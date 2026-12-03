insert into public.store_settings (key, value) values ('loyalty_redemption', 'false')
on conflict (key) do nothing;

alter table public.loyalty_transactions drop constraint loyalty_transactions_kind_check;
alter table public.loyalty_transactions add constraint loyalty_transactions_kind_check
  check (kind in ('manual', 'order_earn', 'order_reversal', 'referral_earn', 'referral_reversal',
    'redeem', 'redemption_reversal'));
alter table public.loyalty_transactions add column expires_at timestamptz;
alter table public.loyalty_transactions add constraint loyalty_award_expiry_valid
  check (expires_at is null or (points > 0 and expires_at > created_at));
alter table public.loyalty_transactions add constraint loyalty_redemption_direction_valid
  check ((kind <> 'redeem' or (points < 0 and order_id is not null))
    and (kind <> 'redemption_reversal' or (points > 0 and order_id is not null)));

-- Each spent point belongs to an original grant. Refunding a spend releases
-- that allocation only, so it cannot renew a grant or widen eligibility.
create table bakery_private.loyalty_allocations (
  source_id uuid not null references public.loyalty_transactions on delete cascade,
  redemption_id uuid not null references public.loyalty_transactions on delete cascade,
  points integer not null check (points > 0),
  primary key (source_id, redemption_id),
  check (source_id <> redemption_id)
);
create index loyalty_allocations_redemption_idx on bakery_private.loyalty_allocations (redemption_id);
alter table bakery_private.loyalty_allocations enable row level security;
revoke all on bakery_private.loyalty_allocations from public, anon, authenticated, service_role;

create function bakery_private.loyalty_grants(p_user uuid)
returns table (grant_id uuid, earned_at timestamptz, expiry timestamptz, unspent bigint, spent bigint, revoked boolean)
language sql stable set search_path = '' as $$
  select grant_event.id, grant_event.created_at, grant_event.expires_at,
    grant_event.points - coalesce(allocation.points_spent, 0), coalesce(allocation.points_spent, 0),
    exists (
      select 1 from public.loyalty_transactions reversal
      where reversal.user_id = p_user and reversal.order_id = grant_event.order_id
        and reversal.kind = case grant_event.kind when 'order_earn' then 'order_reversal'
          when 'referral_earn' then 'referral_reversal' end
    )
  from public.loyalty_transactions grant_event
  left join lateral (
    select sum(e.points) as points_spent
    from bakery_private.loyalty_allocations e
    join public.loyalty_transactions debit on debit.id = e.redemption_id
    where e.source_id = grant_event.id and debit.user_id = p_user and debit.kind = 'redeem'
      and not exists (
        select 1 from public.loyalty_transactions returned
        where returned.user_id = p_user and returned.order_id = debit.order_id
          and returned.kind = 'redemption_reversal'
      )
  ) allocation on true
  where grant_event.user_id = p_user and grant_event.points > 0
    and grant_event.kind in ('manual', 'order_earn', 'referral_earn');
$$;

create function bakery_private.loyalty_balance(p_user uuid)
returns bigint language sql stable set search_path = '' as $$
  -- Reversed grants lose any unused points. Only their previously spent
  -- points become debt. Naturally expired, unused points never become debt.
  select greatest(0, coalesce((
    select sum(case when g.revoked then -g.spent
      when g.expiry is null or g.expiry > now() then g.unspent else 0 end)
    from bakery_private.loyalty_grants(p_user) g
  ), 0) + coalesce((
    select sum(points) from public.loyalty_transactions
    where user_id = p_user and kind = 'manual' and points < 0
  ), 0))::bigint;
$$;

create function bakery_private.checkout_loyalty_points(p_request jsonb)
returns integer language plpgsql immutable set search_path = '' as $$
declare
  v_points jsonb := p_request -> 'loyalty_points';
begin
  if v_points is null then
    return 0;
  end if;
  if jsonb_typeof(v_points) <> 'number' or v_points::text !~ '^(0|[1-9][0-9]{0,5})$' then
    raise exception 'Enter a valid number of bakery points.' using errcode = '22023';
  end if;
  return v_points::text::int;
end;
$$;

create function bakery_private.allocate_loyalty_points(p_order uuid, p_user uuid, p_points int)
returns void language plpgsql set search_path = '' as $$
declare
  v_debit uuid;
  v_remaining int := p_points;
  v_spend int;
  v_grant record;
begin
  insert into public.loyalty_transactions (user_id, order_id, points, kind)
  values (p_user, p_order, -p_points, 'redeem')
  returning id into v_debit;

  for v_grant in
    select * from bakery_private.loyalty_grants(p_user) g
    where not g.revoked and g.unspent > 0 and (g.expiry is null or g.expiry > now())
    order by g.expiry nulls last, g.earned_at, g.grant_id
  loop
    v_spend := least(v_remaining, v_grant.unspent)::int;
    insert into bakery_private.loyalty_allocations (source_id, redemption_id, points)
    values (v_grant.grant_id, v_debit, v_spend);
    v_remaining := v_remaining - v_spend;
    exit when v_remaining = 0;
  end loop;
  if v_remaining <> 0 then
    raise exception 'The available bakery points have changed. Check your order total again.' using errcode = '22023';
  end if;
end;
$$;

alter function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  rename to validate_growth_order_promotions;

create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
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
    or coalesce(p_request ->> 'request_id', '') like 'rzp:%'
    or coalesce(p_request ->> 'request_id', '') like 'recurring:%' then
    raise exception 'Bakery points are available only for one-time cash customer orders.' using errcode = '22023';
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

alter function bakery_private.place_growth_order(jsonb, uuid, boolean)
  rename to place_growth_order_checkout;

create function bakery_private.place_growth_order(p_request jsonb, v_user uuid, p_recurring boolean)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
  v_prior uuid;
  v_prior_points int;
  v_result jsonb;
begin
  -- Compare both parts of the original order contract on retries. The
  -- existing checkout function still compares every other canonical field.
  if v_user is not null and length(v_key) between 1 and 120
    and jsonb_typeof(p_request) = 'object' and octet_length(p_request::text) <= 32000 then
    perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || v_key, 0));
    select id into v_prior from public.orders where created_by = v_user and request_id = v_key;
    if v_prior is not null then
      select coalesce((select -points from public.loyalty_transactions
        where order_id = v_prior and user_id = v_user and kind = 'redeem'), 0) into v_prior_points;
      if v_points <> v_prior_points then
        raise exception 'This request ID has already been used for a different basket.' using errcode = '22023';
      end if;
    end if;
  end if;
  if p_recurring and v_points > 0 then
    raise exception 'Bakery points are available only for one-time cash customer orders.' using errcode = '22023';
  end if;
  v_result := bakery_private.place_growth_order_checkout(p_request, v_user, p_recurring);
  if v_prior is null and v_points > 0 then
    perform bakery_private.allocate_loyalty_points((v_result ->> 'id')::uuid, v_user, v_points);
  end if;
  return v_result;
end;
$$;

revoke all on function bakery_private.loyalty_grants(uuid),
  bakery_private.loyalty_balance(uuid), bakery_private.checkout_loyalty_points(jsonb),
  bakery_private.allocate_loyalty_points(uuid, uuid, int),
  bakery_private.validate_growth_order(jsonb, boolean, uuid),
  bakery_private.validate_growth_order_promotions(jsonb, boolean, uuid),
  bakery_private.place_growth_order(jsonb, uuid, boolean),
  bakery_private.place_growth_order_checkout(jsonb, uuid, boolean)
from public, anon, authenticated, service_role;

create or replace function bakery_private.growth_order_event()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_points int;
  v_referrer uuid;
begin
  if new.status in ('cancelled', 'refunded') then
    if new.coupon_code is not null then
      perform 1 from public.coupons where code = new.coupon_code for update;
      update public.coupon_redemptions set released_at = now()
      where order_id = new.id and released_at is null;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points, case kind
      when 'order_earn' then 'order_reversal'
      when 'referral_earn' then 'referral_reversal'
      else 'redemption_reversal' end
    from public.loyalty_transactions
    where order_id = new.id and kind in ('order_earn', 'referral_earn', 'redeem')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> 'delivered' or not new.paid
    or (old.status = 'delivered' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || new.user_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  if bakery_private.flag('loyalty') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = 'loyalty_paise_per_point'
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
      values (new.user_id, new.id, v_points, 'order_earn', now() + interval '365 days')
      on conflict do nothing;
    end if;
  end if;
  if bakery_private.flag('referrals') then
    if not exists (
      select 1 from public.orders
      where user_id = new.user_id and status = 'delivered' and paid and id <> new.id
    ) then
      update public.referrals set awarded_order_id = new.id
      where referred_id = new.user_id and awarded_order_id is null
      returning referrer_id into v_referrer;
    end if;
    if v_referrer is not null then
      v_points := coalesce((
        select value::integer from public.store_settings where key = 'referral_bonus_points'
      ), 50);
      if v_points > 0 then
        insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
        values (new.user_id, new.id, v_points, 'referral_earn', now() + interval '365 days'),
          (v_referrer, new.id, v_points, 'referral_earn', now() + interval '365 days') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.growth_customer_data()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_code text;
  v_attempt integer;
begin
  if bakery_private.flag('referrals') then
    select code into v_code from public.referral_codes where user_id = v_user;
    for v_attempt in 1..4 loop
      exit when v_code is not null;
      insert into public.referral_codes (user_id, code)
      values (v_user, upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12)))
      on conflict do nothing;
      select code into v_code from public.referral_codes where user_id = v_user;
    end loop;
  end if;
  return jsonb_build_object(
    'loyalty_points', bakery_private.loyalty_balance(v_user),
    'referral_code', v_code,
    'referral_claimed', exists(select 1 from public.referrals where referred_id = v_user),
    'plans', coalesce((
      select jsonb_agg(to_jsonb(sub) - 'user_id' order by sub.next_on, sub.id)
      from (select * from public.subscriptions where user_id = v_user and active order by next_on limit 10) sub
    ), '[]'::jsonb),
    'enquiries', coalesce((
      select jsonb_agg(to_jsonb(req) - 'user_id' - 'staff_note' order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests where user_id = v_user order by created_at desc limit 20) req
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders'
  ]) as flag(key);
$$;

create or replace function public.save_growth_flags(p_flags jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_flag record;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_flags) is distinct from 'object' then
    raise exception 'Feature settings must be an object.' using errcode = '22023';
  end if;
  for v_flag in select key, value from jsonb_each(p_flags) order by key loop
    if v_flag.key not in (
      'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders'
    ) or jsonb_typeof(v_flag.value) <> 'boolean' then
      raise exception 'Invalid growth feature setting.' using errcode = '22023';
    end if;
    if v_flag.key = 'combos' then
      perform pg_advisory_xact_lock(hashtextextended('bakery-combo-recipes', 0));
    end if;
    insert into public.store_settings (key, value) values (v_flag.key, v_flag.value)
    on conflict (key) do update set value = excluded.value;
  end loop;
  perform bakery_private.audit('growth.flags_saved', null, p_flags);
end;
$$;

