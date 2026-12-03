begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('71000000-0000-0000-0000-000000000001', 'delivery-staff@example.invalid', '{}'),
  ('71000000-0000-0000-0000-000000000002', 'delivery-customer@example.invalid', '{}');
insert into public.roles (user_id, role)
values ('71000000-0000-0000-0000-000000000001', 'admin');

insert into public.societies (id, name, zone_id)
values ('72000000-0000-0000-0000-000000000001', 'Delivery test society',
  '30000000-0000-0000-0000-000000000001');

insert into public.delivery_slots (id, zone_id, society_id, starts_at, ends_at, capacity)
select v.id, '30000000-0000-0000-0000-000000000001',
  '72000000-0000-0000-0000-000000000001', v.starts, v.starts + interval '1 hour', 5
from (values
  ('73000000-0000-0000-0000-000000000001'::uuid, now() + interval '1 day'),
  ('73000000-0000-0000-0000-000000000002'::uuid, now() + interval '2 days')
) v(id, starts);

insert into public.orders (id, user_id, request_id, request_payload,
  fulfillment, status, payment, subtotal, delivery, address, delivery_slot_id)
values
  ('74000000-0000-0000-0000-000000000001', '71000000-0000-0000-0000-000000000002',
    'dispatch-one', '{}', 'society', 'packed', 'cash', 20000, 3000, 'Flat 1',
    '73000000-0000-0000-0000-000000000001'),
  ('74000000-0000-0000-0000-000000000002', '71000000-0000-0000-0000-000000000002',
    'dispatch-two', '{}', 'society', 'packed', 'cash', 20000, 3000, 'Flat 2',
    '73000000-0000-0000-0000-000000000001'),
  ('74000000-0000-0000-0000-000000000003', '71000000-0000-0000-0000-000000000002',
    'dispatch-other-window', '{}', 'society', 'packed', 'cash', 20000, 3000, 'Flat 3',
    '73000000-0000-0000-0000-000000000002'),
  ('74000000-0000-0000-0000-000000000004', '71000000-0000-0000-0000-000000000002',
    'dispatch-home', '{}', 'delivery', 'packed', 'cash', 20000, 3000, 'Home', null),
  ('74000000-0000-0000-0000-000000000005', '71000000-0000-0000-0000-000000000002',
    'dispatch-pickup', '{}', 'pickup', 'packed', 'cash', 20000, 0, '', null);

insert into public.deliveries (order_id)
select id from public.orders where id::text like '74000000-%' and fulfillment <> 'pickup';

do $$
begin
  if has_function_privilege('anon', 'public.list_delivery_operations()', 'EXECUTE')
    or has_function_privilege('anon', 'public.dispatch_manual_deliveries(uuid[],text,text)', 'EXECUTE')
    or has_function_privilege('anon', 'public.complete_manual_delivery(uuid,text)', 'EXECUTE')
    or has_column_privilege('authenticated', 'public.deliveries', 'proof_method', 'SELECT') then
    raise exception 'Unauthorized access to staff delivery information';
  end if;
end;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '71000000-0000-0000-0000-000000000002';

do $$
begin
  begin
    perform public.list_delivery_operations();
    raise exception 'A customer read the dispatch board';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.dispatch_manual_deliveries(
      array['74000000-0000-0000-0000-000000000001'::uuid], 'Rider', null
    );
    raise exception 'A customer dispatched their own order';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.complete_manual_delivery(
      '74000000-0000-0000-0000-000000000001', 'recipient'
    );
    raise exception 'A customer recorded proof of delivery';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local request.jwt.claim.sub = '71000000-0000-0000-0000-000000000001';

do $$
declare
  v_one constant uuid := '74000000-0000-0000-0000-000000000001';
  v_two constant uuid := '74000000-0000-0000-0000-000000000002';
  v_other constant uuid := '74000000-0000-0000-0000-000000000003';
  v_home constant uuid := '74000000-0000-0000-0000-000000000004';
  v_pickup constant uuid := '74000000-0000-0000-0000-000000000005';
  v_day date := (now() at time zone 'Asia/Kolkata')::date;
  v_board jsonb;
  v_proof_time text;
begin
  v_board := public.list_delivery_operations();
  if jsonb_array_length(v_board -> 'queue') <> 4
    or v_board #>> '{queue,0,society}' <> 'Delivery test society'
    or v_board #>> '{queue,0,address}' <> 'Flat 1'
    or v_board #> '{queue,0,phone}' is not null then
    raise exception 'Dispatch board omitted a ready delivery or exposed extra personal data';
  end if;

  begin
    perform public.dispatch_manual_deliveries(array[v_one, v_other], 'Rider', null);
    raise exception 'Dispatch allowed different delivery windows in one batch';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.dispatch_manual_deliveries(array[v_one, v_one], 'Rider', null);
    raise exception 'Dispatch allowed a duplicate order';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.dispatch_manual_deliveries(array[v_pickup], 'Rider', null);
    raise exception 'Dispatch allowed a pickup order';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.complete_manual_delivery(v_home, 'recipient');
    raise exception 'Proof allowed delivery without a dispatch';
  exception when invalid_parameter_value then null;
  end;
  if not exists (select from public.orders where id = v_one and status = 'packed' and rider = '') then
    raise exception 'Rejected batch partially dispatched an order';
  end if;

  perform public.dispatch_manual_deliveries(array[v_two, v_one], 'Rider', 'Booking A');
  perform public.dispatch_manual_deliveries(array[v_one, v_two], 'Rider', 'Booking A');
  if (select count(*) from public.orders
      where id in (v_one, v_two) and status = 'out_for_delivery'
        and rider = 'Rider' and courier_reference = 'Booking A') <> 2 then
    raise exception 'Dispatch did not assign both orders';
  end if;
  begin
    perform public.dispatch_manual_deliveries(array[v_two], 'Someone else', 'Booking A');
    raise exception 'Dispatch replaced an existing assignment on retry';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.complete_manual_delivery(v_one, 'photograph');
    raise exception 'Proof accepted an unsupported method';
  exception when invalid_parameter_value then null;
  end;

  perform public.complete_manual_delivery(v_one, 'recipient');
  v_board := public.list_delivery_operations();
  v_proof_time := v_board #>> '{proofs,0,proof_recorded_at}';
  perform public.complete_manual_delivery(v_one, 'recipient');
  v_board := public.list_delivery_operations();
  if not exists (select from public.orders where id = v_one and status = 'delivered')
    or jsonb_array_length(v_board -> 'queue') <> 3
    or jsonb_array_length(v_board -> 'proofs') <> 1
    or v_board #>> '{proofs,0,proof_method}' is distinct from 'recipient'
    or v_proof_time is null
    or v_board #>> '{proofs,0,proof_recorded_at}' is distinct from v_proof_time
    or v_board #> '{proofs,0,address}' is not null then
    raise exception 'Proof did not complete the order and preserve one private record';
  end if;

  perform public.record_delivery_cost(v_one, 1000);
  if (public.get_shop_delivery_report(v_day, v_day) ->> 'contribution')::integer <> 2000 then
    raise exception 'Delivered order is missing from the delivery contribution report';
  end if;

  -- Older apps and direct status processing continue to work without proof.
  perform public.assign_delivery(v_home, null, 'External manual booking');
  perform public.update_order(v_home, 'out_for_delivery');
  perform public.update_order(v_home, 'delivered');
  if not exists (select from public.orders where id = v_home and status = 'delivered') then
    raise exception 'Existing manual dispatch flow stopped working';
  end if;
end;
$$;

set local request.jwt.claim.sub = '71000000-0000-0000-0000-000000000002';

do $$
declare
  v_order jsonb;
begin
  select item into v_order from jsonb_array_elements(public.list_orders(false)) item
  where item ->> 'id' = '74000000-0000-0000-0000-000000000001';
  if v_order ->> 'status' is distinct from 'delivered'
    or v_order ->> 'rider' is distinct from 'Rider'
    or v_order #> '{proof_method}' is not null
    or jsonb_array_length(v_order -> 'history') <> 2 then
    raise exception 'Customer tracking or proof privacy regressed';
  end if;
end;
$$;

rollback;
