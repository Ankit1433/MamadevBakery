begin;

insert into auth.users (id, email, raw_user_meta_data) values
 ('97000000-0000-0000-0000-000000000001', 'advanced-inventory-staff@example.invalid', '{"name":"QA inventory staff"}'),
 ('97000000-0000-0000-0000-000000000002', 'advanced-inventory-other@example.invalid', '{"name":"QA inventory reviewer"}'),
 ('97000000-0000-0000-0000-000000000003', 'advanced-inventory-buyer@example.invalid', '{"name":"QA inventory buyer"}');
insert into public.roles (user_id, role) values
 ('97000000-0000-0000-0000-000000000001', 'admin'),
 ('97000000-0000-0000-0000-000000000002', 'admin');
insert into public.categories(id, name) values('97000000-0000-0000-0000-000000000004', 'QA advanced inventory');
insert into public.products(id, category_id, name, price, mrp, cost)
values ('97000000-0000-0000-0000-000000000005', '97000000-0000-0000-0000-000000000004', 'QA advanced bread', 350, 350, 90);
insert into public.suppliers(id, name) values ('97000000-0000-0000-0000-000000000006', 'QA advanced supplier');

set local role authenticated;
select set_config('request.jwt.claim.sub','97000000-0000-0000-0000-000000000003',true);
do $$
begin
  begin
    perform public.shop_financial_snapshot();
    raise exception 'Expected staff-only ledger read';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.preview_shop_products('[]');
    raise exception 'Expected staff-only preview';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.receive_shop_purchase_shipment(null, '{}');
    raise exception 'Expected staff-only shipment';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.list_shop_stock_counts('97000000-0000-0000-0000-000000000005');
    raise exception 'Expected staff-only physical counts';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub','97000000-0000-0000-0000-000000000001',true);
do $$
declare
  day date := (now() at time zone 'Asia/Kolkata')::date;
  po uuid := '97000000-0000-0000-0000-000000000007';
  sku uuid := '97000000-0000-0000-0000-000000000005';
  row jsonb;
  shipment jsonb;
  first_invoice uuid;
  account uuid;
  batch uuid;
  ledger jsonb;
  fixture jsonb :=
    '[{"name":"QA unchecked item","category":"QA advanced inventory","barcode":"INV4QA","price":300,"mrp":310,"cost":100}]';
begin
  perform public.create_shop_purchase_order(jsonb_build_object(
    'request_id',po,'supplier_id','97000000-0000-0000-0000-000000000006',
    'lines',jsonb_build_array(jsonb_build_object('product_id',sku,'quantity',6,'unit_cost',100))
  ));
  shipment := jsonb_build_object(
    'request_id','97000000-0000-0000-0000-000000000008', 'invoice_number','QA-ADV-FIRST', 'purchased_on',day,
    'lines',jsonb_build_array(
      jsonb_build_object('line_number',1,'quantity',2,'unit_cost',100),
      jsonb_build_object('line_number',1,'quantity',1,'unit_cost',100,'expires_on',day + 4))
  );
  first_invoice := public.receive_shop_purchase_shipment(po, shipment);
  if first_invoice is distinct from public.receive_shop_purchase_shipment(po, shipment) then
    raise exception 'Identical shipment retry returned a different invoice';
  end if;
  select value into row from jsonb_array_elements(public.list_shop_purchase_orders()) where value ->> 'id' = po::text;
  if row ->> 'status' <> 'ordered' or row #>> '{lines,0,remaining_quantity}' <> '3'
      or row ->> 'receipt_count' <> '1' then raise exception 'Partial shipment did not preserve remainder'; end if;
  begin
    perform public.receive_shop_purchase_order(po, jsonb_build_object('invoice_number','QA-OLD', 'purchased_on',day,'expiries','[null]'::jsonb));
    raise exception 'Expected old client to stop after a partial shipment';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.receive_shop_purchase_shipment(po, shipment || jsonb_build_object('invoice_number','QA-ALTERED'));
    raise exception 'A different invoice reused a shipment request key';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.receive_shop_purchase_shipment(po, shipment || jsonb_build_object(
      'request_id','97000000-0000-0000-0000-000000000009', 'invoice_number','QA-ADV-TOO-MUCH',
      'lines','[{"line_number":1,"quantity":2,"unit_cost":100},{"line_number":1,"quantity":2,"unit_cost":100}]'::jsonb
    ));
    raise exception 'Expected aggregated purchase-line limit';
  exception when invalid_parameter_value then null;
  end;
  perform public.receive_shop_purchase_shipment(po, shipment || jsonb_build_object(
    'request_id','97000000-0000-0000-0000-000000000010', 'invoice_number','QA-ADV-SECOND',
    'lines','[{"line_number":1,"quantity":3,"unit_cost":120}]'::jsonb
  ));
  select value into row from jsonb_array_elements(public.list_shop_purchase_orders()) where value ->> 'id' = po::text;
  if row ->> 'status' <> 'received' or row #>> '{lines,0,received_quantity}' <> '6'
      or row ->> 'receipt_count' <> '2' then raise exception 'The final shipment lacks aggregate history'; end if;

  perform public.record_shop_supplier_payment('97000000-0000-0000-0000-000000000011',first_invoice,day,250,'Bank receipt');
  perform public.record_shop_supplier_payment('97000000-0000-0000-0000-000000000011',first_invoice,day,250,'Bank receipt');
  begin
    perform public.record_shop_supplier_payment('97000000-0000-0000-0000-000000000012',first_invoice,day,51,'Overpayment');
    raise exception 'Expected invoice overpayment rejection';
  exception when invalid_parameter_value then null;
  end;
  perform public.record_shop_supplier_payment('97000000-0000-0000-0000-000000000013',first_invoice,day,250,'Bank correction',
    '97000000-0000-0000-0000-000000000011');
  begin
    perform public.record_shop_supplier_payment('97000000-0000-0000-0000-000000000014',first_invoice,day,250,'Duplicate reversal',
      '97000000-0000-0000-0000-000000000011');
    raise exception 'Expected supplier reversal uniqueness';
  exception when unique_violation then null;
  end;
  account := public.approve_shop_credit('advanced-inventory-buyer@example.invalid', 600);
  perform public.record_shop_credit_entry('97000000-0000-0000-0000-000000000015',account,day,500,'Udhar receipt #4');
  perform public.record_shop_credit_entry('97000000-0000-0000-0000-000000000015',account,day,500,'Udhar receipt #4');
  begin
    perform public.record_shop_credit_entry('97000000-0000-0000-0000-000000000016',account,day,101,'Over limit');
    raise exception 'Expected rejection above approved limit';
  exception when invalid_parameter_value then null;
  end;
  perform public.record_shop_credit_entry('97000000-0000-0000-0000-000000000017',account,day,-125,'Repayment #4');
  begin
    perform public.record_shop_credit_entry('97000000-0000-0000-0000-000000000018',account,day,-376,'Overpaid');
    raise exception 'Expected Udhar overpayment rejection';
  exception when invalid_parameter_value then null;
  end;
  perform public.record_shop_expense('97000000-0000-0000-0000-000000000019',day,'utilities',999,'Water bill');
  perform public.record_shop_expense('97000000-0000-0000-0000-000000000020',day,'utilities',999,'Incorrect water bill',
    '97000000-0000-0000-0000-000000000019');
  ledger := public.shop_financial_snapshot();
  select value into row from jsonb_array_elements(ledger -> 'payables') where value ->> 'id' = first_invoice::text;
  if row ->> 'due' <> '300' then raise exception 'Supplier reversal did not restore invoice balance'; end if;
  if ledger #>> '{credit_accounts,0,balance}' <> '375'
      or (select sum((value ->> 'amount')::integer) from jsonb_array_elements(ledger -> 'expenses')) <> 0 then
    raise exception 'Credit or expenses out of balance';
  end if;
  if public.preview_shop_products(fixture) <> 1 or public.preview_shop_products(fixture) <> 1 then
    raise exception 'Catalogue preview did not accept valid rows';
  end if;
  if public.import_shop_products(fixture) <> 1 then raise exception 'Catalogue commit failed'; end if;
  begin
    perform public.preview_shop_products(fixture);
    raise exception 'Preview must identify an existing barcode';
  exception when unique_violation then null;
  end;

  select (value ->> 'batch_id')::uuid into batch
    from jsonb_array_elements(public.list_shop_inventory_batches(sku))
    where value ->> 'invoice_number' = 'QA-ADV-FIRST' and value ->> 'quantity' = '2';
  perform set_config('bakery.qa_audit_batch', batch::text, true);
  perform public.submit_shop_stock_count('97000000-0000-0000-0000-000000000021',batch,2,1,'Short count');
  perform public.submit_shop_stock_count('97000000-0000-0000-0000-000000000021',batch,2,1,'Short count');
  perform public.submit_shop_stock_count('97000000-0000-0000-0000-000000000022',batch,2,2,'Concurrent count');
  begin
    perform public.review_shop_stock_count('97000000-0000-0000-0000-000000000021','approved');
    raise exception 'Expected separate count approver';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub','97000000-0000-0000-0000-000000000002',true);
do $$
declare
  counted uuid := current_setting('bakery.qa_audit_batch')::uuid;
begin
  perform public.review_shop_stock_count('97000000-0000-0000-0000-000000000021','approved');
  perform public.review_shop_stock_count('97000000-0000-0000-0000-000000000021','approved');
  begin
    perform public.review_shop_stock_count('97000000-0000-0000-0000-000000000022','approved');
    raise exception 'Expected stale count rejection after movement';
  exception when invalid_parameter_value then null;
  end;
  if not exists (select 1 from jsonb_array_elements(public.list_shop_inventory_batches(
    '97000000-0000-0000-0000-000000000005')) row where row ->> 'batch_id' = counted::text and row ->> 'quantity' = '1') then
    raise exception 'Physical count did not update the exact batch once';
  end if;
  perform public.review_shop_stock_count('97000000-0000-0000-0000-000000000022','rejected');
  if (public.get_shop_stock_valuation()->>'total_value')::bigint <= 0 then
    raise exception 'Staff valuation is missing';
  end if;
end;
$$;
rollback;
