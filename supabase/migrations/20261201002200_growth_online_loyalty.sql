-- The normal checkout transaction locks and allocates the points when it
-- reserves stock. Existing cancellation and refund events reverse them.
insert into public.store_settings (key, value)
values ('loyalty_online_redemption', 'false') on conflict (key) do nothing;

create or replace function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_result jsonb := bakery_private.validate_growth_order_promotions(p_request, p_lock, p_customer_id);
  v_value bigint;
  v_subtotal bigint;
  v_cost bigint;
begin
  if v_points = 0 then
    return v_result;
  end if;

  if p_customer_id is null then
    raise exception 'Sign in to redeem bakery points.' using errcode = '42501';
  end if;
  if not bakery_private.flag('loyalty_redemption') or not bakery_private.flag('loyalty')
    or v_result ->> 'fulfillment' = 'counter'
    or (trim(coalesce(p_request ->> 'request_id', '')) like 'rzp:%'
      and not bakery_private.flag('loyalty_online_redemption'))
    or coalesce(p_request ->> 'request_id', '') like 'recurring:%' then
    raise exception 'Bakery points are unavailable for this order or payment method.' using errcode = '22023';
  end if;
  if v_result ->> 'coupon_code' is not null then
    raise exception 'Choose a coupon or bakery points for this order.' using errcode = '22023';
  end if;
  if p_lock then
    -- A single short write lock also covers referral events that can affect
    -- two wallets. Acquire it after slot, product and coupon locks.
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  end if;
  if v_points > bakery_private.loyalty_balance(p_customer_id) then
    raise exception 'There are not enough bakery points available.' using errcode = '22023';
  end if;
  v_value := v_points::bigint * 100;
  v_subtotal := (v_result #>> '{quote,subtotal}')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> 'lines') as line(quantity bigint, unit_cost bigint);
  if v_value > v_subtotal / 5 or v_value > v_subtotal - v_cost then
    raise exception 'Fewer bakery points can be used for this basket.' using errcode = '22023';
  end if;
  return jsonb_set(v_result, '{quote,discount}', to_jsonb(v_value));
end;
$$;

-- Internal request IDs are available only through their dedicated RPCs.
create or replace function public.place_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
begin
  if v_key like 'rzp:%' or v_key like 'group:%' or v_key like 'retail-exchange:%'
    or v_key like 'retail-sale:%' then
    raise exception 'This checkout reference is reserved.' using errcode = '22023';
  end if;
  return bakery_private.place_growth_order(p_request, auth.uid(), false);
end;
$$;

create or replace function public.reserve_razorpay_order(p_request jsonb)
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
    perform bakery_private.place_growth_order(v_cash, v_user, false);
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

  v_result := bakery_private.place_growth_order(v_cash, v_user, false);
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

