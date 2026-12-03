begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('93000000-0240-4000-8000-000000000001', 'opening-staff@example.invalid', '{}'),
  ('93000000-0240-4000-8000-000000000002', 'opening-buyer@example.invalid', '{}');
insert into public.roles (user_id, role)
values ('93000000-0240-4000-8000-000000000001', 'admin');
insert into public.products (id, category_id, name, price, mrp, barcode, active) values
  ('93000000-0240-4000-8000-000000000011', '10000000-0000-0000-0000-000000000001',
   'Opening test one', 500, 500, 'QA024-0001', false),
  ('93000000-0240-4000-8000-000000000012', '10000000-0000-0000-0000-000000000001',
   'Opening test two', 500, 500, 'QA024-0002', false);

do $$
declare
  request constant uuid := '93000000-0240-4000-8000-000000000021';
  second_request constant uuid := '93000000-0240-4000-8000-000000000022';
  rows constant jsonb := '[
    {"barcode":"QA024-0002","quantity":9,"expiry_date":"2099-06-05"},
    {"barcode":"QA024-0001","quantity":12}
  ]';
begin
  perform set_config('request.jwt.claim.sub', '93000000-0240-4000-8000-000000000002', true);
  begin
    perform public.import_shop_opening_stock(request, rows, false);
    raise exception 'Customer opened stock';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub', '93000000-0240-4000-8000-000000000001', true);

  if public.import_shop_opening_stock(request, rows, true) <> 2 then
    raise exception 'Opening stock preview did not validate both rows';
  end if;
  if exists (select 1 from public.inventory_batches where product_id = '93000000-0240-4000-8000-000000000011') then
    raise exception 'Opening stock preview changed stock';
  end if;

  begin
    perform public.import_shop_opening_stock(request, rows || '[{"barcode":"missing-code","quantity":6}]', false);
    raise exception 'Unknown product was accepted';
  exception when invalid_parameter_value then null;
  end;
  if exists (select 1 from public.inventory_batches where product_id = '93000000-0240-4000-8000-000000000011') then
    raise exception 'Invalid import changed valid rows';
  end if;

  if public.import_shop_opening_stock(request, rows, false) <> 2
    or public.import_shop_opening_stock(request, rows, false) <> 2 then
    raise exception 'Opening stock import or its replay failed';
  end if;
  if (select count(*) from public.inventory_movements
      where product_id in ('93000000-0240-4000-8000-000000000011', '93000000-0240-4000-8000-000000000012')
      and reason = 'Opening stock') <> 2 then
    raise exception 'Opening stock did not write exactly two movements';
  end if;
  if not exists (
    select 1 from public.inventory_batches
    where product_id = '93000000-0240-4000-8000-000000000012' and quantity = 9
      and expires_at = '2099-06-05 18:30:00+00'
  ) then
    raise exception 'Opening stock expiry did not use the Surat business date';
  end if;
  begin
    perform public.import_shop_opening_stock(second_request, rows, false);
    raise exception 'Existing stock history was overwritten';
  exception when sqlstate 'PT409' then null;
  end;
  begin
    perform public.import_shop_opening_stock(request, jsonb_set(rows, '{0,quantity}', '8'), false);
    raise exception 'Retry ID allowed a changed quantity';
  exception when sqlstate 'PT409' then null;
  end;
end;
$$;

rollback;
