insert into public.store_settings (key, value) values
  ('growth_referral_checks', 'false'), ('growth_membership_discounts', 'false')
on conflict (key) do nothing;

alter table bakery_private.growth_membership_programs add column discount_percent integer not null default 0
  check (discount_percent between 0 and 10);

create function public.save_growth_membership_benefits(
  p_id uuid, p_title text, p_details text, p_active boolean, p_discount_percent integer
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if p_discount_percent is null or p_discount_percent not between 0 and 10 then
    raise exception 'Choose a membership discount from 0 to 10 percent.' using errcode = '22023';
  end if;
  v_id := public.save_growth_membership(p_id, p_title, p_details, p_active);
  update bakery_private.growth_membership_programs set discount_percent = p_discount_percent where id = v_id;
  return v_id;
end;
$$;

alter function bakery_private.validate_growth_order(jsonb, boolean, uuid) rename to validate_growth_order_loyalty;

create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_result jsonb := bakery_private.validate_growth_order_loyalty(p_request, p_lock, p_customer_id);
  v_percent integer;
  v_subtotal bigint;
  v_cost bigint;
  v_discount bigint;
begin
  if p_customer_id is null or not bakery_private.flag('growth_memberships')
      or not bakery_private.flag('growth_membership_discounts')
      or v_result ->> 'fulfillment' = 'counter'
      or v_result ->> 'coupon_code' is not null
      or bakery_private.checkout_loyalty_points(p_request) > 0 then
    return v_result;
  end if;
  if p_lock then
    select p.discount_percent into v_percent
    from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
    where m.user_id = p_customer_id and p.active for share of m, p;
  else
    select p.discount_percent into v_percent
    from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
    where m.user_id = p_customer_id and p.active;
  end if;
  if coalesce(v_percent, 0) = 0 then return v_result; end if;
  v_subtotal := (v_result #>> '{quote,subtotal}')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> 'lines') as line(quantity bigint, unit_cost bigint);
  v_discount := greatest(0, least(v_subtotal * v_percent / 100, v_subtotal - v_cost));
  return jsonb_set(v_result, '{quote,discount}', to_jsonb(v_discount));
end;
$$;

revoke all on function bakery_private.validate_growth_order(jsonb, boolean, uuid),
  bakery_private.validate_growth_order_loyalty(jsonb, boolean, uuid),
  public.save_growth_membership_benefits(uuid,text,text,boolean,integer)
from public, anon, authenticated, service_role;
grant execute on function public.save_growth_membership_benefits(uuid,text,text,boolean,integer) to authenticated;

create or replace function public.get_growth_retention()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  return jsonb_build_object(
    'programs', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.title, p.id) from (
        select id, title, details, discount_percent from bakery_private.growth_membership_programs
        where active and bakery_private.flag('growth_memberships')
        order by title, id limit 30
      ) p
    ), '[]'::jsonb),
    'membership', (select jsonb_build_object('id', p.id, 'title', p.title, 'details', p.details, 'discount_percent', p.discount_percent, 'active', p.active)
      from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
      where m.user_id = v_user),
    'feedback', coalesce((
      select jsonb_agg(to_jsonb(f) - 'user_id' order by f.created_at desc, f.id)
      from (select * from bakery_private.growth_feedback where user_id = v_user
        order by created_at desc, id limit 20) f
    ), '[]'::jsonb)
  );
end;
$$;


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
        and (not bakery_private.flag('growth_referral_checks') or (
          new.subtotal - new.discount >= 10000 and not exists (
            select 1 from public.orders own
            where own.user_id = referrals.referrer_id and own.paid
              and length(regexp_replace(new.phone, '[^0-9]', '', 'g')) >= 10
              and right(regexp_replace(own.phone, '[^0-9]', '', 'g'), 10)
                = right(regexp_replace(new.phone, '[^0-9]', '', 'g'), 10)
          ) and (
            select count(*) from public.loyalty_transactions prior
            where prior.user_id = referrals.referrer_id and prior.kind = 'referral_earn'
              and prior.created_at >= now() - interval '30 days'
          ) < 5
        ))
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


create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns',
    'loyalty_online_redemption', 'growth_group_baskets', 'growth_cart_reminders', 'growth_referral_checks',
    'growth_membership_discounts'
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
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns',
    'loyalty_online_redemption', 'growth_group_baskets', 'growth_cart_reminders', 'growth_referral_checks',
    'growth_membership_discounts'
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
