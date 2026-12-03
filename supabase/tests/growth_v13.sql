\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('9c000000-0000-0000-0000-000000000001', 'growth-new-host@example.invalid', '{}'),
  ('9c000000-0000-0000-0000-000000000002', 'growth-new-guest@example.invalid', '{}'),
  ('9c000000-0000-0000-0000-000000000003', 'growth-new-other@example.invalid', '{}'),
  ('9c000000-0000-0000-0000-000000000004', 'growth-new-staff@example.invalid', '{}');
insert into public.roles values ('9c000000-0000-0000-0000-000000000004', 'admin');
insert into public.products (id, category_id, name, price, mrp, cost)
values ('9c000000-0000-0000-0000-000000000010', '10000000-0000-0000-0000-000000000001',
  'Group and rewards cookies', 12000, 12000, 11500);
insert into public.inventory_batches (id, product_id, quantity)
values ('9c000000-0000-0000-0000-000000000011', '9c000000-0000-0000-0000-000000000010', 10);
insert into public.loyalty_transactions (user_id, points)
values ('9c000000-0000-0000-0000-000000000001', 20);
update public.store_settings set value = 'true'::jsonb where key = 'razorpay';
insert into public.societies (id, zone_id, name) values (
  '9c000000-0000-0000-0000-000000000020', '30000000-0000-0000-0000-000000000001', 'Lantern Society'
);
insert into public.delivery_slots (id, zone_id, society_id, starts_at, ends_at, capacity)
values ('9c000000-0000-0000-0000-000000000021', '30000000-0000-0000-0000-000000000001',
  '9c000000-0000-0000-0000-000000000020', now() + interval '1 day', now() + interval '1 day 1 hour', 2);
insert into public.customer_addresses (id, user_id, label, line, phone, zone_id) values
  ('9c000000-0000-0000-0000-000000000030', '9c000000-0000-0000-0000-000000000001', 'Home',
    'Lantern Society, Udhna Gam, Surat', '9000000123', '30000000-0000-0000-0000-000000000001'),
  ('9c000000-0000-0000-0000-000000000031', '9c000000-0000-0000-0000-000000000002', 'Home',
    'Lantern Society, Udhna Gam, Surat', '+91 9000000123', '30000000-0000-0000-0000-000000000001');
select set_config('growth_v13.basket', '{"9c000000-0000-0000-0000-000000000010":2}', true);

set local role authenticated;
set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000004';
select public.save_growth_flags('{
  "loyalty":true,"loyalty_redemption":true,"growth_group_baskets":true,"society_delivery":true,
  "growth_cart_reminders":true,"growth_memberships":true,"growth_membership_discounts":true,
  "referrals":true,"growth_referral_checks":true
}');
select set_config('growth_v13.program', public.save_growth_membership_benefits(
  null, 'Community membership', 'A checkout discount up to the available margin', true, 10
)::text, true);

set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000001';
do $$
declare request jsonb := jsonb_build_object('request_id', 'reward-held', 'payment', 'upi',
  'fulfillment', 'pickup', 'items', current_setting('growth_v13.basket')::jsonb, 'loyalty_points', 5);
begin
  if public.my_growth_cart_reminders() then raise exception 'Cart reminders did not default to off'; end if;
  begin
    perform public.reserve_razorpay_order(request);
    raise exception 'Disabled online redemption succeeded';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.place_order(request || '{"request_id":"rzp:reward-held","payment":"cash"}');
    raise exception 'Public checkout forged a private reference';
  exception when invalid_parameter_value then null;
  end;
end;
$$;
select public.set_my_growth_cart_reminders(true, true);
select public.set_my_growth_membership(current_setting('growth_v13.program')::uuid);
select set_config('growth_v13.group', public.create_growth_group(
  '9c000000-0000-0000-0000-000000000021', '9c000000-0000-0000-0000-000000000030'
)::text, true);
select set_config('growth_v13.invite', public.list_my_growth_groups() #>> '{0,invite_code}', true);
select set_config('growth_v13.referral', public.growth_customer_data() ->> 'referral_code', true);

do $$
declare
  quote jsonb;
  total bigint;
  group_id uuid := current_setting('growth_v13.group')::uuid;
  basket jsonb := current_setting('growth_v13.basket')::jsonb;
  order_id uuid;
begin
  quote := public.save_growth_group_basket(group_id, '9c000000-0000-0000-0000-000000000030', basket);
  if quote ->> 'discount' is distinct from '1000' then
    raise exception 'Membership discount did not respect margin floor: %', quote;
  end if;
  total := (quote ->> 'subtotal')::bigint + (quote ->> 'delivery')::bigint - (quote ->> 'discount')::bigint;
  begin
    perform public.place_growth_group_basket(group_id, total - 1);
    raise exception 'Checkout accepted a total different from the reviewed quote';
  exception when invalid_parameter_value then null;
  end;
  order_id := public.place_growth_group_basket(group_id, total);
  if public.place_growth_group_basket(group_id, total) is distinct from order_id
    or public.list_my_growth_groups() #>> '{0,my_order_id}' is distinct from order_id::text then
    raise exception 'Group order ownership or replay failed';
  end if;
  perform set_config('growth_v13.host_order', order_id::text, true);
end;
$$;

set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000002';
select public.claim_growth_referral(current_setting('growth_v13.referral'));
select public.join_growth_group(current_setting('growth_v13.invite')::uuid);
do $$
declare
  quote jsonb;
  total bigint;
  group_id uuid := current_setting('growth_v13.group')::uuid;
  basket jsonb := current_setting('growth_v13.basket')::jsonb;
  summary jsonb := public.list_my_growth_groups() -> 0;
begin
  if summary ->> 'invite_code' is not null or summary ->> 'my_order_id' is not null
    or summary -> 'my_items' is distinct from '{}'::jsonb or summary ->> 'member_count' is distinct from '2' then
    raise exception 'Another member can read the invitation or personal basket';
  end if;
  begin
    perform public.save_growth_group_basket(group_id, '9c000000-0000-0000-0000-000000000030', basket);
    raise exception 'A member could replace their address with another customer address';
  exception when invalid_parameter_value then null;
  end;
  quote := public.save_growth_group_basket(group_id, '9c000000-0000-0000-0000-000000000031', basket);
  if quote ->> 'discount' is distinct from '0' then
    raise exception 'Another customer obtained the host membership discount';
  end if;
  total := (quote ->> 'subtotal')::bigint + (quote ->> 'delivery')::bigint;
  perform set_config('growth_v13.guest_order', public.place_growth_group_basket(group_id, total)::text, true);
end;
$$;

set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000003';
do $$
begin
  if public.list_my_growth_groups() <> '[]'::jsonb then
    raise exception 'Anonymous group membership inference';
  end if;
  begin
    perform public.place_growth_group_basket(current_setting('growth_v13.group')::uuid, 0);
    raise exception 'A nonmember could access the group order';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.queue_growth_cart_reminders();
    raise exception 'A customer gained the reminder worker RPC';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000004';
select public.mark_paid(current_setting('growth_v13.host_order')::uuid);
select public.mark_paid(current_setting('growth_v13.guest_order')::uuid);
select public.update_order(current_setting('growth_v13.guest_order')::uuid, 'confirmed');
select public.update_order(current_setting('growth_v13.guest_order')::uuid, 'preparing');
select public.update_order(current_setting('growth_v13.guest_order')::uuid, 'packed');
select public.assign_delivery(current_setting('growth_v13.guest_order')::uuid, 'QA rider', '');
select public.update_order(current_setting('growth_v13.guest_order')::uuid, 'out_for_delivery');
select public.update_order(current_setting('growth_v13.guest_order')::uuid, 'delivered');
select public.save_growth_flags('{"loyalty_online_redemption":true}');

reset role;
do $$
begin
  if exists (select 1 from public.referrals where referred_id = '9c000000-0000-0000-0000-000000000002'
    and awarded_order_id is not null) then
    raise exception 'Shared delivery phone passed the additional referral checks';
  end if;
  if (select last_cart_activity from bakery_private.growth_cart_reminders
      where user_id = '9c000000-0000-0000-0000-000000000001') is not null then
    raise exception 'Placing the group order did not clear pending cart activity';
  end if;
end;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000001';
do $$
declare
  request jsonb := jsonb_build_object('request_id', 'reward-held', 'payment', 'upi',
    'fulfillment', 'pickup', 'items', current_setting('growth_v13.basket')::jsonb, 'loyalty_points', 5);
  held jsonb;
begin
  if public.list_my_growth_groups() #>> '{0,my_order_paid}' is distinct from 'true' then
    raise exception 'Cash collection is not reflected in the group summary';
  end if;
  held := public.reserve_razorpay_order(request);
  if public.reserve_razorpay_order(request) is distinct from held
    or public.growth_customer_data() ->> 'loyalty_points' is distinct from '15' then
    raise exception 'Online reservation did not hold the points exactly once';
  end if;
  begin
    perform public.reserve_razorpay_order(request || '{"loyalty_points":3}');
    raise exception 'Online reservation replay changed the points';
  exception when invalid_parameter_value then null;
  end;
  perform set_config('growth_v13.held', held ->> 'order_id', true);
end;
$$;

reset role;
update bakery_private.razorpay_reservations set expires_at = now() - interval '1 second'
where order_id = current_setting('growth_v13.held')::uuid;
set local role service_role;
do $$
begin
  if not public.expire_razorpay_order(current_setting('growth_v13.held')::uuid)
    or public.expire_razorpay_order(current_setting('growth_v13.held')::uuid) then
    raise exception 'Expired online redemption was not released once';
  end if;
end;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000001';
do $$
declare
  request jsonb := jsonb_build_object('request_id', 'reward-captured', 'payment', 'upi',
    'fulfillment', 'pickup', 'items', current_setting('growth_v13.basket')::jsonb, 'loyalty_points', 5);
begin
  if public.growth_customer_data() ->> 'loyalty_points' is distinct from '20' then
    raise exception 'Expiration did not return the reserved loyalty points';
  end if;
  perform set_config('growth_v13.capture', public.reserve_razorpay_order(request) ->> 'order_id', true);
end;
$$;

set local role service_role;
do $$
declare
  order_id uuid := current_setting('growth_v13.capture')::uuid;
  intent jsonb;
begin
  intent := public.claim_razorpay_order(order_id, '9c000000-0000-0000-0000-000000000001');
  if intent ->> 'amount' is distinct from '23500' then
    raise exception 'Gateway expected a total other than the discounted amount: %', intent;
  end if;
  perform public.bind_razorpay_order(order_id, 'order_QAGrowth', intent ->> 'receipt', 23500, 'INR');
  perform public.confirm_razorpay_capture('growth-new-capture', 'order_QAGrowth', 'pay_QAGrowth', 23500, 'INR');
  perform public.confirm_razorpay_capture('growth-new-capture', 'order_QAGrowth', 'pay_QAGrowth', 23500, 'INR');
end;
$$;

reset role;
update bakery_private.growth_cart_reminders set last_cart_activity = now() - interval '26 hours'
where user_id = '9c000000-0000-0000-0000-000000000001';
set local role service_role;
do $$
begin
  if public.queue_growth_cart_reminders() <> 1 or public.queue_growth_cart_reminders() <> 0 then
    raise exception 'Consent-based reminders were duplicated or omitted';
  end if;
end;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000002';
do $$
begin
  if exists (select 1 from public.notifications where notification_kind = 'cart') then
    raise exception 'A different customer saw an opted-in reminder';
  end if;
end;
$$;
set local request.jwt.claim.sub = '9c000000-0000-0000-0000-000000000001';
do $$
begin
  if public.growth_customer_data() ->> 'loyalty_points' is distinct from '15'
    or (select count(*) from public.notifications where notification_kind = 'cart') <> 1 then
    raise exception 'Captured loyalty redemption or inbox reminder was incomplete';
  end if;
end;
$$;
select public.set_my_growth_cart_reminders(false, true);
do $$
begin
  if public.my_growth_cart_reminders() or exists (select 1 from public.notifications where notification_kind = 'cart') then
    raise exception 'Reminder opt-out left consent or inbox data';
  end if;
end;
$$;

rollback;
