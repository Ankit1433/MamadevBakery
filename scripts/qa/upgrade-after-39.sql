-- Keep the previous till and customer APIs usable after the addressable upgrade.
begin;
select set_config('bakery.qa.v13_order', (select order_id::text from bakery_upgrade_qa.v13_sale), true);

set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000003';
do $$
declare
  sale_id uuid := current_setting('bakery.qa.v13_order')::uuid;
  product constant text := '91000000-0000-0000-0000-000000000005';
  receipt jsonb;
  replacement jsonb;
  invoice jsonb;
  day date := (now() at time zone 'Asia/Kolkata')::date;
  summary jsonb;
begin
  receipt := public.get_counter_retail_sale(sale_id);
  invoice := public.get_counter_invoice(sale_id);
  replacement := public.record_counter_item_return(
    sale_id, '91000000-0000-0000-0000-000000000013',
    jsonb_build_object(product, 1), 'v1.3 retained partial return'
  );
  summary := public.get_bakery_owner_day(day);
  if receipt->>'tender' is distinct from 'udhar'
    or receipt->>'paid_without_cash' is distinct from '10000'
    or invoice #>> '{lines,0,hsn}' is distinct from '1905'
    or replacement->>'amount' is distinct from '5000'
    or replacement #>> '{lines,0,quantity}' is distinct from '1'
    or summary->>'revenue_goal_paise' is distinct from '120000'
    or summary->>'margin_goal_bps' is distinct from '3500' then
    raise exception 'Upgrade changed retained retail, invoice, or daily-goal records';
  end if;
end
$$;

set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000010';
do $$
begin
  if public.get_my_store_credit()->>'balance' is distinct from '5000' then
    raise exception 'Upgrade changed retained customer store credit';
  end if;
end
$$;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000002';
do $$
begin
  if public.get_my_store_credit()->>'balance' is distinct from '0' then
    raise exception 'Upgrade exposed another customer’s store credit';
  end if;
  begin
    perform public.get_counter_invoice(current_setting('bakery.qa.v13_order')::uuid);
    raise exception 'Upgrade exposed another customer’s staff invoice';
  exception when insufficient_privilege then null;
  end;
end
$$;
rollback;
