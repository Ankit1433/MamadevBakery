create function public.save_growth_flags(p_flags jsonb)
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
      'coupons', 'combos', 'society_delivery', 'loyalty', 'referrals', 'recurring_orders', 'bulk_orders'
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

create function public.save_growth_coupon(p_coupon jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_code text := upper(trim(coalesce(p_coupon ->> 'code', '')));
begin
  perform bakery_private.require_admin();
  if v_code !~ '^[A-Z0-9_-]{2,32}$' then
    raise exception 'Use a 2–32 character coupon code.' using errcode = '22023';
  end if;
  insert into public.coupons (code, minimum, amount, active, starts_at, ends_at, global_limit, per_user_limit)
  values (
    v_code, coalesce((p_coupon ->> 'minimum')::int, 0), (p_coupon ->> 'amount')::int,
    coalesce((p_coupon ->> 'active')::boolean, true),
    coalesce((p_coupon ->> 'starts_at')::timestamptz, now()),
    (p_coupon ->> 'ends_at')::timestamptz,
    (p_coupon ->> 'global_limit')::int, (p_coupon ->> 'per_user_limit')::int
  )
  on conflict (code) do update set minimum = excluded.minimum, amount = excluded.amount,
    active = excluded.active, starts_at = excluded.starts_at, ends_at = excluded.ends_at,
    global_limit = excluded.global_limit, per_user_limit = excluded.per_user_limit;
  perform bakery_private.audit('growth.coupon_saved', null, jsonb_build_object('code', v_code));
end;
$$;

create function public.save_growth_combo(p_combo jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_combo_id uuid;
  v_product_id uuid;
  v_parts jsonb := p_combo -> 'components';
  v_unit record;
  v_count integer := 0;
begin
  perform bakery_private.require_admin();
  v_product_id := (p_combo ->> 'product_id')::uuid;
  if jsonb_typeof(v_parts) is distinct from 'object' then
    raise exception 'Enter the products and quantities in this combo.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-combo-recipes', 0));
  if not exists (select 1 from public.products where id = v_product_id)
    or exists (select 1 from public.combo_items where product_id = v_product_id) then
    raise exception 'Choose a standalone product that is not part of another combo.' using errcode = '22023';
  end if;
  for v_unit in select key, value from jsonb_each(v_parts) loop
    if v_unit.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_unit.value) <> 'number' or v_unit.value::text !~ '^([1-9]|1[0-9]|20)$' then
      raise exception 'Each component must have 1 to 20 units.' using errcode = '22023';
    end if;
    if v_unit.key::uuid = v_product_id or exists (
      select 1 from public.combos where product_id = v_unit.key::uuid
    ) or not exists (select 1 from public.products where id = v_unit.key::uuid) then
      raise exception 'Combo components must be individual catalogue products.' using errcode = '22023';
    end if;
    v_count := v_count + v_unit.value::text::int;
  end loop;
  if v_count not between 2 and 20 then
    raise exception 'A combo must contain between 2 and 20 units in total.' using errcode = '22023';
  end if;
  insert into public.combos (product_id, active)
  values (v_product_id, coalesce((p_combo ->> 'active')::boolean, true))
  on conflict (product_id) do update set active = excluded.active
  returning id into v_combo_id;
  delete from public.combo_items where combo_id = v_combo_id;
  insert into public.combo_items (combo_id, product_id, quantity)
  select v_combo_id, key::uuid, value::text::int from jsonb_each(v_parts);
  perform bakery_private.audit('growth.combo_saved', v_product_id);
end;
$$;

create function public.save_growth_society(p_society jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_zone uuid;
  v_name text := trim(coalesce(p_society ->> 'name', ''));
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_society ->> 'id', '')::uuid, gen_random_uuid());
  v_zone := (p_society ->> 'zone_id')::uuid;
  if length(v_name) not between 3 and 85 or v_name ~ ',' then
    raise exception 'Enter a society name between 3 and 85 characters.' using errcode = '22023';
  end if;
  if exists (
    select 1 from public.delivery_slots where society_id = v_id and zone_id <> v_zone
  ) then
    raise exception 'Create a new society to move to another zone after scheduling slots.' using errcode = '22023';
  end if;
  insert into public.societies (id, zone_id, name, active)
  values (v_id, v_zone, v_name, coalesce((p_society ->> 'active')::boolean, true))
  on conflict (id) do update set zone_id = excluded.zone_id, name = excluded.name, active = excluded.active;
  perform bakery_private.audit('growth.society_saved', v_id);
end;
$$;

create function public.save_growth_slot(p_slot jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_zone uuid;
  v_society uuid;
  v_starts timestamptz;
  v_ends timestamptz;
  v_capacity int;
  v_used int;
  v_existing public.delivery_slots;
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_slot ->> 'id', '')::uuid, gen_random_uuid());
  v_zone := (p_slot ->> 'zone_id')::uuid;
  v_society := nullif(p_slot ->> 'society_id', '')::uuid;
  v_starts := (p_slot ->> 'starts_at')::timestamptz;
  v_ends := (p_slot ->> 'ends_at')::timestamptz;
  v_capacity := (p_slot ->> 'capacity')::int;
  if v_starts is null or v_ends is null or v_ends <= v_starts
    or v_ends - v_starts > interval '24 hours'
    or v_capacity is null or v_capacity not between 1 and 1000 then
    raise exception 'Enter a valid delivery window and capacity.' using errcode = '22023';
  end if;
  if v_society is not null and not exists (
    select 1 from public.societies where id = v_society and zone_id = v_zone
  ) then
    raise exception 'The society is outside the selected delivery zone.' using errcode = '22023';
  end if;
  select * into v_existing from public.delivery_slots where id = v_id for update;
  if found then
    select count(*) into v_used from public.orders
    where delivery_slot_id = v_id and status not in ('cancelled', 'refunded');
    if v_used > v_capacity or (v_used > 0 and (
      v_existing.starts_at <> v_starts or v_existing.ends_at <> v_ends
      or v_existing.zone_id <> v_zone or v_existing.society_id is distinct from v_society
    )) then
      raise exception 'Booked slots keep their destination and times and need capacity for all orders.'
        using errcode = '22023';
    end if;
  elsif v_starts <= now() then
    raise exception 'Choose a delivery window in the future.' using errcode = '22023';
  end if;
  insert into public.delivery_slots (id, zone_id, society_id, starts_at, ends_at, capacity, active)
  values (v_id, v_zone, v_society, v_starts, v_ends, v_capacity, coalesce((p_slot ->> 'active')::boolean, true))
  on conflict (id) do update set zone_id = excluded.zone_id, society_id = excluded.society_id,
    starts_at = excluded.starts_at, ends_at = excluded.ends_at, capacity = excluded.capacity, active = excluded.active;
  perform bakery_private.audit('growth.slot_saved', v_id);
end;
$$;

create function public.save_growth_free_delivery(p_zone_id uuid, p_threshold integer)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  update public.delivery_zones set free_delivery_threshold = p_threshold
  where id = p_zone_id and (p_threshold is null or p_threshold >= minimum);
  if not found then
    raise exception 'Threshold must meet the selected delivery zone minimum.' using errcode = '22023';
  end if;
  perform bakery_private.audit('growth.free_delivery_saved', p_zone_id, jsonb_build_object('threshold', p_threshold));
end;
$$;

create function bakery_private.slot_bookings(p_slot_id uuid)
returns bigint language sql stable set search_path = '' as $$
  select count(*) from public.orders
  where delivery_slot_id = p_slot_id and status not in ('cancelled', 'refunded');
$$;

create function public.list_growth_slots(p_zone_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', slot.id, 'society', coalesce(soc.name, ''),
    'starts_at', slot.starts_at, 'ends_at', slot.ends_at,
    'remaining', greatest(slot.capacity - bakery_private.slot_bookings(slot.id), 0),
    'label', to_char(slot.starts_at at time zone 'Asia/Kolkata', 'DD Mon, HH24:MI') || '–' ||
      to_char(slot.ends_at at time zone 'Asia/Kolkata', 'HH24:MI') || ' IST'
  ) order by slot.starts_at, slot.id), '[]'::jsonb)
  from public.delivery_slots slot
  join public.delivery_zones zone on zone.id = slot.zone_id and zone.active
  left join public.societies soc on soc.id = slot.society_id
  where slot.zone_id = p_zone_id and slot.active and slot.starts_at > now()
    and slot.starts_at < now() + interval '30 days'
    and ((slot.society_id is null and not zone.preorder_only)
      or (soc.active and soc.zone_id = zone.id and bakery_private.flag('society_delivery')));
$$;

revoke execute on function public.save_growth_flags(jsonb), public.save_growth_coupon(jsonb),
  public.save_growth_combo(jsonb), public.save_growth_society(jsonb), public.save_growth_slot(jsonb),
  public.save_growth_free_delivery(uuid, integer), public.list_growth_slots(uuid)
  from public, anon, authenticated;
grant execute on function public.save_growth_flags(jsonb), public.save_growth_coupon(jsonb),
  public.save_growth_combo(jsonb), public.save_growth_society(jsonb), public.save_growth_slot(jsonb),
  public.save_growth_free_delivery(uuid, integer) to authenticated;
grant execute on function public.list_growth_slots(uuid) to anon, authenticated;
