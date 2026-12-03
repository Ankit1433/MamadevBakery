\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('93000000-0000-0000-0000-000000000001', 'shop-qa-purchaser@example.invalid', '{"name":"QA Purchaser"}'),
  ('93000000-0000-0000-0000-000000000002', 'shop-qa-visitor@example.invalid', '{"name":"QA Visitor"}');
insert into public.roles (user_id, role)
values ('93000000-0000-0000-0000-000000000001', 'admin');

set local role authenticated;
select set_config('request.jwt.claim.sub', '93000000-0000-0000-0000-000000000002', true);
do $$
begin
  begin
    perform public.list_shop_purchase_orders();
    raise exception 'Non-staff could read purchase orders.';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.list_shop_inventory_batches();
    raise exception 'Non-staff could export batch inventory.';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.discard_shop_inventory(gen_random_uuid(), gen_random_uuid(), 1, 'damaged');
    raise exception 'Non-staff could call stock disposal.';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '93000000-0000-0000-0000-000000000001', true);

do $$
declare
  v_product constant uuid := '20000000-0000-0000-0000-000000000001';
  v_day date := (now() at time zone 'Asia/Kolkata')::date;
  v_request jsonb;
  v_invoice jsonb;
  v_po uuid;
  v_cancelled uuid;
  v_receipt uuid;
  v_supplier uuid;
  v_before integer;
  v_batch uuid;
  v_expired uuid;
  v_disposal uuid := gen_random_uuid();
  v_expired_disposal uuid := gen_random_uuid();
begin
  v_supplier := public.save_shop_supplier('{"name":"QA Purchase Order Supplier"}');
  v_request := jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', v_supplier, 'lines',
    jsonb_build_array(jsonb_build_object('product_id', v_product, 'quantity', 4, 'unit_cost', 2000),
      jsonb_build_object('product_id', v_product, 'quantity', 3, 'unit_cost', 2100)));
  v_before := jsonb_array_length(public.list_shop_inventory_batches(v_product));
  v_po := public.create_shop_purchase_order(v_request);
  if public.create_shop_purchase_order(v_request) is distinct from v_po
      or jsonb_array_length(public.list_shop_inventory_batches(v_product)) <> v_before then
    raise exception 'Planning changed stock or did not handle a retry.';
  end if;

  v_invoice := jsonb_build_object('invoice_number', 'QA-PO-42', 'purchased_on', v_day - 3,
    'expiries', jsonb_build_array(v_day + 2, v_day - 1));
  begin
    perform public.receive_shop_purchase_order(v_po,
      v_invoice || jsonb_build_object('expiries', jsonb_build_array(v_day + 2, v_day - 4)));
    raise exception 'Receipt accepted an expiry before the purchase date.';
  exception when invalid_parameter_value then null;
  end;
  if jsonb_array_length(public.list_shop_inventory_batches(v_product)) <> v_before then
    raise exception 'Failed receiving left behind stock.';
  end if;
  v_receipt := public.receive_shop_purchase_order(v_po, v_invoice);
  if public.receive_shop_purchase_order(v_po, v_invoice) is distinct from v_receipt
      or jsonb_array_length(public.list_shop_inventory_batches(v_product)) <> v_before + 2 then
    raise exception 'Receiving was not idempotent.';
  end if;
  if not exists (select 1 from jsonb_array_elements(public.list_shop_purchase_orders()) po
      where po ->> 'id' = v_po::text and po ->> 'status' = 'received'
        and po ->> 'receipt_id' = v_receipt::text) then
    raise exception 'Purchase order was not marked received.';
  end if;
  begin
    perform public.receive_shop_purchase_order(v_po, v_invoice || '{"invoice_number":"altered"}');
    raise exception 'Received order accepted a changed retry.';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.cancel_shop_purchase_order(v_po);
    raise exception 'Received order could be cancelled.';
  exception when invalid_parameter_value then null;
  end;
  v_cancelled := public.create_shop_purchase_order(v_request || jsonb_build_object('request_id', gen_random_uuid()));
  perform public.cancel_shop_purchase_order(v_cancelled);
  perform public.cancel_shop_purchase_order(v_cancelled);
  begin
    perform public.receive_shop_purchase_order(v_cancelled, v_invoice);
    raise exception 'Cancelled order could receive inventory.';
  exception when invalid_parameter_value then null;
  end;

  select (batch ->> 'batch_id')::uuid into strict v_batch
    from jsonb_array_elements(public.list_shop_inventory_batches(v_product)) batch
    where batch ->> 'invoice_number' = 'QA-PO-42' and batch -> 'expired' = 'false';
  select (batch ->> 'batch_id')::uuid into strict v_expired
    from jsonb_array_elements(public.list_shop_inventory_batches(v_product)) batch
    where batch ->> 'invoice_number' = 'QA-PO-42' and batch -> 'expired' = 'true';

  begin
    perform public.discard_shop_inventory(gen_random_uuid(), v_batch, 1, 'expired');
    raise exception 'Unexpired batch could be marked expired.';
  exception when invalid_parameter_value then null;
  end;
  perform public.discard_shop_inventory(v_disposal, v_batch, 2, 'damaged', 'Damaged packaging');
  perform public.discard_shop_inventory(v_disposal, v_batch, 2, 'damaged', 'Damaged packaging');
  if not exists (select 1 from jsonb_array_elements(public.list_shop_inventory_batches(v_product)) batch
      where batch ->> 'batch_id' = v_batch::text and batch ->> 'quantity' = '2') then
    raise exception 'Stock disposal changed more than the selected units.';
  end if;
  begin
    perform public.discard_shop_inventory(v_disposal, v_batch, 1, 'damaged');
    raise exception 'Stock disposal retry allowed different data.';
  exception when invalid_parameter_value then null;
  end;
  perform public.discard_shop_inventory(v_expired_disposal, v_expired, 3, 'expired');
  if exists (select 1 from jsonb_array_elements(public.list_shop_inventory_batches(v_product)) batch
      where batch ->> 'batch_id' = v_expired::text) then
    raise exception 'The fully discarded batch remained available.';
  end if;
  if not exists (select 1 from jsonb_array_elements(public.list_inventory_movements(v_product)) movement
      where movement ->> 'reason' = 'Expired stock disposal' and movement ->> 'delta' = '-3') then
    raise exception 'Stock disposal was missing from stock history.';
  end if;
end;
$$;
rollback;
