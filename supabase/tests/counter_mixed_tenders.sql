begin;

insert into auth.users(id,email)
values ('ac140000-0000-0000-0000-000000000001','mixed-cashier@example.invalid'),
       ('ac140000-0000-0000-0000-000000000002','mixed-customer@example.invalid'),
       ('ac140000-0000-0000-0000-000000000007','mixed-other-clerk@example.invalid');
insert into public.roles(user_id,role)
values ('ac140000-0000-0000-0000-000000000001','admin');
insert into bakery_private.staff_members(user_id,role,active)
values ('ac140000-0000-0000-0000-000000000007','cashier',true);

set local role authenticated;
set local request.jwt.claim.sub = 'ac140000-0000-0000-0000-000000000001';

do $$
declare
  item constant uuid := '20000000-0000-0000-0000-000000000001';
  receipt constant uuid := 'ac140000-0000-0000-0000-000000000004';
  lines jsonb := jsonb_build_array(jsonb_build_object('product_id',item,'quantity',2,'base_quantity',1));
  tenders constant jsonb := '{"cash":1500,"upi":2000,"card":1500,"udhar":2000,"store_credit":2000}';
  business_day date := (now() at time zone 'Asia/Kolkata')::date;
  account uuid;
  seed_sale uuid;
  bill jsonb;
  sale uuid;
  first_return jsonb;
  before_figures jsonb;
  figures jsonb;
  before_stock integer;
begin
  perform public.save_retail_counter_enabled(true);
  if public.mixed_counter_enabled() then raise exception 'Split payments must be disabled initially'; end if;
  perform public.save_mixed_counter_enabled(true);
  account := public.approve_shop_credit('mixed-customer@example.invalid', 3500);
  seed_sale := (public.place_retail_counter_order(
    'ac140000-0000-0000-0000-000000000003', jsonb_build_array(lines -> 0 || '{"quantity":1}'),
    'cash', null, 4500) ->> 'id')::uuid;
  perform public.record_counter_item_return(seed_sale, gen_random_uuid(),
    jsonb_build_object(item,1), 'Credit opening return', null, account);
  before_figures := public.get_shop_cash_day(business_day) -> 'figures';
  select (p ->> 'stock')::integer into before_stock from jsonb_array_elements(public.list_products()) p
    where p ->> 'id' = item::text;

  begin
    perform public.place_mixed_counter_order(receipt, lines, tenders, account, 9000, 2000, false);
    raise exception 'An unverified UPI receipt was accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.place_mixed_counter_order(receipt, lines, tenders, account, 8999, 2000, true);
    raise exception 'A mismatched tender total was accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.place_mixed_counter_order(receipt, lines, tenders, account, 9000, 1499, true);
    raise exception 'Insufficient cash was accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.place_mixed_counter_order(receipt, lines,
      tenders || '{"cash":1000}', account, 8500, 2000, true);
    raise exception 'Client-supplied lower price was accepted';
  exception when sqlstate 'PT409' then null; end;
  if (select (p ->> 'stock')::integer from jsonb_array_elements(public.list_products()) p
    where p ->> 'id' = item::text) <> before_stock then raise exception 'Invalid requests moved stock'; end if;

  bill := public.place_mixed_counter_order(receipt, lines, tenders, account, 9000, 2000, true);
  sale := (bill ->> 'id')::uuid;
  perform set_config('app.test_mixed_owner_sale', sale::text, true);
  if bill ->> 'tender' <> 'mixed' or (bill ->> 'change_due')::integer <> 500
    or jsonb_array_length(bill -> 'tenders') <> 5 then raise exception 'Invalid mixed sale receipt: %', bill; end if;
  if (public.get_counter_retail_sale(sale) -> 'tenders') is distinct from (bill -> 'tenders')
    then raise exception 'Receipt does not reflect the mixed ledger'; end if;
  if not (public.get_my_counter_shortcuts() -> 'popular_product_ids') @> jsonb_build_array(item)
    or not exists (
      select 1 from jsonb_array_elements(public.get_my_counter_shortcuts() -> 'recent') recent
      where recent->>'id' = sale::text
    ) then raise exception 'Counter shortcuts did not include the clerk sale'; end if;
  if public.place_mixed_counter_order(receipt, lines, tenders, account, 9000, 2000, true)->>'id' <> sale::text
    then raise exception 'Sale retry produced a different order'; end if;
  if (select (p ->> 'stock')::integer from jsonb_array_elements(public.list_products()) p
    where p ->> 'id' = item::text) <> before_stock - 2 then raise exception 'Retry duplicated stock movement'; end if;
  begin
    perform public.place_mixed_counter_order(receipt, lines, tenders, account, 9000, 2200, true);
    raise exception 'Conflicting retry accepted';
  exception when sqlstate 'PT409' then null; end;
  begin
    perform public.place_mixed_counter_order(gen_random_uuid(), lines, tenders, account, 9000, 2000, true);
    raise exception 'A second sale exceeded the Udhar limit';
  exception when sqlstate 'PT409' then null; end;

  -- Once a customer has paid down part of their Udhar, only outstanding debt
  -- can be reduced; the rest of the debt-funded refund becomes store credit.
  perform public.record_shop_credit_entry(gen_random_uuid(),account,business_day,-500,'Test repayment');
  first_return := public.record_counter_item_return(sale, 'ac140000-0000-0000-0000-000000000005',
    jsonb_build_object(item,1), 'Partial return');
  if first_return ->> 'settlement' <> 'mixed' or not (first_return -> 'refund_tenders' @>
    '[{"method":"udhar","amount":1500},{"method":"store_credit","amount":2500},{"method":"card","amount":500}]'::jsonb)
    then raise exception 'Invalid partial settlement: %', first_return; end if;
  if public.record_counter_item_return(sale,'ac140000-0000-0000-0000-000000000005',
      jsonb_build_object(item,1), 'Partial return') is distinct from first_return
    then raise exception 'Partial return retry disagreed'; end if;
  perform public.record_counter_item_return(sale,'ac140000-0000-0000-0000-000000000006',
    jsonb_build_object(item,1), 'Finish return');
  if public.get_counter_retail_sale(sale)->>'status' <> 'refunded'
    then raise exception 'Completed return did not refund order'; end if;
  figures := public.get_shop_cash_day(business_day) -> 'figures';
  if (figures ->> 'counter_cash')::bigint - (before_figures ->> 'counter_cash')::bigint <> 1500
    or (figures ->> 'upi')::bigint - (before_figures ->> 'upi')::bigint <> 2000
    or (figures ->> 'card')::bigint - (before_figures ->> 'card')::bigint <> 1500
    or (figures ->> 'cash_refunds')::bigint - (before_figures ->> 'cash_refunds')::bigint <> 1500
    or (figures ->> 'upi_item_refunds')::bigint - (before_figures ->> 'upi_item_refunds')::bigint <> 2000
    or (figures ->> 'card_item_refunds')::bigint - (before_figures ->> 'card_item_refunds')::bigint <> 1500
    then raise exception 'Cash close did not reconcile original methods: %', figures; end if;
end;
$$;

set local request.jwt.claim.sub = 'ac140000-0000-0000-0000-000000000002';
do $$
begin
  begin
    perform public.mixed_counter_enabled();
    raise exception 'Customer reached the staff mixed counter';
  exception when insufficient_privilege then null; end;
  if (public.get_my_store_credit()->>'balance')::bigint <> 5000 then
    raise exception 'Returned store credit did not preserve the original balance and settled Udhar';
  end if;
end;
$$;

set local request.jwt.claim.sub = 'ac140000-0000-0000-0000-000000000007';
do $$
declare
  item constant uuid := '20000000-0000-0000-0000-000000000001';
  before uuid := current_setting('app.test_mixed_owner_sale')::uuid;
  bill jsonb;
begin
  if jsonb_array_length(public.get_my_counter_shortcuts() -> 'recent') <> 0 then
    raise exception 'Counter shortcuts exposed another clerk’s receipt';
  end if;
  begin
    perform public.get_counter_invoice(before);
    raise exception 'Cashier retrieved another clerk’s counter invoice';
  exception when insufficient_privilege then null; end;
  begin
    perform public.save_mixed_counter_enabled(false);
    raise exception 'Cashier was able to change split tender settings';
  exception when insufficient_privilege then null; end;
  bill := public.place_mixed_counter_order(gen_random_uuid(),
    jsonb_build_array(jsonb_build_object('product_id',item,'quantity',1,'base_quantity',1)),
    '{"cash":2500,"card":2000}',null,4500,2500,false);
  if bill->>'tender' <> 'mixed' or (bill->>'change_due')::bigint <> 0 then
    raise exception 'Cashier could not complete approved split tender sale';
  end if;
end;
$$;

rollback;
