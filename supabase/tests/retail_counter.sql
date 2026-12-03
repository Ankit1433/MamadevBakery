\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('98100000-0000-0000-0000-000000000001', 'retail-staff@example.invalid', '{"name":"Retail Clerk"}'),
  ('98100000-0000-0000-0000-000000000002', 'retail-buyer@example.invalid', '{"name":"Retail Buyer"}'),
  ('98100000-0000-0000-0000-000000000003', 'retail-other@example.invalid', '{"name":"Other Buyer"}');
insert into public.roles(user_id, role) values ('98100000-0000-0000-0000-000000000001', 'admin');
insert into public.products(id, category_id, name, price, mrp, cost) select
  '98100000-0000-0000-0000-000000000010', category_id, 'QA Multipack', 6000, 6000, 3000
from public.products order by id limit 1;
insert into public.inventory_batches(id, product_id, quantity)
values ('98100000-0000-0000-0000-000000000011', '98100000-0000-0000-0000-000000000010', 24);

set local role authenticated;
select set_config('request.jwt.claim.sub','98100000-0000-0000-0000-000000000001',true);
do $$
begin
  if public.retail_counter_features() then raise exception 'Retail operations are enabled by default'; end if;
end;
$$;
select public.save_retail_counter_enabled(true);
do $$
declare
  product constant uuid := '98100000-0000-0000-0000-000000000010';
  original constant uuid := '98100000-0000-0000-0000-000000000012';
  repay constant uuid := '98100000-0000-0000-0000-000000000013';
  clerk constant uuid := '98100000-0000-0000-0000-000000000001';
  buyer constant uuid := '98100000-0000-0000-0000-000000000002';
  third_party constant uuid := '98100000-0000-0000-0000-000000000003';
  usdhr uuid;
  unit uuid;
  bill jsonb;
  bill_id uuid;
  magnified jsonb;
  invoice jsonb;
  note jsonb;
  sale_key uuid;
  cash_start bigint;
  actual_cash bigint;
  day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  cash_start := (public.get_shop_cash_day(day) #>> '{figures,counter_cash}')::bigint;
  usdhr := public.approve_shop_credit('retail-buyer@example.invalid', 50000);
  unit := public.save_counter_unit(null, product, 'Half dozen', 6, true);
  perform public.save_counter_unit(unit, product, 'Half dozen', 6, true);
  perform public.save_counter_invoice_template('itemized', 'Test seller', 'Surat', '', '');
  perform public.save_retail_product_tax(product, '1905', 500);
  magnified := jsonb_build_array(jsonb_build_object('product_id', product, 'unit_id', unit,
    'quantity', 1, 'base_quantity', 6));
  begin
    perform public.place_retail_counter_order(gen_random_uuid(),
      jsonb_set(magnified, '{0,base_quantity}', '4'), 'udhar', usdhr, 24000);
    raise exception 'A false base count was accepted.';
  exception when sqlstate 'PT409' then null;
  end;

  bill := public.place_retail_counter_order(original, magnified, 'udhar', usdhr, 36000);
  bill_id := (bill ->> 'id')::uuid;
  if (bill ->> 'payment_due')::bigint <> 0 or bill ->> 'tender' <> 'udhar'
    or (bill ->> 'paid_without_cash')::bigint <> 36000
    or (public.place_retail_counter_order(original, magnified, 'udhar', usdhr, 36000) ->> 'id')::uuid <> bill_id
    then raise exception 'Udhar counter sale totals or retry are incorrect.'; end if;
  if (public.get_shop_cash_day(day) #>> '{figures,counter_cash}')::bigint <> cash_start then
    raise exception 'Udhar sale recorded phantom cash.';
  end if;
  begin
    perform public.place_retail_counter_order(gen_random_uuid(),magnified,'udhar',usdhr,36000);
    raise exception 'The Udhar limit was bypassed.';
  exception when sqlstate 'PT409' then null;
  end;
  begin
    perform public.update_order(bill_id, 'refunded');
    raise exception 'Legacy full refund bypassed the account ledger.';
  exception when sqlstate 'PT409' then null;
  end;
  invoice := public.get_counter_invoice(bill_id);
  if (invoice #>> '{lines,0,hsn}') is distinct from '1905' or
    (invoice #>> '{lines,0,estimated_gst}')::bigint is distinct from 1714::bigint then
    raise exception 'Incorrect snapshotted HSN or GST estimate.';
  end if;
  perform public.save_retail_product_tax(product, '1906', 1000);
  if public.get_counter_invoice(bill_id) is distinct from invoice then
    raise exception 'Old invoice changed when HSN/rate was updated.';
  end if;

  perform public.record_shop_credit_entry(repay, usdhr, day, -33000, 'QA partial payment');
  if public.preview_counter_item_return(bill_id, jsonb_build_object(product::text, 2)) <> 12000 then
    raise exception 'Counter return preview did not use the original order price.';
  end if;
  note := public.record_counter_item_return(bill_id, repay,
    jsonb_build_object(product::text, 2), 'Return prepaid units');
  if (note ->> 'amount')::bigint <> 12000 or note ->> 'settlement' <> 'udhar'
    or public.record_counter_item_return(bill_id, repay,
      jsonb_build_object(product::text, 2), 'Return prepaid units') is distinct from note then
    raise exception 'Udhar return did not reverse debt and paid balance exactly once.';
  end if;

  perform set_config('request.jwt.claim.sub', buyer::text, true);
  if (public.get_my_store_credit() ->> 'balance')::bigint <> 9000 then
    raise exception 'The approved customer did not receive prepaid refund value.';
  end if;
  begin
    perform public.counter_retail_options();
    raise exception 'A customer can see staff account data.';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub', third_party::text, true);
  if (public.get_my_store_credit() ->> 'balance')::bigint <> 0 then
    raise exception 'Credit balance leaked between customers.';
  end if;
  perform set_config('request.jwt.claim.sub', clerk::text, true);

  bill := public.place_retail_counter_order(gen_random_uuid(),
    jsonb_build_array(jsonb_build_object('product_id',product,'quantity',1,'base_quantity',1)),
    'store_credit',usdhr,6000);
  if (bill ->> 'payment_due')::bigint <> 0 or bill ->> 'tender' <> 'store_credit' then
    raise exception 'Store credit sale recorded cash.';
  end if;
  note := public.record_counter_item_return((bill ->> 'id')::uuid, gen_random_uuid(),
    jsonb_build_object(product::text, 1), 'Credit sale return');
  if note ->> 'settlement' <> 'store_credit' then
    raise exception 'Store credit was convertible to cash.';
  end if;

  bill := public.place_order(jsonb_build_object('request_id','qa-exchange-retail',
    'fulfillment','counter','payment','cash','items',jsonb_build_object(product::text,2)));
  bill_id := (bill ->> 'id')::uuid;
  begin
    perform public.record_counter_item_return(bill_id,gen_random_uuid(),jsonb_build_object(product::text,3),'Too many units');
    raise exception 'A return exceeded its sale.';
  exception when sqlstate 'PT409' then null; end;
  sale_key := gen_random_uuid();
  begin
    perform public.record_counter_item_return(bill_id,sale_key,jsonb_build_object(product::text,1),
      'Exchange one for two',jsonb_build_object(product::text,2),null,11000,6000);
    raise exception 'Exchange accepted a stale settlement quote.';
  exception when sqlstate 'PT409' then null; end;
  note := public.record_counter_item_return(bill_id,sale_key,jsonb_build_object(product::text,1),
    'Exchange one for two',jsonb_build_object(product::text,2),null,12000,6000);
  if (note ->> 'cash_difference')::bigint <> 6000 or note ->> 'exchange_order_id' is null then
    raise exception 'Exchange difference is incorrect.';
  end if;
  begin
    perform public.update_order(bill_id, 'refunded');
    raise exception 'Legacy full refund bypassed the partial return.';
  exception when sqlstate 'PT409' then null;
  end;
  actual_cash := (public.get_shop_cash_day(day) #>> '{figures,counter_cash}')::bigint;
  if actual_cash - cash_start <> 24000 then raise exception 'Exchange cash collections incorrectly recorded.'; end if;
end;
$$;

reset role;
do $$
begin
  begin
    delete from auth.users where id = '98100000-0000-0000-0000-000000000002';
    raise exception 'Closing an account orphaned an outstanding retail balance.';
  exception when sqlstate 'PT409' then null;
  end;
  if (select quantity from public.inventory_batches where id = '98100000-0000-0000-0000-000000000011')
    is distinct from 13 then raise exception 'Sales or exchange used the wrong stock quantity.'; end if;
  if exists (select 1 from public.refunds r join public.payments p on p.id = r.payment_id
    join bakery_private.counter_item_returns n on n.order_id = p.order_id)
    then raise exception 'A return was counted twice across refund ledgers.'; end if;
end;
$$;
set constraints all immediate;
rollback;
