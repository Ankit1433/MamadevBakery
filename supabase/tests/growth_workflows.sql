\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('96000000-0000-0000-0000-000000000001', 'growth-staff@example.invalid', '{"name":"Growth Staff"}'),
  ('96000000-0000-0000-0000-000000000002', 'growth-buyer@example.invalid', '{"name":"Growth Buyer"}'),
  ('96000000-0000-0000-0000-000000000003', 'growth-referrer@example.invalid', '{"name":"Growth Referrer"}');
insert into public.roles (user_id, role) values ('96000000-0000-0000-0000-000000000001', 'admin');

set local role authenticated;
set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000002';
do $$
begin
  begin
    perform public.save_growth_flags('{"coupons":true}');
    raise exception 'Customer edited feature flags';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.growth_admin_data();
    raise exception 'Customer read growth administration data';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000001';
select public.save_growth_flags('{
  "coupons":true,"combos":true,"society_delivery":true,"loyalty":true,
  "referrals":true,"recurring_orders":true,"bulk_orders":true
}');
select public.save_growth_coupon('{"code":"GROWTHQA","amount":1000,"global_limit":2,"per_user_limit":1}');
select public.save_growth_combo('{
  "product_id":"20000000-0000-0000-0000-000000000008","components":{
    "20000000-0000-0000-0000-000000000001":2,
    "20000000-0000-0000-0000-000000000002":1
  }
}');
select public.save_growth_society('{
  "id":"96000000-0000-0000-0000-000000000004","name":"Sunrise Society",
  "zone_id":"30000000-0000-0000-0000-000000000001"
}');
select public.save_growth_slot(jsonb_build_object(
  'id', '96000000-0000-0000-0000-000000000005',
  'society_id', '96000000-0000-0000-0000-000000000004',
  'zone_id', '30000000-0000-0000-0000-000000000001',
  'starts_at', now() + interval '2 days', 'ends_at', now() + interval '2 days 1 hour',
  'capacity', 1
));
select public.save_growth_free_delivery('30000000-0000-0000-0000-000000000001', 23000);

set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000003';
select set_config('growth.referral', public.growth_customer_data() ->> 'referral_code', true);
set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000002';
select public.claim_growth_referral(current_setting('growth.referral'));
insert into public.customer_addresses (id, label, line, phone, zone_id)
values ('96000000-0000-0000-0000-000000000006', 'Home', 'Sunrise Society, Udhna Gam, Surat',
  '+919000000002', '30000000-0000-0000-0000-000000000001');

do $$
declare
  request jsonb := '{
    "items":{"20000000-0000-0000-0000-000000000008":1,"20000000-0000-0000-0000-000000000001":1},
    "fulfillment":"society","slot":"96000000-0000-0000-0000-000000000005",
    "address_id":"96000000-0000-0000-0000-000000000006","coupon":"GROWTHQA","request_id":"growth-society"
  }';
  quote jsonb;
  cart jsonb;
  order_key text;
  bread_stock int;
begin
  select (value ->> 'stock')::int into bread_stock from jsonb_array_elements(public.list_products())
  where value ->> 'id' = '20000000-0000-0000-0000-000000000001';
  perform set_config('growth.stock_before', bread_stock::text, true);
  quote := public.quote_order(request);
  if quote is distinct from '{"subtotal":33400,"delivery":0,"discount":1000}'::jsonb then
    raise exception 'Free delivery and coupon did not use server price, got %', quote;
  end if;
  cart := public.place_order(request);
  order_key := cart ->> 'id';
  if order_key is null or cart ->> 'slot' not like '% Sunrise Society' then
    raise exception 'Society receipt lacks its booked group';
  end if;
  perform set_config('growth.order', order_key, true);
  if public.list_growth_slots('30000000-0000-0000-0000-000000000001') #>> '{0,remaining}' is distinct from '0' then
    raise exception 'Remaining society slot capacity did not fall to zero';
  end if;
  begin
    perform public.place_order(request || '{"request_id":"growth-full-slot","coupon":""}');
    raise exception 'Booking exceeded the slot capacity';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.place_order(request || '{"request_id":"growth-per-user","fulfillment":"pickup"}');
    raise exception 'Coupon exceeded its per-customer limit';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.place_order(request || '{"request_id":"growth-bundle-overlap","fulfillment":"pickup","coupon":"",
      "items":{"20000000-0000-0000-0000-000000000008":1,"20000000-0000-0000-0000-000000000001":30}}');
    raise exception 'Mixed standalone and bundle allocations exceeded stock';
  exception when raise_exception then
    if sqlerrm not like 'Insufficient stock for %' then raise; end if;
  end;
  select (value ->> 'stock')::int into bread_stock from jsonb_array_elements(public.list_products())
  where value ->> 'id' = '20000000-0000-0000-0000-000000000001';
  if bread_stock <> current_setting('growth.stock_before')::integer - 3 then
    raise exception 'Direct and combo quantities were not deducted together';
  end if;
end;
$$;

select set_config('growth.bulk', public.submit_growth_bulk(
  'office','Forty snack boxes for our office meeting.','+919000000002',null
)::text, true);
select set_config('growth.plan', public.submit_growth_recurring(jsonb_build_object(
  'next_on', (now() at time zone 'Asia/Kolkata')::date,
  'fulfillment', 'pickup', 'consent', true,
  'items', '{"20000000-0000-0000-0000-000000000001":1}'::jsonb
))::text, true);

set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000003';
do $$
begin
  if public.growth_customer_data() -> 'enquiries' <> '[]'::jsonb then
    raise exception 'Customer read another enquiry';
  end if;
  begin
    perform public.cancel_growth_recurring(current_setting('growth.plan')::uuid);
    raise exception 'Customer cancelled another plan';
  exception when invalid_parameter_value then null;
  end;
end;
$$;
select public.place_order('{
  "items":{"20000000-0000-0000-0000-000000000007":1},"fulfillment":"pickup",
  "request_id":"growth-use-global-coupon","coupon":"GROWTHQA"
}') ->> 'id' as second_coupon_order;

set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000001';
select public.update_order(current_setting('growth.order')::uuid, 'cancelled');
do $$
declare v_bread int;
begin
  select (value ->> 'stock')::int into v_bread from jsonb_array_elements(public.list_products())
  where value ->> 'id' = '20000000-0000-0000-0000-000000000001';
  if v_bread <> current_setting('growth.stock_before')::integer then
    raise exception 'Cancellation did not restore the exact component allocations';
  end if;
end;
$$;

select public.review_growth_bulk(current_setting('growth.bulk')::uuid, 'in_progress', 'Staff contacted buyer');
select public.review_growth_recurring(current_setting('growth.plan')::uuid, true);
select set_config('growth.weekly', public.generate_growth_recurring(current_setting('growth.plan')::uuid) ->> 'id', true);
do $$
begin
  begin
    perform public.generate_growth_recurring(current_setting('growth.plan')::uuid);
    raise exception 'An approved recurring plan generated twice for one week';
  exception when invalid_parameter_value then null;
  end;
end;
$$;

select public.update_order(current_setting('growth.weekly')::uuid, 'confirmed');
select public.update_order(current_setting('growth.weekly')::uuid, 'preparing');
select public.update_order(current_setting('growth.weekly')::uuid, 'packed');
select public.update_order(current_setting('growth.weekly')::uuid, 'ready_for_pickup');
select public.mark_paid(current_setting('growth.weekly')::uuid);
select public.update_order(current_setting('growth.weekly')::uuid, 'delivered');

set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000002';
do $$
declare v_data jsonb := public.growth_customer_data();
begin
  if v_data ->> 'loyalty_points' is distinct from '54'
    or v_data #>> '{enquiries,0,status}' is distinct from 'in_progress'
    or v_data #>> '{enquiries,0,staff_note}' is not null
    or v_data #>> '{plans,0,last_order_id}' is distinct from current_setting('growth.weekly') then
    raise exception 'Customer data has incorrect referral, rewards, enquiry or plan';
  end if;
end;
$$;
select public.place_order('{
  "items":{"20000000-0000-0000-0000-000000000007":1},"fulfillment":"pickup",
  "request_id":"growth-coupon-released","coupon":"GROWTHQA"
}') ->> 'id' as reused_released_coupon;
set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000003';
do $$
begin
  if public.growth_customer_data() ->> 'loyalty_points' is distinct from '50' then
    raise exception 'Referrer did not receive their award';
  end if;
end;
$$;
set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000001';
select public.update_order(current_setting('growth.weekly')::uuid, 'refunded');
set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000002';
do $$
begin
  if public.growth_customer_data() ->> 'loyalty_points' is distinct from '0' then
    raise exception 'Loyalty ledger did not reverse a refund';
  end if;
end;
$$;
reset role;
insert into public.store_settings(key, value) values ('storefront', '{"accepting_orders":false}')
on conflict (key) do update set value = excluded.value;
set local role authenticated;
do $$
begin
  begin
    perform public.quote_order('{"items":{"20000000-0000-0000-0000-000000000001":1},"fulfillment":"pickup"}');
    raise exception 'Closed storefront accepted a quote';
  exception when invalid_parameter_value then null;
  end;
end;
$$;
set local request.jwt.claim.sub = '96000000-0000-0000-0000-000000000001';
select public.place_order('{
  "items":{"20000000-0000-0000-0000-000000000008":1},
  "fulfillment":"counter","request_id":"growth-counter"
}') ->> 'id' as counter_bundle_still_sold;
rollback;
