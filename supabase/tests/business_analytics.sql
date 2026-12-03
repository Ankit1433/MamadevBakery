begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('97500000-0000-0000-0000-000000000001', 'analytics-staff@example.invalid', '{"name":"Analytics Staff"}'),
  ('97500000-0000-0000-0000-000000000002', 'analytics-buyer@example.invalid', '{"name":"Private Test Name"}');
insert into public.roles (user_id, role) values ('97500000-0000-0000-0000-000000000001', 'admin');
insert into public.categories (id, name) values ('97500000-0000-0000-0000-000000000010', 'Analytics fixtures');
insert into public.products (id, category_id, name, price, mrp, cost, low_stock) values
  ('97500000-0000-0000-0000-000000000011', '97500000-0000-0000-0000-000000000010', 'Forecast bread', 199, 199, 50, 2),
  ('97500000-0000-0000-0000-000000000012', '97500000-0000-0000-0000-000000000010', 'Forecast bun', 200, 200, 40, 2),
  ('97500000-0000-0000-0000-000000000013', '97500000-0000-0000-0000-000000000010', 'Older stock', 200, 200, 60, 2),
  ('97500000-0000-0000-0000-000000000014', '97500000-0000-0000-0000-000000000010', 'Sparse history', 200, 200, 40, 2);
insert into public.inventory_batches (id, product_id, quantity, expires_at, created_at) values
  ('97500000-0000-0000-0000-000000000021', '97500000-0000-0000-0000-000000000011', 3, null, now() - interval '100 days'),
  ('97500000-0000-0000-0000-000000000022', '97500000-0000-0000-0000-000000000012', 3, null, now() - interval '100 days'),
  ('97500000-0000-0000-0000-000000000023', '97500000-0000-0000-0000-000000000013', 4, null, now() - interval '70 days'),
  ('97500000-0000-0000-0000-000000000024', '97500000-0000-0000-0000-000000000013', 1, now() - interval '50 days', now() - interval '80 days'),
  ('97500000-0000-0000-0000-000000000025', '97500000-0000-0000-0000-000000000014', 4, null, now() - interval '10 days');

-- Select an older report window and seed a disjoint recent history for demand.
do $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  day date;
  instant timestamptz;
  order_ref uuid;
  payment_ref uuid;
  product_ref uuid;
  batch_ref uuid;
begin
  for i in 1..19 loop
    day := case when i = 1 then today - 46 when i in (2, 3, 5) then today - 45
      when i = 4 then today - 48 else today - (i - 5) end;
    instant := (day + time '10:00') at time zone 'Asia/Kolkata';
    order_ref := ('97500000-0000-0000-0000-' || lpad((100 + i)::text, 12, '0'))::uuid;
    payment_ref := ('97500000-0000-0000-0000-' || lpad((200 + i)::text, 12, '0'))::uuid;
    product_ref := case when i <= 12 then '97500000-0000-0000-0000-000000000011'::uuid
      else '97500000-0000-0000-0000-000000000012'::uuid end;
    batch_ref := case when i <= 12 then '97500000-0000-0000-0000-000000000021'::uuid
      else '97500000-0000-0000-0000-000000000022'::uuid end;
    insert into public.orders (id, user_id, created_by, request_id, request_payload, fulfillment, status,
      payment, paid, subtotal, delivery, discount, created_at)
    values (order_ref, '97500000-0000-0000-0000-000000000002', '97500000-0000-0000-0000-000000000002',
      'analytics-' || i, '{}', case when i <= 2 then 'delivery' else 'pickup' end,
      case when i in (2, 5) then 'refunded' else 'delivered' end, 'cash', i not in (2, 5),
      case when i <= 5 then 399 when i <= 12 then 796 else 200 end,
      case when i <= 2 then 50 else 0 end, case when i <= 5 then 19 else 0 end, instant);
    insert into public.payments (id, order_id, provider, method, status, amount, paid_at)
    select payment_ref, order_ref, 'manual', 'cash', case when i in (2, 5) then 'refunded' else 'paid' end,
      total, instant + interval '10 minutes' from public.orders where id = order_ref;
    if i <> 5 then
      insert into public.order_status_history (order_id, status, at) values (order_ref, 'delivered', instant);
    end if;
    if i in (2, 5) then
      insert into public.refunds (payment_id, amount, recorded_at)
      select payment_ref, total, instant + interval '30 minutes' from public.orders where id = order_ref;
    end if;
    if i <= 5 then
      insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost) values
        (order_ref, '97500000-0000-0000-0000-000000000011', 'Forecast bread', 1, 199, 50),
        (order_ref, '97500000-0000-0000-0000-000000000012', 'Forecast bun', 1, 200, 40);
      if i <= 4 then
        insert into public.inventory_movements
          (batch_id, product_id, order_id, delta, kind, reason, created_at) values
          ('97500000-0000-0000-0000-000000000021', '97500000-0000-0000-0000-000000000011',
            order_ref, -1, 'sale', 'Fixture sale', instant),
          ('97500000-0000-0000-0000-000000000022', '97500000-0000-0000-0000-000000000012',
            order_ref, -1, 'sale', 'Fixture sale', instant);
      end if;
    else
      insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
      select order_ref, p.id, p.name, case when i <= 12 then 4 else 1 end, p.price, p.cost
      from public.products p where p.id = product_ref;
      insert into public.inventory_movements
        (batch_id, product_id, order_id, delta, kind, reason, created_at)
      values (batch_ref, product_ref, order_ref, case when i <= 12 then -4 else -1 end, 'sale', 'Fixture sale', instant);
    end if;
    if i <= 2 then
      insert into public.deliveries (order_id, status, actual_cost) values
        (order_ref, 'delivered', case when i = 1 then 20 end);
    end if;
  end loop;
  insert into bakery_private.stock_disposals (request_id, batch_id, quantity, reason, note, created_at)
  values ('97500000-0000-0000-0000-000000000030', '97500000-0000-0000-0000-000000000024',
    2, 'expired', '', ((today - 45) + time '11:00') at time zone 'Asia/Kolkata');
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '97500000-0000-0000-0000-000000000002', true);
do $$
begin
  begin
    perform public.get_bakery_analytics(current_date, current_date);
    raise exception 'A customer read shop analytics';
  exception when insufficient_privilege then null; end;
  begin
    perform public.set_bakery_analytics_enabled(true);
    raise exception 'A customer enabled analytics';
  exception when insufficient_privilege then null; end;
  begin
    perform public.set_bakery_sales_target(date_trunc('month', current_date)::date, 50000);
    raise exception 'A customer saved an analytics target';
  exception when insufficient_privilege then null; end;
end;
$$;

select set_config('request.jwt.claim.sub', '97500000-0000-0000-0000-000000000001', true);
do $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  target_month date := date_trunc('month', (today - 45)::timestamp)::date;
  report jsonb;
  forecast jsonb;
  stale jsonb;
begin
  if public.get_bakery_analytics(today, today) <> '{"enabled":false}'::jsonb then
    raise exception 'Analytics was enabled before staff opted in';
  end if;
  perform public.set_bakery_analytics_enabled(true);
  perform public.set_bakery_sales_target(target_month, 50000);
  report := public.get_bakery_analytics(today - 46, today - 45, 'day');
  if not (report #> '{summary}' @> '{"orders":3,"merchandise":1140,"refunds":430,"gross_margin":870,"net_sales":810,"previous_net_sales":380,"operating_result":null}'::jsonb)
     or not (report #> '{delivery}' @> '{"delivered":2,"priced":1,"contribution":30}'::jsonb)
     or report #>> '{target,goal}' <> '50000'
     or jsonb_array_length(report->'trend') <> 2
     or report #>> '{products,0,merchandise}' <> '570'
     or report #>> '{categories,0,merchandise}' <> '1140'
     or report #>> '{pairs,0,together}' <> '3'
     or report #>> '{peak_hours,0,hour}' <> '10' then
    raise exception 'Incorrect paid sale, refund, timing, margin, target, affinity or delivery totals: %', report;
  end if;
  if (report->'segments')::text like '%Private Test Name%' or (report->'segments')::text like '%9750%' then
    raise exception 'Segmentation exposes customer identifiers';
  end if;
  select item into forecast from jsonb_array_elements(report->'forecasts') t(item) where item->>'name' = 'Forecast bread';
  if not (forecast @> '{"selling_days":7,"expected_week":7,"suggested_purchase":6}'::jsonb) then
    raise exception 'Forecast does not match recorded complete-day demand: %', forecast;
  end if;
  select item into forecast from jsonb_array_elements(report->'forecasts') t(item) where item->>'name' = 'Sparse history';
  if not (forecast @> '{"expected_week":null,"suggested_purchase":null}'::jsonb) then
    raise exception 'Forecast should remain unknown for sparse history: %', forecast;
  end if;
  select item into stale from jsonb_array_elements(report->'inventory') t(item) where item->>'name' = 'Older stock';
  if not (stale @> '{"dead_stock":true,"expiry_loss":2,"estimated_expiry_loss_paise":120}'::jsonb) then
    raise exception 'Inventory age or expiry loss is incorrect: %', stale;
  end if;
  select item into stale from jsonb_array_elements(report->'inventory') t(item) where item->>'name' = 'Forecast bread';
  if not (stale @> '{"turnover":0.09}'::jsonb) then
    raise exception 'Inventory turnover does not reconcile to the period balancing movements: %', stale;
  end if;
  if to_regprocedure('public.record_shop_expense(uuid,date,text,bigint,text,uuid)') is not null then
    perform public.record_delivery_cost('97500000-0000-0000-0000-000000000102', 25);
    perform public.record_shop_expense('97500000-0000-0000-0000-000000000301', today - 46, 'rent', 100, 'Fixture rent');
    perform public.record_shop_expense('97500000-0000-0000-0000-000000000302', today - 46, 'supplies', 40, 'Fixture supplies');
    perform public.record_shop_expense('97500000-0000-0000-0000-000000000303', today - 45, 'supplies', 40,
      'Corrected fixture supplies', '97500000-0000-0000-0000-000000000302');
    report := public.get_bakery_analytics(today - 46, today - 45, 'day');
    if not (report #> '{summary}' @> '{"operating_expenses":100,"operating_result":395}'::jsonb)
        or not (report #> '{delivery}' @> '{"priced":2,"priced_refunds":50,"contribution":5}'::jsonb) then
      raise exception 'Recorded expenses, corrections or delivery costs did not reconcile: %', report;
    end if;
  end if;
  if jsonb_array_length(public.get_bakery_analytics(today - 46, today - 45, 'year')->'trend') <> 1 then
    raise exception 'The yearly bucket returned an unexpected series';
  end if;
  begin
    perform public.get_bakery_analytics(today, 'infinity'::date);
    raise exception 'An invalid reporting range was accepted';
  exception when invalid_parameter_value then null; end;
end;
$$;

rollback;
