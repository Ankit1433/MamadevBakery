insert into public.store_settings (key, value)
values ('growth_group_baskets', 'false') on conflict (key) do nothing;

create table bakery_private.growth_groups (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users on delete cascade,
  slot_id uuid not null references public.delivery_slots on delete cascade,
  invite_code uuid not null unique default gen_random_uuid(),
  closed_at timestamptz,
  created_at timestamptz not null default now()
);
create index growth_groups_owner_idx on bakery_private.growth_groups (owner_id, created_at desc);

create table bakery_private.growth_group_members (
  group_id uuid not null references bakery_private.growth_groups on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  address_id uuid references public.customer_addresses on delete set null,
  items jsonb not null default '{}',
  order_id uuid unique references public.orders on delete set null,
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
create index growth_group_members_user_idx on bakery_private.growth_group_members (user_id);
alter table bakery_private.growth_groups enable row level security;
alter table bakery_private.growth_group_members enable row level security;
revoke all on bakery_private.growth_groups, bakery_private.growth_group_members
  from public, anon, authenticated, service_role;

create function public.list_my_growth_groups()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(result.group_data order by result.starts_at desc), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'id', g.id, 'starts_at', s.starts_at, 'society', coalesce(a.name, ''),
      'slot_id', g.slot_id, 'zone_id', s.zone_id, 'owner', g.owner_id = m.user_id,
      'invite_code', case when g.owner_id = m.user_id and g.closed_at is null
        and s.starts_at > now() and s.active and a.active then g.invite_code end,
      'accepting_members', g.closed_at is null and s.starts_at > now() and s.active and a.active,
      'open_for_orders', s.starts_at > now() and s.active and a.active,
      'member_count', (
        select count(*) from bakery_private.growth_group_members other where other.group_id = g.id
      ),
      'my_items', m.items, 'my_address_id', m.address_id, 'my_order_id', m.order_id,
      'my_order_status', o.status, 'my_order_paid', coalesce(o.paid, false),
      'my_total', o.total
    ) as group_data, s.starts_at
    from bakery_private.growth_group_members m
    join bakery_private.growth_groups g on g.id = m.group_id
    join public.delivery_slots s on s.id = g.slot_id
    join public.societies a on a.id = s.society_id
    left join public.orders o on o.id = m.order_id and o.user_id = m.user_id
    where m.user_id = auth.uid()
    order by s.starts_at desc
    limit 20
  ) result;
$$;

create function public.create_growth_group(p_slot_id uuid, p_address_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
begin
  if not bakery_private.flag('growth_group_baskets') or not bakery_private.flag('society_delivery') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('growth-group-owner:' || v_user::text, 0));
  if (
    select count(*) from bakery_private.growth_groups g
    join public.delivery_slots s on s.id = g.slot_id
    where g.owner_id = v_user and g.closed_at is null and s.starts_at > now()
  ) >= 5 then
    raise exception 'Close an existing group before creating another.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.delivery_slots s
    join public.societies a on a.id = s.society_id and a.active and a.zone_id = s.zone_id
    join public.delivery_zones z on z.id = s.zone_id and z.active
    join public.customer_addresses address on address.zone_id = s.zone_id and address.user_id = v_user
    where s.id = p_slot_id and s.active and s.starts_at > now() and address.id = p_address_id
      and bakery_private.match_area(address.line, a.name) > 0
  ) then
    raise exception 'Choose a society slot for your saved address.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_groups (owner_id, slot_id) values (v_user, p_slot_id)
  returning id into v_id;
  insert into bakery_private.growth_group_members (group_id, user_id, address_id)
  values (v_id, v_user, p_address_id);
  return v_id;
end;
$$;

create function public.join_growth_group(p_invite_code uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group uuid;
begin
  if not bakery_private.flag('growth_group_baskets') or not bakery_private.flag('society_delivery') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  select g.id into v_group
  from bakery_private.growth_groups g
  join public.delivery_slots s on s.id = g.slot_id
  join public.societies a on a.id = s.society_id and a.active
  where g.invite_code = p_invite_code and g.closed_at is null and s.active and s.starts_at > now()
  for update of g;
  if not found then raise exception 'This invitation is unavailable.' using errcode = '22023'; end if;
  if exists (select 1 from bakery_private.growth_group_members where group_id = v_group and user_id = v_user) then
    return v_group;
  end if;
  if (select count(*) from bakery_private.growth_group_members where group_id = v_group) >= 32 then
    raise exception 'This group is full.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_group_members (group_id, user_id) values (v_group, v_user);
  return v_group;
end;
$$;

create function public.close_growth_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update bakery_private.growth_groups set closed_at = coalesce(closed_at, now())
  where id = p_group_id and owner_id = bakery_private.growth_actor();
  if not found then raise exception 'This group is unavailable.' using errcode = '22023'; end if;
end;
$$;

create function bakery_private.growth_group_request(p_group uuid, p_slot uuid, p_address uuid, p_items jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('request_id', 'group:' || p_group::text, 'fulfillment', 'society',
    'slot', p_slot, 'address_id', p_address, 'items', p_items);
$$;

create function public.save_growth_group_basket(p_group_id uuid, p_address_id uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group bakery_private.growth_groups;
  v_quote jsonb;
begin
  if not bakery_private.flag('growth_group_baskets') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  select g.* into v_group from bakery_private.growth_groups g
  join bakery_private.growth_group_members m on m.group_id = g.id
  where g.id = p_group_id and m.user_id = v_user and m.order_id is null for update of g;
  if not found or p_address_id is null then
    raise exception 'This basket or saved address is unavailable.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_items) is distinct from 'object' or octet_length(p_items::text) > 10000 then
    raise exception 'Choose a valid basket.' using errcode = '22023';
  end if;
  v_quote := bakery_private.validate_growth_order(
    bakery_private.growth_group_request(v_group.id, v_group.slot_id, p_address_id, p_items), false, v_user
  ) -> 'quote';
  update bakery_private.growth_group_members set items = p_items, address_id = p_address_id
  where group_id = p_group_id and user_id = v_user;
  return v_quote;
end;
$$;

create function public.place_growth_group_basket(p_group_id uuid, p_expected_total bigint)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group bakery_private.growth_groups;
  v_member bakery_private.growth_group_members;
  v_order uuid;
  v_request jsonb;
  v_quote jsonb;
begin
  select g.* into v_group from bakery_private.growth_groups g
    join bakery_private.growth_group_members m on m.group_id = g.id
    where g.id = p_group_id and m.user_id = v_user for update of g;
  if not found then raise exception 'This basket is unavailable.' using errcode = '22023'; end if;
  select * into strict v_member from bakery_private.growth_group_members
    where group_id = p_group_id and user_id = v_user;
  if v_member.order_id is not null then return v_member.order_id; end if;
  if not bakery_private.flag('growth_group_baskets') or v_member.address_id is null or v_member.items = '{}' then
    raise exception 'Save your basket before placing the order.' using errcode = '22023';
  end if;
  v_request := bakery_private.growth_group_request(
    v_group.id, v_group.slot_id, v_member.address_id, v_member.items
  );
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || (v_request ->> 'request_id'), 0));
  perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
  v_quote := bakery_private.validate_growth_order(v_request, true, v_user) -> 'quote';
  if p_expected_total is distinct from (
    (v_quote ->> 'subtotal')::bigint + (v_quote ->> 'delivery')::bigint - (v_quote ->> 'discount')::bigint
  ) then
    raise exception 'The basket price changed. Review your basket again.' using errcode = '22023';
  end if;
  v_order := (bakery_private.place_growth_order(v_request, v_user, false) ->> 'id')::uuid;
  update bakery_private.growth_group_members set order_id = v_order where group_id = p_group_id and user_id = v_user;
  return v_order;
end;
$$;

revoke all on function bakery_private.growth_group_request(uuid, uuid, uuid, jsonb),
  public.list_my_growth_groups(), public.create_growth_group(uuid, uuid), public.join_growth_group(uuid),
  public.close_growth_group(uuid), public.save_growth_group_basket(uuid, uuid, jsonb),
  public.place_growth_group_basket(uuid, bigint) from public, anon, authenticated, service_role;
grant execute on function public.list_my_growth_groups(), public.create_growth_group(uuid, uuid),
  public.join_growth_group(uuid), public.close_growth_group(uuid), public.save_growth_group_basket(uuid, uuid, jsonb),
  public.place_growth_group_basket(uuid, bigint) to authenticated;
