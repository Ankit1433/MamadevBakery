create table bakery_private.analytics_sales_targets (
  month date primary key check (isfinite(month) and extract(day from month) = 1),
  target_paise bigint not null check (target_paise between 1 and 100000000000),
  updated_at timestamptz not null default now()
);

alter table bakery_private.analytics_sales_targets enable row level security;
revoke all on bakery_private.analytics_sales_targets from public, anon, authenticated, service_role;

insert into public.store_settings (key, value) values ('business_analytics', 'false')
on conflict (key) do nothing;

create function public.set_bakery_analytics_enabled(p_enabled boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_enabled is null then
    raise exception 'Choose whether to enable analytics.' using errcode = '22023';
  end if;
  insert into public.store_settings (key, value) values ('business_analytics', to_jsonb(p_enabled))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('analytics.availability', null, jsonb_build_object('enabled', p_enabled));
end;
$$;

create function public.set_bakery_sales_target(p_month date, p_target_paise bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    raise exception 'Business analytics is disabled.' using errcode = '55000';
  end if;
  if p_month is null or not isfinite(p_month) or extract(day from p_month) <> 1
      or p_month < (now() at time zone 'Asia/Kolkata')::date - 1095
      or p_month > (now() at time zone 'Asia/Kolkata')::date + 366
      or p_target_paise is not null and p_target_paise not between 1 and 100000000000 then
    raise exception 'Choose a reporting month and a valid target in paise.' using errcode = '22023';
  end if;
  if p_target_paise is null then
    delete from bakery_private.analytics_sales_targets where month = p_month;
  else
    insert into bakery_private.analytics_sales_targets (month, target_paise)
    values (p_month, p_target_paise)
    on conflict (month) do update set target_paise = excluded.target_paise, updated_at = now();
  end if;
  perform bakery_private.audit('analytics.target_changed', null,
    jsonb_build_object('month', p_month, 'target_paise', p_target_paise));
end;
$$;

-- The inventory/accounting migration normally supplies this ledger. A standalone
-- BI migration still reports the recorded sales and leaves operating results null.
create function bakery_private.analytics_expenses(p_from date, p_to date)
returns table (day date, amount numeric)
language plpgsql stable set search_path = '' as $$
begin
  if to_regclass('bakery_private.shop_expense_entries') is not null then
    return query execute 'select occurred_on, sum(amount) from bakery_private.shop_expense_entries
      where occurred_on between $1 and $2 group by occurred_on' using p_from, p_to;
  end if;
end;
$$;

create function public.get_bakery_analytics(p_from date, p_to date, p_period text default 'day')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_previous date;
  v_scan_day date;
  v_scan_start timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_target_month date;
  v_expense_ledger boolean := to_regclass('bakery_private.shop_expense_entries') is not null;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    return jsonb_build_object('enabled', false);
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to > v_today or p_from < v_today - 1095 or p_to - p_from > 365
      or p_period is null or p_period not in ('day', 'week', 'month', 'year') then
    raise exception 'Select a reporting range of up to 366 days within the past three years.' using errcode = '22023';
  end if;
  v_previous := p_from - (p_to - p_from + 1);
  v_target_month := date_trunc('month', p_to::timestamp)::date;
  v_scan_day := least(v_previous, v_today - 90, v_target_month);
  v_scan_start := v_scan_day::timestamp at time zone 'Asia/Kolkata';
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := least(now(), (p_to + 1)::timestamp at time zone 'Asia/Kolkata');

  return (
    with candidates as (
      select p.order_id from public.payments p where p.paid_at >= v_scan_start and p.paid_at <= now()
      union
      select h.order_id from public.order_status_history h
        where h.status = 'delivered' and h.at >= v_scan_start and h.at <= now()
    ), recognized as materialized (
      select o.id, o.user_id, o.created_at, o.subtotal, o.discount, o.delivery, o.total, o.fulfillment,
        (greatest(p.paid_at, completed.at) at time zone 'Asia/Kolkata')::date as day, d.actual_cost
      from candidates q join public.orders o on o.id = q.order_id
      join public.payments p on p.order_id = o.id and p.paid_at is not null
      cross join lateral (
        select min(h.at) as at from public.order_status_history h where h.order_id = o.id and h.status = 'delivered'
      ) completed
      left join public.deliveries d on d.order_id = o.id
      where completed.at <= now() and p.paid_at <= now() and greatest(p.paid_at, completed.at) >= v_scan_start
    ), selected_sales as materialized (
      select * from recognized where day between p_from and p_to
    ), fulfilled_refunds as materialized (
      select r.id, o.id as order_id, (r.recorded_at at time zone 'Asia/Kolkata')::date as day,
        r.amount, case when o.total = 0 then 0 else floor(r.amount::numeric * o.delivery / o.total) end as delivery_refund
      from public.refunds r join public.payments p on p.id = r.payment_id and p.paid_at is not null
      join public.orders o on o.id = p.order_id
      where r.recorded_at >= v_scan_start and r.recorded_at <= now()
        and p.paid_at <= r.recorded_at
        and exists (select 1 from public.order_status_history h
          where h.order_id = o.id and h.status = 'delivered' and h.at <= r.recorded_at)
    ), lines as materialized (
      select s.id as order_id, s.day, i.product_id, i.name, i.quantity,
        i.quantity::bigint * i.unit_price as merchandise,
        i.quantity::bigint * i.unit_cost as line_cost,
        floor(running.gross * s.discount / s.subtotal)
          - floor((running.gross - i.quantity::bigint * i.unit_price) * s.discount / s.subtotal) as discount
      from selected_sales s
      join (
        select i.*, sum(i.quantity::bigint * i.unit_price) over (
          partition by i.order_id order by i.product_id rows unbounded preceding
        ) as gross
        from public.order_items i join selected_sales incl on incl.id = i.order_id
      ) running on running.order_id = s.id
      cross join lateral (select running.product_id, running.name, running.quantity,
        running.unit_price, running.unit_cost) i
    ), sales_by_day as (
      select day, count(*) as orders, sum(subtotal - discount) as merchandise, sum(delivery) as delivery,
        sum(total) filter (where fulfillment = 'counter') as counter,
        sum(total) filter (where fulfillment <> 'counter') as online
      from recognized where day between v_previous and p_to or day between v_target_month and p_to
      group by day
    ), refunds_by_day as (
      select day, sum(amount) as amount, sum(delivery_refund) as delivery_refund
      from fulfilled_refunds group by day
    ), picked_days as (
      select (p_from + d) as day from generate_series(0, p_to - p_from) days(d)
    ), trends as (
      select date_trunc(p_period, calendar.day::timestamp)::date as period,
        coalesce(sum(s.orders), 0) as orders, coalesce(sum(s.merchandise), 0) as merchandise,
        coalesce(sum(s.delivery), 0) as delivery, coalesce(sum(r.amount), 0) as refunds,
        coalesce(sum(s.merchandise + s.delivery), 0) - coalesce(sum(r.amount), 0) as net_sales
      from picked_days calendar left join sales_by_day s using (day) left join refunds_by_day r using (day)
      group by 1
    ), product_summary as (
      select l.product_id, p.category_id, p.name, sum(l.quantity) as units,
        sum(l.merchandise - l.discount) as merchandise, sum(l.line_cost) as cost
      from lines l join public.products p on p.id = l.product_id
      group by l.product_id, p.category_id, p.name
    ), category_summary as (
      select c.name, sum(s.units) as units, sum(s.merchandise) as merchandise, sum(s.cost) as cost
      from product_summary s join public.categories c on c.id = s.category_id group by c.id, c.name
    ), scope as (
      select coalesce(sum(merchandise), 0) as merchandise, coalesce(sum(delivery), 0) as delivery,
        coalesce(sum(orders), 0) as orders, coalesce(sum(counter), 0) as counter_sales,
        coalesce(sum(online), 0) as online_sales
      from sales_by_day where day between p_from and p_to
    ), scope_refunds as (
      select coalesce(sum(amount), 0) as refunds from refunds_by_day where day between p_from and p_to
    ), selected_costs as (
      select coalesce(sum(line_cost), 0) as cost from lines
    ), expenses as (
      select coalesce(sum(amount), 0) as expense from bakery_private.analytics_expenses(p_from, p_to)
    ), delivery_details as (
      select count(*) as delivered, count(actual_cost) as priced,
        coalesce(sum(delivery) filter (where actual_cost is not null), 0) as priced_fees,
        coalesce(sum(actual_cost), 0) as recorded_costs
      from selected_sales where fulfillment in ('delivery', 'society')
    ), priced_delivery_refunds as (
      select coalesce(sum(r.delivery_refund), 0) as amount
      from fulfilled_refunds r join public.deliveries d on d.order_id = r.order_id and d.actual_cost is not null
      where r.day between p_from and p_to
    ), prior_period as (
      select coalesce((select sum(merchandise + delivery) from sales_by_day where day >= v_previous and day < p_from), 0)
        - coalesce((select sum(amount) from refunds_by_day where day >= v_previous and day < p_from), 0) as net_sales
    ), target as (
      select (select target_paise from bakery_private.analytics_sales_targets where month = v_target_month) as goal,
        coalesce((select sum(merchandise + delivery) from sales_by_day where day between v_target_month and p_to), 0)
        - coalesce((select sum(amount) from refunds_by_day where day between v_target_month and p_to), 0) as achieved
    ), recent_consumption as materialized (
      select m.product_id, r.day, sum(-m.delta) as units
      from recognized r join public.inventory_movements m on m.order_id = r.id
      where r.day >= v_today - 30 and m.kind = 'sale' and m.delta < 0
      group by m.product_id, r.day
    ), demand as (
      select product_id, count(*) filter (where day >= v_today - 28 and day < v_today) as days_with_sales,
        coalesce(sum(units) filter (where day >= v_today - 28 and day < v_today), 0) as units_28
      from recent_consumption group by product_id
    ), shop_demand as (
      select count(distinct day) as days_with_sales from recognized where day >= v_today - 28 and day < v_today
    ), stock as (
      select product_id,
        coalesce(sum(quantity) filter (where expires_at is null or expires_at > now()), 0) as sellable,
        coalesce(sum(quantity) filter (where expires_at <= now()), 0) as expired,
        coalesce(sum(quantity) filter (where (expires_at is null or expires_at > now())
          and created_at < ((v_today - 30)::timestamp at time zone 'Asia/Kolkata')), 0) as older_sellable
      from public.inventory_batches where quantity > 0 group by product_id
    ), inventory_disposals as (
      select b.product_id, sum(d.quantity) as expiry_loss
      from bakery_private.stock_disposals d join public.inventory_batches b on b.id = d.batch_id
      where d.reason = 'expired' and d.created_at >= v_start and d.created_at < v_end group by b.product_id
    ), inventory_period_movements as (
      select m.batch_id,
        sum(m.delta::bigint) as after_open,
        coalesce(sum(m.delta::bigint) filter (where m.created_at >= v_end), 0) as after_close
      from public.inventory_movements m where m.created_at >= v_start group by m.batch_id
    ), inventory_boundaries as (
      select b.product_id,
        sum(case when b.created_at < v_start then b.quantity - coalesce(m.after_open, 0) else 0 end) as opening,
        sum(case when b.created_at < v_end then b.quantity - coalesce(m.after_close, 0) else 0 end) as closing
      from public.inventory_batches b left join inventory_period_movements m on m.batch_id = b.id
      where b.created_at < v_end group by b.product_id
    ), inventory_sales as (
      select m.product_id, sum(-m.delta::bigint) as units
      from selected_sales r join public.inventory_movements m on m.order_id = r.id
      where m.kind = 'sale' and m.delta < 0 group by m.product_id
    ), inventory as (
      select p.id, p.name, p.low_stock, coalesce(s.sellable, 0) as available,
        coalesce(s.expired, 0) as expired, coalesce(d.expiry_loss, 0) as expiry_loss,
        coalesce(d.expiry_loss, 0) * p.cost::bigint as estimated_expiry_loss_paise,
        coalesce(s.older_sellable, 0) > 0 and recent.product_id is null as dead_stock,
        coalesce(s.sellable, 0) <= p.low_stock as low,
        case when boundaries.opening + boundaries.closing > 0
          then round(2 * coalesce(sales.units, 0)::numeric / (boundaries.opening + boundaries.closing), 2) end as turnover
      from public.products p left join stock s on s.product_id = p.id
      left join inventory_disposals d on d.product_id = p.id
      left join inventory_boundaries boundaries on boundaries.product_id = p.id
      left join inventory_sales sales on sales.product_id = p.id
      left join (select distinct product_id from recent_consumption) recent on recent.product_id = p.id
      where p.active or d.product_id is not null
    ), estimates as (
      select p.id, p.name, coalesce(d.days_with_sales, 0) as selling_days, coalesce(s.sellable, 0) as available,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14 then ceil(d.units_28 / 4.0) end as expected_week,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14
          then greatest(ceil(d.units_28 / 4.0) + p.low_stock - coalesce(s.sellable, 0), 0) end as suggested_purchase
      from public.products p cross join shop_demand shop left join demand d on d.product_id = p.id
      left join stock s on s.product_id = p.id
      where p.active and (coalesce(s.sellable, 0) > 0 or d.product_id is not null)
    ), customer_signals as (
      select user_id, max(day) as latest, count(*) as frequency, sum(total) as paid_value
      from recognized where user_id is not null and day >= v_today - 89 group by user_id
    ), segments as (
      select case when latest < v_today - 30 then 'at_risk' when paid_value >= 500000 then 'high_spend'
        when frequency >= 3 then 'repeat' else 'recent' end as segment, count(*) as customers
      from customer_signals group by 1
    ), pairs as (
      select a.product_id as a_id, b.product_id as b_id, count(*) as together
      from selected_sales s join public.order_items a on a.order_id = s.id
      join public.order_items b on b.order_id = s.id and a.product_id < b.product_id
      group by a.product_id, b.product_id having count(*) >= 3
      order by together desc, a_id, b_id limit 15
    ), hours as (
      select extract(hour from created_at at time zone 'Asia/Kolkata')::integer as hour, count(*) as orders
      from selected_sales group by 1
    ), weekdays as (
      select extract(isodow from created_at at time zone 'Asia/Kolkata')::integer as weekday, count(*) as orders
      from selected_sales group by 1
    )
    select jsonb_build_object(
      'enabled', true, 'from', p_from, 'to', p_to, 'previous_from', v_previous, 'previous_to', p_from - 1,
      'summary', to_jsonb(scope) || to_jsonb(scope_refunds) || to_jsonb(selected_costs) || jsonb_build_object(
        'gross_margin', scope.merchandise - selected_costs.cost,
        'net_sales', scope.merchandise + scope.delivery - scope_refunds.refunds,
        'previous_net_sales', prior_period.net_sales,
        'operating_expenses', case when v_expense_ledger then expenses.expense end,
        'operating_result', case when v_expense_ledger and delivery_details.delivered = delivery_details.priced then
          scope.merchandise + scope.delivery - scope_refunds.refunds - selected_costs.cost
            - delivery_details.recorded_costs - expenses.expense end
      ),
      'target', to_jsonb(target) || jsonb_build_object('month', v_target_month),
      'delivery', to_jsonb(delivery_details) || jsonb_build_object('priced_refunds', priced_delivery_refunds.amount,
        'contribution', delivery_details.priced_fees - priced_delivery_refunds.amount - delivery_details.recorded_costs),
      'trend', coalesce((select jsonb_agg(to_jsonb(t) order by t.period) from trends t), '[]'::jsonb),
      'products', coalesce((select jsonb_agg(to_jsonb(p) order by p.merchandise desc, p.product_id) from (
        select s.*, merchandise - cost as margin from product_summary s order by merchandise desc, product_id limit 100
      ) p), '[]'::jsonb),
      'categories', coalesce((select jsonb_agg(to_jsonb(c) order by c.merchandise desc, c.name) from (
        select s.*, merchandise - cost as margin from category_summary s order by merchandise desc, name limit 100
      ) c), '[]'::jsonb),
      'peak_hours', coalesce((select jsonb_agg(to_jsonb(h) order by h.hour) from hours h), '[]'::jsonb),
      'weekdays', coalesce((select jsonb_agg(to_jsonb(w) order by w.weekday) from weekdays w), '[]'::jsonb),
      'inventory', coalesce((select jsonb_agg(to_jsonb(i) order by i.dead_stock desc, i.low desc, i.expired desc, i.name, i.id) from (
        select * from inventory s order by dead_stock desc, low desc, expired desc, name, id limit 100
      ) i), '[]'::jsonb),
      'forecasts', coalesce((select jsonb_agg(to_jsonb(f) order by f.suggested_purchase desc nulls last, f.name, f.id) from (
        select * from estimates s order by suggested_purchase desc nulls last, name, id limit 100
      ) f), '[]'::jsonb),
      'segments', coalesce((select jsonb_agg(to_jsonb(s) order by s.segment) from segments s), '[]'::jsonb),
      'pairs', coalesce((select jsonb_agg(jsonb_build_object('first', a.name, 'second', b.name, 'together', pair.together)
        order by pair.together desc, pair.a_id, pair.b_id)
        from pairs pair join public.products a on a.id = pair.a_id join public.products b on b.id = pair.b_id), '[]'::jsonb)
    ) from scope cross join scope_refunds cross join selected_costs cross join expenses
      cross join prior_period cross join target cross join delivery_details cross join priced_delivery_refunds
  );
end;
$$;

revoke execute on function bakery_private.analytics_expenses(date, date),
  public.set_bakery_analytics_enabled(boolean), public.set_bakery_sales_target(date, bigint),
  public.get_bakery_analytics(date, date, text) from public, anon, authenticated, service_role;
grant execute on function public.set_bakery_analytics_enabled(boolean), public.set_bakery_sales_target(date, bigint),
  public.get_bakery_analytics(date, date, text) to authenticated;
