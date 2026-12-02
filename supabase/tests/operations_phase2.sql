\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('91000000-0000-0000-0000-000000000001', 'shop-qa-buyer@example.invalid', '{"name":"Ops Customer"}'),
  ('91000000-0000-0000-0000-000000000002', 'shop-qa-staff@example.invalid', '{"name":"Ops Staff"}');
insert into public.roles (user_id, role)
values ('91000000-0000-0000-0000-000000000002', 'admin');

set local role anon;
do $$
begin
  if public.get_storefront_settings() -> 'accepting_orders' is distinct from 'true'::jsonb then
    raise exception 'New installation should accept online orders.';
  end if;
  begin
    perform public.list_shop_suppliers();
    raise exception 'Anonymous access to suppliers was accepted.';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '91000000-0000-0000-0000-000000000001', true);
do $$
begin
  begin
    perform public.get_shop_cash_day((now() at time zone 'Asia/Kolkata')::date);
    raise exception 'Customer access to the cash drawer was accepted.';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.receive_shop_purchase('{}');
    raise exception 'Customer access to the receiving function was accepted.';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.import_shop_products('[]');
    raise exception 'Customer access to product import was accepted.';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.get_shop_delivery_report(current_date - 1, current_date);
    raise exception 'Customer access to delivery contribution was accepted.';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '91000000-0000-0000-0000-000000000002', true);

do $$
declare
  product constant uuid := '20000000-0000-0000-0000-000000000001';
  request constant uuid := '91000000-0000-0000-0000-000000000003';
  closing_request constant uuid := '91000000-0000-0000-0000-000000000004';
  movement_request constant uuid := '91000000-0000-0000-0000-000000000005';
  day date := (now() at time zone 'Asia/Kolkata')::date;
  supplier_id uuid;
  purchase_id uuid;
  movement_id uuid;
  closing_id uuid;
  received_before integer;
  received_after integer;
  record_data jsonb;
  previous jsonb;
  figure jsonb;
  delivery_id uuid;
  counter_id uuid;
begin
  supplier_id := public.save_shop_supplier('{"name":"QA Flour Supplier","phone":"9999999999"}');
  if public.list_shop_suppliers() -> 0 ->> 'id' is distinct from supplier_id::text then
    raise exception 'Supplier could not be retrieved.';
  end if;

  select count(*) into received_before from jsonb_array_elements(public.list_inventory_movements(product));
  record_data := jsonb_build_object('request_id', request, 'supplier_id', supplier_id,
    'invoice_number', 'QA-721', 'purchased_on', day, 'lines', jsonb_build_array(
    jsonb_build_object('product_id', product, 'quantity', 4, 'unit_cost', 3540, 'expires_on', day + 3),
    jsonb_build_object('product_id', product, 'quantity', 2, 'unit_cost', 1550)));
  purchase_id := public.receive_shop_purchase(record_data);
  if public.receive_shop_purchase(record_data) <> purchase_id then
    raise exception 'Repeated purchase generated a second receipt.';
  end if;
  if (public.list_shop_purchases() -> 0 ->> 'total')::bigint is distinct from 17260::bigint then
    raise exception 'Purchase total did not use staff-supplied costs in paise.';
  end if;
  select count(*) into received_after from jsonb_array_elements(public.list_inventory_movements(product));
  if received_after - received_before <> 2 then
    raise exception 'Purchase retry wrote unexpected number of movements.';
  end if;

  begin
    perform public.receive_shop_purchase(record_data || jsonb_build_object('invoice_number', 'changed'));
    raise exception 'A changed purchase retry was accepted.';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.receive_shop_purchase(record_data || jsonb_build_object('request_id', gen_random_uuid()));
    raise exception 'The same supplier invoice was received twice.';
  exception when unique_violation then null;
  end;
  begin
    perform public.receive_shop_purchase(record_data || jsonb_build_object('request_id', gen_random_uuid(),
      'invoice_number', 'QA-invalid', 'lines', (record_data -> 'lines') || jsonb_build_array(
      jsonb_build_object('product_id', gen_random_uuid(), 'quantity', 2, 'unit_cost', 1000))));
    raise exception 'An invoice with an invalid product was accepted.';
  exception when invalid_parameter_value then null;
  end;
  if jsonb_array_length(public.list_shop_purchases()) <> 1 then
    raise exception 'A partially failed invoice was recorded.';
  end if;

  begin
    perform public.import_shop_products('[{"name":"Atomic bread","category":"Bread & buns","barcode":"00123","price":4500,"mrp":5000,"cost":2500},{"name":"Invalid","category":"Missing","barcode":"00456","price":5000,"mrp":5000,"cost":2500}]');
    raise exception 'The invalid product file was imported.';
  exception when invalid_parameter_value then null;
  end;
  if exists (select 1 from jsonb_array_elements(public.list_products(true)) p where p ->> 'barcode' = '00123') then
    raise exception 'Product import did not roll back its first row.';
  end if;
  if public.import_shop_products('[{"name":"Atomic bread","category":"Bread & buns","barcode":"00123","price":4500,"mrp":5000,"cost":2500}]') <> 1 then
    raise exception 'Valid product file count was incorrect.';
  end if;
  if not exists (select 1 from jsonb_array_elements(public.list_products(true)) p
    where p ->> 'barcode' = '00123' and p -> 'active' = 'false'::jsonb and p ->> 'stock' = '0') then
    raise exception 'Import must create inactive items without stock.';
  end if;

  perform public.save_storefront_settings('{"name":"QA Bakery","whatsapp":"919876543210","address":"Surat","hours":"09:00 to 20:00","accepting_orders":false,"expiry_alert_days":14,"staffSecret":"ignored"}');
  if public.get_storefront_settings() ->> 'name' <> 'QA Bakery'
    or public.get_storefront_settings() ->> 'expiry_alert_days' <> '14'
    or public.get_storefront_settings() ? 'staffSecret' then
    raise exception 'Storefront settings were not projected safely.';
  end if;
  begin
    perform public.place_order(jsonb_build_object('fulfillment','pickup', 'request_id','ops-closed',
      'payment','cash', 'items',jsonb_build_object(product, 1)));
    raise exception 'Closed storefront accepted an online order.';
  exception when object_not_in_prerequisite_state or insufficient_privilege or invalid_parameter_value then
    if sqlerrm not ilike '%closed%' and sqlerrm not ilike '%paus%' then
      raise;
    end if;
  end;
  counter_id := (public.place_order(jsonb_build_object('fulfillment','counter', 'request_id','ops-counter',
    'payment','cash', 'items',jsonb_build_object(product, 1))) ->> 'id')::uuid;
  movement_id := public.record_shop_cash_movement(movement_request, day, 'out', 300, 'Bank deposit');
  if public.record_shop_cash_movement(movement_request, day, 'out', 300, 'Bank deposit') <> movement_id then
    raise exception 'Cash movement retry generated a second record.';
  end if;
  figure := public.get_shop_cash_day(day) -> 'figures';
  if (figure ->> 'counter_cash')::bigint <> 4500 or (figure ->> 'cash_out')::bigint <> 300 then
    raise exception 'Counter cash or drawer movement aggregated incorrectly.';
  end if;
  closing_id := public.close_shop_cash_day(closing_request, day, 1000, 5200, '', null);
  if public.close_shop_cash_day(closing_request, day, 1000, 5200, '', null) <> closing_id then
    raise exception 'Cash closing retry generated a second record.';
  end if;

  begin
    perform public.close_shop_cash_day(gen_random_uuid(), day, 1000, 5200, 'stale data', null);
    raise exception 'A stale cash closing was accepted.';
  exception when serialization_failure then null;
  end;
  perform public.record_shop_cash_movement(gen_random_uuid(), day, 'in', 500, 'Deposit returned');
  begin
    perform public.close_shop_cash_day(gen_random_uuid(), day, 1000, 5200, '', closing_id);
    raise exception 'An unexplained cash variance was accepted.';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.close_shop_cash_day(gen_random_uuid(), day, 1000, 5680, 'Stale activity', closing_id, 5200);
    raise exception 'A closing based on stale cash activity was accepted.';
  exception when serialization_failure then null;
  end;
  perform public.close_shop_cash_day(gen_random_uuid(), day, 1000, 5680, 'Twenty paise short', closing_id, 5700);
  previous := public.get_shop_cash_day(day) -> 'closings';
  if jsonb_array_length(previous) <> 2 or (previous -> 0 ->> 'variance')::bigint <> -20
      or (previous -> 1 ->> 'expected_cash')::bigint <> 5200 then
    raise exception 'Cash closing history did not preserve prior figures.';
  end if;

  perform public.update_order(counter_id, 'refunded');
  figure := public.get_shop_cash_day(day) -> 'figures';
  if (figure ->> 'counter_cash')::bigint <> 4500 or (figure ->> 'cash_refunds')::bigint <> 4500 then
    raise exception 'Cash collection and refund must remain separate after a refund.';
  end if;

  perform public.save_storefront_settings('{"name":"QA Bakery","accepting_orders":true}');
  if public.get_storefront_settings() ->> 'expiry_alert_days' <> '14' then
    raise exception 'An older storefront save did not preserve the expiry window.';
  end if;
  begin
    perform public.save_storefront_settings('{"accepting_orders":true,"expiry_alert_days":91}');
    raise exception 'Storefront accepted an invalid expiry alert window.';
  exception when invalid_parameter_value then
    null;
  end;

  delivery_id := (public.place_order('{"fulfillment":"delivery","request_id":"ops-delivery","payment":"cash","items":{"20000000-0000-0000-0000-000000000001":5},"address":{"line":"12 Main Road, Udhna Gam, Surat","phone":"9000000001","zone_id":"30000000-0000-0000-0000-000000000001"}}') ->> 'id')::uuid;
  perform public.record_delivery_cost(delivery_id, 3200);
  if public.get_delivery_cost(delivery_id) is distinct from 3200 then
    raise exception 'Delivery expense was not recorded.';
  end if;
  perform public.update_order(delivery_id, 'confirmed');
  perform public.update_order(delivery_id, 'preparing');
  perform public.update_order(delivery_id, 'packed');
  perform public.assign_delivery(delivery_id, 'QA Rider', '');
  perform public.update_order(delivery_id, 'out_for_delivery');
  perform public.update_order(delivery_id, 'delivered');
  figure := public.get_shop_delivery_report(day, day);
  if (figure ->> 'priced_count')::integer <> 1 or (figure ->> 'contribution')::integer <> -200 then
    raise exception 'Delivery contribution should subtract recorded expenses from the actual fee. Got %', figure;
  end if;
  perform public.mark_paid(delivery_id);
  perform public.update_order(delivery_id, 'refunded');
  figure := public.get_shop_delivery_report(day, day);
  if (figure ->> 'priced_count')::integer <> 1 or (figure ->> 'contribution')::integer <> -3200 then
    raise exception 'Refunded delivery must retain its expense without its fee.';
  end if;

end;
$$;

rollback;
