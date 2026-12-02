\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('91000000-0000-0000-0000-000000000001', 'payment-customer@example.invalid', '{"name":"Checkout QA"}'),
  ('91000000-0000-0000-0000-000000000002', 'payment-other@example.invalid', '{"name":"Other checkout QA"}'),
  ('91000000-0000-0000-0000-000000000003', 'payment-staff@example.invalid', '{"name":"Staff checkout QA"}');
insert into public.roles (user_id, role)
values ('91000000-0000-0000-0000-000000000003', 'admin');

set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000001';
do $$
begin
  if public.razorpay_enabled() then raise exception 'Payment intake must default off'; end if;
  begin
    perform public.reserve_razorpay_order(
      '{"fulfillment":"pickup","request_id":"test-start","payment":"upi","items":{"20000000-0000-0000-0000-000000000001":1}}'
    );
    raise exception 'A disabled gateway reserved stock';
  exception when object_not_in_prerequisite_state then null;
  end;
end
$$;

reset role;
update public.store_settings set value = 'true'::jsonb where key = 'razorpay';
select bakery_private.available_quantity('20000000-0000-0000-0000-000000000001') as initial_stock \gset

set local role authenticated;
select public.reserve_razorpay_order(
  '{"fulfillment":"pickup","request_id":"test-first","payment":"upi","items":{"20000000-0000-0000-0000-000000000001":1}}'
)->>'order_id' as order_id \gset
select set_config('bakery_test.first_order', :'order_id', true);

do $$
declare v_order uuid := current_setting('bakery_test.first_order')::uuid;
begin
  if public.reserve_razorpay_order(
    '{"fulfillment":"pickup","request_id":"test-first","payment":"upi","items":{"20000000-0000-0000-0000-000000000001":1}}'
  )->>'order_id' <> v_order::text then
    raise exception 'Retry changed the reserved order';
  end if;
  if (select status from public.orders where id = v_order) <> 'awaiting_confirmation' then
    raise exception 'Reservation did not enter awaiting payment';
  end if;
  begin
    perform public.reserve_razorpay_order(
      '{"fulfillment":"pickup","request_id":"test-first","payment":"upi","items":{"20000000-0000-0000-0000-000000000001":2}}'
    );
    raise exception 'Mismatched idempotency basket was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.reserve_razorpay_order(
      '{"fulfillment":"pickup","request_id":"test-another","payment":"upi","items":{"20000000-0000-0000-0000-000000000001":1}}'
    );
    raise exception 'Customer created overlapping holds';
  exception when object_not_in_prerequisite_state then null;
  end;
  begin
    perform public.claim_razorpay_order(v_order, auth.uid());
    raise exception 'Customer claimed a service-only PSP intent';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.request_razorpay_refund(v_order);
    raise exception 'Customer gained staff refund access';
  exception when insufficient_privilege then null;
  end;
end
$$;

set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000003';
do $$
begin
  begin
    perform public.update_order(current_setting('bakery_test.first_order')::uuid, 'confirmed');
    raise exception 'Staff fulfilled an unpaid online order';
  exception when object_not_in_prerequisite_state then null;
  end;
end
$$;

reset role;
set local role service_role;
do $$
declare
  v_order uuid := current_setting('bakery_test.first_order')::uuid;
  v_intent jsonb;
  v_token text;
begin
  begin
    perform public.claim_razorpay_order(v_order, '91000000-0000-0000-0000-000000000002');
    raise exception 'An unrelated customer accessed another reservation';
  exception when no_data_found then null;
  end;
  v_intent := public.claim_razorpay_order(v_order, '91000000-0000-0000-0000-000000000001');
  if v_intent->>'create_allowed' <> 'true' or (v_intent->>'amount')::bigint <> 4500 then
    raise exception 'The first claim must allow one gateway operation at the server price';
  end if;
  if public.claim_razorpay_order(v_order, '91000000-0000-0000-0000-000000000001')->>'create_allowed' <> 'false' then
    raise exception 'Ambiguous gateway attempt could create a duplicate';
  end if;
  begin
    perform public.bind_razorpay_order(v_order, 'order_Phase2TestOne', v_intent->>'receipt', 1, 'INR');
    raise exception 'Mismatched provider total was bound';
  exception when invalid_parameter_value then null;
  end;
  perform public.bind_razorpay_order(v_order, 'order_Phase2TestOne', v_intent->>'receipt', 4500, 'INR');
  v_token := public.create_razorpay_checkout_ticket(v_order);
  if v_token !~ '^[a-f0-9]{64}$'
    or public.resolve_razorpay_checkout_ticket(v_token)->>'provider_order_id' <> 'order_Phase2TestOne' then
    raise exception 'A valid short-lived ticket did not resolve';
  end if;
  if public.resolve_razorpay_checkout_ticket(repeat('f',64)) is not null then
    raise exception 'An unissued token resolved';
  end if;
  perform public.confirm_razorpay_capture('phase2-first', 'order_Phase2TestOne', 'pay_Phase2TestOne', 4500, 'INR');
  perform public.confirm_razorpay_capture('phase2-first', 'order_Phase2TestOne', 'pay_Phase2TestOne', 4500, 'INR');
  if public.resolve_razorpay_checkout_ticket(v_token) is not null then
    raise exception 'A captured payment can launch a new checkout';
  end if;
end
$$;

reset role;
do $$
begin
  if not exists (select 1 from public.orders where id = current_setting('bakery_test.first_order')::uuid and paid and status = 'placed') then
    raise exception 'Capture did not release the order into staff fulfillment';
  end if;
end
$$;
select set_config('bakery_test.initial_stock', :'initial_stock', true);

set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000001';
select public.reserve_razorpay_order(
  '{"fulfillment":"pickup","request_id":"test-expired","payment":"card","items":{"20000000-0000-0000-0000-000000000001":1}}'
)->>'order_id' as expired_id \gset
select set_config('bakery_test.expired_order', :'expired_id', true);

reset role;
set local role service_role;
do $$
declare
  v_order uuid := current_setting('bakery_test.expired_order')::uuid;
  v_intent jsonb;
begin
  v_intent := public.claim_razorpay_order(v_order, '91000000-0000-0000-0000-000000000001');
  perform public.bind_razorpay_order(v_order, 'order_Phase2TestLate', v_intent->>'receipt', 4500, 'INR');
  perform public.create_razorpay_checkout_ticket(v_order);
end
$$;

reset role;
update bakery_private.razorpay_reservations set expires_at = now() - interval '1 minute'
where order_id = :'expired_id';
update public.store_settings set value = 'false'::jsonb where key = 'razorpay';
set local role service_role;
do $$
declare v_order uuid := current_setting('bakery_test.expired_order')::uuid;
begin
  if not public.expire_razorpay_order(v_order) or public.expire_razorpay_order(v_order) then
    raise exception 'Stock was not released exactly once';
  end if;
  perform public.confirm_razorpay_capture('phase2-late', 'order_Phase2TestLate', 'pay_Phase2TestLate', 4500, 'INR');
end
$$;

reset role;
do $$
begin
  if not exists (
    select 1 from public.orders o
      join public.payments p on p.order_id = o.id
      join bakery_private.razorpay_refund_jobs j on j.payment_id = p.id
    where o.id = current_setting('bakery_test.expired_order')::uuid
      and o.status = 'cancelled' and not o.paid and p.status = 'paid' and j.state = 'queued'
  ) then
    raise exception 'A late capture after closing intake did not queue a full refund';
  end if;
  if bakery_private.available_quantity('20000000-0000-0000-0000-000000000001')
    <> current_setting('bakery_test.initial_stock')::bigint - 1 then
    raise exception 'Expiry did not restore only the expired reservation stock';
  end if;
end
$$;

select id as payment_id from public.payments where order_id = :'expired_id' \gset
select set_config('bakery_test.refund_payment', :'payment_id', true);
set local role service_role;
do $$
declare
  v_payment uuid := current_setting('bakery_test.refund_payment')::uuid;
  v_job jsonb;
begin
  v_job := public.claim_razorpay_refund(v_payment);
  if v_job->>'create_allowed' <> 'true' or public.claim_razorpay_refund(v_payment)->>'create_allowed' <> 'false' then
    raise exception 'Gateway refund side effect was not limited to one claim';
  end if;
  begin
    perform public.record_razorpay_refund('pay_Phase2TestLate', 'rfnd_Phase2TestLate', v_job->>'receipt', 1, 'processed');
    raise exception 'A mismatched refund could settle the order';
  exception when invalid_parameter_value then null;
  end;
  perform public.record_razorpay_refund('pay_Phase2TestLate', 'rfnd_Phase2TestLate', v_job->>'receipt', 4500, 'pending');
  perform public.record_razorpay_refund('pay_Phase2TestLate', 'rfnd_Phase2TestLate', null, 4500, 'processed');
  perform public.record_razorpay_refund('pay_Phase2TestLate', 'rfnd_Phase2TestLate', null, 4500, 'processed');
end
$$;

reset role;
do $$
begin
  if not exists (
    select 1 from public.orders o join public.payments p on p.order_id = o.id
    join public.refunds f on f.payment_id = p.id
    where o.id = current_setting('bakery_test.expired_order')::uuid
      and o.status = 'refunded' and p.status = 'refunded' and f.amount = 4500
  ) then
    raise exception 'Confirmed gateway refund was not persisted';
  end if;
end
$$;
rollback;
