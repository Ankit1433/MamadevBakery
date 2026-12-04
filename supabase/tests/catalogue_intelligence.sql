begin;
insert into auth.users (id,email,raw_user_meta_data) values
  ('27400000-0000-0000-0000-000000000001','catalogue-staff@example.invalid','{"name":"Fixture inventory owner"}'),
  ('27400000-0000-0000-0000-000000000002','catalogue-customer@example.invalid','{}'),
  ('27400000-0000-0000-0000-000000000003','catalogue-cashier@example.invalid','{}'),
  ('27400000-0000-0000-0000-000000000004','catalogue-operator@example.invalid','{}'),
  ('27400000-0000-0000-0000-000000000005','catalogue-owner@example.invalid','{}');
insert into public.roles (user_id,role) values ('27400000-0000-0000-0000-000000000001','admin');
insert into bakery_private.staff_members (user_id,role,active) values
  ('27400000-0000-0000-0000-000000000003','cashier',true),
  ('27400000-0000-0000-0000-000000000004','inventory',true),
  ('27400000-0000-0000-0000-000000000005','owner',true);

set local role authenticated;
set local request.jwt.claim.sub = '27400000-0000-0000-0000-000000000002';
do $$
begin
  begin
    perform public.list_counter_catalogue_codes();
    raise exception 'Customer could list counter identifiers';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.get_product_inventory_details();
    raise exception 'Customer could read inventory details';
  exception when insufficient_privilege then null;
  end;
end $$;
set local request.jwt.claim.sub = '27400000-0000-0000-0000-000000000003';
do $$
begin
  if jsonb_typeof(public.list_counter_catalogue_codes()) <> 'array'
      or (public.list_counter_catalogue_codes() -> 0) ? 'unit_cost' then
    raise exception 'Cashier catalogue lookup did not respect its allowed projection';
  end if;
  begin
    perform public.get_product_inventory_details();
    raise exception 'Cashier could inspect catalogue prices';
  exception when insufficient_privilege then null;
  end;
end $$;
set local request.jwt.claim.sub = '27400000-0000-0000-0000-000000000004';
do $$
begin
  if public.get_product_inventory_details() <> '{}'::jsonb
      or jsonb_typeof(public.get_inventory_reorder_list()) <> 'array' then
    raise exception 'Inventory operator could not use stock tools';
  end if;
  begin
    perform public.get_shop_stock_valuation();
    raise exception 'Inventory operator could read financial valuation';
  exception when insufficient_privilege then null;
  end;
end $$;
set local request.jwt.claim.sub = '27400000-0000-0000-0000-000000000005';
do $$
begin
  if public.get_product_inventory_details('20000000-0000-0000-0000-000000000001') ->> 'sku' is null then
    raise exception 'Owner could not open inventory details';
  end if;
end $$;
set local request.jwt.claim.sub = '27400000-0000-0000-0000-000000000001';
do $$
declare
  v_id uuid;
  v_second uuid;
  v_stock_sku text;
  v_before jsonb;
  v_after jsonb;
  v_barcode text := '000-CATALOGUE-14';
  v_supplier uuid;
  v_sale jsonb;
  v_order uuid;
  v_day date := (now() at time zone 'Asia/Kolkata')::date;
  v_product jsonb := '{"category_id":"10000000-0000-0000-0000-000000000001","name":"QA Inventory Intelligence","price":4500,"mrp":5500,"cost":3501,"barcode":"000-CATALOGUE-14"}';
  v_settings jsonb := '{"shelf":"Front","rack":"R2","storage_location":"Ambient","margin_threshold_bps":2000,"additional_barcodes":["000-ALT-14"]}';
  v_other jsonb := '{"category_id":"10000000-0000-0000-0000-000000000001","name":"QA Inventory Intelligence other","price":5000,"mrp":5500,"cost":3500,"barcode":"000-CATALOGUE-OTHER-14"}';
begin
  v_id := public.save_inventory_product(v_product, v_settings);
  v_before := public.get_product_inventory_details(v_id);
  if v_before ->> 'rack' <> 'R2'
      or v_before #>> '{product,barcode}' <> v_barcode
      or v_before #>> '{price_history,0,origin}' <> 'created'
      or v_before #>> '{price_history,0,actor_name}' <> 'Fixture inventory owner'
      or v_before #>> '{price_history,0,margin_bps}' <> '2220'
      or not (v_before -> 'additional_barcodes') ? '000-ALT-14' then
    raise exception 'Product details or immutable catalogue-cost snapshots did not match';
  end if;

  v_supplier := public.save_shop_supplier('{"name":"QA Catalogue History Supplier"}');
  perform public.receive_shop_purchase(jsonb_build_object('request_id',gen_random_uuid(),
    'supplier_id',v_supplier,'invoice_number','QA-CATALOGUE-HISTORY-1','purchased_on',v_day,
    'lines',jsonb_build_array(jsonb_build_object('product_id',v_id,'quantity',3,'unit_cost',3205,'expires_on',v_day+1))));
  v_sale := public.place_order(jsonb_build_object('fulfillment','counter','payment','cash',
    'request_id','qa-history-counter','items',jsonb_build_object(v_id::text,1)));
  v_order := (v_sale ->> 'id')::uuid;

  begin
    perform public.save_inventory_product(v_product || '{"name":"qa  INVENTORY Intelligence","barcode":"000-DUP-14"}', v_settings);
    raise exception 'Normalised duplicate product was created';
  exception when unique_violation then null;
  end;
  begin
    perform public.save_inventory_product(v_other || '{"barcode":"000-ALT-14"}', v_settings || '{"additional_barcodes":[]}');
    raise exception 'An alternate barcode was reused as a primary barcode';
  exception when unique_violation then null;
  end;

  begin
    perform public.save_inventory_product(v_product || jsonb_build_object('id',v_id,'price',3400),
      v_settings || jsonb_build_object('revision',v_before ->> 'revision'));
    raise exception 'Below-cost price was saved without explicit review';
  exception when sqlstate 'PT409' then null;
  end;

  perform public.save_inventory_product(v_product || jsonb_build_object('id',v_id,'price',3400),
    v_settings || jsonb_build_object('revision',v_before ->> 'revision'),true);
  v_after := public.get_product_inventory_details(v_id);
  if v_after #>> '{price_history,0,price}' <> '3400'
      or v_after #>> '{price_history,1,price}' <> '4500'
      or v_after #>> '{price_history,1,unit_cost}' <> '3501'
      or v_after #>> '{purchase_costs,0,unit_cost}' <> '3205'
      or v_after #>> '{purchase_costs,0,quantity}' <> '3'
      or v_after ->> 'sku' <> v_before ->> 'sku' then
    raise exception 'Catalogue edit failed to preserve baseline amounts and SKU';
  end if;

  if not exists (select 1 from jsonb_array_elements(public.get_inventory_reorder_list()) row
      where row ->> 'product_id' = v_id::text and row ->> 'available' = '2'
      and row ->> 'expiring' = '2' and row ->> 'suggested_units' = '5') then
    raise exception 'Reorder must use still-safe units and exclude stock nearing expiry';
  end if;
  perform set_config('bakery.test_history_order',v_order::text,true);
  perform set_config('bakery.test_history_product',v_id::text,true);

  v_second := public.save_inventory_product(v_other, '{"additional_barcodes":[]}');
  v_stock_sku := public.get_product_inventory_details(v_second) ->> 'sku';
  begin
    perform public.bulk_assign_product_barcodes(jsonb_build_array(
      jsonb_build_object('sku',v_stock_sku,'barcode','000-FIRST-14'),
      jsonb_build_object('sku',v_stock_sku,'barcode','000-ALT-14')));
    raise exception 'Bulk assignment reused an occupied code';
  exception when unique_violation then null;
  end;
  if (public.get_product_inventory_details(v_second) -> 'additional_barcodes') ? '000-FIRST-14' then
    raise exception 'Bulk assignment committed a partially rejected file';
  end if;
  perform public.bulk_assign_product_barcodes(
    jsonb_build_array(jsonb_build_object('sku',v_stock_sku,'barcode','000-FIRST-14')));
  perform public.bulk_assign_product_barcodes(
    jsonb_build_array(jsonb_build_object('sku',v_stock_sku,'barcode','000-FIRST-14')));
  if jsonb_array_length(public.get_product_inventory_details(v_second) -> 'additional_barcodes') <> 1 then
    raise exception 'Bulk alias retry did not preserve cardinality';
  end if;
  begin
    perform public.preview_shop_products('[{"name":"Separate import","category":"Bread & buns","barcode":"000-FIRST-14","price":4000,"mrp":5500,"cost":2000}]');
    raise exception 'Import preview did not detect a claimed alternate barcode';
  exception when unique_violation then null;
  end;
end $$;
reset role;
do $$
begin
  if not exists (select 1 from public.order_items
      where order_id = current_setting('bakery.test_history_order')::uuid
        and product_id = current_setting('bakery.test_history_product')::uuid
        and unit_price = 4500 and unit_cost = 3501) then
    raise exception 'Catalogue price change altered historical order amounts';
  end if;
end $$;
rollback;
