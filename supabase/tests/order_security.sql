\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('90000000-0000-0000-0000-000000000001', 'qa-customer@example.invalid', '{"name":"QA Customer"}'),
  ('90000000-0000-0000-0000-000000000002', 'qa-other@example.invalid', '{"name":"QA Other"}'),
  ('90000000-0000-0000-0000-000000000003', 'qa-staff@example.invalid', '{"name":"QA Staff"}');
insert into public.roles (user_id, role) values
  ('90000000-0000-0000-0000-000000000003', 'admin');

set local role anon;
do $$
declare
  item jsonb;
begin
  select value into item
  from jsonb_array_elements(public.list_products(false))
  where value->>'id' = '20000000-0000-0000-0000-000000000001';
  if item is null or item->>'price' is distinct from '4500' or item->>'cost' is distinct from '0' then
    raise exception 'Guest catalog must return only the expected public amounts, got %', item;
  end if;

  begin
    perform public.place_order('{"fulfillment":"pickup","request_id":"qa-anonymous","items":{"20000000-0000-0000-0000-000000000001":1}}');
    raise exception 'An anonymous account placed an order';
  exception when insufficient_privilege then
    null;
  end;
end
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '90000000-0000-0000-0000-000000000001', true);

do $$
declare
  product_id constant uuid := '20000000-0000-0000-0000-000000000001';
  zone_id constant uuid := '30000000-0000-0000-0000-000000000001';
  address_id constant uuid := '90000000-0000-0000-0000-000000000004';
  item_stock integer;
  request jsonb;
  quote jsonb;
  placed jsonb;
  retry jsonb;
  stock_after integer;
begin
  if not exists (select 1 from public.profiles where id = auth.uid()) then
    raise exception 'Authentication signup did not create a profile';
  end if;

  insert into public.customer_addresses (id, label, line, phone, zone_id)
  values (address_id, 'Home', '12 Udhna Gam, Surat', '+919000000001', zone_id);

  request := jsonb_build_object(
    'items', jsonb_build_object(product_id::text, 5),
    'fulfillment', 'delivery',
    'address_id', address_id,
    'request_id', 'qa-delivery-001',
    'payment', 'cash',
    'subtotal', 1,
    'delivery', 0,
    'discount', 22500
  );

  quote := public.quote_order(request);
  if quote->>'subtotal' is distinct from '22500'
      or quote->>'delivery' is distinct from '3000'
      or quote->>'discount' is distinct from '0' then
    raise exception 'Database quote must use catalog and zone amounts, got %', quote;
  end if;

  begin
    perform public.quote_order(request || jsonb_build_object(
      'items', jsonb_build_object(product_id::text, 1)
    ));
    raise exception 'Delivery below the configured minimum was quoted';
  exception when invalid_parameter_value then
    null;
  end;

  begin
    perform public.quote_order((request - 'address_id') || jsonb_build_object(
      'address', jsonb_build_object(
        'label', 'Other', 'line', '12 Unserved Locality, Surat',
        'phone', '+919000000001', 'zone_id', zone_id
      )
    ));
    raise exception 'An address outside the selected zone was quoted';
  exception when invalid_parameter_value then
    null;
  end;

  begin
    perform public.place_order(request || '{"fulfillment":"counter"}');
    raise exception 'A customer created a staff-only counter sale';
  exception when insufficient_privilege then
    null;
  end;

  select (value->>'stock')::integer into strict item_stock
  from jsonb_array_elements(public.list_products(false))
  where value->>'id' = product_id::text;
  perform set_config('qa.stock_before', item_stock::text, true);

  placed := public.place_order(request);
  retry := public.place_order(request);
  if placed->>'id' is null or retry->>'id' is distinct from placed->>'id'
      or placed->>'status' is distinct from 'placed'
      or placed->'quote'->>'subtotal' is distinct from '22500'
      or placed->'lines'->0->>'unit_price' is distinct from '4500'
      or placed->'lines'->0->>'unit_cost' is distinct from '0' then
    raise exception 'Receipt must use catalog amounts and retries must return the same order';
  end if;

  select (value->>'stock')::integer into strict stock_after
  from jsonb_array_elements(public.list_products(false))
  where value->>'id' = product_id::text;
  if stock_after is distinct from item_stock - 5 then
    raise exception 'Existing order retry changed inventory';
  end if;

  begin
    perform public.place_order(request || jsonb_build_object(
      'items', jsonb_build_object(product_id::text, 6)
    ));
    raise exception 'A different basket reused an existing request ID';
  exception when invalid_parameter_value then
    null;
  end;

  perform set_config('qa.order_id', placed->>'id', true);
  if not exists (select 1 from public.orders where id = (placed->>'id')::uuid) then
    raise exception 'Order owner cannot see their order';
  end if;

  begin
    perform public.update_order((placed->>'id')::uuid, 'confirmed');
    raise exception 'A customer confirmed an order';
  exception when insufficient_privilege then
    null;
  end;

  begin
    perform public.adjust_stock(product_id, 5, 'QA fixture');
    raise exception 'A customer adjusted inventory';
  exception when insufficient_privilege then
    null;
  end;

  begin
    perform public.list_inventory_movements(product_id);
    raise exception 'A customer received stock movement history';
  exception when insufficient_privilege then
    null;
  end;
end
$$;

select set_config('request.jwt.claim.sub', '90000000-0000-0000-0000-000000000002', true);
do $$
begin
  if exists (select 1 from public.orders where id = current_setting('qa.order_id')::uuid) then
    raise exception 'An unrelated customer can see an order';
  end if;
  if jsonb_array_length(public.list_orders(false)) <> 0 then
    raise exception 'An unrelated customer received orders from list_orders';
  end if;
  if exists (select 1 from public.customer_addresses) then
    raise exception 'An unrelated customer can see another address';
  end if;

  begin
    perform public.list_orders(true);
    raise exception 'A customer listed all orders';
  exception when insufficient_privilege then
    null;
  end;
end
$$;

select set_config('request.jwt.claim.sub', '90000000-0000-0000-0000-000000000003', true);
do $$
declare
  order_id constant uuid := current_setting('qa.order_id')::uuid;
  product_id constant uuid := '20000000-0000-0000-0000-000000000001';
  order_data jsonb;
  counter_sale jsonb;
  restored_stock integer;
  recorded_stock jsonb;
begin
  begin
    perform public.update_order(order_id, 'delivered');
    raise exception 'A placed order was delivered without fulfillment steps';
  exception when invalid_parameter_value then
    null;
  end;
  perform public.update_order(order_id, 'confirmed');
  perform public.assign_delivery(order_id, 'QA Rider', 'QA-01');
  perform public.mark_paid(order_id);
  perform public.update_order(order_id, 'cancelled');

  select value into strict order_data
  from jsonb_array_elements(public.list_orders(true))
  where value->>'id' = order_id::text;
  if order_data->>'status' is distinct from 'cancelled'
      or order_data->>'rider' is distinct from 'QA Rider'
      or order_data->>'paid' is distinct from 'true' then
    raise exception 'Staff mutations must persist in the order, got %', order_data;
  end if;

  select (value->>'stock')::integer into strict restored_stock
  from jsonb_array_elements(public.list_products(false))
  where value->>'id' = product_id::text;
  if restored_stock is distinct from current_setting('qa.stock_before')::integer then
    raise exception 'Cancelling the paid order did not restore the reserved stock';
  end if;

  select jsonb_agg(value order by value->>'kind') into recorded_stock
  from jsonb_array_elements(public.list_inventory_movements(product_id))
  where value->>'order_id' = order_id::text;
  if recorded_stock is null or not recorded_stock @> '[{"kind":"sale","delta":-5},{"kind":"restore","delta":5}]'::jsonb then
    raise exception 'Staff inventory history is missing order sales or restores';
  end if;

  counter_sale := public.place_order(jsonb_build_object(
    'fulfillment', 'counter', 'payment', 'upi', 'request_id', 'qa-counter-001',
    'items', jsonb_build_object(product_id::text, 1)
  ));
  if counter_sale->>'status' is distinct from 'delivered'
      or counter_sale->>'paid' is distinct from 'true'
      or counter_sale->>'payment' is distinct from 'upi'
      or counter_sale->'quote'->>'subtotal' is distinct from '4500' then
    raise exception 'Counter sales must create a settled sale, got %', counter_sale;
  end if;
end
$$;

rollback;
