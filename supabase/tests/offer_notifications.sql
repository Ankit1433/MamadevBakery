begin;
update public.store_settings set value = 'true'
where key in ('notifications', 'marketing', 'coupons', 'birthday_reminders');
insert into public.coupons (code, amount) values ('OFFERQA', 100), ('SECONDOFFERQA', 100);
insert into auth.users (id, email, raw_user_meta_data) values
  ('94140000-0000-0000-0000-000000000001', 'offer-admin@example.invalid', '{"name":"Admin"}'),
  ('94140000-0000-0000-0000-000000000002', 'offer-buyer@example.invalid', '{"name":"Buyer"}'),
  ('94140000-0000-0000-0000-000000000003', 'offer-private@example.invalid', '{"name":"Private"}'),
  ('94140000-0000-0000-0000-000000000004', 'offer-no-push@example.invalid', '{"name":"No push"}');
insert into public.roles (user_id, role) values ('94140000-0000-0000-0000-000000000001', 'admin');

do $$
begin
  if has_function_privilege('anon', 'public.set_bakery_offer_consent(boolean)', 'execute')
    or has_function_privilege('authenticated', 'public.claim_bakery_notification_deliveries(integer)', 'execute')
    or has_table_privilege('authenticated', 'bakery_private.offer_announcements', 'select')
    or has_column_privilege('authenticated', 'public.customers', 'marketing_opt_in', 'update') then
    raise exception 'Unexpected offer notification privileges';
  end if;
end
$$;

set local role authenticated;
set local request.jwt.claim.sub = '94140000-0000-0000-0000-000000000002';
select public.enable_bakery_push('94140000-0000-0000-0000-000000000022', auth.uid(),
  'test_offer_buyer_FCM_token', 'android', 'gu');
select public.set_bakery_offer_consent(true);
do $$
begin
  if not (public.bakery_push_preferences('94140000-0000-0000-0000-000000000022')
      @> '{"offers_available":true,"offers_enabled":true,"registered":true}') then
    raise exception 'Offer consent did not persist';
  end if;
  begin
    perform public.enqueue_bakery_offer_announcement('OFFERQA');
    raise exception 'Customer queued an offer announcement';
  exception when insufficient_privilege then
    null;
  end;
end
$$;

set local request.jwt.claim.sub = '94140000-0000-0000-0000-000000000003';
select public.enable_bakery_push('94140000-0000-0000-0000-000000000033', auth.uid(),
  'test_offer_private_FCM_token', 'web', 'hi');

set local request.jwt.claim.sub = '94140000-0000-0000-0000-000000000004';
select public.set_bakery_offer_consent(true);

set local request.jwt.claim.sub = '94140000-0000-0000-0000-000000000001';
do $$
begin
  if public.enqueue_bakery_offer_announcement('OFFERQA') <> 1 then
    raise exception 'Offers must go only to customers who consented and enabled push';
  end if;
  if public.enqueue_bakery_offer_announcement('OFFERQA') <> 0 then
    raise exception 'A duplicate offer queued new deliveries';
  end if;
  if not (public.get_bakery_offer_announcements() -> 'recent' -> 0
    @> '{"recipients":1,"sent":0,"pending":1,"discarded":0}') then
    raise exception 'Staff announcement totals did not match the queue';
  end if;
  begin
    perform public.enqueue_bakery_offer_announcement('SECONDOFFERQA');
    raise exception 'A second campaign was allowed within one day';
  exception when object_not_in_prerequisite_state then
    null;
  end;
end
$$;

set local request.jwt.claim.sub = '94140000-0000-0000-0000-000000000003';
do $$
begin
  if exists (select 1 from public.notifications where offer_code = 'OFFERQA') then
    raise exception 'Customer read another customer''s announcement';
  end if;
end
$$;
reset role;

-- The worker hands out only eligible deliveries; revocation invalidates a live lease.
set local role service_role;
do $$
declare
  v_claim record;
begin
  select * into strict v_claim from public.claim_bakery_notification_deliveries();
  if v_claim.order_id is not null or v_claim.order_status is distinct from 'promotion'
    or v_claim.token is distinct from 'test_offer_buyer_FCM_token'
    or not public.bakery_notification_delivery_active(v_claim.id, v_claim.lease_id, v_claim.token) then
    raise exception 'Only the current consenting device may receive an offer';
  end if;
  perform set_config('bakery.test_offer_delivery', v_claim.id::text, true);
  perform set_config('bakery.test_offer_lease', v_claim.lease_id::text, true);
end
$$;
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '94140000-0000-0000-0000-000000000002';
select public.set_bakery_offer_consent(false);
select public.set_bakery_offer_consent(true);
reset role;

set local role service_role;
do $$
begin
  if public.bakery_notification_delivery_active(
    current_setting('bakery.test_offer_delivery')::bigint,
    current_setting('bakery.test_offer_lease')::uuid, 'test_offer_buyer_FCM_token'
  ) or exists (select 1 from public.claim_bakery_notification_deliveries()) then
    raise exception 'An opted-out campaign was revived when consent was granted again';
  end if;
end
$$;
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '94140000-0000-0000-0000-000000000001';
do $$
begin
  if not (public.get_bakery_offer_announcements() -> 'recent' -> 0
    @> '{"recipients":1,"sent":0,"pending":0,"discarded":1}') then
    raise exception 'Staff cannot see that revocation stopped the delivery';
  end if;
end
$$;
reset role;
rollback;
