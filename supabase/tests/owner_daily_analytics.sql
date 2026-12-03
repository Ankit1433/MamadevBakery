begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('97600000-0000-0000-0000-000000000001', 'owner-day-staff@example.invalid', '{}'),
  ('97600000-0000-0000-0000-000000000002', 'owner-day-buyer@example.invalid', '{}');
insert into public.roles (user_id, role) values ('97600000-0000-0000-0000-000000000001', 'admin');
insert into public.categories (id, name) values ('97600000-0000-0000-0000-000000000010', 'Owner summary fixtures');
insert into public.products (id, category_id, name, price, mrp, cost, low_stock) values
  ('97600000-0000-0000-0000-000000000011', '97600000-0000-0000-0000-000000000010', 'Short-dated loaves', 10000, 10000, 2000, 2),
  ('97600000-0000-0000-0000-000000000012', '97600000-0000-0000-0000-000000000010', 'Slow-moving rolls', 4000, 4000, 500, 2);
insert into public.inventory_batches (id, product_id, quantity, expires_at, created_at) values
  ('97600000-0000-0000-0000-000000000021', '97600000-0000-0000-0000-000000000011', 5, now() + interval '2 days', now() - interval '8 days'),
  ('97600000-0000-0000-0000-000000000022', '97600000-0000-0000-0000-000000000011', 3, now() + interval '10 days', now() - interval '8 days'),
  ('97600000-0000-0000-0000-000000000023', '97600000-0000-0000-0000-000000000012', 1, null, now() - interval '40 days');

do $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  business_day date := today - 2;
  instant timestamptz := (business_day + time '10:00') at time zone 'Asia/Kolkata';
  order_ref uuid;
  payment_ref uuid;
begin
  insert into public.orders (id, request_id, request_payload, fulfillment, status, payment, paid, subtotal, delivery, discount, created_at)
  values
    ('97600000-0000-0000-0000-000000000031', 'owner-late-delivery', '{}', 'delivery', 'delivered', 'cash', true, 10000, 500, 1000, instant - interval '1 day'),
    ('97600000-0000-0000-0000-000000000032', 'owner-original-sale', '{}', 'pickup', 'refunded', 'cash', false, 4000, 0, 0, instant - interval '2 days'),
    ('97600000-0000-0000-0000-000000000033', 'owner-cancelled-before-delivery', '{}', 'pickup', 'refunded', 'cash', false, 4000, 0, 0, instant - interval '3 days'),
    ('97600000-0000-0000-0000-000000000034', 'owner-counter-day-summary', '{}', 'counter', 'delivered', 'cash', true, 1000, 0, 0, instant),
    ('97600000-0000-0000-0000-000000000035', 'owner-open-order', '{}', 'pickup', 'preparing', 'cash', false, 1000, 0, 0, instant);

  insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost) values
    ('97600000-0000-0000-0000-000000000031', '97600000-0000-0000-0000-000000000011', 'Short-dated loaves', 1, 10000, 2000),
    ('97600000-0000-0000-0000-000000000032', '97600000-0000-0000-0000-000000000012', 'Slow-moving rolls', 1, 4000, 500),
    ('97600000-0000-0000-0000-000000000034', '97600000-0000-0000-0000-000000000011', 'Short-dated loaves', 1, 1000, 200);
  insert into public.payments (id, order_id, provider, method, status, amount, paid_at) values
    ('97600000-0000-0000-0000-000000000041', '97600000-0000-0000-0000-000000000031', 'manual', 'cash', 'paid', 9500, instant - interval '1 day'),
    ('97600000-0000-0000-0000-000000000042', '97600000-0000-0000-0000-000000000032', 'manual', 'cash', 'refunded', 4000, instant - interval '2 days'),
    ('97600000-0000-0000-0000-000000000043', '97600000-0000-0000-0000-000000000033', 'manual', 'cash', 'refunded', 4000, instant - interval '3 days'),
    -- Credit at the register still records a settled order, independently of cash collected.
    ('97600000-0000-0000-0000-000000000044', '97600000-0000-0000-0000-000000000034', 'manual', 'cash', 'paid', 0, instant);
  insert into public.order_status_history (order_id, status, at) values
    ('97600000-0000-0000-0000-000000000031', 'delivered', instant),
    ('97600000-0000-0000-0000-000000000032', 'delivered', instant - interval '2 days'),
    ('97600000-0000-0000-0000-000000000034', 'delivered', instant);
  insert into public.refunds (payment_id, amount, recorded_at) values
    ('97600000-0000-0000-0000-000000000042', 4000, instant + interval '20 minutes'),
    ('97600000-0000-0000-0000-000000000043', 4000, instant + interval '20 minutes');
  insert into public.deliveries (order_id, status) values ('97600000-0000-0000-0000-000000000031', 'delivered');

  -- Demand uses physical stock consumption. Of eight sellable units, only
  -- three have a shelf life covering the full seven-day planning horizon.
  for i in 1..14 loop
    instant := ((today - i - 6) + time '10:00') at time zone 'Asia/Kolkata';
    order_ref := ('97600000-0000-0000-0000-' || lpad((100 + i)::text, 12, '0'))::uuid;
    payment_ref := ('97600000-0000-0000-0000-' || lpad((200 + i)::text, 12, '0'))::uuid;
    insert into public.orders (id, request_id, request_payload, fulfillment, status, payment, paid, subtotal, created_at)
    values (order_ref, 'owner-demand-' || i, '{}', 'pickup', 'delivered', 'cash', true, 10000, instant);
    insert into public.payments (id, order_id, provider, method, status, amount, paid_at)
    values (payment_ref, order_ref, 'manual', 'cash', 'paid', 10000, instant);
    insert into public.order_status_history (order_id, status, at) values (order_ref, 'delivered', instant);
    if i <= 7 then
      insert into public.inventory_movements (batch_id, product_id, order_id, delta, kind, reason, created_at)
      values ('97600000-0000-0000-0000-000000000021', '97600000-0000-0000-0000-000000000011',
        order_ref, -4, 'sale', 'Forecast fixture', instant);
    end if;
  end loop;
end;
$$;

update public.store_settings set value = 'true'::jsonb where key = 'retail_counter';

set local role authenticated;
select set_config('request.jwt.claim.sub', '97600000-0000-0000-0000-000000000002', true);
do $$
begin
  begin
    perform public.get_bakery_owner_day(current_date);
    raise exception 'Customer read the owner summary';
  exception when insufficient_privilege then null; end;
  begin
    perform public.set_bakery_owner_day_goals(current_date, 10000, 5000);
    raise exception 'Customer changed a shop goal';
  exception when insufficient_privilege then null; end;
end;
$$;

select set_config('request.jwt.claim.sub', '97600000-0000-0000-0000-000000000001', true);
do $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  summary_day date := today - 2;
  summary jsonb;
  report jsonb;
  forecast jsonb;
  stock jsonb;
  counter_sale jsonb;
begin
  if public.get_bakery_owner_day(summary_day) <> '{"enabled":false}'::jsonb then
    raise exception 'Owner summary was visible before enabling analytics';
  end if;
  perform public.set_bakery_analytics_enabled(true);
  perform public.set_bakery_owner_day_goals(summary_day, 10000, 6500);
  summary := public.get_bakery_owner_day(summary_day);
  if not summary @> '{"enabled":true,"partial_day":false,"net_revenue_paise":6500,
    "refunds_paise":4000,"completed_orders":2,"gross_margin_bps":6333,
    "revenue_goal_paise":10000,"margin_goal_bps":6500,"unpriced_deliveries":1}'::jsonb then
    raise exception 'Daily sales, refunds, cost, or goals did not reconcile: %', summary;
  end if;
  if (summary->>'low_stock_products')::integer < 1 or (summary->>'expiring_products')::integer < 1
      or (summary->>'dead_stock_products')::integer < 1 or (summary->>'open_orders')::integer < 1 then
    raise exception 'Expected current owner alerts were omitted: %', summary;
  end if;
  if not public.get_bakery_owner_day(today) @> '{"partial_day":true,"gross_margin_bps":null}'::jsonb then
    raise exception 'An incomplete day with no sales showed an earned margin';
  end if;
  perform public.set_bakery_owner_day_goals(summary_day, null, 0);
  if not public.get_bakery_owner_day(summary_day) @> '{"revenue_goal_paise":null,"margin_goal_bps":0}'::jsonb then
    raise exception 'Clearing one goal incorrectly cleared the other goal';
  end if;
  perform public.set_bakery_owner_day_goals(summary_day, null, null);
  if not public.get_bakery_owner_day(summary_day) @> '{"revenue_goal_paise":null,"margin_goal_bps":null}'::jsonb then
    raise exception 'Daily goals did not clear';
  end if;
  begin
    perform public.set_bakery_owner_day_goals(summary_day, 0, 10001);
    raise exception 'Invalid target values were accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.get_bakery_owner_day('infinity'::date);
    raise exception 'Invalid report day was accepted';
  exception when invalid_parameter_value then null; end;

  report := public.get_bakery_analytics(summary_day, summary_day);
  select item into forecast from jsonb_array_elements(report->'forecasts') t(item) where item->>'name' = 'Short-dated loaves';
  if forecast is null or not forecast @> '{"available":8,"selling_days":7,"expected_week":7,"suggested_purchase":6}'::jsonb then
    raise exception 'Reorder estimate counted units expiring within seven days: %', forecast;
  end if;
  select item into stock from jsonb_array_elements(report->'inventory') t(item) where item->>'name' = 'Slow-moving rolls';
  if stock is null or not stock @> '{"dead_stock":true,"older_sellable":1}'::jsonb then
    raise exception 'Older quantity is missing from the dead-stock signal: %', stock;
  end if;

  if to_regprocedure('public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)') is not null then
    counter_sale := public.place_order('{"request_id":"owner-partial-counter-sale","fulfillment":"counter",
      "payment":"cash","items":{"97600000-0000-0000-0000-000000000011":2}}'::jsonb);
    perform public.record_counter_item_return((counter_sale ->> 'id')::uuid,
      '97600000-0000-0000-0000-000000000036', '{"97600000-0000-0000-0000-000000000011":1}', 'Daily partial return');
    summary := public.get_bakery_owner_day(today);
    report := public.get_bakery_analytics(today, today);
    if not summary @> '{"net_revenue_paise":10000,"refunds_paise":10000,"gross_margin_bps":6000,"completed_orders":1}'::jsonb
        or not report->'summary' @> '{"net_sales":10000,"refunds":10000,"orders":1}'::jsonb then
      raise exception 'Counter return did not reach both sales reports exactly once: % %', summary, report->'summary';
    end if;
  end if;
end;
$$;

rollback;
