\set ON_ERROR_STOP on
begin;

update public.store_settings set value = 'true'::jsonb where key = 'notifications';
insert into auth.users (id, email) values
  ('19000000-0000-0000-0000-000000000001', 'notice-owner@example.invalid'),
  ('19000000-0000-0000-0000-000000000002', 'notice-other@example.invalid');

set local role authenticated;
select set_config('request.jwt.claim.sub', '19000000-0000-0000-0000-000000000001', true);
select public.enable_bakery_push(
  '29000000-0000-0000-0000-000000000001',
  '19000000-0000-0000-0000-000000000001', 'local-mock-token-long-enough-for-owner', 'web', 'gu'
);

do $$
begin
  if not (public.bakery_push_preferences('29000000-0000-0000-0000-000000000001')
    @> '{"available":true,"registered":true}'::jsonb) then
    raise exception 'Successful consent did not register the installation.';
  end if;
end;
$$;

reset role;
insert into public.orders
  (id, user_id, created_by, request_id, request_payload, fulfillment, status, payment, subtotal)
values
  ('39000000-0000-0000-0000-000000000001', '19000000-0000-0000-0000-000000000001',
   '19000000-0000-0000-0000-000000000001', 'notice-cash', '{}', 'pickup', 'placed', 'cash', 19900),
  ('39000000-0000-0000-0000-000000000002', '19000000-0000-0000-0000-000000000001',
   '19000000-0000-0000-0000-000000000001', 'notice-online', '{}', 'pickup',
   'awaiting_confirmation', 'upi', 19900);

-- A provisional placed history row rolls back within the online reservation.
insert into public.order_status_history (order_id, status)
values ('39000000-0000-0000-0000-000000000002', 'placed');
delete from public.order_status_history
where order_id = '39000000-0000-0000-0000-000000000002';
insert into public.order_status_history (order_id, status) values
  ('39000000-0000-0000-0000-000000000002', 'awaiting_confirmation'),
  ('39000000-0000-0000-0000-000000000001', 'placed');
set constraints bakery_order_notification immediate;

do $$
begin
  if (select count(*) from bakery_private.notification_outbox) <> 1
    or exists (
      select 1 from public.notifications
      where order_id = '39000000-0000-0000-0000-000000000002'
    ) then
    raise exception 'The deferred outbox created a provisional payment notification.';
  end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '19000000-0000-0000-0000-000000000002', true);
do $$
begin
  if exists (select 1 from public.notifications) then
    raise exception 'Cross-account inbox read succeeded.';
  end if;
  perform public.disable_bakery_push('29000000-0000-0000-0000-000000000001');
  if (public.bakery_push_preferences('29000000-0000-0000-0000-000000000001') ->> 'registered')::boolean then
    raise exception 'Another account can inspect an installation.';
  end if;
  begin
    perform public.enable_bakery_push(
      '29000000-0000-0000-0000-000000000001',
      '19000000-0000-0000-0000-000000000002', 'different-mock-token-that-is-long-enough', 'web', 'hi'
    );
    raise exception 'An installation was transferred without the existing token.';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.claim_bakery_notification_deliveries(1);
    raise exception 'A customer claimed the private outbox.';
  exception when insufficient_privilege then null;
  end;
end;
$$;

select set_config('request.jwt.claim.sub', '19000000-0000-0000-0000-000000000001', true);
do $$
declare
  v_id uuid;
begin
  select id into strict v_id from public.notifications;
  perform public.mark_bakery_notification_read(v_id);
  if exists (select 1 from public.notifications where id = v_id and read_at is null) then
    raise exception 'A notification could not be marked read.';
  end if;
end;
$$;

set local role service_role;
create temp table claimed_notice as select * from public.claim_bakery_notification_deliveries(1);
do $$
declare
  v_job record;
begin
  select * into strict v_job from claimed_notice;
  if v_job.language <> 'gu'
    or not public.bakery_notification_delivery_active(v_job.id, v_job.lease_id, v_job.token)
    or exists (select 1 from public.claim_bakery_notification_deliveries(1)) then
    raise exception 'The worker did not obtain an exclusive, consented lease.';
  end if;
  if public.finish_bakery_notification_delivery(v_job.id, gen_random_uuid(), 'sent')
    or not public.finish_bakery_notification_delivery(v_job.id, v_job.lease_id, 'retry', 'mock_network')
    or exists (select 1 from public.claim_bakery_notification_deliveries(1)) then
    raise exception 'Retry did not preserve the job with a scheduled backoff.';
  end if;
end;
$$;

reset role;
update bakery_private.notification_outbox set available_at = now();
set local role service_role;
create temp table requeued_notice as select * from public.claim_bakery_notification_deliveries(1);
do $$
declare
  v_job record;
begin
  select * into strict v_job from requeued_notice;
  if not public.finish_bakery_notification_delivery(
    v_job.id, v_job.lease_id, 'sent', 'mock-provider-id'
  ) or public.finish_bakery_notification_delivery(v_job.id, v_job.lease_id, 'sent')
  then raise exception 'Delivery completion was not idempotent.'; end if;
end;
$$;

reset role;
insert into public.order_status_history (order_id, status)
values ('39000000-0000-0000-0000-000000000001', 'ready_for_pickup');
set local role service_role;
create temp table revoked_notice as select * from public.claim_bakery_notification_deliveries(1);
grant select on revoked_notice to authenticated;

set local role authenticated;
do $$
begin
  perform public.disable_bakery_push('29000000-0000-0000-0000-000000000001');
  if public.refresh_bakery_push(
    '29000000-0000-0000-0000-000000000001',
    '19000000-0000-0000-0000-000000000001', 'new-mock-token-after-revocation', 'hi'
  ) then raise exception 'Refresh reactivated revoked consent.'; end if;
end;
$$;

set local role service_role;
do $$
declare
  v_job record;
begin
  select * into strict v_job from revoked_notice;
  if public.bakery_notification_delivery_active(v_job.id, v_job.lease_id, v_job.token)
    or exists (select 1 from public.claim_bakery_notification_deliveries(1)) then
    raise exception 'A revoked device can still receive deliveries.';
  end if;
end;
$$;

rollback;
\echo Order notification ownership, deferred status, lease, retry and opt-out assertions passed.
