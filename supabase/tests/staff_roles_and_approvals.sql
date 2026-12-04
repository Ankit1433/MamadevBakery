begin;

insert into auth.users(id,email,raw_user_meta_data) values
 ('94200000-0000-0000-0000-000000000001','owner@example.invalid','{"name":"Shop owner"}'),
 ('94200000-0000-0000-0000-000000000002','legacy@example.invalid','{"name":"Legacy administrator"}'),
 ('94200000-0000-0000-0000-000000000003','cashier@example.invalid','{"name":"Cashier"}'),
 ('94200000-0000-0000-0000-000000000004','inventory@example.invalid','{"name":"Inventory operator"}'),
 ('94200000-0000-0000-0000-000000000005','shopper@example.invalid','{"name":"Test buyer"}');
insert into public.roles(user_id,role) values
 ('94200000-0000-0000-0000-000000000001','admin'), ('94200000-0000-0000-0000-000000000002','admin');
select bakery_private.bootstrap_staff_owner('94200000-0000-0000-0000-000000000001');
insert into public.categories(id,name) values ('94200000-0000-0000-0000-000000000010','Role test category');
insert into public.products(id,category_id,name,price,mrp,cost)
values ('94200000-0000-0000-0000-000000000011','94200000-0000-0000-0000-000000000010',
  'Role test product', 575, 600, 150);
insert into public.inventory_batches(product_id,quantity)
values ('94200000-0000-0000-0000-000000000011', 25);
insert into public.orders(id,user_id,created_by,request_id,request_payload,fulfillment,status,payment,subtotal,customer,address,phone,instructions)
values ('94200000-0000-0000-0000-000000000012','94200000-0000-0000-0000-000000000005',
  '94200000-0000-0000-0000-000000000005','role-test-delivery','{}','delivery','placed','cash',575,
  'Test Buyer','Fixture private address','0001234567','Fixture private instructions');
insert into public.orders(id,created_by,request_id,request_payload,fulfillment,status,payment,subtotal,customer)
values ('94200000-0000-0000-0000-000000000014','94200000-0000-0000-0000-000000000002',
  'role-other-counter','{}','counter','delivered','cash',575,'Counter sale');
insert into public.order_items(order_id,product_id,name,quantity,unit_price,unit_cost)
values ('94200000-0000-0000-0000-000000000012','94200000-0000-0000-0000-000000000011','Test product',1,575,150);
update public.store_settings set value = 'true' where key in ('offline_billing','retail_counter');
create temp table approval_test_ids(name text primary key, id uuid);
grant all on approval_test_ids to authenticated;

set local role authenticated;
select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000001',true);
select public.set_staff_account('cashier@example.invalid','cashier',true);
select public.set_staff_account('inventory@example.invalid','inventory',true);
select public.save_staff_approval_threshold('stock',5);
select public.save_staff_approval_threshold('refund',200);
select public.save_staff_approval_threshold('credit_limit',10000);
select public.save_staff_approval_threshold('discount',200);

do $$
begin
  if not public.staff_can('staff_management') or public.staff_access()->>'role' <> 'owner' then
    raise exception 'Owner role missing';
  end if;
  begin
    perform public.set_staff_account('owner@example.invalid','cashier',false);
    raise exception 'Owner was allowed to remove their own access';
  exception when insufficient_privilege then null;
  end;
end
$$;

select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000002',true);
do $$
begin
  if not public.is_admin() or public.staff_access()->>'role' <> 'administrator' then
    raise exception 'Existing administrator lost full operations';
  end if;
  begin
    perform public.approve_shop_credit('shopper@example.invalid',15000);
    raise exception 'Administrator changed credit beyond threshold without approval';
  exception when sqlstate 'PT428' then null;
  end;
  begin
    perform public.save_growth_coupon('{"code":"ROLE-COUPON","amount":300}');
    raise exception 'Administrator set exceptional discount without approval';
  exception when sqlstate 'PT428' then null;
  end;
  begin
    perform public.resolve_staff_approval(gen_random_uuid(), true);
    raise exception 'Administrator bypassed owner review';
  exception when insufficient_privilege then null;
  end;
end
$$;

select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000003',true);
select set_config('request.jwt.claims', jsonb_build_object(
  'session_id','94200000-0000-0000-0000-000000000090',
  'amr',jsonb_build_array(jsonb_build_object('method','password','timestamp', floor(extract(epoch from now()))))
)::text,true);
do $$
declare
  fixture jsonb;
  v_sale jsonb;
  v_detail text;
  v_approval uuid;
begin
  if public.is_admin() or not public.staff_can('counter') or public.staff_can('inventory') then
    raise exception 'Cashier permission matrix incorrect';
  end if;
  if not public.record_staff_login() or public.record_staff_login() then
    raise exception 'Staff login did not deduplicate Auth session';
  end if;
  select item into fixture from jsonb_array_elements(public.list_orders(true)) item
  where item->>'id' = '94200000-0000-0000-0000-000000000012';
  if fixture is null or fixture->>'address' <> '' or fixture->>'phone' <> ''
    or fixture->>'instructions' <> '' or fixture #>> '{lines,0,unit_cost}' <> '0' then
    raise exception 'Cashier order contains private address or cost';
  end if;
  if exists (select from public.orders where id = '94200000-0000-0000-0000-000000000012') then
    raise exception 'Cashier accessed raw shopper order through RLS';
  end if;
  begin
    perform public.get_counter_retail_sale('94200000-0000-0000-0000-000000000014');
    raise exception 'Cashier accessed another clerk’s counter receipt';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.list_delivery_operations();
    raise exception 'Cashier bypassed delivery address restriction';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.set_staff_account('cashier@example.invalid','owner',true);
    raise exception 'Cashier elevated own role';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.roles(user_id,role) values (auth.uid(),'admin');
    raise exception 'Cashier inserted a legacy role';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.shop_financial_snapshot();
    raise exception 'Cashier accessed accounting';
  exception when insufficient_privilege then null;
  end;
  v_sale := public.place_order('{"fulfillment":"counter","payment":"cash","request_id":"role-counter",
    "items":{"94200000-0000-0000-0000-000000000011":2},"total":1}');
  if (v_sale #>> '{quote,subtotal}')::int <> 1150 or v_sale #>> '{lines,0,unit_cost}' <> '0'
    or public.place_order('{"fulfillment":"counter","payment":"cash","request_id":"role-counter",
    "items":{"94200000-0000-0000-0000-000000000011":2}}')->>'id' is distinct from v_sale->>'id' then
    raise exception 'Cashier checkout bypassed price or retry controls';
  end if;
  begin
    perform public.record_counter_item_return((v_sale->>'id')::uuid,'94200000-0000-0000-0000-000000000013',
      '{"94200000-0000-0000-0000-000000000011":1}','Role test return');
    raise exception 'Cashier returned above threshold without approval';
  exception when sqlstate 'PT428' then
    get stacked diagnostics v_detail = PG_EXCEPTION_DETAIL;
  end;
  v_approval := public.request_staff_approval('refund',v_detail::jsonb->'payload','Check test return');
  insert into approval_test_ids values ('return_approval',v_approval),('return_order',(v_sale->>'id')::uuid);
  if public.request_staff_approval('refund',v_detail::jsonb->'payload','Check test return again') <> v_approval then
    raise exception 'Identical approval request duplicated';
  end if;
end
$$;

select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000004',true);
do $$
declare
  v_detail text;
begin
  if not public.staff_can('inventory') or not public.staff_can('purchases')
    or public.staff_can('accounting') then
    raise exception 'Inventory permission matrix incorrect';
  end if;
  perform public.list_shop_inventory_batches('94200000-0000-0000-0000-000000000011');
  perform public.list_shop_purchase_orders();
  begin
    perform public.list_orders(true);
    raise exception 'Inventory operator accessed customer order detail';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.shop_financial_snapshot();
    raise exception 'Inventory operator accessed accounting';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.adjust_stock('94200000-0000-0000-0000-000000000011',7,'Stock count estimate',null);
    raise exception 'Inventory adjusted above threshold without approval';
  exception when sqlstate 'PT428' then
    get stacked diagnostics v_detail = PG_EXCEPTION_DETAIL;
  end;
  insert into approval_test_ids values ('stock_approval',
    public.request_staff_approval('stock',v_detail::jsonb->'payload','Check fixture stock'));
  if exists (select from jsonb_array_elements(public.get_staff_approvals()->'requests') row
    where row->>'kind' = 'refund') then
    raise exception 'Inventory operator saw another clerk’s approval';
  end if;
end
$$;

select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000001',true);
select public.resolve_staff_approval((select id from approval_test_ids where name='return_approval'), true);
select public.resolve_staff_approval((select id from approval_test_ids where name='stock_approval'), true);
select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000004',true);
do $$
begin
  begin
    perform public.adjust_stock('94200000-0000-0000-0000-000000000011',8,'Stock count estimate',null);
    raise exception 'Approval reused on modified stock amount';
  exception when sqlstate 'PT428' then null;
  end;
  perform public.adjust_stock('94200000-0000-0000-0000-000000000011',7,'Stock count estimate',null);
  begin
    perform public.adjust_stock('94200000-0000-0000-0000-000000000011',7,'Stock count estimate',null);
    raise exception 'Single-use approval was reused';
  exception when sqlstate 'PT428' then null;
  end;
end
$$;

select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000003',true);
select public.record_counter_item_return((select id from approval_test_ids where name='return_order'),
  '94200000-0000-0000-0000-000000000013','{"94200000-0000-0000-0000-000000000011":1}','Role test return');
select public.record_counter_item_return((select id from approval_test_ids where name='return_order'),
  '94200000-0000-0000-0000-000000000013','{"94200000-0000-0000-0000-000000000011":1}','Role test return');

select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000001',true);
select public.set_staff_account('legacy@example.invalid','administrator',false);
select set_config('request.jwt.claim.sub','94200000-0000-0000-0000-000000000002',true);
do $$
begin
  if public.is_admin() or public.staff_access() is not null then
    raise exception 'Deactivated legacy admin retained staff access';
  end if;
  if public.customer_account_deletion_available() then
    raise exception 'Deactivated staff could remove their retained business identity';
  end if;
end
$$;

reset role;
do $$
begin
  if (select count(*) from bakery_private.counter_item_returns
      where id='94200000-0000-0000-0000-000000000013') <> 1
    or (select count(*) from bakery_private.staff_approval_requests where status='used'
      and id in (select id from approval_test_ids)) <> 2 then
    raise exception 'Approved operations failed to reconcile or duplicated';
  end if;
end
$$;
rollback;
