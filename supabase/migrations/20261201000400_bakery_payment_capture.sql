-- Server-only capture receiver. The store flag stays disabled until a payment
-- order creator and checkout UI are configured.
create table public.payment_webhook_events (
  event_id text primary key,
  order_id uuid not null references public.orders,
  provider_order_id text not null,
  provider_payment_id text not null,
  amount bigint not null check (amount > 0),
  currency text not null check (currency = 'INR'),
  received_at timestamptz not null default now()
);
alter table public.payment_webhook_events enable row level security;
revoke all on public.payment_webhook_events from public, anon, authenticated;

create function public.confirm_razorpay_capture(
  p_event_id text, p_provider_order_id text, p_provider_payment_id text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_event public.payment_webhook_events;
  v_order public.orders;
  v_payment public.payments;
  v_order_id uuid;
begin
  if not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;
  if coalesce(p_event_id, '') !~ '^[A-Za-z0-9_-]{1,120}$'
    or coalesce(p_provider_order_id, '') !~ '^order_[A-Za-z0-9]{1,80}$'
    or coalesce(p_provider_payment_id, '') !~ '^pay_[A-Za-z0-9]{1,80}$'
    or coalesce(p_amount, 0) <= 0 or p_currency is distinct from 'INR' then
    raise exception 'Invalid gateway capture details.' using errcode = '22023';
  end if;

  -- Order before payment matches the lock order used by staff operations.
  select order_id into v_order_id from public.payments
    where provider = 'razorpay' and provider_order_id = p_provider_order_id;
  if not found then
    raise exception 'Gateway order is not registered.' using errcode = 'P0001';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments
    where order_id = v_order_id and provider = 'razorpay' and provider_order_id = p_provider_order_id
    for update;
  if not found or v_payment.amount <> p_amount or v_order.total <> p_amount
    or v_payment.currency <> p_currency then
    raise exception 'Gateway capture does not match the order total.' using errcode = '22023';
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

  if v_payment.status = 'paid' and v_payment.provider_payment_id = p_provider_payment_id then
    return;
  end if;
  if v_payment.status <> 'pending' or v_order.status in ('cancelled', 'refunded') then
    raise exception 'Order is unavailable for capture.' using errcode = '22023';
  end if;

  update public.payments set status = 'paid', paid_at = now(), provider_payment_id = p_provider_payment_id
    where id = v_payment.id;
  update public.orders set paid = true where id = v_order_id;
  perform bakery_private.audit('payment.gateway_captured', v_order_id);
end;
$$;
revoke execute on function public.confirm_razorpay_capture(text, text, text, bigint, text)
  from public, anon, authenticated;
grant execute on function public.confirm_razorpay_capture(text, text, text, bigint, text)
  to service_role;
