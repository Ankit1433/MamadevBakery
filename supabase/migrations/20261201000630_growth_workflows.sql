create function bakery_private.growth_actor()
returns uuid language plpgsql stable set search_path = '' as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  return auth.uid();
end;
$$;

create function bakery_private.growth_order_event()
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
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points,
      case when kind = 'order_earn' then 'order_reversal' else 'referral_reversal' end
    from public.loyalty_transactions
    where order_id = new.id and kind in ('order_earn', 'referral_earn')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> 'delivered' or not new.paid
    or (old.status = 'delivered' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || new.user_id::text, 0));
  if bakery_private.flag('loyalty') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = 'loyalty_paise_per_point'
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind)
      values (new.user_id, new.id, v_points, 'order_earn')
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
        insert into public.loyalty_transactions (user_id, order_id, points, kind)
        values (new.user_id, new.id, v_points, 'referral_earn'),
          (v_referrer, new.id, v_points, 'referral_earn') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$;

create trigger bakery_growth_order_event
after update of status, paid on public.orders
for each row when (old.status is distinct from new.status or old.paid is distinct from new.paid)
execute function bakery_private.growth_order_event();

create function public.claim_growth_referral(p_code text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_other uuid;
begin
  if not bakery_private.flag('referrals') then
    raise exception 'Referrals are currently unavailable.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || v_user::text, 0));
  select user_id into v_other from public.referral_codes where code = upper(trim(p_code));
  if v_other is null or v_other = v_user then
    raise exception 'This referral code is unavailable for your account.' using errcode = '22023';
  end if;
  if exists (select 1 from public.orders where user_id = v_user and status = 'delivered' and paid)
    or exists (select 1 from public.order_status_history h join public.orders o on o.id = h.order_id
      where o.user_id = v_user and h.status = 'refunded' and exists (
        select 1 from public.order_status_history delivered
        where delivered.order_id = o.id and delivered.status = 'delivered'
      )) then
    raise exception 'Apply a referral code before your first completed order.' using errcode = '22023';
  end if;
  insert into public.referrals (referred_id, referrer_id) values (v_user, v_other)
  on conflict (referred_id) do nothing;
  if not found then
    raise exception 'Your account already has a referral.' using errcode = '22023';
  end if;
end;
$$;

create function public.submit_growth_bulk(p_kind text, p_message text, p_contact text, p_needed_on date)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_contact text := trim(coalesce(p_contact, ''));
  v_id uuid;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if not bakery_private.flag('bulk_orders') then
    raise exception 'Special order requests are currently unavailable.' using errcode = '22023';
  end if;
  if p_kind is null or p_kind not in ('bulk', 'office', 'celebration')
    or length(trim(coalesce(p_message, ''))) not between 8 and 2000
    or v_contact !~ '^[0-9+() -]{10,20}$'
    or length(regexp_replace(v_contact, '[^0-9]', '', 'g')) not between 10 and 15
    or (p_needed_on is not null and p_needed_on not between v_today and v_today + 365) then
    raise exception 'Enter the contact number, order details and requested future date.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-bulk:' || v_user::text, 0));
  if (select count(*) from public.bulk_order_requests
    where user_id = v_user and created_at >= now() - interval '24 hours') >= 10 then
    raise exception 'Too many special order requests today.' using errcode = 'P0001';
  end if;
  insert into public.bulk_order_requests (user_id, kind, message, contact, needed_on)
  values (v_user, p_kind, trim(p_message), v_contact, p_needed_on) returning id into v_id;
  return v_id;
end;
$$;

create function public.review_growth_bulk(p_id uuid, p_status text, p_staff_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_status is null or p_status not in ('pending', 'in_progress', 'closed')
    or length(coalesce(p_staff_note, '')) > 1000 then
    raise exception 'Choose a valid enquiry status and note.' using errcode = '22023';
  end if;
  update public.bulk_order_requests
  set status = p_status, staff_note = trim(coalesce(p_staff_note, '')), updated_at = now()
  where id = p_id;
  if not found then
    raise exception 'Enquiry not found.' using errcode = '22023';
  end if;
  perform bakery_private.audit('growth.enquiry_updated', p_id, jsonb_build_object('status', p_status));
end;
$$;

create function public.submit_growth_recurring(p_plan jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
  v_address uuid;
  v_next date := (p_plan ->> 'next_on')::date;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_fulfillment text := p_plan ->> 'fulfillment';
  v_items jsonb := p_plan -> 'items';
  v_recurrence record;
begin
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  if p_plan -> 'consent' is distinct from 'true'::jsonb
    or v_next is null or v_next not between v_today and v_today + 90
    or v_fulfillment is null or v_fulfillment not in ('pickup', 'delivery')
    or jsonb_typeof(v_items) is distinct from 'object'
    or octet_length(v_items::text) > 2048 then
    raise exception 'Choose a valid first date and agree to weekly recurring orders.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_object_keys(v_items)) not between 1 and 20 then
    raise exception 'Choose between 1 and 20 products for the plan.' using errcode = '22023';
  end if;
  for v_recurrence in select key, value from jsonb_each(v_items) loop
    if v_recurrence.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_recurrence.value) <> 'number'
      or v_recurrence.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
    if not exists (select 1 from public.products where id = v_recurrence.key::uuid and active) then
      raise exception 'A selected product is unavailable.' using errcode = '22023';
    end if;
  end loop;
  if v_fulfillment = 'delivery' then
    v_address := (p_plan ->> 'address_id')::uuid;
    if not exists (
      select 1 from public.customer_addresses a
      join public.delivery_zones z on z.id = a.zone_id and z.active and not z.preorder_only
      where a.id = v_address and a.user_id = v_user
    ) then
      raise exception 'Choose one of your regular delivery addresses.' using errcode = '22023';
    end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-recurring:' || v_user::text, 0));
  if (select count(*) from public.subscriptions where user_id = v_user and active) >= 5 then
    raise exception 'Your account can have up to five recurring plans.' using errcode = '22023';
  end if;
  insert into public.subscriptions (user_id, address_id, schedule, items, active, next_on)
  values (v_user, v_address, jsonb_build_object(
    'fulfillment', v_fulfillment, 'weekday_iso', extract(isodow from v_next)
  ), v_items, true, v_next) returning id into v_id;
  return v_id;
end;
$$;

create function public.cancel_growth_recurring(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  update public.subscriptions set active = false, approved = false, updated_at = now()
  where id = p_id and user_id = v_user;
  if not found then
    raise exception 'Recurring plan not found.' using errcode = '22023';
  end if;
end;
$$;

create function public.review_growth_recurring(p_id uuid, p_approved boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_approved is null then
    raise exception 'Choose whether to approve the plan.' using errcode = '22023';
  end if;
  update public.subscriptions set approved = p_approved, updated_at = now()
  where id = p_id and active;
  if not found then
    raise exception 'Recurring plan is unavailable.' using errcode = '22023';
  end if;
  perform bakery_private.audit('growth.recurring_reviewed', p_id, jsonb_build_object('approved', p_approved));
end;
$$;

create function public.generate_growth_recurring(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_plan public.subscriptions;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_order jsonb;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  select * into v_plan from public.subscriptions where id = p_id and active and approved for update;
  if not found or v_plan.next_on is null or v_plan.next_on > v_today
    or coalesce(v_plan.schedule ->> 'fulfillment', '') not in ('pickup', 'delivery') then
    raise exception 'This recurring plan has no approved order due.' using errcode = '22023';
  end if;
  v_order := bakery_private.place_growth_order(jsonb_build_object(
    'request_id', 'recurring:' || p_id::text || ':' || v_plan.next_on::text,
    'items', v_plan.items, 'fulfillment', v_plan.schedule ->> 'fulfillment',
    'address_id', v_plan.address_id, 'payment', 'cash', 'instructions', 'Weekly recurring order'
  ), v_plan.user_id, true);
  update public.subscriptions
  set last_order_id = (v_order ->> 'id')::uuid, next_on = v_today + (7 - ((v_today - v_plan.next_on) % 7)),
    updated_at = now()
  where id = p_id;
  perform bakery_private.audit('growth.recurring_generated', p_id, jsonb_build_object('order_id', v_order -> 'id'));
  return v_order;
end;
$$;

create function public.growth_customer_data()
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
    'loyalty_points', coalesce((select sum(points) from public.loyalty_transactions where user_id = v_user), 0),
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

create function public.growth_admin_data()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'coupons', coalesce((select jsonb_agg(to_jsonb(c) order by c.active desc, c.code)
      from public.coupons c), '[]'::jsonb),
    'combos', coalesce((
      select jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'name', p.name, 'components', coalesce((
          select jsonb_object_agg(product_id, quantity) from public.combo_items where combo_id = c.id
        ), '{}'::jsonb)) order by p.name, c.id)
      from public.combos c join public.products p on p.id = c.product_id
    ), '[]'::jsonb),
    'zones', coalesce((select jsonb_agg(to_jsonb(z) order by z.name, z.id)
      from public.delivery_zones z), '[]'::jsonb),
    'societies', coalesce((select jsonb_agg(to_jsonb(s) order by s.name, s.id)
      from public.societies s), '[]'::jsonb),
    'slots', coalesce((
      select jsonb_agg(to_jsonb(s) || jsonb_build_object(
        'booked', bakery_private.slot_bookings(s.id), 'society', coalesce(soc.name, '')
      ) order by s.starts_at, s.id)
      from (select * from public.delivery_slots where ends_at >= now() - interval '7 days'
        order by starts_at limit 200) s left join public.societies soc on soc.id = s.society_id
    ), '[]'::jsonb),
    'plans', coalesce((
      select jsonb_agg(to_jsonb(sub) || jsonb_build_object('customer', coalesce(p.name, ''))
        order by sub.next_on, sub.id)
      from (select * from public.subscriptions where active order by next_on nulls last limit 200) sub
      left join public.profiles p on p.id = sub.user_id
    ), '[]'::jsonb),
    'enquiries', coalesce((
      select jsonb_agg(to_jsonb(req) || jsonb_build_object('customer', coalesce(p.name, ''))
        order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests order by created_at desc limit 200) req
      left join public.profiles p on p.id = req.user_id
    ), '[]'::jsonb)
  );
end;
$$;

revoke execute on function public.claim_growth_referral(text),
  public.submit_growth_bulk(text, text, text, date), public.review_growth_bulk(uuid, text, text),
  public.submit_growth_recurring(jsonb), public.cancel_growth_recurring(uuid), public.review_growth_recurring(uuid, boolean),
  public.generate_growth_recurring(uuid), public.growth_customer_data(), public.growth_admin_data()
  from public, anon, authenticated;
grant execute on function public.claim_growth_referral(text),
  public.submit_growth_bulk(text, text, text, date), public.review_growth_bulk(uuid, text, text),
  public.submit_growth_recurring(jsonb), public.cancel_growth_recurring(uuid), public.review_growth_recurring(uuid, boolean),
  public.generate_growth_recurring(uuid), public.growth_customer_data(), public.growth_admin_data()
  to authenticated;
