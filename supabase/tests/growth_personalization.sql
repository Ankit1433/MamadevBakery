\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email) values
  ('96200000-0000-0000-0000-000000000001', 'preferences-staff@example.invalid'),
  ('96200000-0000-0000-0000-000000000002', 'preferences-buyer@example.invalid'),
  ('96200000-0000-0000-0000-000000000003', 'preferences-other@example.invalid');
insert into public.roles (user_id, role) values ('96200000-0000-0000-0000-000000000001', 'admin');
update public.store_settings set value = 'true'::jsonb where key = 'razorpay';

insert into public.orders (id, user_id, created_by, request_id, request_payload, fulfillment, status,
  payment, paid, subtotal)
select id::uuid, user_id::uuid, user_id::uuid, 'personalization-' || id, '{}', 'pickup',
  status, 'cash', paid, 4500
from (values
  ('96200000-0000-0000-0000-000000000011', '96200000-0000-0000-0000-000000000002', 'delivered', true),
  ('96200000-0000-0000-0000-000000000012', '96200000-0000-0000-0000-000000000002', 'refunded', true),
  ('96200000-0000-0000-0000-000000000013', '96200000-0000-0000-0000-000000000002', 'delivered', false),
  ('96200000-0000-0000-0000-000000000014', '96200000-0000-0000-0000-000000000003', 'delivered', true)
) as orders(id, user_id, status, paid);
insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
select orders.id, products.id, products.name, 1, products.price, products.cost
from public.orders orders
join public.products products on products.id = case orders.id
  when '96200000-0000-0000-0000-000000000011' then '20000000-0000-0000-0000-000000000001'::uuid
  else '20000000-0000-0000-0000-000000000004'::uuid end
where orders.request_id like 'personalization-%';

set local role anon;
do $$
begin
  begin
    perform public.growth_purchase_suggestions();
    raise exception 'Guests can query personalization';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local role authenticated;
set local request.jwt.claim.sub = '96200000-0000-0000-0000-000000000001';
select public.save_growth_flags('{"birthday_reminders":true,"personalized_catalogue":true,
  "bulk_orders":true,"coupons":true,"combos":true}');
select public.save_growth_coupon('{"code":"FUNDEDQA","amount":1000}');
select public.save_growth_coupon('{"code":"LOSSQA","amount":2000}');
select public.save_growth_combo('{"product_id":"20000000-0000-0000-0000-000000000008",
  "components":{"20000000-0000-0000-0000-000000000001":2}}');
do $$
begin
  begin
    perform public.save_growth_combo('{"product_id":"20000000-0000-0000-0000-000000000008",
      "components":{"20000000-0000-0000-0000-000000000001":20}}');
    raise exception 'Staff could save an active bundle priced below cost';
  exception when invalid_parameter_value then null;
  end;
end;
$$;

set local request.jwt.claim.sub = '96200000-0000-0000-0000-000000000002';
do $$
declare
  v_history jsonb := public.growth_purchase_suggestions();
  v_order jsonb := '{"fulfillment":"pickup","request_id":"margin-reject",
    "items":{"20000000-0000-0000-0000-000000000001":1}}';
begin
  if v_history -> 'frequent_ids' is distinct from '["20000000-0000-0000-0000-000000000001"]'::jsonb
    or v_history -> 'recommended_ids' is distinct from '["20000000-0000-0000-0000-000000000009"]'::jsonb then
    raise exception 'Recommendations included unpaid, refunded or another buyer history: %', v_history;
  end if;

  if public.quote_order(v_order || '{"coupon":"FUNDEDQA"}') ->> 'discount' is distinct from '1000' then
    raise exception 'A funded promotion was not honored';
  end if;
  begin
    perform public.quote_order(v_order || '{"coupon":"LOSSQA"}');
    raise exception 'Quote allowed a discount below merchandise cost';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.place_order(v_order || '{"coupon":"LOSSQA"}');
    raise exception 'Order placement allowed a discount below merchandise cost';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.reserve_razorpay_order(v_order || '{"coupon":"LOSSQA","payment":"upi"}');
    raise exception 'Razorpay reservation allowed a discount below merchandise cost';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.queue_growth_birthday_reminders();
    raise exception 'A customer can run the birthday scheduler';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.save_growth_birthday_preferences(true, 2, 30);
    raise exception 'Invalid birthday was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    update public.customers set birthday_reminders_opt_in = true;
    raise exception 'A customer can bypass the birthday preference setter';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.submit_growth_bulk('birthday', 'Eggless chocolate birthday cake', '+919876543210', null);
    raise exception 'Birthday cake preorder was accepted without a requested date';
  exception when invalid_parameter_value then null;
  end;

  perform public.submit_growth_bulk('birthday', 'Eggless chocolate birthday cake', '+919876543210',
    (now() at time zone 'Asia/Kolkata')::date + 2);
  perform public.submit_growth_bulk('festival', 'Diwali hampers for ten families', '+919876543210',
    (now() at time zone 'Asia/Kolkata')::date + 2);
end;
$$;

select public.save_growth_birthday_preferences(true,
  extract(month from now() at time zone 'Asia/Kolkata')::integer,
  extract(day from now() at time zone 'Asia/Kolkata')::integer
);

set local request.jwt.claim.sub = '96200000-0000-0000-0000-000000000003';
do $$
begin
  if public.growth_birthday_preferences() ->> 'enabled' is distinct from 'false'
    or public.growth_birthday_preferences() ->> 'month' is not null
    or public.growth_purchase_suggestions() -> 'frequent_ids'
       is distinct from '["20000000-0000-0000-0000-000000000004"]'::jsonb then
    raise exception 'Personalization used data from a different account';
  end if;
end;
$$;

set local role service_role;
set local request.jwt.claim.sub = '';
do $$
begin
  if public.queue_growth_birthday_reminders() <> 1
    or public.queue_growth_birthday_reminders() <> 0 then
    raise exception 'Birthday schedule did not deliver exactly one annual reminder';
  end if;
end;
$$;
reset role;
do $$
begin
  if (select count(*) from public.notifications where notification_kind = 'birthday'
      and user_id = '96200000-0000-0000-0000-000000000002') <> 1
    or exists (select 1 from public.orders where request_id = 'margin-reject') then
    raise exception 'Birthday inbox ownership or failed checkout consistency changed';
  end if;
end;
$$;

reset role;
update public.store_settings set value = 'true'::jsonb where key = 'notifications';
set local role authenticated;
set local request.jwt.claim.sub = '96200000-0000-0000-0000-000000000003';
select public.enable_bakery_push('96200000-0000-0000-0000-000000000098',
  '96200000-0000-0000-0000-000000000003', 'growth-qa-example-birthday-device-token', 'web', 'en');
select public.save_growth_birthday_preferences(true,
  extract(month from now() at time zone 'Asia/Kolkata')::integer,
  extract(day from now() at time zone 'Asia/Kolkata')::integer
);
set local role service_role;
set local request.jwt.claim.sub = '';
select public.queue_growth_birthday_reminders();
set local role authenticated;
set local request.jwt.claim.sub = '96200000-0000-0000-0000-000000000003';
select public.save_growth_birthday_preferences(false, null, null);
reset role;
do $$
begin
  if not exists (select 1 from bakery_private.notification_outbox
      where installation_id = '96200000-0000-0000-0000-000000000098'
        and discarded_at is not null and last_error = 'PREFERENCE_CHANGED') then
    raise exception 'Withdrawing a birthday reminder did not cancel its pending push';
  end if;
end;
$$;

update public.products set cost = 15000 where id = '20000000-0000-0000-0000-000000000001';
set local role authenticated;
set local request.jwt.claim.sub = '96200000-0000-0000-0000-000000000002';
do $$
begin
  begin
    perform public.quote_order('{"fulfillment":"pickup","items":{"20000000-0000-0000-0000-000000000008":1}}');
    raise exception 'A change to component cost left a below-cost bundle purchasable';
  exception when invalid_parameter_value then null;
  end;
  perform public.save_growth_birthday_preferences(false, null, null);
  if public.growth_birthday_preferences() ->> 'enabled' is distinct from 'false'
    or public.growth_birthday_preferences() ->> 'day' is not null then
    raise exception 'Birthday reminder withdrawal did not delete the date';
  end if;
end;
$$;
rollback;
