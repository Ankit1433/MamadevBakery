-- Build v1.3 records through the same authenticated functions used by the till.
begin;

insert into auth.users (id, email, raw_user_meta_data)
values ('91000000-0000-0000-0000-000000000010', 'v13-credit@example.invalid', '{"name":"Upgrade Credit Buyer"}');

insert into public.store_settings (key, value) values ('business_analytics', 'true')
on conflict (key) do update set value = excluded.value;

set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000003';
do $$
declare
  product constant uuid := '91000000-0000-0000-0000-000000000005';
  day date := (now() at time zone 'Asia/Kolkata')::date;
  account uuid;
  unit uuid;
  sale jsonb;
begin
  perform public.save_retail_counter_enabled(true);
  perform public.save_counter_invoice_template('itemized', 'Upgrade Fixture', 'Surat', '', '');
  perform public.save_retail_product_tax(product, '1905', 500);
  account := public.approve_shop_credit('v13-credit@example.invalid', 20000);
  unit := public.save_counter_unit(null, product, 'Fixture Pair', 2, true);
  sale := public.place_retail_counter_order(
    '91000000-0000-0000-0000-000000000011',
    jsonb_build_array(jsonb_build_object('product_id', product, 'unit_id', unit,
      'quantity', 1, 'base_quantity', 2)),
    'udhar', account, 10000
  );
  perform public.record_shop_credit_entry(
    '91000000-0000-0000-0000-000000000012', account, day, -10000, 'v1.3 retained repayment'
  );
  perform public.record_counter_item_return((sale->>'id')::uuid,
    '91000000-0000-0000-0000-000000000013', jsonb_build_object(product::text, 1),
    'v1.3 retained partial return'
  );
  perform public.set_bakery_owner_day_goals(day, 120000, 3500);
end
$$;
reset role;

alter view bakery_upgrade_qa.live_records rename to v12_records;
create view bakery_upgrade_qa.v13_sale as
  select order_id from bakery_private.counter_retail_orders
    where request_id = '91000000-0000-0000-0000-000000000011';

create view bakery_upgrade_qa.live_records as
  select * from bakery_upgrade_qa.v12_records
  union all select 'v1.3 role holder', to_jsonb(u) from auth.users u
    where u.id = '91000000-0000-0000-0000-000000000010'
  union all select 'v1.3 retail order', to_jsonb(o) from bakery_private.counter_retail_orders o
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 converted sale', to_jsonb(o) from public.orders o
    join bakery_upgrade_qa.v13_sale s on o.id = s.order_id
  union all select 'v1.3 order lines', to_jsonb(i) from public.order_items i
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 payment', to_jsonb(p) from public.payments p
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 settlement', to_jsonb(t) from bakery_private.counter_retail_tenders t
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 invoice', to_jsonb(i) from bakery_private.counter_invoices i
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 existing return', to_jsonb(r) from bakery_private.counter_item_returns r
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 returned units', to_jsonb(l) from bakery_private.counter_item_return_lines l
    join bakery_private.counter_item_returns r on r.id = l.return_id
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 account', to_jsonb(a) from bakery_private.shop_credit_accounts a
    where a.user_id = '91000000-0000-0000-0000-000000000010'
  union all select 'v1.3 account ledger', to_jsonb(e) from bakery_private.shop_credit_entries e
    join bakery_private.shop_credit_accounts a on a.id = e.account_id
    where a.user_id = '91000000-0000-0000-0000-000000000010'
  union all select 'v1.3 store credit', to_jsonb(c) from bakery_private.store_credit_entries c
    join bakery_upgrade_qa.v13_sale using (order_id)
  union all select 'v1.3 daily goals', to_jsonb(g) from bakery_private.analytics_daily_goals g;

truncate bakery_upgrade_qa.previous_records;
insert into bakery_upgrade_qa.previous_records select * from bakery_upgrade_qa.live_records;
commit;
