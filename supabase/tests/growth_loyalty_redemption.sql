begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('98000000-0000-0000-0000-000000000001', 'loyalty-buyer@example.invalid', '{"name":"Loyalty buyer"}'),
  ('98000000-0000-0000-0000-000000000002', 'loyalty-staff@example.invalid', '{"name":"Loyalty staff"}'),
  ('98000000-0000-0000-0000-000000000003', 'loyalty-other@example.invalid', '{"name":"Other buyer"}');
insert into public.roles (user_id, role) values ('98000000-0000-0000-0000-000000000002', 'admin');
insert into public.products (id, category_id, name, price, mrp, cost)
values ('98000000-0000-0000-0000-000000000010', '10000000-0000-0000-0000-000000000001',
  'QA Rewards Product', 10000, 10000, 8500);
insert into public.inventory_batches (id, product_id, quantity)
values ('98000000-0000-0000-0000-000000000011', '98000000-0000-0000-0000-000000000010', 9);

insert into public.loyalty_transactions (id, user_id, points, created_at, expires_at)
values
  ('98000000-0000-0000-0000-000000000020', '98000000-0000-0000-0000-000000000001', 100, now() - interval '1 year', null),
  ('98000000-0000-0000-0000-000000000021', '98000000-0000-0000-0000-000000000001', 12, now() - interval '1 day', now() + interval '1 day'),
  ('98000000-0000-0000-0000-000000000022', '98000000-0000-0000-0000-000000000001', 50, now() - interval '2 days', now() - interval '1 day');
update public.store_settings set value = 'true'::jsonb where key in ('loyalty', 'coupons', 'razorpay');

set local role authenticated;
set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000001';
do $$
declare
  basket jsonb := '{"request_id":"loyalty-retry","fulfillment":"pickup","items":{"98000000-0000-0000-0000-000000000010":1},"loyalty_points":12}';
begin
  if public.growth_customer_data() ->> 'loyalty_points' <> '112' then
    raise exception 'Available loyalty points must exclude expired awards.';
  end if;
  begin
    perform public.place_order(basket);
    raise exception 'Loyalty redemption must start disabled.';
  exception when invalid_parameter_value then null;
  end;
end;
$$;

set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000002';
select public.save_growth_flags('{"loyalty_redemption":true}');
set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000001';
do $$
declare
  basket jsonb := '{"request_id":"loyalty-retry","fulfillment":"pickup","items":{"98000000-0000-0000-0000-000000000010":1},"loyalty_points":12,"discount":99999}';
  invalid jsonb;
  first_order jsonb;
  retried jsonb;
begin
  foreach invalid in array array[
    basket || '{"loyalty_points":16}', basket || '{"loyalty_points":-1}',
    basket || '{"loyalty_points":1.5}', basket || '{"loyalty_points":"12"}',
    basket || '{"loyalty_points":null}', basket || '{"coupon":"CHAITIME"}'
  ]::jsonb[] loop
    begin
      perform public.place_order(invalid);
      raise exception 'Invalid or below-margin loyalty redemption succeeded.';
    exception when invalid_parameter_value then null;
    end;
  end loop;
  begin
    perform public.reserve_razorpay_order(basket || '{"payment":"upi"}');
    raise exception 'Online payment cannot redeem cash-only rewards.';
  exception when invalid_parameter_value then null;
  end;
  if public.quote_order(basket) ->> 'discount' <> '1200'
      or public.growth_customer_data() ->> 'loyalty_points' <> '112' then
    raise exception 'Quote must use server pricing and must not debit points.';
  end if;
  first_order := public.place_order(basket);
  retried := public.place_order(basket);
  if first_order ->> 'id' <> retried ->> 'id'
      or first_order #>> '{quote,discount}' <> '1200'
      or public.growth_customer_data() ->> 'loyalty_points' <> '100' then
    raise exception 'Order should have saved one server-priced reward debit, including on retries.';
  end if;
  perform set_config('growth.qa_loyalty_order', first_order ->> 'id', true);
  foreach invalid in array array[
    basket - 'loyalty_points', basket || '{"loyalty_points":1}'
  ]::jsonb[] loop
    begin
      perform public.place_order(invalid);
      raise exception 'Retry with a changed loyalty debit was accepted.';
    exception when invalid_parameter_value then null;
    end;
  end loop;
end;
$$;

reset role;
do $$
begin
  if (select quantity from public.inventory_batches where id = '98000000-0000-0000-0000-000000000011') <> 8 then
    raise exception 'An invalid or replayed loyalty order consumed inventory.';
  end if;
  if (select points from bakery_private.loyalty_allocations
      where source_id = '98000000-0000-0000-0000-000000000021') <> 12 then
    raise exception 'The first-expiring grant must be allocated first.';
  end if;
end;
$$;

-- Pretend the grant expired after order placement. Refund must use the
-- original expiry and return inventory independently of reward expiry.
update public.loyalty_transactions set expires_at = now() - interval '1 hour'
where id = '98000000-0000-0000-0000-000000000021';
set local role authenticated;
set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000002';
select public.update_order(current_setting('growth.qa_loyalty_order')::uuid, 'cancelled');
select public.update_order(current_setting('growth.qa_loyalty_order')::uuid, 'cancelled');

set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000003';
do $$
begin
  if public.growth_customer_data() ->> 'loyalty_points' <> '0' then
    raise exception 'Another customer can read the loyalty wallet.';
  end if;
  begin
    perform 1 from public.loyalty_transactions;
    raise exception 'Backing loyalty ledger is directly readable.';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000001';
do $$
declare
  order_row jsonb;
begin
  if public.growth_customer_data() ->> 'loyalty_points' <> '100' then
    raise exception 'Returning a spend renewed already expired points.';
  end if;
  order_row := public.place_order('{"request_id":"loyalty-earning","fulfillment":"pickup","items":{"98000000-0000-0000-0000-000000000010":1}}');
  perform set_config('growth.qa_paid_order', order_row ->> 'id', true);
end;
$$;

set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000002';
select public.update_order(current_setting('growth.qa_paid_order')::uuid, 'confirmed');
select public.update_order(current_setting('growth.qa_paid_order')::uuid, 'preparing');
select public.update_order(current_setting('growth.qa_paid_order')::uuid, 'packed');
select public.update_order(current_setting('growth.qa_paid_order')::uuid, 'ready_for_pickup');
select public.mark_paid(current_setting('growth.qa_paid_order')::uuid);
select public.update_order(current_setting('growth.qa_paid_order')::uuid, 'delivered');
set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000001';
do $$
declare
  order_row jsonb;
begin
  if public.growth_customer_data() ->> 'loyalty_points' <> '110' then
    raise exception 'The delivered, paid order must earn exactly ten points.';
  end if;
  order_row := public.place_order('{"request_id":"loyalty-spend","fulfillment":"pickup","items":{"98000000-0000-0000-0000-000000000010":1},"loyalty_points":10}');
  perform set_config('growth.qa_spend_order', order_row ->> 'id', true);
end;
$$;

set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000002';
select public.update_order(current_setting('growth.qa_paid_order')::uuid, 'refunded');
select public.update_order(current_setting('growth.qa_paid_order')::uuid, 'refunded');
set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000001';
do $$
begin
  if public.growth_customer_data() ->> 'loyalty_points' <> '90' then
    raise exception 'A refunded earning grant must revoke previously spent points once.';
  end if;
end;
$$;
set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000002';
select public.update_order(current_setting('growth.qa_spend_order')::uuid, 'cancelled');
set local request.jwt.claim.sub = '98000000-0000-0000-0000-000000000001';
do $$
begin
  if public.growth_customer_data() ->> 'loyalty_points' <> '100' then
    raise exception 'Returning a spend from a refunded grant must clear its debt without recreating the grant.';
  end if;
end;
$$;

reset role;
do $$
begin
  if (select count(*) from public.loyalty_transactions
      where order_id = current_setting('growth.qa_paid_order')::uuid and kind = 'order_reversal') <> 1
     or (select count(*) from public.loyalty_transactions
      where order_id = current_setting('growth.qa_loyalty_order')::uuid and kind = 'redemption_reversal') <> 1 then
    raise exception 'Repeated refund or cancellation created duplicate loyalty reversals.';
  end if;
end;
$$;
rollback;
