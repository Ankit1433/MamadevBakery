create table public.cash_movements (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  business_date date not null,
  direction text not null check (direction in ('in', 'out')),
  amount bigint not null check (amount between 1 and 10000000000),
  reason text not null check (length(reason) between 1 and 240),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
create index cash_movements_day_idx on public.cash_movements (business_date, created_at desc);

create table public.cash_closings (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  business_date date not null,
  version integer not null check (version > 0),
  opening_cash bigint not null check (opening_cash between 0 and 10000000000),
  counted_cash bigint not null check (counted_cash between 0 and 10000000000),
  expected_cash bigint not null,
  variance bigint generated always as (counted_cash - expected_cash) stored,
  figures jsonb not null check (jsonb_typeof(figures) = 'object'),
  note text not null check (length(note) <= 400),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  unique (business_date, version)
);

alter table public.cash_movements enable row level security;
alter table public.cash_closings enable row level security;
revoke all on public.cash_movements, public.cash_closings from public, anon, authenticated, service_role;

create index payments_collection_date_idx on public.payments (paid_at) where paid_at is not null;
create index refunds_recorded_date_idx on public.refunds (recorded_at);

create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '' as $$
  with bounds as (
    select p_day::timestamp at time zone 'Asia/Kolkata' as starts_at,
      (p_day + 1)::timestamp at time zone 'Asia/Kolkata' as ends_at
  ), collected as (
    select coalesce(sum(p.amount) filter (where p.method = 'cash' and o.fulfillment = 'counter'), 0) as counter_cash,
      coalesce(sum(p.amount) filter (where p.method = 'cash' and o.fulfillment <> 'counter'), 0) as order_cash,
      coalesce(sum(p.amount) filter (where p.method = 'upi'), 0) as upi,
      coalesce(sum(p.amount) filter (where p.method = 'card'), 0) as card
    from public.payments p join public.orders o on o.id = p.order_id cross join bounds b
    where p.paid_at >= b.starts_at and p.paid_at < b.ends_at
  ), refunded as (
    select coalesce(sum(r.amount) filter (where p.method = 'cash'), 0) as cash_refunds
    from public.refunds r join public.payments p on p.id = r.payment_id cross join bounds b
    where r.recorded_at >= b.starts_at and r.recorded_at < b.ends_at
  ), moved as (
    select coalesce(sum(amount) filter (where direction = 'in'), 0) as cash_in,
      coalesce(sum(amount) filter (where direction = 'out'), 0) as cash_out
    from public.cash_movements where business_date = p_day
  )
  select to_jsonb(collected) || to_jsonb(refunded) || to_jsonb(moved)
  from collected cross join refunded cross join moved;
$$;

create function public.get_shop_cash_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_day is null or not isfinite(p_day) or p_day > (now() at time zone 'Asia/Kolkata')::date then
    raise exception 'Choose today or an earlier business date.' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'day', p_day, 'figures', bakery_private.cash_figures(p_day),
    'closings', coalesce((select jsonb_agg(to_jsonb(c) - 'request_id' - 'created_by' order by c.version desc)
      from (select * from public.cash_closings where business_date = p_day order by version desc limit 30) c), '[]'::jsonb),
    'movements', coalesce((select jsonb_agg(to_jsonb(m) - 'request_id' - 'created_by' order by m.created_at desc, m.id)
      from (select * from public.cash_movements where business_date = p_day order by created_at desc, id limit 100) m), '[]'::jsonb)
  );
end;
$$;

create function public.record_shop_cash_movement(
  p_request_id uuid, p_day date, p_direction text, p_amount bigint, p_reason text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reason text := trim(coalesce(p_reason, ''));
  v_previous public.cash_movements;
  v_id uuid;
begin
  if p_request_id is null then
    raise exception 'Cash movement request ID is required.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:cash-movement:' || p_request_id, 0));
  select * into v_previous from public.cash_movements where request_id = p_request_id;
  if found then
    if (v_previous.business_date, v_previous.direction, v_previous.amount, v_previous.reason)
        is distinct from (p_day, p_direction, p_amount, v_reason) then
      raise exception 'Cash movement retry does not match the saved request.' using errcode = '22023';
    end if;
    return v_previous.id;
  end if;
  if p_day is null or not isfinite(p_day) or p_day > (now() at time zone 'Asia/Kolkata')::date
    or p_direction is null or p_direction not in ('in', 'out') or p_amount is null or p_amount <= 0
    or length(v_reason) not between 1 and 240 then
    raise exception 'Enter a direction, cash amount and reason.' using errcode = '22023';
  end if;
  insert into public.cash_movements (request_id, business_date, direction, amount, reason, created_by)
    values (p_request_id, p_day, p_direction, p_amount, v_reason, v_actor) returning id into v_id;
  perform bakery_private.audit('cash.movement', v_id, jsonb_build_object('day', p_day, 'direction', p_direction, 'amount', p_amount));
  return v_id;
end;
$$;

create function public.close_shop_cash_day(
  p_request_id uuid, p_day date, p_opening bigint, p_counted bigint, p_note text,
  p_previous uuid default null, p_expected bigint default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_latest public.cash_closings;
  v_existing public.cash_closings;
  v_figures jsonb;
  v_expected bigint;
  v_note text := trim(coalesce(p_note, ''));
  v_id uuid;
begin
  if p_request_id is null or p_day is null or not isfinite(p_day)
      or p_day > (now() at time zone 'Asia/Kolkata')::date
      or p_opening is null or p_opening not between 0 and 10000000000
      or p_counted is null or p_counted not between 0 and 10000000000 or length(v_note) > 400 then
    raise exception 'Enter the opening float and counted cash.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:cash-closing-request:' || p_request_id, 0));
  select * into v_existing from public.cash_closings where request_id = p_request_id;
  if found then
    if (v_existing.business_date, v_existing.opening_cash, v_existing.counted_cash, v_existing.note)
        is distinct from (p_day, p_opening, p_counted, v_note)
      or (p_expected is not null and p_expected is distinct from v_existing.expected_cash) then
      raise exception 'Cash close retry does not match the saved request.' using errcode = '22023';
    end if;
    return v_existing.id;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:cash-day:' || p_day, 0));
  select * into v_latest from public.cash_closings where business_date = p_day order by version desc limit 1;
  if p_previous is distinct from v_latest.id then
    raise exception 'The closing changed. Reload the cash day before saving.' using errcode = '40001';
  end if;
  v_figures := bakery_private.cash_figures(p_day);
  v_expected := p_opening + (v_figures ->> 'counter_cash')::bigint + (v_figures ->> 'order_cash')::bigint
    - (v_figures ->> 'cash_refunds')::bigint + (v_figures ->> 'cash_in')::bigint - (v_figures ->> 'cash_out')::bigint;
  if p_expected is not null and p_expected is distinct from v_expected then
    raise exception 'Cash activity changed. Reload the cash day before saving.' using errcode = '40001';
  end if;
  if v_note = '' and (v_expected <> p_counted or v_latest.id is not null) then
    raise exception 'Add a reason for a variance or correction.' using errcode = '22023';
  end if;
  insert into public.cash_closings
    (request_id, business_date, version, opening_cash, counted_cash, expected_cash, figures, note, created_by)
  values (p_request_id, p_day, coalesce(v_latest.version, 0) + 1, p_opening, p_counted,
    v_expected, v_figures, v_note, v_actor) returning id into v_id;
  perform bakery_private.audit('cash.closed', v_id,
    jsonb_build_object('day', p_day, 'expected', v_expected, 'counted', p_counted));
  return v_id;
end;
$$;

alter table public.deliveries add column actual_cost integer check (actual_cost between 0 and 100000000);

create function public.record_delivery_cost(p_order_id uuid, p_cost integer)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_cost is null or p_cost not between 0 and 100000000 then
    raise exception 'Enter a delivery cost in paise.' using errcode = '22023';
  end if;
  update public.deliveries set actual_cost = p_cost, updated_at = now() where order_id = p_order_id;
  if not found then
    raise exception 'No delivery is linked to this order.' using errcode = '22023';
  end if;
  perform bakery_private.audit('delivery.cost_recorded', p_order_id, jsonb_build_object('cost', p_cost));
end;
$$;

create function public.get_delivery_cost(p_order_id uuid)
returns integer language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (select actual_cost from public.deliveries where order_id = p_order_id);
end;
$$;

create function public.get_shop_delivery_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to - p_from > 90 then
    raise exception 'Select a reporting range of up to 91 days.' using errcode = '22023';
  end if;
  return (
    with delivered as (
      select o.id, case when o.status = 'refunded' then 0 else o.delivery end as fee,
        s.at as completed_at, d.actual_cost
      from public.order_status_history s join public.orders o on o.id = s.order_id
      join public.deliveries d on d.order_id = o.id
      where s.status = 'delivered' and o.status in ('delivered', 'refunded')
        and s.at >= p_from::timestamp at time zone 'Asia/Kolkata'
        and s.at < (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
    )
    select jsonb_build_object(
      'count', count(*), 'priced_count', count(actual_cost),
      'fees', coalesce(sum(fee), 0), 'actual_costs', coalesce(sum(actual_cost), 0),
      'contribution', coalesce(sum(fee - actual_cost), 0),
      'rows', coalesce(jsonb_agg(jsonb_build_object(
        'order_id', id, 'completed_at', completed_at, 'fee', fee, 'actual_cost', actual_cost)
        order by completed_at desc, id), '[]'::jsonb))
    from delivered
  );
end;
$$;

create index order_history_delivered_time_idx on public.order_status_history (at, order_id)
  where status = 'delivered';

revoke execute on function bakery_private.cash_figures(date), public.get_shop_cash_day(date),
  public.record_shop_cash_movement(uuid, date, text, bigint, text),
  public.close_shop_cash_day(uuid, date, bigint, bigint, text, uuid, bigint),
  public.record_delivery_cost(uuid, integer), public.get_delivery_cost(uuid),
  public.get_shop_delivery_report(date, date)
from public, anon, authenticated, service_role;

grant execute on function public.get_shop_cash_day(date),
  public.record_shop_cash_movement(uuid, date, text, bigint, text),
  public.close_shop_cash_day(uuid, date, bigint, bigint, text, uuid, bigint),
  public.record_delivery_cost(uuid, integer), public.get_delivery_cost(uuid),
  public.get_shop_delivery_report(date, date)
to authenticated;
