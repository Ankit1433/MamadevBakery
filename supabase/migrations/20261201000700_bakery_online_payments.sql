-- The original order transaction remains the only source of price and stock.
-- Online checkout changes its result into an unpaid reservation in the same transaction.
create table bakery_private.razorpay_reservations (
  order_id uuid primary key references public.orders,
  receipt text not null unique,
  expires_at timestamptz not null,
  creation_attempted_at timestamptz,
  last_checked_at timestamptz,
  checkout_token_hash bytea unique,
  checkout_token_expires_at timestamptz
);
create index razorpay_reservations_expiry_idx
  on bakery_private.razorpay_reservations (expires_at);

create table bakery_private.razorpay_refund_jobs (
  payment_id uuid primary key references public.payments,
  requested_by uuid references auth.users on delete set null,
  receipt text not null unique,
  provider_refund_id text unique,
  state text not null default 'queued' check (state in ('queued', 'submitted', 'processed', 'failed')),
  creation_attempted_at timestamptz,
  last_checked_at timestamptz,
  created_at timestamptz not null default now()
);
alter table bakery_private.razorpay_reservations enable row level security;
alter table bakery_private.razorpay_refund_jobs enable row level security;

create function public.razorpay_enabled()
returns boolean language sql stable security definer set search_path = '' as $$
  select bakery_private.flag('razorpay')
$$;

create function public.reserve_razorpay_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_request_id text := p_request ->> 'request_id';
  v_method text := p_request ->> 'payment';
  v_cash jsonb;
  v_result jsonb;
  v_order public.orders;
begin
  if v_user is null then
    raise exception 'Sign in before starting online payment.' using errcode = '42501';
  end if;
  if not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;
  if jsonb_typeof(p_request) is distinct from 'object'
    or octet_length(p_request::text) > 32000
    or coalesce(v_request_id, '') !~ '^[A-Za-z0-9_-]{1,90}$'
    or coalesce(v_method, '') not in ('card', 'upi')
    or coalesce(p_request ->> 'fulfillment', '') not in ('pickup', 'delivery', 'society') then
    raise exception 'Invalid online checkout request.' using errcode = '22023';
  end if;

  v_request_id := 'rzp:' || v_request_id;
  v_cash := p_request || jsonb_build_object('payment', 'cash', 'request_id', v_request_id);
  -- Match the existing checkout lock order. This also closes a race with a
  -- direct cash-order call using the reserved request ID prefix.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || v_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
  select * into v_order from public.orders
    where created_by = v_user and request_id = v_request_id;
  if found then
    if v_order.payment <> v_method or not exists (
      select 1 from bakery_private.razorpay_reservations where order_id = v_order.id
    ) then
      raise exception 'This checkout reference has already been used.' using errcode = '22023';
    end if;
    -- Reuse the existing canonical request comparison on retries.
    perform public.place_order(v_cash);
    return jsonb_build_object('order_id', v_order.id);
  end if;

  if exists (
    select 1 from bakery_private.razorpay_reservations r
    join public.orders o on o.id = r.order_id
    where o.user_id = v_user and o.status = 'awaiting_confirmation'
      and not o.paid
  ) then
    raise exception 'You already have a pending online payment. Open Orders to resume it.'
      using errcode = '55000';
  end if;

  v_result := public.place_order(v_cash);
  select * into strict v_order from public.orders where id = (v_result ->> 'id')::uuid;
  if v_order.total <= 0 then
    raise exception 'Choose cash checkout for a zero-total order.' using errcode = '22023';
  end if;

  insert into bakery_private.razorpay_reservations(order_id, receipt, expires_at)
    values (v_order.id, 'b' || replace(v_order.id::text, '-', ''), now() + interval '15 minutes');
  update public.payments set provider = 'razorpay', method = v_method
    where order_id = v_order.id;
  update public.orders set payment = v_method, status = 'awaiting_confirmation'
    where id = v_order.id;
  update public.order_status_history set status = 'awaiting_confirmation'
    where order_id = v_order.id and status = 'placed';
  perform bakery_private.audit('payment.stock_reserved', v_order.id);
  return jsonb_build_object('order_id', v_order.id);
end;
$$;

create function bakery_private.guard_online_order_progress()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.fulfillment <> 'counter' and old.payment in ('upi', 'card')
    and not old.paid and not new.paid and new.status is distinct from old.status
    and new.status not in ('cancelled', 'refunded') then
    raise exception 'Wait for verified online payment before fulfilling this order.'
      using errcode = '55000';
  end if;
  return new;
end;
$$;

create trigger guard_online_order_progress
  before update of status on public.orders
  for each row execute function bakery_private.guard_online_order_progress();

-- All mutating online-payment RPCs use order -> payment -> gateway job lock order.
create function public.claim_razorpay_order(p_order_id uuid, p_customer uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_payment public.payments;
  v_res bakery_private.razorpay_reservations;
  v_create boolean;
begin
  if not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;
  select * into v_order from public.orders where id = p_order_id and user_id = p_customer for update;
  if not found then
    raise exception 'Online order is unavailable.' using errcode = 'P0002';
  end if;
  select * into v_payment from public.payments where order_id = p_order_id and provider = 'razorpay' for update;
  if not found then
    raise exception 'Online order is unavailable.' using errcode = 'P0002';
  end if;
  select * into strict v_res from bakery_private.razorpay_reservations where order_id = p_order_id for update;
  if v_order.status <> 'awaiting_confirmation' or v_order.paid or v_res.expires_at <= clock_timestamp() then
    return jsonb_build_object('state', case when v_order.paid then 'paid' else 'closed' end);
  end if;
  v_create := v_payment.provider_order_id is null and v_res.creation_attempted_at is null;
  if v_create then
    update bakery_private.razorpay_reservations set creation_attempted_at = clock_timestamp()
      where order_id = p_order_id;
  end if;
  return jsonb_build_object(
    'state', 'pending', 'order_id', p_order_id, 'receipt', v_res.receipt,
    'expires_at', v_res.expires_at, 'amount', v_payment.amount, 'method', v_payment.method,
    'provider_order_id', v_payment.provider_order_id, 'create_allowed', v_create
  );
end;
$$;

create function public.bind_razorpay_order(
  p_order_id uuid, p_provider_order_id text, p_receipt text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_payment public.payments;
begin
  perform 1 from public.orders where id = p_order_id for update;
  select * into v_payment from public.payments where order_id = p_order_id and provider = 'razorpay' for update;
  if not found or coalesce(p_provider_order_id, '') !~ '^order_[A-Za-z0-9]{1,80}$'
    or v_payment.amount is distinct from p_amount or p_currency is distinct from v_payment.currency
    or not exists (
      select 1 from bakery_private.razorpay_reservations
      where order_id = p_order_id and receipt = p_receipt and creation_attempted_at is not null
    )
    or (v_payment.provider_order_id is not null and v_payment.provider_order_id <> p_provider_order_id) then
    raise exception 'The gateway order does not match the reservation.' using errcode = '22023';
  end if;
  update public.payments set provider_order_id = p_provider_order_id
    where id = v_payment.id and provider_order_id is null;
end;
$$;

create function public.create_razorpay_checkout_ticket(p_order_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  perform 1 from public.orders
    where id = p_order_id and status = 'awaiting_confirmation' and not paid for update;
  if not found or not bakery_private.flag('razorpay') then
    raise exception 'This payment reservation has closed.' using errcode = '55000';
  end if;
  update bakery_private.razorpay_reservations r
    set checkout_token_hash = sha256(convert_to(v_token, 'UTF8')),
        checkout_token_expires_at = least(r.expires_at, clock_timestamp() + interval '5 minutes')
    where r.order_id = p_order_id and r.expires_at > clock_timestamp()
      and exists (
        select 1 from public.payments p
        where p.order_id = p_order_id and p.provider = 'razorpay'
          and p.status = 'pending' and p.provider_order_id is not null
      );
  if not found then
    raise exception 'This payment reservation has closed.' using errcode = '55000';
  end if;
  return v_token;
end;
$$;

create function public.resolve_razorpay_checkout_ticket(p_ticket text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'provider_order_id', p.provider_order_id, 'amount', p.amount, 'method', p.method,
    'expires_at', r.expires_at
  )
  from bakery_private.razorpay_reservations r
  join public.orders o on o.id = r.order_id
  join public.payments p on p.order_id = r.order_id
  where p_ticket ~ '^[a-f0-9]{64}$'
    and r.checkout_token_hash = sha256(convert_to(p_ticket, 'UTF8'))
    and r.checkout_token_expires_at > now() and r.expires_at > now()
    and o.status = 'awaiting_confirmation' and not o.paid
    and p.status = 'pending' and p.provider_order_id is not null
    and bakery_private.flag('razorpay')
$$;

create function bakery_private.release_razorpay_order(p_order_id uuid)
returns boolean language plpgsql set search_path = '' as $$
declare
  v_order public.orders;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found or v_order.paid or v_order.status <> 'awaiting_confirmation' then
    return false;
  end if;
  if not exists (
    select 1 from bakery_private.razorpay_reservations
    where order_id = p_order_id and expires_at <= clock_timestamp()
  ) then
    return false;
  end if;
  perform bakery_private.restore_order_stock(p_order_id);
  update public.orders set status = 'cancelled' where id = p_order_id;
  insert into public.order_status_history(order_id, status) values (p_order_id, 'cancelled');
  update public.deliveries set status = 'cancelled', updated_at = now() where order_id = p_order_id;
  perform bakery_private.audit('payment.reservation_expired', p_order_id);
  return true;
end;
$$;

create function public.expire_razorpay_order(p_order_id uuid)
returns boolean language sql security definer set search_path = '' as $$
  select bakery_private.release_razorpay_order(p_order_id)
$$;

create or replace function public.confirm_razorpay_capture(
  p_event_id text, p_provider_order_id text, p_provider_payment_id text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_event public.payment_webhook_events;
  v_order public.orders;
  v_payment public.payments;
  v_order_id uuid;
  v_reservation boolean;
begin
  if coalesce(p_event_id, '') !~ '^[A-Za-z0-9_-]{1,120}$'
    or coalesce(p_provider_order_id, '') !~ '^order_[A-Za-z0-9]{1,80}$'
    or coalesce(p_provider_payment_id, '') !~ '^pay_[A-Za-z0-9]{1,80}$'
    or coalesce(p_amount, 0) <= 0 or p_currency is distinct from 'INR' then
    raise exception 'Invalid gateway capture details.' using errcode = '22023';
  end if;

  select order_id into v_order_id from public.payments
    where provider = 'razorpay' and provider_order_id = p_provider_order_id;
  if not found then
    raise exception 'Gateway order is not registered.' using errcode = 'P0001';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments
    where order_id = v_order_id and provider = 'razorpay' and provider_order_id = p_provider_order_id for update;
  if not found or v_payment.amount <> p_amount or v_order.total <> p_amount
    or v_payment.currency <> p_currency then
    raise exception 'Gateway capture does not match the order total.' using errcode = '22023';
  end if;
  v_reservation := exists (
    select 1 from bakery_private.razorpay_reservations where order_id = v_order_id
  );
  -- Existing held payments can be settled or refunded after intake is disabled.
  if not v_reservation and not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;

  insert into public.payment_webhook_events (
    event_id, order_id, provider_order_id, provider_payment_id, amount, currency
  ) values (p_event_id, v_order_id, p_provider_order_id, p_provider_payment_id, p_amount, p_currency)
  on conflict (event_id) do nothing;
  if not found then
    select * into v_event from public.payment_webhook_events where event_id = p_event_id;
    if v_event.provider_order_id is distinct from p_provider_order_id
      or v_event.provider_payment_id is distinct from p_provider_payment_id
      or v_event.amount is distinct from p_amount or v_event.currency is distinct from p_currency then
      raise exception 'Gateway event has already been used for a different capture.' using errcode = '22023';
    end if;
    return;
  end if;

  if v_payment.status in ('paid', 'refunded') and v_payment.provider_payment_id = p_provider_payment_id then
    return;
  end if;
  if v_payment.status <> 'pending' or v_order.status = 'refunded'
    or (not v_reservation and v_order.status = 'cancelled') then
    raise exception 'Order is unavailable for capture.' using errcode = '22023';
  end if;

  if v_reservation and bakery_private.release_razorpay_order(v_order_id) then
    v_order.status := 'cancelled';
  end if;
  update public.payments set status = 'paid', paid_at = now(), provider_payment_id = p_provider_payment_id
    where id = v_payment.id;
  if v_order.status = 'cancelled' then
    insert into bakery_private.razorpay_refund_jobs(payment_id, receipt)
      values (v_payment.id, 'r' || replace(v_payment.id::text, '-', ''))
      on conflict (payment_id) do nothing;
    perform bakery_private.audit('payment.late_capture_refund_queued', v_order_id);
    return;
  end if;

  update public.orders set paid = true,
    status = case when v_reservation then 'placed' else status end
    where id = v_order_id;
  if v_reservation then
    insert into public.order_status_history(order_id, status) values (v_order_id, 'placed');
  end if;
  perform bakery_private.audit('payment.gateway_captured', v_order_id);
end;
$$;

create function public.request_razorpay_refund(p_order_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_admin uuid := bakery_private.require_admin();
  v_order public.orders;
  v_payment public.payments;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  select * into v_payment from public.payments where order_id = p_order_id and provider = 'razorpay' for update;
  if not found or v_order.status not in ('cancelled', 'delivered', 'refunded') or v_payment.status = 'pending' then
    raise exception 'Close the order before requesting a refund for a captured payment.' using errcode = '22023';
  end if;
  if v_payment.status = 'paid' then
    insert into bakery_private.razorpay_refund_jobs(payment_id, requested_by, receipt)
      values (v_payment.id, v_admin, 'r' || replace(v_payment.id::text, '-', ''))
      on conflict (payment_id) do nothing;
    if found then
      perform bakery_private.audit('payment.gateway_refund_requested', p_order_id);
    end if;
  end if;
  return v_payment.id;
end;
$$;

create function public.claim_razorpay_refund(p_payment_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order_id uuid;
  v_payment public.payments;
  v_job bakery_private.razorpay_refund_jobs;
  v_create boolean;
begin
  select order_id into v_order_id from public.payments where id = p_payment_id;
  perform 1 from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments where id = p_payment_id and provider = 'razorpay' for update;
  select * into v_job from bakery_private.razorpay_refund_jobs where payment_id = p_payment_id for update;
  if not found or v_payment.id is null or v_payment.provider_payment_id is null then
    raise exception 'Gateway refund is unavailable.' using errcode = 'P0002';
  end if;
  v_create := v_job.state = 'queued' and v_job.creation_attempted_at is null;
  if v_create then
    update bakery_private.razorpay_refund_jobs set creation_attempted_at = clock_timestamp()
      where payment_id = p_payment_id;
  end if;
  return jsonb_build_object(
    'payment_id', p_payment_id, 'provider_payment_id', v_payment.provider_payment_id,
    'provider_refund_id', v_job.provider_refund_id, 'receipt', v_job.receipt,
    'amount', v_payment.amount, 'state', v_job.state, 'create_allowed', v_create
  );
end;
$$;

create function public.record_razorpay_refund(
  p_provider_payment_id text, p_provider_refund_id text, p_receipt text, p_amount bigint, p_status text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order_id uuid;
  v_order public.orders;
  v_payment public.payments;
  v_job bakery_private.razorpay_refund_jobs;
begin
  select order_id into v_order_id from public.payments
    where provider = 'razorpay' and provider_payment_id = p_provider_payment_id;
  if not found then
    raise exception 'Gateway refund is not registered.' using errcode = 'P0002';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments where order_id = v_order_id for update;
  select * into v_job from bakery_private.razorpay_refund_jobs where payment_id = v_payment.id for update;
  if not found or (v_job.receipt is distinct from p_receipt
    and v_job.provider_refund_id is distinct from p_provider_refund_id)
    or (v_job.provider_refund_id is not null and v_job.provider_refund_id <> p_provider_refund_id)
    or coalesce(p_provider_refund_id, '') !~ '^rfnd_[A-Za-z0-9]{1,80}$'
    or p_amount is distinct from v_payment.amount
    or coalesce(p_status, '') not in ('pending', 'processed', 'failed')
    or v_payment.status not in ('paid', 'refunded')
    or v_order.status not in ('cancelled', 'delivered', 'refunded') then
    raise exception 'Gateway refund does not match this order.' using errcode = '22023';
  end if;
  if v_job.state = 'processed' then return; end if;

  update bakery_private.razorpay_refund_jobs
    set provider_refund_id = p_provider_refund_id,
        state = case when p_status = 'pending' then 'submitted' else p_status end
    where payment_id = v_payment.id;
  if p_status = 'processed' then
    insert into public.refunds(payment_id, recorded_by, amount, provider_reference)
      values (v_payment.id, v_job.requested_by, p_amount, p_provider_refund_id);
    update public.payments set status = 'refunded' where id = v_payment.id;
    update public.orders set status = 'refunded', paid = false where id = v_order_id;
    insert into public.order_status_history(order_id, status, updated_by)
      values (v_order_id, 'refunded', v_job.requested_by);
    perform bakery_private.audit('payment.gateway_refunded', v_order_id);
  end if;
end;
$$;

-- A bad or inconclusive provider response must not leave expired stock held.
-- Check bounded batches in oldest-check-first order to prevent backlog starvation.
create function public.list_razorpay_reconciliation()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_orders jsonb; v_refunds jsonb;
begin
  with due as (
    select r.order_id, r.receipt, r.expires_at, p.provider_order_id,
      p.amount, o.status, r.creation_attempted_at
    from bakery_private.razorpay_reservations r
    join public.payments p using (order_id)
    join public.orders o on o.id = r.order_id
    where p.status = 'pending'
      and (o.status = 'awaiting_confirmation'
        or (o.status = 'cancelled' and r.creation_attempted_at is not null
          and r.expires_at > now() - interval '24 hours'))
      and (r.last_checked_at is null or r.last_checked_at < now() - interval '45 seconds')
    order by r.expires_at <= now() and o.status = 'awaiting_confirmation' desc,
      r.last_checked_at asc nulls first, r.expires_at
    limit 30 for update of r skip locked
  ), checked as (
    update bakery_private.razorpay_reservations r set last_checked_at = clock_timestamp()
      from due where r.order_id = due.order_id returning due.*
  )
  select coalesce(jsonb_agg(to_jsonb(checked)), '[]'::jsonb) into v_orders from checked;

  with due as (
    select payment_id
    from bakery_private.razorpay_refund_jobs
    where state in ('queued', 'submitted')
      and (last_checked_at is null or last_checked_at < now() - interval '45 seconds')
    order by last_checked_at asc nulls first, created_at
    limit 30 for update skip locked
  ), checked as (
    update bakery_private.razorpay_refund_jobs j set last_checked_at = clock_timestamp()
      from due where j.payment_id = due.payment_id returning j.payment_id
  )
  select coalesce(jsonb_agg(checked.payment_id), '[]'::jsonb) into v_refunds from checked;
  return jsonb_build_object('orders', v_orders, 'refunds', v_refunds);
end;
$$;

revoke execute on function public.razorpay_enabled(), public.reserve_razorpay_order(jsonb),
  public.request_razorpay_refund(uuid), public.claim_razorpay_order(uuid,uuid),
  public.bind_razorpay_order(uuid,text,text,bigint,text), public.expire_razorpay_order(uuid),
  public.claim_razorpay_refund(uuid), public.record_razorpay_refund(text,text,text,bigint,text),
  public.list_razorpay_reconciliation(), public.create_razorpay_checkout_ticket(uuid),
  public.resolve_razorpay_checkout_ticket(text) from public, anon, authenticated, service_role;
grant execute on function public.razorpay_enabled(), public.reserve_razorpay_order(jsonb),
  public.request_razorpay_refund(uuid) to authenticated;
grant execute on function public.claim_razorpay_order(uuid,uuid),
  public.bind_razorpay_order(uuid,text,text,bigint,text), public.expire_razorpay_order(uuid),
  public.claim_razorpay_refund(uuid), public.record_razorpay_refund(text,text,text,bigint,text),
  public.list_razorpay_reconciliation(), public.create_razorpay_checkout_ticket(uuid),
  public.resolve_razorpay_checkout_ticket(text) to service_role;
