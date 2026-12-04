-- Mamadev Bakery 1.4.0 upgrade from 39 migrations.
-- Source revision 61fce19553470431b901178c87f3213a442f582f. Baseline revision 4963db142bf6f93105677b1f274ae83c2a33491f.
-- Review the target and verify a restorable backup before applying.
-- The upgrade preserves existing data and skips sample seed.

begin;
lock table supabase_migrations.schema_migrations in share row exclusive mode;

do $bakery_upgrade$
begin
  if (select array_agg(version order by version) from supabase_migrations.schema_migrations)
     is distinct from array['20261201000100', '20261201000200', '20261201000300', '20261201000400', '20261201000500', '20261201000600', '20261201000610', '20261201000620', '20261201000630', '20261201000640', '20261201000700', '20261201000800', '20261201000810', '20261201000900', '20261201001000', '20261201001100', '20261201001110', '20261201001200', '20261201001210', '20261201001300', '20261201001400', '20261201001600', '20261201001610', '20261201001700', '20261201001710', '20261201001720', '20261201001730', '20261201001800', '20261201001810', '20261201001900', '20261201002000', '20261201002010', '20261201002020', '20261201002200', '20261201002210', '20261201002220', '20261201002230', '20261201002400', '20261201002500']::text[] then
    raise exception 'Unexpected migration history. This upgrade requires the exact 39-version baseline and applies once.';
  end if;
end
$bakery_upgrade$;

-- 20261201002600_bakery_staff_roles.sql
-- Explicit staff records override legacy grants. Existing admins retain their access.
create table bakery_private.staff_members (
  user_id uuid primary key references auth.users on delete restrict,
  role text not null check (role in ('owner', 'administrator', 'cashier', 'inventory')),
  active boolean not null,
  changed_by uuid references auth.users on delete set null,
  changed_at timestamptz not null default now()
);

create table bakery_private.staff_login_sessions (
  session_id uuid primary key,
  user_id uuid not null references auth.users on delete restrict,
  recorded_at timestamptz not null default now()
);

alter table bakery_private.staff_members enable row level security;
alter table bakery_private.staff_login_sessions enable row level security;
revoke all on bakery_private.staff_members, bakery_private.staff_login_sessions
  from public, anon, authenticated, service_role;

create function bakery_private.effective_staff_role(p_user uuid)
returns text language sql stable set search_path = '' as $$
  select case
    when s.user_id is not null then case when s.active then s.role end
    when exists (select 1 from public.roles r where r.user_id = p_user and r.role = 'admin')
      then 'administrator'
  end
  from (select p_user as user_id) actor
  left join bakery_private.staff_members s using (user_id);
$$;

create function bakery_private.active_staff_capabilities(p_role text)
returns text[] language sql immutable set search_path = '' as $$
  select case p_role
    when 'owner' then array[
      'counter', 'orders', 'returns', 'inventory', 'purchases', 'accounting',
      'reports', 'settings', 'staff_management', 'approvals'
    ]
    when 'administrator' then array[
      'counter', 'orders', 'returns', 'inventory', 'purchases', 'accounting',
      'reports', 'settings'
    ]
    when 'cashier' then array['counter', 'orders', 'returns']
    when 'inventory' then array['inventory', 'purchases']
    else array[]::text[]
  end;
$$;

create function public.staff_access()
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when r.role is not null then jsonb_build_object(
    'role', r.role, 'capabilities', bakery_private.active_staff_capabilities(r.role)
  ) end
  from (select bakery_private.effective_staff_role(auth.uid()) as role) r;
$$;

create function public.staff_can(p_capability text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(p_capability = any(
    bakery_private.active_staff_capabilities(bakery_private.effective_staff_role(auth.uid()))
  ), false);
$$;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(bakery_private.effective_staff_role(auth.uid()) in ('owner', 'administrator'), false);
$$;

create function bakery_private.require_staff(p_capability text)
returns uuid language plpgsql stable set search_path = '' as $$
begin
  if auth.uid() is null or not public.staff_can(p_capability) then
    raise exception 'You do not have permission for this staff operation.' using errcode = '42501';
  end if;
  return auth.uid();
end;
$$;

create function bakery_private.has_staff_identity(p_user uuid)
returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from bakery_private.staff_members where user_id = p_user)
    or exists (select 1 from public.roles where user_id = p_user and role = 'admin');
$$;

-- The initial owner is selected explicitly by a database operator after review.
-- The legacy administrator remains an administrator unless an owner changes it.
create function bakery_private.bootstrap_staff_owner(p_user uuid)
returns void language plpgsql set search_path = '' as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('bakery-staff-membership', 0));
  if exists (select 1 from bakery_private.staff_members where active and role = 'owner') then
    raise exception 'An owner is already active. Use the staff management screen.' using errcode = 'PT409';
  end if;
  if not exists (
    select 1 from public.roles where user_id = p_user and role = 'admin'
  ) then
    raise exception 'Choose the reviewed existing administrator account.' using errcode = '22023';
  end if;
  insert into bakery_private.staff_members(user_id, role, active)
  values (p_user, 'owner', true)
  on conflict (user_id) do update set role = 'owner', active = true, changed_at = now();
  perform bakery_private.audit('staff.owner_bootstrapped', p_user);
end;
$$;

create function public.list_staff_accounts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('staff_management');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', id, 'email', email, 'role', coalesce(s.role, 'administrator'),
      'active', coalesce(s.active, true), 'changed_at', s.changed_at
    ) order by lower(email), id)
    from auth.users u left join bakery_private.staff_members s on s.user_id = u.id
    where s.user_id is not null
      or exists (select 1 from public.roles r where r.user_id = u.id and r.role = 'admin')
  ), '[]'::jsonb);
end;
$$;

create function public.set_staff_account(p_email text, p_role text, p_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid;
  v_target uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('bakery-staff-membership', 0));
  v_actor := bakery_private.require_staff('staff_management');
  if p_role is null or p_role not in ('owner', 'administrator', 'cashier', 'inventory')
    or p_active is null or length(trim(coalesce(p_email, ''))) not between 3 and 254 then
    raise exception 'Choose an existing staff email, role and status.' using errcode = '22023';
  end if;
  select id into v_target from auth.users where lower(email) = lower(trim(p_email)) for update;
  if v_target is null then
    raise exception 'Create the staff sign-in account first.' using errcode = '22023';
  end if;
  if v_target = v_actor then
    raise exception 'You cannot change your own owner account.' using errcode = '42501';
  end if;
  insert into bakery_private.staff_members(user_id, role, active, changed_by)
    values (v_target, p_role, p_active, v_actor)
  on conflict (user_id) do update set role = excluded.role, active = excluded.active,
    changed_by = excluded.changed_by, changed_at = now();
  perform bakery_private.audit(
    'staff.access_changed', v_target, jsonb_build_object('role', p_role, 'active', p_active)
  );
  return v_target;
end;
$$;

create function public.record_staff_login()
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_role text := bakery_private.effective_staff_role(v_user);
  v_claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  v_session text := v_claims ->> 'session_id';
  v_password_at numeric;
begin
  if v_role is null or v_session is null
    or v_session !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
    return false;
  end if;
  select max((method ->> 'timestamp')::numeric) into v_password_at
    from jsonb_array_elements(case when jsonb_typeof(v_claims -> 'amr') = 'array'
      then v_claims -> 'amr' else '[]'::jsonb end) method
    where method ->> 'method' = 'password' and jsonb_typeof(method -> 'timestamp') = 'number';
  if v_password_at is null or v_password_at not between
    extract(epoch from statement_timestamp()) - 300 and extract(epoch from statement_timestamp()) then
    return false;
  end if;
  insert into bakery_private.staff_login_sessions(session_id, user_id)
    values (v_session::uuid, v_user) on conflict (session_id) do nothing;
  if found then
    perform bakery_private.audit('staff.password_sign_in', v_user, jsonb_build_object('role', v_role));
    return true;
  end if;
  return false;
end;
$$;

create function public.list_staff_activity(p_limit integer default 100)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('staff_management');
  if p_limit is null or p_limit not between 1 and 200 then
    raise exception 'Choose up to 200 activity records.' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'action', a.action, 'created_at', a.created_at, 'entity_id', a.entity_id,
      'actor_id', a.actor_id, 'actor_name', p.name
    ) order by a.created_at desc, a.id desc)
    from (
      select id, action, created_at, entity_id, actor_id from public.audit_logs
      where actor_id is not null or action = 'staff.owner_bootstrapped'
      order by created_at desc, id desc limit p_limit
    ) a left join public.profiles p on p.id = a.actor_id
  ), '[]'::jsonb);
end;
$$;

revoke all on function bakery_private.effective_staff_role(uuid),
  bakery_private.active_staff_capabilities(text), bakery_private.require_staff(text),
  bakery_private.has_staff_identity(uuid), bakery_private.bootstrap_staff_owner(uuid),
  public.staff_access(), public.staff_can(text), public.list_staff_accounts(),
  public.set_staff_account(text, text, boolean), public.record_staff_login(),
  public.list_staff_activity(integer)
from public, anon, authenticated, service_role;
grant execute on function public.staff_access(), public.staff_can(text), public.list_staff_accounts(),
  public.set_staff_account(text, text, boolean), public.record_staff_login(),
  public.list_staff_activity(integer) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002600', 'bakery_staff_roles', array[$bakery_migration_20261201002600$
-- Explicit staff records override legacy grants. Existing admins retain their access.
create table bakery_private.staff_members (
  user_id uuid primary key references auth.users on delete restrict,
  role text not null check (role in ('owner', 'administrator', 'cashier', 'inventory')),
  active boolean not null,
  changed_by uuid references auth.users on delete set null,
  changed_at timestamptz not null default now()
);

create table bakery_private.staff_login_sessions (
  session_id uuid primary key,
  user_id uuid not null references auth.users on delete restrict,
  recorded_at timestamptz not null default now()
);

alter table bakery_private.staff_members enable row level security;
alter table bakery_private.staff_login_sessions enable row level security;
revoke all on bakery_private.staff_members, bakery_private.staff_login_sessions
  from public, anon, authenticated, service_role;

create function bakery_private.effective_staff_role(p_user uuid)
returns text language sql stable set search_path = '' as $$
  select case
    when s.user_id is not null then case when s.active then s.role end
    when exists (select 1 from public.roles r where r.user_id = p_user and r.role = 'admin')
      then 'administrator'
  end
  from (select p_user as user_id) actor
  left join bakery_private.staff_members s using (user_id);
$$;

create function bakery_private.active_staff_capabilities(p_role text)
returns text[] language sql immutable set search_path = '' as $$
  select case p_role
    when 'owner' then array[
      'counter', 'orders', 'returns', 'inventory', 'purchases', 'accounting',
      'reports', 'settings', 'staff_management', 'approvals'
    ]
    when 'administrator' then array[
      'counter', 'orders', 'returns', 'inventory', 'purchases', 'accounting',
      'reports', 'settings'
    ]
    when 'cashier' then array['counter', 'orders', 'returns']
    when 'inventory' then array['inventory', 'purchases']
    else array[]::text[]
  end;
$$;

create function public.staff_access()
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when r.role is not null then jsonb_build_object(
    'role', r.role, 'capabilities', bakery_private.active_staff_capabilities(r.role)
  ) end
  from (select bakery_private.effective_staff_role(auth.uid()) as role) r;
$$;

create function public.staff_can(p_capability text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(p_capability = any(
    bakery_private.active_staff_capabilities(bakery_private.effective_staff_role(auth.uid()))
  ), false);
$$;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(bakery_private.effective_staff_role(auth.uid()) in ('owner', 'administrator'), false);
$$;

create function bakery_private.require_staff(p_capability text)
returns uuid language plpgsql stable set search_path = '' as $$
begin
  if auth.uid() is null or not public.staff_can(p_capability) then
    raise exception 'You do not have permission for this staff operation.' using errcode = '42501';
  end if;
  return auth.uid();
end;
$$;

create function bakery_private.has_staff_identity(p_user uuid)
returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from bakery_private.staff_members where user_id = p_user)
    or exists (select 1 from public.roles where user_id = p_user and role = 'admin');
$$;

-- The initial owner is selected explicitly by a database operator after review.
-- The legacy administrator remains an administrator unless an owner changes it.
create function bakery_private.bootstrap_staff_owner(p_user uuid)
returns void language plpgsql set search_path = '' as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('bakery-staff-membership', 0));
  if exists (select 1 from bakery_private.staff_members where active and role = 'owner') then
    raise exception 'An owner is already active. Use the staff management screen.' using errcode = 'PT409';
  end if;
  if not exists (
    select 1 from public.roles where user_id = p_user and role = 'admin'
  ) then
    raise exception 'Choose the reviewed existing administrator account.' using errcode = '22023';
  end if;
  insert into bakery_private.staff_members(user_id, role, active)
  values (p_user, 'owner', true)
  on conflict (user_id) do update set role = 'owner', active = true, changed_at = now();
  perform bakery_private.audit('staff.owner_bootstrapped', p_user);
end;
$$;

create function public.list_staff_accounts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('staff_management');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', id, 'email', email, 'role', coalesce(s.role, 'administrator'),
      'active', coalesce(s.active, true), 'changed_at', s.changed_at
    ) order by lower(email), id)
    from auth.users u left join bakery_private.staff_members s on s.user_id = u.id
    where s.user_id is not null
      or exists (select 1 from public.roles r where r.user_id = u.id and r.role = 'admin')
  ), '[]'::jsonb);
end;
$$;

create function public.set_staff_account(p_email text, p_role text, p_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid;
  v_target uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('bakery-staff-membership', 0));
  v_actor := bakery_private.require_staff('staff_management');
  if p_role is null or p_role not in ('owner', 'administrator', 'cashier', 'inventory')
    or p_active is null or length(trim(coalesce(p_email, ''))) not between 3 and 254 then
    raise exception 'Choose an existing staff email, role and status.' using errcode = '22023';
  end if;
  select id into v_target from auth.users where lower(email) = lower(trim(p_email)) for update;
  if v_target is null then
    raise exception 'Create the staff sign-in account first.' using errcode = '22023';
  end if;
  if v_target = v_actor then
    raise exception 'You cannot change your own owner account.' using errcode = '42501';
  end if;
  insert into bakery_private.staff_members(user_id, role, active, changed_by)
    values (v_target, p_role, p_active, v_actor)
  on conflict (user_id) do update set role = excluded.role, active = excluded.active,
    changed_by = excluded.changed_by, changed_at = now();
  perform bakery_private.audit(
    'staff.access_changed', v_target, jsonb_build_object('role', p_role, 'active', p_active)
  );
  return v_target;
end;
$$;

create function public.record_staff_login()
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_role text := bakery_private.effective_staff_role(v_user);
  v_claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  v_session text := v_claims ->> 'session_id';
  v_password_at numeric;
begin
  if v_role is null or v_session is null
    or v_session !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
    return false;
  end if;
  select max((method ->> 'timestamp')::numeric) into v_password_at
    from jsonb_array_elements(case when jsonb_typeof(v_claims -> 'amr') = 'array'
      then v_claims -> 'amr' else '[]'::jsonb end) method
    where method ->> 'method' = 'password' and jsonb_typeof(method -> 'timestamp') = 'number';
  if v_password_at is null or v_password_at not between
    extract(epoch from statement_timestamp()) - 300 and extract(epoch from statement_timestamp()) then
    return false;
  end if;
  insert into bakery_private.staff_login_sessions(session_id, user_id)
    values (v_session::uuid, v_user) on conflict (session_id) do nothing;
  if found then
    perform bakery_private.audit('staff.password_sign_in', v_user, jsonb_build_object('role', v_role));
    return true;
  end if;
  return false;
end;
$$;

create function public.list_staff_activity(p_limit integer default 100)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('staff_management');
  if p_limit is null or p_limit not between 1 and 200 then
    raise exception 'Choose up to 200 activity records.' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'action', a.action, 'created_at', a.created_at, 'entity_id', a.entity_id,
      'actor_id', a.actor_id, 'actor_name', p.name
    ) order by a.created_at desc, a.id desc)
    from (
      select id, action, created_at, entity_id, actor_id from public.audit_logs
      where actor_id is not null or action = 'staff.owner_bootstrapped'
      order by created_at desc, id desc limit p_limit
    ) a left join public.profiles p on p.id = a.actor_id
  ), '[]'::jsonb);
end;
$$;

revoke all on function bakery_private.effective_staff_role(uuid),
  bakery_private.active_staff_capabilities(text), bakery_private.require_staff(text),
  bakery_private.has_staff_identity(uuid), bakery_private.bootstrap_staff_owner(uuid),
  public.staff_access(), public.staff_can(text), public.list_staff_accounts(),
  public.set_staff_account(text, text, boolean), public.record_staff_login(),
  public.list_staff_activity(integer)
from public, anon, authenticated, service_role;
grant execute on function public.staff_access(), public.staff_can(text), public.list_staff_accounts(),
  public.set_staff_account(text, text, boolean), public.record_staff_login(),
  public.list_staff_activity(integer) to authenticated;
$bakery_migration_20261201002600$]::text[]);

-- 20261201002610_bakery_staff_legacy_access.sql
-- Upgrade only these reviewed call sites. Every other existing privileged
-- operation keeps its full administrator check and does not gain a grant.
do $$
declare
  endpoint record;
  definition text;
  original constant text := 'bakery_private.require_admin()';
begin
  for endpoint in
    select * from (values
      ('bakery_private.validate_growth_order_snapshot(jsonb,boolean,uuid)', 'counter'),
      ('bakery_private.place_growth_order_checkout(jsonb,uuid,boolean)', 'counter'),
      ('public.advanced_pos_status()', 'counter'),
      ('public.sync_offline_counter(uuid,uuid,jsonb,jsonb)', 'counter'),
      ('public.cancel_offline_counter(uuid,uuid)', 'counter'),
      ('public.place_retail_counter_order(uuid,jsonb,text,uuid,bigint)', 'counter'),
      ('public.get_counter_retail_sale(uuid)', 'counter'),
      ('public.get_counter_invoice(uuid)', 'counter'),
      ('public.retail_counter_features()', 'counter'),
      ('public.update_order(uuid,text)', 'orders'),
      ('public.mark_paid(uuid)', 'orders'),
      ('public.get_counter_item_returns(uuid)', 'returns'),
      ('public.preview_counter_item_return(uuid,jsonb)', 'returns'),
      ('public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)', 'returns'),
      ('public.get_counter_credit_note(uuid)', 'returns'),
      ('public.record_counter_return(uuid,text)', 'returns'),
      ('public.save_category(jsonb)', 'inventory'),
      ('public.save_product(jsonb)', 'inventory'),
      ('public.adjust_stock(uuid,integer,text,timestamp with time zone)', 'inventory'),
      ('public.list_inventory_movements(uuid)', 'inventory'),
      ('public.list_shop_inventory_batches(uuid)', 'inventory'),
      ('public.submit_shop_stock_count(uuid,uuid,integer,integer,text)', 'inventory'),
      ('public.list_shop_stock_counts(uuid)', 'inventory'),
      ('public.discard_shop_inventory(uuid,uuid,integer,text,text)', 'inventory'),
      ('public.preview_shop_products(jsonb)', 'inventory'),
      ('public.import_shop_products(jsonb)', 'inventory'),
      ('public.import_shop_opening_stock(uuid,jsonb,boolean)', 'inventory'),
      ('public.list_shop_suppliers()', 'purchases'),
      ('public.list_shop_purchases()', 'purchases'),
      ('public.list_shop_purchase_orders()', 'purchases'),
      ('public.create_shop_purchase_order(jsonb)', 'purchases'),
      ('public.receive_shop_purchase(jsonb)', 'purchases'),
      ('public.receive_shop_purchase_order(uuid,jsonb)', 'purchases'),
      ('public.receive_shop_purchase_shipment(uuid,jsonb)', 'purchases'),
      ('bakery_private.receive_shop_purchase_internal(jsonb)', 'purchases')
    ) policy(signature, capability)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if length(definition) - length(replace(definition, original, '')) <> length(original) then
      raise exception 'Unexpected authorization guard in %', endpoint.signature;
    end if;
    execute replace(definition, original, format('bakery_private.require_staff(%L)', endpoint.capability));
  end loop;
end
$$;

-- The full report still shows saved cost. Narrow role responses never inherit
-- it through an old counter RPC that requests the original staff projection.
do $$
declare
  definition text := pg_get_functiondef('bakery_private.order_data(public.orders,boolean)'::regprocedure);
  original constant text := 'case when p_show_cost then line.unit_cost else 0 end';
begin
  if strpos(definition, original) = 0 then
    raise exception 'Expected order cost projection was not found';
  end if;
  execute replace(definition, original,
    'case when p_show_cost and public.is_admin() then line.unit_cost else 0 end');
end
$$;

do $$
declare
  definition text := pg_get_functiondef('public.list_products(boolean)'::regprocedure);
  original constant text := 'public.is_admin() as admin';
begin
  if strpos(definition, original) = 0 then
    raise exception 'Expected inventory catalogue projection was not found';
  end if;
  execute replace(definition, original, 'public.staff_can(''inventory'') as admin');
end
$$;

create or replace function public.list_orders(p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_full boolean := public.is_admin();
begin
  if v_user is null then
    raise exception 'Sign in to view orders.' using errcode = '42501';
  end if;
  if not coalesce(p_all, false) then
    return coalesce((
      select jsonb_agg(bakery_private.order_data(o, false) order by o.created_at desc, o.id)
      from public.orders o where o.user_id = v_user
    ), '[]'::jsonb);
  end if;

  perform bakery_private.require_staff('orders');
  return coalesce((
    select jsonb_agg(
      case
        when v_full then bakery_private.order_data(o, true)
        else bakery_private.order_data(o, false)
          || jsonb_build_object('customer',
               case when o.fulfillment = 'counter' then 'Counter sale'
                    when o.status in ('delivered','cancelled','refunded') then ''
                    when strpos(o.customer, '@') > 0 then 'Customer'
                    else left(split_part(trim(o.customer), ' ', 1), 48) end,
               'address', '', 'phone', '', 'instructions', '',
               'rider', '', 'courier_reference', '')
      end order by o.created_at desc, o.id)
    from public.orders o
    where v_full or o.fulfillment <> 'counter' or o.created_by = v_user
  ), '[]'::jsonb);
end;
$$;

-- Product photos are managed by inventory accounts. Direct order and profile
-- policies remain full-admin-only so the scoped list above cannot be bypassed.
alter policy product_images_staff_select on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_insert on storage.objects
  with check (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_update on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')))
  with check (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_delete on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')));

-- Inventory purchase lists include invoice/receipt amounts needed to receive
-- a shipment. Supplier balances, customer finances and reports remain closed.
-- Account tender on the counter uses an audited, exact lookup for limited roles.
create or replace function public.counter_retail_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  return jsonb_build_object('units', coalesce((
    select jsonb_agg(to_jsonb(u) order by u.product_id, u.label, u.id)
    from bakery_private.counter_units u
  ), '[]'::jsonb), 'accounts', coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
      'email', u.email, 'limit', a.credit_limit,
      'udhar_balance', bakery_private.retail_account_balance(a.id, false),
      'store_credit', bakery_private.retail_account_balance(a.id, true))
      order by lower(coalesce(nullif(p.name, ''), u.email)), a.id)
    from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
    left join public.profiles p on p.id = a.user_id
    where public.staff_can('accounting')
  ), '[]'::jsonb));
end;
$$;

create function public.lookup_counter_customer(p_email text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_account jsonb;
begin
  perform bakery_private.require_staff('counter');
  if not bakery_private.flag('retail_counter')
    or length(trim(coalesce(p_email, ''))) not between 3 and 254 then
    return null;
  end if;
  select jsonb_build_object(
    'id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
    'email', u.email, 'limit', a.credit_limit,
    'udhar_balance', bakery_private.retail_account_balance(a.id, false),
    'store_credit', bakery_private.retail_account_balance(a.id, true)
  ) into v_account
  from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
  left join public.profiles p on p.id = a.user_id
  where lower(u.email) = lower(trim(p_email))
    and not bakery_private.has_staff_identity(u.id)
    and (a.credit_limit > 0 or bakery_private.retail_account_balance(a.id, true) > 0);
  if v_account is not null then
    perform bakery_private.audit('counter.account_looked_up', (v_account ->> 'id')::uuid);
  end if;
  return v_account;
end;
$$;
revoke all on function public.lookup_counter_customer(text) from public, anon, authenticated, service_role;
grant execute on function public.lookup_counter_customer(text) to authenticated;

-- Do not let one client delete an active or disabled staff identity through
-- the customer account flow. Also exclude staff from approval as new debtors.
do $$
declare
  definition text;
  signature text;
begin
  foreach signature in array array['public.customer_account_deletion_available()', 'public.delete_customer_account(uuid)'] loop
    definition := pg_get_functiondef(signature::regprocedure);
    if strpos(definition, 'public.is_admin()') = 0 then
      raise exception 'Expected staff identity guard was not found in %', signature;
    end if;
    execute replace(definition, 'public.is_admin()', 'bakery_private.has_staff_identity(auth.uid())');
  end loop;
  definition := pg_get_functiondef('public.approve_shop_credit(text,bigint)'::regprocedure);
  if strpos(definition, 'exists (select 1 from public.roles where user_id = v_user and role = ''admin'')') = 0 then
    raise exception 'Expected debtor role guard was not found';
  end if;
  execute replace(definition, 'exists (select 1 from public.roles where user_id = v_user and role = ''admin'')',
    'bakery_private.has_staff_identity(v_user)');

  definition := pg_get_functiondef(
    'public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)'::regprocedure
  );
  if strpos(definition, 'if not bakery_private.flag(''retail_counter'') then') = 0 then
    raise exception 'Expected counter return validation was not found';
  end if;
  execute replace(definition, 'if not bakery_private.flag(''retail_counter'') then',
    'if p_store_credit_account is not null then
    perform bakery_private.require_staff(''accounting'');
  end if;
  if not bakery_private.flag(''retail_counter'') then');
end
$$;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002610', 'bakery_staff_legacy_access', array[$bakery_migration_20261201002610$
-- Upgrade only these reviewed call sites. Every other existing privileged
-- operation keeps its full administrator check and does not gain a grant.
do $$
declare
  endpoint record;
  definition text;
  original constant text := 'bakery_private.require_admin()';
begin
  for endpoint in
    select * from (values
      ('bakery_private.validate_growth_order_snapshot(jsonb,boolean,uuid)', 'counter'),
      ('bakery_private.place_growth_order_checkout(jsonb,uuid,boolean)', 'counter'),
      ('public.advanced_pos_status()', 'counter'),
      ('public.sync_offline_counter(uuid,uuid,jsonb,jsonb)', 'counter'),
      ('public.cancel_offline_counter(uuid,uuid)', 'counter'),
      ('public.place_retail_counter_order(uuid,jsonb,text,uuid,bigint)', 'counter'),
      ('public.get_counter_retail_sale(uuid)', 'counter'),
      ('public.get_counter_invoice(uuid)', 'counter'),
      ('public.retail_counter_features()', 'counter'),
      ('public.update_order(uuid,text)', 'orders'),
      ('public.mark_paid(uuid)', 'orders'),
      ('public.get_counter_item_returns(uuid)', 'returns'),
      ('public.preview_counter_item_return(uuid,jsonb)', 'returns'),
      ('public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)', 'returns'),
      ('public.get_counter_credit_note(uuid)', 'returns'),
      ('public.record_counter_return(uuid,text)', 'returns'),
      ('public.save_category(jsonb)', 'inventory'),
      ('public.save_product(jsonb)', 'inventory'),
      ('public.adjust_stock(uuid,integer,text,timestamp with time zone)', 'inventory'),
      ('public.list_inventory_movements(uuid)', 'inventory'),
      ('public.list_shop_inventory_batches(uuid)', 'inventory'),
      ('public.submit_shop_stock_count(uuid,uuid,integer,integer,text)', 'inventory'),
      ('public.list_shop_stock_counts(uuid)', 'inventory'),
      ('public.discard_shop_inventory(uuid,uuid,integer,text,text)', 'inventory'),
      ('public.preview_shop_products(jsonb)', 'inventory'),
      ('public.import_shop_products(jsonb)', 'inventory'),
      ('public.import_shop_opening_stock(uuid,jsonb,boolean)', 'inventory'),
      ('public.list_shop_suppliers()', 'purchases'),
      ('public.list_shop_purchases()', 'purchases'),
      ('public.list_shop_purchase_orders()', 'purchases'),
      ('public.create_shop_purchase_order(jsonb)', 'purchases'),
      ('public.receive_shop_purchase(jsonb)', 'purchases'),
      ('public.receive_shop_purchase_order(uuid,jsonb)', 'purchases'),
      ('public.receive_shop_purchase_shipment(uuid,jsonb)', 'purchases'),
      ('bakery_private.receive_shop_purchase_internal(jsonb)', 'purchases')
    ) policy(signature, capability)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if length(definition) - length(replace(definition, original, '')) <> length(original) then
      raise exception 'Unexpected authorization guard in %', endpoint.signature;
    end if;
    execute replace(definition, original, format('bakery_private.require_staff(%L)', endpoint.capability));
  end loop;
end
$$;

-- The full report still shows saved cost. Narrow role responses never inherit
-- it through an old counter RPC that requests the original staff projection.
do $$
declare
  definition text := pg_get_functiondef('bakery_private.order_data(public.orders,boolean)'::regprocedure);
  original constant text := 'case when p_show_cost then line.unit_cost else 0 end';
begin
  if strpos(definition, original) = 0 then
    raise exception 'Expected order cost projection was not found';
  end if;
  execute replace(definition, original,
    'case when p_show_cost and public.is_admin() then line.unit_cost else 0 end');
end
$$;

do $$
declare
  definition text := pg_get_functiondef('public.list_products(boolean)'::regprocedure);
  original constant text := 'public.is_admin() as admin';
begin
  if strpos(definition, original) = 0 then
    raise exception 'Expected inventory catalogue projection was not found';
  end if;
  execute replace(definition, original, 'public.staff_can(''inventory'') as admin');
end
$$;

create or replace function public.list_orders(p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_full boolean := public.is_admin();
begin
  if v_user is null then
    raise exception 'Sign in to view orders.' using errcode = '42501';
  end if;
  if not coalesce(p_all, false) then
    return coalesce((
      select jsonb_agg(bakery_private.order_data(o, false) order by o.created_at desc, o.id)
      from public.orders o where o.user_id = v_user
    ), '[]'::jsonb);
  end if;

  perform bakery_private.require_staff('orders');
  return coalesce((
    select jsonb_agg(
      case
        when v_full then bakery_private.order_data(o, true)
        else bakery_private.order_data(o, false)
          || jsonb_build_object('customer',
               case when o.fulfillment = 'counter' then 'Counter sale'
                    when o.status in ('delivered','cancelled','refunded') then ''
                    when strpos(o.customer, '@') > 0 then 'Customer'
                    else left(split_part(trim(o.customer), ' ', 1), 48) end,
               'address', '', 'phone', '', 'instructions', '',
               'rider', '', 'courier_reference', '')
      end order by o.created_at desc, o.id)
    from public.orders o
    where v_full or o.fulfillment <> 'counter' or o.created_by = v_user
  ), '[]'::jsonb);
end;
$$;

-- Product photos are managed by inventory accounts. Direct order and profile
-- policies remain full-admin-only so the scoped list above cannot be bypassed.
alter policy product_images_staff_select on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_insert on storage.objects
  with check (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_update on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')))
  with check (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_delete on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')));

-- Inventory purchase lists include invoice/receipt amounts needed to receive
-- a shipment. Supplier balances, customer finances and reports remain closed.
-- Account tender on the counter uses an audited, exact lookup for limited roles.
create or replace function public.counter_retail_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  return jsonb_build_object('units', coalesce((
    select jsonb_agg(to_jsonb(u) order by u.product_id, u.label, u.id)
    from bakery_private.counter_units u
  ), '[]'::jsonb), 'accounts', coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
      'email', u.email, 'limit', a.credit_limit,
      'udhar_balance', bakery_private.retail_account_balance(a.id, false),
      'store_credit', bakery_private.retail_account_balance(a.id, true))
      order by lower(coalesce(nullif(p.name, ''), u.email)), a.id)
    from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
    left join public.profiles p on p.id = a.user_id
    where public.staff_can('accounting')
  ), '[]'::jsonb));
end;
$$;

create function public.lookup_counter_customer(p_email text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_account jsonb;
begin
  perform bakery_private.require_staff('counter');
  if not bakery_private.flag('retail_counter')
    or length(trim(coalesce(p_email, ''))) not between 3 and 254 then
    return null;
  end if;
  select jsonb_build_object(
    'id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
    'email', u.email, 'limit', a.credit_limit,
    'udhar_balance', bakery_private.retail_account_balance(a.id, false),
    'store_credit', bakery_private.retail_account_balance(a.id, true)
  ) into v_account
  from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
  left join public.profiles p on p.id = a.user_id
  where lower(u.email) = lower(trim(p_email))
    and not bakery_private.has_staff_identity(u.id)
    and (a.credit_limit > 0 or bakery_private.retail_account_balance(a.id, true) > 0);
  if v_account is not null then
    perform bakery_private.audit('counter.account_looked_up', (v_account ->> 'id')::uuid);
  end if;
  return v_account;
end;
$$;
revoke all on function public.lookup_counter_customer(text) from public, anon, authenticated, service_role;
grant execute on function public.lookup_counter_customer(text) to authenticated;

-- Do not let one client delete an active or disabled staff identity through
-- the customer account flow. Also exclude staff from approval as new debtors.
do $$
declare
  definition text;
  signature text;
begin
  foreach signature in array array['public.customer_account_deletion_available()', 'public.delete_customer_account(uuid)'] loop
    definition := pg_get_functiondef(signature::regprocedure);
    if strpos(definition, 'public.is_admin()') = 0 then
      raise exception 'Expected staff identity guard was not found in %', signature;
    end if;
    execute replace(definition, 'public.is_admin()', 'bakery_private.has_staff_identity(auth.uid())');
  end loop;
  definition := pg_get_functiondef('public.approve_shop_credit(text,bigint)'::regprocedure);
  if strpos(definition, 'exists (select 1 from public.roles where user_id = v_user and role = ''admin'')') = 0 then
    raise exception 'Expected debtor role guard was not found';
  end if;
  execute replace(definition, 'exists (select 1 from public.roles where user_id = v_user and role = ''admin'')',
    'bakery_private.has_staff_identity(v_user)');

  definition := pg_get_functiondef(
    'public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)'::regprocedure
  );
  if strpos(definition, 'if not bakery_private.flag(''retail_counter'') then') = 0 then
    raise exception 'Expected counter return validation was not found';
  end if;
  execute replace(definition, 'if not bakery_private.flag(''retail_counter'') then',
    'if p_store_credit_account is not null then
    perform bakery_private.require_staff(''accounting'');
  end if;
  if not bakery_private.flag(''retail_counter'') then');
end
$$;
$bakery_migration_20261201002610$]::text[]);

-- 20261201002620_bakery_cashier_order_scope.sql
-- A counter reference supplied by a client cannot widen the cashier's scope.
-- Only the cashier's own counter records are accessible. A cashier may manage
-- customer orders through the limited order projection without raw contact data.
create function bakery_private.require_cashier_order_scope(
  p_order uuid, p_receipt_only boolean default true
)
returns void language plpgsql stable set search_path = '' as $$
begin
  if bakery_private.effective_staff_role(auth.uid()) = 'cashier' and not exists (
    select 1 from public.orders o where o.id = p_order and (
      (o.fulfillment = 'counter' and o.created_by = auth.uid())
      or (not p_receipt_only and o.fulfillment <> 'counter')
    )
  ) then
    raise exception 'That receipt is outside your cashier account.' using errcode = '42501';
  end if;
end;
$$;
revoke all on function bakery_private.require_cashier_order_scope(uuid, boolean)
from public, anon, authenticated, service_role;

do $$
declare
  endpoint record;
  definition text;
  scoped text;
begin
  for endpoint in select * from (values
    ('public.get_counter_invoice(uuid)', 'counter', 'p_order'),
    ('public.get_counter_retail_sale(uuid)', 'counter', 'p_order'),
    ('public.get_counter_item_returns(uuid)', 'returns', 'p_order_id'),
    ('public.preview_counter_item_return(uuid,jsonb)', 'returns', 'p_order_id'),
    ('public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)', 'returns', 'p_order_id'),
    ('public.get_counter_credit_note(uuid)', 'returns', 'p_order_id'),
    ('public.record_counter_return(uuid,text)', 'returns', 'p_order_id'),
    ('public.update_order(uuid,text)', 'orders', 'p_id, false'),
    ('public.mark_paid(uuid)', 'orders', 'p_id, false')
  ) scope(signature, capability, parameters)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if strpos(definition, format('bakery_private.require_staff(%L)', endpoint.capability)) = 0 then
      raise exception 'Expected staff capability is missing from %', endpoint.signature;
    end if;
    -- Insert once at the start of the executable body, before any retry can
    -- return a receipt. Existing definitions may have CRLF, indentation, or
    -- uppercase BEGIN after being installed through a SQL editor.
    scoped := regexp_replace(definition, E'^([ \t]*begin)\\M',
      E'\\1\n  ' || format('perform bakery_private.require_cashier_order_scope(%s);', endpoint.parameters),
      'in');
    if scoped = definition then
      raise exception 'Expected cashier scope insertion point was not found in %', endpoint.signature;
    end if;
    execute scoped;
  end loop;
end
$$;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002620', 'bakery_cashier_order_scope', array[$bakery_migration_20261201002620$
-- A counter reference supplied by a client cannot widen the cashier's scope.
-- Only the cashier's own counter records are accessible. A cashier may manage
-- customer orders through the limited order projection without raw contact data.
create function bakery_private.require_cashier_order_scope(
  p_order uuid, p_receipt_only boolean default true
)
returns void language plpgsql stable set search_path = '' as $$
begin
  if bakery_private.effective_staff_role(auth.uid()) = 'cashier' and not exists (
    select 1 from public.orders o where o.id = p_order and (
      (o.fulfillment = 'counter' and o.created_by = auth.uid())
      or (not p_receipt_only and o.fulfillment <> 'counter')
    )
  ) then
    raise exception 'That receipt is outside your cashier account.' using errcode = '42501';
  end if;
end;
$$;
revoke all on function bakery_private.require_cashier_order_scope(uuid, boolean)
from public, anon, authenticated, service_role;

do $$
declare
  endpoint record;
  definition text;
  scoped text;
begin
  for endpoint in select * from (values
    ('public.get_counter_invoice(uuid)', 'counter', 'p_order'),
    ('public.get_counter_retail_sale(uuid)', 'counter', 'p_order'),
    ('public.get_counter_item_returns(uuid)', 'returns', 'p_order_id'),
    ('public.preview_counter_item_return(uuid,jsonb)', 'returns', 'p_order_id'),
    ('public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)', 'returns', 'p_order_id'),
    ('public.get_counter_credit_note(uuid)', 'returns', 'p_order_id'),
    ('public.record_counter_return(uuid,text)', 'returns', 'p_order_id'),
    ('public.update_order(uuid,text)', 'orders', 'p_id, false'),
    ('public.mark_paid(uuid)', 'orders', 'p_id, false')
  ) scope(signature, capability, parameters)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if strpos(definition, format('bakery_private.require_staff(%L)', endpoint.capability)) = 0 then
      raise exception 'Expected staff capability is missing from %', endpoint.signature;
    end if;
    -- Insert once at the start of the executable body, before any retry can
    -- return a receipt. Existing definitions may have CRLF, indentation, or
    -- uppercase BEGIN after being installed through a SQL editor.
    scoped := regexp_replace(definition, E'^([ \t]*begin)\\M',
      E'\\1\n  ' || format('perform bakery_private.require_cashier_order_scope(%s);', endpoint.parameters),
      'in');
    if scoped = definition then
      raise exception 'Expected cashier scope insertion point was not found in %', endpoint.signature;
    end if;
    execute scoped;
  end loop;
end
$$;
$bakery_migration_20261201002620$]::text[]);

-- 20261201002700_bakery_staff_approvals.sql
-- Thresholds start unconfigured. An owner chooses store policy before approvals apply.
create table bakery_private.staff_approval_thresholds (
  kind text primary key check (kind in ('refund', 'stock', 'credit_limit', 'discount', 'discount_percent')),
  threshold bigint not null check (threshold >= 0)
);

create table bakery_private.staff_approval_requests (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('refund', 'stock', 'credit_limit', 'discount', 'discount_percent')),
  payload jsonb not null,
  reason text not null,
  requester uuid not null references auth.users on delete restrict,
  requested_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'used')),
  decided_by uuid references auth.users on delete restrict,
  decided_at timestamptz,
  used_at timestamptz
);
create index staff_approval_actor_status_idx
  on bakery_private.staff_approval_requests(requester, status, expires_at);

alter table bakery_private.staff_approval_thresholds enable row level security;
alter table bakery_private.staff_approval_requests enable row level security;
revoke all on bakery_private.staff_approval_thresholds, bakery_private.staff_approval_requests
  from public, anon, authenticated, service_role;

create function bakery_private.staff_approval_capability(p_kind text)
returns text language sql immutable set search_path = '' as $$
  select case p_kind
    when 'refund' then 'returns'
    when 'stock' then 'inventory'
    when 'credit_limit' then 'accounting'
    when 'discount' then 'settings'
    when 'discount_percent' then 'settings'
  end;
$$;

create function public.save_staff_approval_threshold(p_kind text, p_threshold bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('approvals');
  if bakery_private.staff_approval_capability(p_kind) is null
    or (p_threshold is not null and (
      p_threshold < 0 or p_threshold > case p_kind
        when 'stock' then 1000000 when 'discount_percent' then 10 else 1000000000 end
    )) then
    raise exception 'Enter a valid threshold or leave it empty.' using errcode = '22023';
  end if;
  if p_threshold is null then
    delete from bakery_private.staff_approval_thresholds where kind = p_kind;
  else
    insert into bakery_private.staff_approval_thresholds(kind, threshold)
      values (p_kind, p_threshold)
    on conflict (kind) do update set threshold = excluded.threshold;
  end if;
  perform bakery_private.audit('staff.approval_threshold_saved', null,
    jsonb_build_object('kind', p_kind, 'threshold', p_threshold));
end;
$$;

create function public.get_staff_approvals()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_owner boolean := public.staff_can('approvals');
begin
  if v_actor is null or bakery_private.effective_staff_role(v_actor) is null then
    raise exception 'Staff access is required.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'can_review', v_owner,
    'thresholds', coalesce((
      select jsonb_object_agg(kind, threshold) from bakery_private.staff_approval_thresholds
    ), '{}'::jsonb),
    'requests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id, 'kind', a.kind, 'payload', a.payload, 'reason', a.reason,
        'status', case when a.status in ('pending','approved') and a.expires_at <= now()
          then 'expired' else a.status end,
        'requested_at', a.requested_at, 'requester', a.requester,
        'requester_name', p.name, 'is_mine', a.requester = v_actor
      ) order by a.requested_at desc, a.id)
      from (
        select * from bakery_private.staff_approval_requests
        where v_owner or requester = v_actor
        order by requested_at desc, id limit 100
      ) a left join public.profiles p on p.id = a.requester
    ), '[]'::jsonb)
  );
end;
$$;

create function public.request_staff_approval(p_kind text, p_payload jsonb, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_staff(bakery_private.staff_approval_capability(p_kind));
  v_id uuid;
begin
  if not exists (select 1 from bakery_private.staff_approval_thresholds where kind = p_kind)
    or jsonb_typeof(p_payload) is distinct from 'object'
    or octet_length(p_payload::text) not between 3 and 12000
    or length(trim(coalesce(p_reason, ''))) not between 1 and 200 then
    raise exception 'Provide an approval action and a brief reason.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-approval-request:' || v_actor::text, 0));
  select id into v_id from bakery_private.staff_approval_requests
  where requester = v_actor and kind = p_kind and payload = p_payload
    and status in ('pending','approved') and expires_at > now()
  order by requested_at desc limit 1;
  if v_id is not null then return v_id; end if;
  if (select count(*) from bakery_private.staff_approval_requests where requester = v_actor
    and expires_at > now()) >= 30 then
    raise exception 'Wait before submitting another approval request.' using errcode = 'PT429';
  end if;
  insert into bakery_private.staff_approval_requests(kind, payload, reason, requester)
    values (p_kind, p_payload, trim(p_reason), v_actor) returning id into v_id;
  perform bakery_private.audit('staff.approval_requested', v_id, jsonb_build_object('kind', p_kind));
  return v_id;
end;
$$;

create function public.resolve_staff_approval(p_id uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_staff('approvals');
  v_request bakery_private.staff_approval_requests;
begin
  if p_approve is null then
    raise exception 'Choose an approval decision.' using errcode = '22023';
  end if;
  select * into v_request from bakery_private.staff_approval_requests where id = p_id for update;
  if not found or v_request.status <> 'pending' or v_request.expires_at <= now() then
    raise exception 'This approval is unavailable.' using errcode = 'PT409';
  end if;
  if v_request.requester = v_actor then
    raise exception 'Another owner must review this request.' using errcode = '42501';
  end if;
  if p_approve and not (bakery_private.staff_approval_capability(v_request.kind) = any(
    bakery_private.active_staff_capabilities(bakery_private.effective_staff_role(v_request.requester))
  )) then
    raise exception 'The requester no longer has this staff permission.' using errcode = '42501';
  end if;
  update bakery_private.staff_approval_requests set status = case when p_approve then 'approved' else 'rejected' end,
    decided_by = v_actor, decided_at = now() where id = p_id;
  perform bakery_private.audit('staff.approval_decided', p_id, jsonb_build_object('approved', p_approve));
end;
$$;

create function bakery_private.require_staff_approval(p_kind text, p_value bigint, p_payload jsonb)
returns void language plpgsql set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_threshold bigint;
  v_id uuid;
begin
  select threshold into v_threshold from bakery_private.staff_approval_thresholds where kind = p_kind;
  if v_threshold is null or p_value is null or p_value <= v_threshold or v_actor is null then
    return;
  end if;
  if public.staff_can('approvals') then
    perform bakery_private.audit('staff.owner_sensitive_operation', null,
      jsonb_build_object('kind', p_kind, 'value', p_value));
    return;
  end if;
  select id into v_id from bakery_private.staff_approval_requests
  where requester = v_actor and kind = p_kind and payload = p_payload
    and expires_at > now() and status = 'approved'
  order by decided_at, id limit 1 for update;
  if v_id is null then
    raise exception 'This operation needs owner approval.' using errcode = 'PT428',
      detail = jsonb_build_object('kind', p_kind, 'payload', p_payload, 'value', p_value)::text;
  end if;
  update bakery_private.staff_approval_requests set status = 'used', used_at = now() where id = v_id;
  perform bakery_private.audit('staff.approval_used', v_id, jsonb_build_object('kind', p_kind));
end;
$$;

create function bakery_private.guard_staff_manual_refund()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_payment public.payments;
begin
  select * into strict v_payment from public.payments where id = new.payment_id;
  if v_payment.provider = 'manual' then
    perform bakery_private.require_staff_approval('refund', new.amount,
      jsonb_build_object('source', 'manual', 'order_id', v_payment.order_id, 'amount', new.amount));
  end if;
  return new;
end;
$$;
create trigger staff_approval_manual_refund before insert on public.refunds
for each row execute function bakery_private.guard_staff_manual_refund();

create function bakery_private.guard_staff_item_return()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_prior bigint;
begin
  -- The established return RPC already locks the original order before inserting.
  select coalesce(sum(amount), 0) into v_prior from bakery_private.counter_item_returns
  where order_id = new.order_id;
  perform bakery_private.require_staff_approval('refund', v_prior + new.amount,
    jsonb_build_object('source', 'counter_items', 'order_id', new.order_id,
      'amount', new.amount, 'request', new.request));
  return new;
end;
$$;
create trigger staff_approval_item_return before insert on bakery_private.counter_item_returns
for each row execute function bakery_private.guard_staff_item_return();

create function bakery_private.guard_staff_gateway_refund()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_payment public.payments;
begin
  -- A replay of an already authorized job does not consume another approval.
  if exists (select 1 from bakery_private.razorpay_refund_jobs where payment_id = new.payment_id) then
    return new;
  end if;
  select * into strict v_payment from public.payments where id = new.payment_id;
  perform bakery_private.require_staff_approval('refund', v_payment.amount,
    jsonb_build_object('source', 'gateway', 'order_id', v_payment.order_id, 'amount', v_payment.amount));
  return new;
end;
$$;
create trigger staff_approval_gateway_refund before insert on bakery_private.razorpay_refund_jobs
for each row execute function bakery_private.guard_staff_gateway_refund();

create function bakery_private.guard_staff_credit_limit()
returns trigger language plpgsql set search_path = '' as $$
begin
  perform bakery_private.require_staff_approval('credit_limit', abs(new.credit_limit - old.credit_limit),
    jsonb_build_object('customer_id', new.user_id, 'previous', old.credit_limit, 'limit', new.credit_limit));
  return new;
end;
$$;
create trigger staff_approval_credit_limit before update of credit_limit on bakery_private.shop_credit_accounts
for each row when (old.credit_limit is distinct from new.credit_limit)
execute function bakery_private.guard_staff_credit_limit();

-- Bind approvals to the original typed operation. Locking, current-state price
-- checks and retry behavior stay in the reviewed legacy routines.
do $$
declare
  endpoint record;
  definition text;
begin
  for endpoint in select * from (values
    ('public.adjust_stock(uuid,integer,text,timestamp with time zone)',
      'perform 1 from public.products where id = p_product_id for update;',
      'perform bakery_private.require_staff_approval(''stock'', abs(p_delta::bigint), jsonb_build_object(
        ''source'', ''manual'', ''product_id'', p_product_id, ''delta'', p_delta,
        ''reason'', trim(p_reason), ''expires_at'', p_expires_at));'),
    ('public.discard_shop_inventory(uuid,uuid,integer,text,text)',
      'select * into v_batch from public.inventory_batches where id = p_batch_id for update;',
      'perform bakery_private.require_staff_approval(''stock'', p_quantity, jsonb_build_object(
        ''source'', ''discard'', ''batch_id'', p_batch_id, ''quantity'', p_quantity,
        ''reason'', p_reason, ''note'', v_note));'),
    ('public.review_shop_stock_count(uuid,text)',
      '-- Match checkout''s product-before-batch lock order and reject a stale physical snapshot.',
      'perform bakery_private.require_staff_approval(''stock'', abs(v_count.counted::bigint-v_count.expected),
        jsonb_build_object(''source'', ''count'', ''count_id'', p_id,
          ''expected'', v_count.expected, ''counted'', v_count.counted));'),
    ('public.save_growth_coupon(jsonb)',
      'insert into public.coupons (code, minimum, amount, active, starts_at, ends_at, global_limit, per_user_limit)',
      'if coalesce((p_coupon ->> ''active'')::boolean, true) then
    perform bakery_private.require_staff_approval(''discount'', (p_coupon ->> ''amount'')::bigint,
      jsonb_build_object(''coupon'', p_coupon));
  end if;'),
    ('public.save_growth_membership_benefits(uuid,text,text,boolean,integer)',
      'v_id := public.save_growth_membership(p_id, p_title, p_details, p_active);',
      'if p_active then
    perform bakery_private.require_staff_approval(''discount_percent'', p_discount_percent,
      jsonb_build_object(''program_id'', p_id, ''title'', p_title, ''details'', p_details,
        ''active'', p_active, ''percent'', p_discount_percent));
  end if;')
  ) hooks(signature, anchor, statement)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if length(definition) - length(replace(definition, endpoint.anchor, '')) <> length(endpoint.anchor) then
      raise exception 'Unexpected staff approval insertion point in %', endpoint.signature;
    end if;
    execute replace(definition, endpoint.anchor, endpoint.statement || E'\n  ' || endpoint.anchor);
  end loop;
end
$$;

revoke all on function bakery_private.staff_approval_capability(text),
  bakery_private.require_staff_approval(text, bigint, jsonb), bakery_private.guard_staff_manual_refund(),
  bakery_private.guard_staff_item_return(), bakery_private.guard_staff_gateway_refund(), bakery_private.guard_staff_credit_limit(),
  public.save_staff_approval_threshold(text,bigint), public.get_staff_approvals(),
  public.request_staff_approval(text,jsonb,text), public.resolve_staff_approval(uuid,boolean)
from public, anon, authenticated, service_role;
grant execute on function public.save_staff_approval_threshold(text,bigint), public.get_staff_approvals(),
  public.request_staff_approval(text,jsonb,text), public.resolve_staff_approval(uuid,boolean) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002700', 'bakery_staff_approvals', array[$bakery_migration_20261201002700$
-- Thresholds start unconfigured. An owner chooses store policy before approvals apply.
create table bakery_private.staff_approval_thresholds (
  kind text primary key check (kind in ('refund', 'stock', 'credit_limit', 'discount', 'discount_percent')),
  threshold bigint not null check (threshold >= 0)
);

create table bakery_private.staff_approval_requests (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('refund', 'stock', 'credit_limit', 'discount', 'discount_percent')),
  payload jsonb not null,
  reason text not null,
  requester uuid not null references auth.users on delete restrict,
  requested_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'used')),
  decided_by uuid references auth.users on delete restrict,
  decided_at timestamptz,
  used_at timestamptz
);
create index staff_approval_actor_status_idx
  on bakery_private.staff_approval_requests(requester, status, expires_at);

alter table bakery_private.staff_approval_thresholds enable row level security;
alter table bakery_private.staff_approval_requests enable row level security;
revoke all on bakery_private.staff_approval_thresholds, bakery_private.staff_approval_requests
  from public, anon, authenticated, service_role;

create function bakery_private.staff_approval_capability(p_kind text)
returns text language sql immutable set search_path = '' as $$
  select case p_kind
    when 'refund' then 'returns'
    when 'stock' then 'inventory'
    when 'credit_limit' then 'accounting'
    when 'discount' then 'settings'
    when 'discount_percent' then 'settings'
  end;
$$;

create function public.save_staff_approval_threshold(p_kind text, p_threshold bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('approvals');
  if bakery_private.staff_approval_capability(p_kind) is null
    or (p_threshold is not null and (
      p_threshold < 0 or p_threshold > case p_kind
        when 'stock' then 1000000 when 'discount_percent' then 10 else 1000000000 end
    )) then
    raise exception 'Enter a valid threshold or leave it empty.' using errcode = '22023';
  end if;
  if p_threshold is null then
    delete from bakery_private.staff_approval_thresholds where kind = p_kind;
  else
    insert into bakery_private.staff_approval_thresholds(kind, threshold)
      values (p_kind, p_threshold)
    on conflict (kind) do update set threshold = excluded.threshold;
  end if;
  perform bakery_private.audit('staff.approval_threshold_saved', null,
    jsonb_build_object('kind', p_kind, 'threshold', p_threshold));
end;
$$;

create function public.get_staff_approvals()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_owner boolean := public.staff_can('approvals');
begin
  if v_actor is null or bakery_private.effective_staff_role(v_actor) is null then
    raise exception 'Staff access is required.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'can_review', v_owner,
    'thresholds', coalesce((
      select jsonb_object_agg(kind, threshold) from bakery_private.staff_approval_thresholds
    ), '{}'::jsonb),
    'requests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id, 'kind', a.kind, 'payload', a.payload, 'reason', a.reason,
        'status', case when a.status in ('pending','approved') and a.expires_at <= now()
          then 'expired' else a.status end,
        'requested_at', a.requested_at, 'requester', a.requester,
        'requester_name', p.name, 'is_mine', a.requester = v_actor
      ) order by a.requested_at desc, a.id)
      from (
        select * from bakery_private.staff_approval_requests
        where v_owner or requester = v_actor
        order by requested_at desc, id limit 100
      ) a left join public.profiles p on p.id = a.requester
    ), '[]'::jsonb)
  );
end;
$$;

create function public.request_staff_approval(p_kind text, p_payload jsonb, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_staff(bakery_private.staff_approval_capability(p_kind));
  v_id uuid;
begin
  if not exists (select 1 from bakery_private.staff_approval_thresholds where kind = p_kind)
    or jsonb_typeof(p_payload) is distinct from 'object'
    or octet_length(p_payload::text) not between 3 and 12000
    or length(trim(coalesce(p_reason, ''))) not between 1 and 200 then
    raise exception 'Provide an approval action and a brief reason.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-approval-request:' || v_actor::text, 0));
  select id into v_id from bakery_private.staff_approval_requests
  where requester = v_actor and kind = p_kind and payload = p_payload
    and status in ('pending','approved') and expires_at > now()
  order by requested_at desc limit 1;
  if v_id is not null then return v_id; end if;
  if (select count(*) from bakery_private.staff_approval_requests where requester = v_actor
    and expires_at > now()) >= 30 then
    raise exception 'Wait before submitting another approval request.' using errcode = 'PT429';
  end if;
  insert into bakery_private.staff_approval_requests(kind, payload, reason, requester)
    values (p_kind, p_payload, trim(p_reason), v_actor) returning id into v_id;
  perform bakery_private.audit('staff.approval_requested', v_id, jsonb_build_object('kind', p_kind));
  return v_id;
end;
$$;

create function public.resolve_staff_approval(p_id uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_staff('approvals');
  v_request bakery_private.staff_approval_requests;
begin
  if p_approve is null then
    raise exception 'Choose an approval decision.' using errcode = '22023';
  end if;
  select * into v_request from bakery_private.staff_approval_requests where id = p_id for update;
  if not found or v_request.status <> 'pending' or v_request.expires_at <= now() then
    raise exception 'This approval is unavailable.' using errcode = 'PT409';
  end if;
  if v_request.requester = v_actor then
    raise exception 'Another owner must review this request.' using errcode = '42501';
  end if;
  if p_approve and not (bakery_private.staff_approval_capability(v_request.kind) = any(
    bakery_private.active_staff_capabilities(bakery_private.effective_staff_role(v_request.requester))
  )) then
    raise exception 'The requester no longer has this staff permission.' using errcode = '42501';
  end if;
  update bakery_private.staff_approval_requests set status = case when p_approve then 'approved' else 'rejected' end,
    decided_by = v_actor, decided_at = now() where id = p_id;
  perform bakery_private.audit('staff.approval_decided', p_id, jsonb_build_object('approved', p_approve));
end;
$$;

create function bakery_private.require_staff_approval(p_kind text, p_value bigint, p_payload jsonb)
returns void language plpgsql set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_threshold bigint;
  v_id uuid;
begin
  select threshold into v_threshold from bakery_private.staff_approval_thresholds where kind = p_kind;
  if v_threshold is null or p_value is null or p_value <= v_threshold or v_actor is null then
    return;
  end if;
  if public.staff_can('approvals') then
    perform bakery_private.audit('staff.owner_sensitive_operation', null,
      jsonb_build_object('kind', p_kind, 'value', p_value));
    return;
  end if;
  select id into v_id from bakery_private.staff_approval_requests
  where requester = v_actor and kind = p_kind and payload = p_payload
    and expires_at > now() and status = 'approved'
  order by decided_at, id limit 1 for update;
  if v_id is null then
    raise exception 'This operation needs owner approval.' using errcode = 'PT428',
      detail = jsonb_build_object('kind', p_kind, 'payload', p_payload, 'value', p_value)::text;
  end if;
  update bakery_private.staff_approval_requests set status = 'used', used_at = now() where id = v_id;
  perform bakery_private.audit('staff.approval_used', v_id, jsonb_build_object('kind', p_kind));
end;
$$;

create function bakery_private.guard_staff_manual_refund()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_payment public.payments;
begin
  select * into strict v_payment from public.payments where id = new.payment_id;
  if v_payment.provider = 'manual' then
    perform bakery_private.require_staff_approval('refund', new.amount,
      jsonb_build_object('source', 'manual', 'order_id', v_payment.order_id, 'amount', new.amount));
  end if;
  return new;
end;
$$;
create trigger staff_approval_manual_refund before insert on public.refunds
for each row execute function bakery_private.guard_staff_manual_refund();

create function bakery_private.guard_staff_item_return()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_prior bigint;
begin
  -- The established return RPC already locks the original order before inserting.
  select coalesce(sum(amount), 0) into v_prior from bakery_private.counter_item_returns
  where order_id = new.order_id;
  perform bakery_private.require_staff_approval('refund', v_prior + new.amount,
    jsonb_build_object('source', 'counter_items', 'order_id', new.order_id,
      'amount', new.amount, 'request', new.request));
  return new;
end;
$$;
create trigger staff_approval_item_return before insert on bakery_private.counter_item_returns
for each row execute function bakery_private.guard_staff_item_return();

create function bakery_private.guard_staff_gateway_refund()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_payment public.payments;
begin
  -- A replay of an already authorized job does not consume another approval.
  if exists (select 1 from bakery_private.razorpay_refund_jobs where payment_id = new.payment_id) then
    return new;
  end if;
  select * into strict v_payment from public.payments where id = new.payment_id;
  perform bakery_private.require_staff_approval('refund', v_payment.amount,
    jsonb_build_object('source', 'gateway', 'order_id', v_payment.order_id, 'amount', v_payment.amount));
  return new;
end;
$$;
create trigger staff_approval_gateway_refund before insert on bakery_private.razorpay_refund_jobs
for each row execute function bakery_private.guard_staff_gateway_refund();

create function bakery_private.guard_staff_credit_limit()
returns trigger language plpgsql set search_path = '' as $$
begin
  perform bakery_private.require_staff_approval('credit_limit', abs(new.credit_limit - old.credit_limit),
    jsonb_build_object('customer_id', new.user_id, 'previous', old.credit_limit, 'limit', new.credit_limit));
  return new;
end;
$$;
create trigger staff_approval_credit_limit before update of credit_limit on bakery_private.shop_credit_accounts
for each row when (old.credit_limit is distinct from new.credit_limit)
execute function bakery_private.guard_staff_credit_limit();

-- Bind approvals to the original typed operation. Locking, current-state price
-- checks and retry behavior stay in the reviewed legacy routines.
do $$
declare
  endpoint record;
  definition text;
begin
  for endpoint in select * from (values
    ('public.adjust_stock(uuid,integer,text,timestamp with time zone)',
      'perform 1 from public.products where id = p_product_id for update;',
      'perform bakery_private.require_staff_approval(''stock'', abs(p_delta::bigint), jsonb_build_object(
        ''source'', ''manual'', ''product_id'', p_product_id, ''delta'', p_delta,
        ''reason'', trim(p_reason), ''expires_at'', p_expires_at));'),
    ('public.discard_shop_inventory(uuid,uuid,integer,text,text)',
      'select * into v_batch from public.inventory_batches where id = p_batch_id for update;',
      'perform bakery_private.require_staff_approval(''stock'', p_quantity, jsonb_build_object(
        ''source'', ''discard'', ''batch_id'', p_batch_id, ''quantity'', p_quantity,
        ''reason'', p_reason, ''note'', v_note));'),
    ('public.review_shop_stock_count(uuid,text)',
      '-- Match checkout''s product-before-batch lock order and reject a stale physical snapshot.',
      'perform bakery_private.require_staff_approval(''stock'', abs(v_count.counted::bigint-v_count.expected),
        jsonb_build_object(''source'', ''count'', ''count_id'', p_id,
          ''expected'', v_count.expected, ''counted'', v_count.counted));'),
    ('public.save_growth_coupon(jsonb)',
      'insert into public.coupons (code, minimum, amount, active, starts_at, ends_at, global_limit, per_user_limit)',
      'if coalesce((p_coupon ->> ''active'')::boolean, true) then
    perform bakery_private.require_staff_approval(''discount'', (p_coupon ->> ''amount'')::bigint,
      jsonb_build_object(''coupon'', p_coupon));
  end if;'),
    ('public.save_growth_membership_benefits(uuid,text,text,boolean,integer)',
      'v_id := public.save_growth_membership(p_id, p_title, p_details, p_active);',
      'if p_active then
    perform bakery_private.require_staff_approval(''discount_percent'', p_discount_percent,
      jsonb_build_object(''program_id'', p_id, ''title'', p_title, ''details'', p_details,
        ''active'', p_active, ''percent'', p_discount_percent));
  end if;')
  ) hooks(signature, anchor, statement)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if length(definition) - length(replace(definition, endpoint.anchor, '')) <> length(endpoint.anchor) then
      raise exception 'Unexpected staff approval insertion point in %', endpoint.signature;
    end if;
    execute replace(definition, endpoint.anchor, endpoint.statement || E'\n  ' || endpoint.anchor);
  end loop;
end
$$;

revoke all on function bakery_private.staff_approval_capability(text),
  bakery_private.require_staff_approval(text, bigint, jsonb), bakery_private.guard_staff_manual_refund(),
  bakery_private.guard_staff_item_return(), bakery_private.guard_staff_gateway_refund(), bakery_private.guard_staff_credit_limit(),
  public.save_staff_approval_threshold(text,bigint), public.get_staff_approvals(),
  public.request_staff_approval(text,jsonb,text), public.resolve_staff_approval(uuid,boolean)
from public, anon, authenticated, service_role;
grant execute on function public.save_staff_approval_threshold(text,bigint), public.get_staff_approvals(),
  public.request_staff_approval(text,jsonb,text), public.resolve_staff_approval(uuid,boolean) to authenticated;
$bakery_migration_20261201002700$]::text[]);

-- 20261201002800_counter_mixed_tenders.sql
-- A mixed sale uses the existing order, stock and item-return transaction.
-- The manual payment row remains the order status carrier. Monetary effects are
-- exclusively recorded as immutable tender legs and their return allocations.
create table bakery_private.counter_mixed_sales (
  order_id uuid primary key references public.orders,
  account_id uuid references bakery_private.shop_credit_accounts,
  cash_received bigint not null check (cash_received >= 0),
  change_due bigint not null check (change_due between 0 and cash_received),
  upi_verified boolean not null
);
create table bakery_private.counter_mixed_tenders (
  order_id uuid not null references bakery_private.counter_mixed_sales,
  method text not null check (method in ('cash', 'upi', 'card', 'udhar', 'store_credit')),
  amount bigint not null check (amount > 0),
  primary key (order_id, method)
);
create table bakery_private.counter_mixed_returns (
  return_id uuid not null references bakery_private.counter_item_returns deferrable initially deferred,
  order_id uuid not null,
  method text not null,
  amount bigint not null check (amount > 0),
  udhar_credit bigint not null default 0
    check (udhar_credit between 0 and amount and (method = 'udhar' or udhar_credit = 0)),
  primary key (return_id, method),
  foreign key (order_id, method) references bakery_private.counter_mixed_tenders
);
create index counter_mixed_returns_order_idx on bakery_private.counter_mixed_returns (order_id, method);
alter table bakery_private.counter_mixed_sales enable row level security;
alter table bakery_private.counter_mixed_tenders enable row level security;
alter table bakery_private.counter_mixed_returns enable row level security;
revoke all on bakery_private.counter_mixed_sales, bakery_private.counter_mixed_tenders,
  bakery_private.counter_mixed_returns from public, anon, authenticated, service_role;

insert into public.store_settings (key, value) values ('mixed_counter', 'false'::jsonb)
on conflict (key) do nothing;

create function public.mixed_counter_enabled()
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  return bakery_private.flag('retail_counter') and bakery_private.flag('mixed_counter');
end;
$$;

create function public.save_mixed_counter_enabled(p_enabled boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('settings');
  if p_enabled is null then
    raise exception 'Choose whether split payments are enabled.' using errcode = '22023';
  end if;
  insert into public.store_settings(key, value) values ('mixed_counter', to_jsonb(p_enabled))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('counter.mixed_setting_saved', null, jsonb_build_object('enabled', p_enabled));
  return p_enabled;
end;
$$;

create function bakery_private.counter_mixed_sale_details(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('tender', 'mixed', 'cash_received', s.cash_received,
    'change_due', s.change_due, 'upi_verified', s.upi_verified,
    'paid_without_cash', coalesce(sum(t.amount) filter (where method in ('udhar', 'store_credit')), 0),
    'payment_due', coalesce(sum(t.amount) filter (where method in ('cash', 'upi', 'card')), 0),
    'tenders', jsonb_agg(jsonb_build_object('method', t.method, 'amount', t.amount) order by t.method))
  from bakery_private.counter_mixed_sales s
  join bakery_private.counter_mixed_tenders t on t.order_id = s.order_id
  where s.order_id = p_order group by s.order_id;
$$;

alter function bakery_private.counter_retail_sale_data(uuid) rename to counter_retail_sale_data_before_mixed;
create function bakery_private.counter_retail_sale_data(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.counter_retail_sale_data_before_mixed(p_order) ||
    coalesce(bakery_private.counter_mixed_sale_details(p_order), '{}'::jsonb);
$$;

create function public.place_mixed_counter_order(
  p_request_id uuid, p_lines jsonb, p_tenders jsonb, p_account_id uuid,
  p_expected_total bigint, p_cash_received bigint, p_upi_verified boolean
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_staff('counter');
  receipt_key text := 'retail-sale:' || p_request_id;
  original bakery_private.counter_retail_orders;
  request jsonb;
  details jsonb;
  order_request jsonb;
  quote jsonb;
  account bakery_private.shop_credit_accounts;
  sale_id uuid;
  cash bigint;
  upi bigint;
  udhar bigint;
  store_credit bigint;
  day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_request_id is null or p_expected_total is null or p_expected_total not between 1 and 10000000000
    or p_cash_received is null or p_cash_received not between 0 and 10000000000
    or p_upi_verified is null or jsonb_typeof(p_tenders) is distinct from 'object'
    or octet_length(p_tenders::text) > 256 or jsonb_typeof(p_lines) is distinct from 'array'
    or octet_length(p_lines::text) > 12000 then
    raise exception 'Enter a valid retail basket and split payment.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_each(p_tenders)) not between 2 and 5
    or exists (
      select 1 from jsonb_each(p_tenders) tender
      where tender.key not in ('cash', 'upi', 'card', 'udhar', 'store_credit')
        or jsonb_typeof(tender.value) <> 'number'
        or tender.value::text !~ '^[1-9][0-9]{0,10}$'
    ) then
    raise exception 'Enter at least two payment amounts in whole paise.' using errcode = '22023';
  end if;
  if (select sum(value::bigint) from jsonb_each_text(p_tenders)) <> p_expected_total then
    raise exception 'Payment amounts must equal the bill total.' using errcode = '22023';
  end if;
  cash := coalesce((p_tenders ->> 'cash')::bigint, 0);
  upi := coalesce((p_tenders ->> 'upi')::bigint, 0);
  udhar := coalesce((p_tenders ->> 'udhar')::bigint, 0);
  store_credit := coalesce((p_tenders ->> 'store_credit')::bigint, 0);
  if p_cash_received < cash or (cash = 0 and p_cash_received <> 0) then
    raise exception 'Cash received must cover the cash portion of the bill.' using errcode = '22023';
  end if;
  if (upi > 0) <> p_upi_verified then
    raise exception 'Verify UPI in the shop bank or merchant app before recording payment.' using errcode = '22023';
  end if;
  if (p_account_id is not null) <> (udhar + store_credit > 0) then
    raise exception 'Choose an active approved customer account.' using errcode = '22023';
  end if;

  request := jsonb_build_object('lines', p_lines, 'tenders', p_tenders,
    'account_id', p_account_id, 'expected_total', p_expected_total,
    'cash_received', p_cash_received, 'upi_verified', p_upi_verified);
  perform pg_advisory_xact_lock(hashtextextended('bakery:retail-order:' || p_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended(clerk::text || ':' || receipt_key, 0));
  select * into original from bakery_private.counter_retail_orders where request_id = p_request_id;
  if found then
    if (original.staff_id, original.request) is distinct from (clerk, request) then
      raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
    end if;
    return bakery_private.counter_retail_sale_data(original.order_id);
  end if;
  if exists (select 1 from public.orders where created_by = clerk and request_id = receipt_key) then
    raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
  end if;
  if not bakery_private.flag('retail_counter') or not bakery_private.flag('mixed_counter') then
    raise exception 'Split payments are disabled.' using errcode = '42501';
  end if;

  if p_account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = p_account_id for update;
    if not found or account.user_id is null then
      raise exception 'Choose an active approved customer account.' using errcode = '22023';
    end if;
    if udhar > 0 and bakery_private.retail_account_balance(p_account_id, false) + udhar > account.credit_limit then
      raise exception 'The sale exceeds the approved Udhar limit.' using errcode = 'PT409';
    end if;
    if store_credit > 0 and bakery_private.retail_account_balance(p_account_id, true) < store_credit then
      raise exception 'The sale exceeds the available store credit.' using errcode = 'PT409';
    end if;
  end if;

  details := bakery_private.counter_convert_units(p_lines);
  -- Use a non-cash legacy marker so the cash-only exchange cannot settle a
  -- split return against a new cash receipt. Split refunds still use item returns.
  order_request := jsonb_build_object('items', details -> 'items', 'fulfillment', 'counter',
    'request_id', receipt_key, 'payment', 'card');
  quote := bakery_private.validate_growth_order(order_request, true, clerk) -> 'quote';
  if ((quote ->> 'subtotal')::bigint + (quote ->> 'delivery')::bigint
      - (quote ->> 'discount')::bigint) is distinct from p_expected_total then
    raise exception 'Retail prices changed. Review the bill before accepting payment.' using errcode = 'PT409';
  end if;

  sale_id := (bakery_private.place_growth_order(order_request, clerk, false) ->> 'id')::uuid;
  insert into bakery_private.counter_retail_orders(request_id, staff_id, order_id, request, units)
  values (p_request_id, clerk, sale_id, request, details -> 'units');
  insert into bakery_private.counter_mixed_sales values (
    sale_id, p_account_id, p_cash_received, p_cash_received - cash, p_upi_verified);
  insert into bakery_private.counter_mixed_tenders (order_id, method, amount)
  select sale_id, key, value::bigint from jsonb_each_text(p_tenders);
  update public.payments set amount = 0 where order_id = sale_id;
  if udhar > 0 then
    insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
    values (gen_random_uuid(), p_account_id, day, udhar, 'Counter sale ' || sale_id, clerk);
  end if;
  if store_credit > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, amount, staff_id)
    values (p_account_id, sale_id, -store_credit, clerk);
  end if;
  perform bakery_private.audit('counter.mixed_sale', sale_id, jsonb_build_object('tenders', p_tenders));
  return bakery_private.counter_retail_sale_data(sale_id);
end;
$$;

alter table bakery_private.counter_item_returns drop constraint counter_item_returns_settlement_check;
alter table bakery_private.counter_item_returns add constraint counter_item_returns_settlement_check
  check (settlement in ('manual', 'store_credit', 'udhar', 'mixed'));

create or replace function bakery_private.guard_legacy_counter_refund()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale_id uuid;
begin
  select order_id into sale_id from public.payments where id = new.payment_id;
  if exists (select 1 from bakery_private.counter_item_returns where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_retail_tenders where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_mixed_sales where order_id = sale_id) then
    raise exception 'Use item returns for this counter receipt.' using errcode = 'PT409';
  end if;
  return new;
end;
$$;

alter function bakery_private.counter_return_settlement(uuid, uuid, uuid, bigint)
  rename to counter_return_settlement_before_mixed;
create function bakery_private.counter_return_settlement(
  p_return uuid, p_order uuid, p_credit_account uuid, p_amount bigint
)
returns text language plpgsql set search_path = '' as $$
declare
  mixed bakery_private.counter_mixed_sales;
  account bakery_private.shop_credit_accounts;
  tender record;
  remaining bigint := p_amount;
  share bigint;
  debt bigint;
  credit bigint := 0;
  credit_from_udhar bigint;
begin
  select * into mixed from bakery_private.counter_mixed_sales where order_id = p_order;
  if not found then
    return bakery_private.counter_return_settlement_before_mixed(p_return, p_order, p_credit_account, p_amount);
  end if;
  if p_credit_account is not null then
    raise exception 'Return split payments to their original methods.' using errcode = '22023';
  end if;
  if mixed.account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = mixed.account_id for update;
    if not found or account.user_id is null then
      raise exception 'The original customer account needs review before returning this payment.' using errcode = 'PT409';
    end if;
  end if;

  -- record_counter_item_return has locked the order. Prior requests leave each
  -- method's unused share available, with a consistent debt-first priority.
  for tender in
    select t.method, t.amount - coalesce((
      select sum(r.amount) from bakery_private.counter_mixed_returns r
      where r.order_id = p_order and r.method = t.method), 0) as available
    from bakery_private.counter_mixed_tenders t where t.order_id = p_order
    order by array_position(array['udhar', 'store_credit', 'card', 'upi', 'cash']::text[], t.method)
  loop
    exit when remaining = 0;
    share := least(remaining, tender.available);
    continue when share <= 0;
    credit_from_udhar := 0;
    if tender.method = 'udhar' then
      debt := least(share, bakery_private.retail_account_balance(mixed.account_id, false));
      if debt > 0 then
        insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
        values (gen_random_uuid(), mixed.account_id, (now() at time zone 'Asia/Kolkata')::date,
          -debt, 'Counter return ' || p_return, auth.uid());
      end if;
      credit_from_udhar := share - debt;
      credit := credit + credit_from_udhar;
    elsif tender.method = 'store_credit' then
      credit := credit + share;
    end if;
    insert into bakery_private.counter_mixed_returns (return_id, order_id, method, amount, udhar_credit)
    values (p_return, p_order, tender.method, share, credit_from_udhar);
    remaining := remaining - share;
  end loop;
  if remaining <> 0 then
    raise exception 'The refund exceeds the remaining payment amounts.' using errcode = 'PT409';
  end if;
  if credit > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, return_id, amount, staff_id)
    values (mixed.account_id, p_order, p_return, credit, auth.uid());
  end if;
  return 'mixed';
end;
$$;

alter function bakery_private.counter_item_return_data(uuid) rename to counter_item_return_data_before_mixed;
create function bakery_private.counter_item_return_data(p_return uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.counter_item_return_data_before_mixed(p_return) ||
    coalesce((select jsonb_build_object('refund_tenders',
      jsonb_agg(jsonb_build_object('method', method, 'amount', total) order by method))
      from (
        select method, sum(amount) as total
        from (
          select method, amount - udhar_credit as amount
          from bakery_private.counter_mixed_returns where return_id = p_return
          union all
          select 'store_credit', udhar_credit
          from bakery_private.counter_mixed_returns where return_id = p_return and udhar_credit > 0
        ) allocations
        where amount > 0 group by method
      ) amounts having count(*) > 0), '{}'::jsonb);
$$;

alter function bakery_private.cash_figures(date) rename to cash_figures_before_mixed;
create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '' as $$
  with bounds as (
    select p_day::timestamp at time zone 'Asia/Kolkata' as start_at,
      (p_day + 1)::timestamp at time zone 'Asia/Kolkata' as end_at
  ), base as (select bakery_private.cash_figures_before_mixed(p_day) as figures),
  paid as (
    select coalesce(sum(t.amount) filter (where t.method = 'cash'), 0) as cash,
      coalesce(sum(t.amount) filter (where t.method = 'upi'), 0) as upi,
      coalesce(sum(t.amount) filter (where t.method = 'card'), 0) as card,
      coalesce(sum(t.amount) filter (where t.method = 'udhar'), 0) as udhar,
      coalesce(sum(t.amount) filter (where t.method = 'store_credit'), 0) as store_credit
    from bakery_private.counter_mixed_tenders t join public.payments p on p.order_id = t.order_id
    cross join bounds b where p.paid_at >= b.start_at and p.paid_at < b.end_at
  ), returned as (
    select coalesce(sum(t.amount) filter (where t.method = 'cash'), 0) as cash,
      coalesce(sum(t.amount) filter (where t.method = 'upi'), 0) as upi,
      coalesce(sum(t.amount) filter (where t.method = 'card'), 0) as card
    from bakery_private.counter_mixed_returns t join bakery_private.counter_item_returns r on r.id = t.return_id
    cross join bounds b where r.created_at >= b.start_at and r.created_at < b.end_at
  )
  select figures || jsonb_build_object(
    'counter_cash', (figures ->> 'counter_cash')::bigint + paid.cash,
    'upi', (figures ->> 'upi')::bigint + paid.upi,
    'card', (figures ->> 'card')::bigint + paid.card,
    'counter_udhar', (figures ->> 'counter_udhar')::bigint + paid.udhar,
    'counter_store_credit', (figures ->> 'counter_store_credit')::bigint + paid.store_credit,
    'cash_refunds', (figures ->> 'cash_refunds')::bigint + returned.cash,
    'upi_item_refunds', (figures ->> 'upi_item_refunds')::bigint + returned.upi,
    'card_item_refunds', (figures ->> 'card_item_refunds')::bigint + returned.card
  ) from base cross join paid cross join returned;
$$;

create or replace function public.get_counter_invoice(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  perform bakery_private.require_cashier_order_scope(p_order);
  return (select details || jsonb_build_object('tender',
    coalesce(t.method, s.payment), 'paid_without_cash', coalesce(t.paid_without_cash, 0))
    || coalesce(bakery_private.counter_mixed_sale_details(p_order), '{}'::jsonb)
    from bakery_private.counter_invoices i join public.orders s on s.id = i.order_id
    left join bakery_private.counter_retail_tenders t on t.order_id = i.order_id
    where i.order_id = p_order);
end;
$$;

revoke all on function public.mixed_counter_enabled(), public.save_mixed_counter_enabled(boolean),
  public.place_mixed_counter_order(uuid,jsonb,jsonb,uuid,bigint,bigint,boolean),
  bakery_private.counter_mixed_sale_details(uuid), bakery_private.counter_item_return_data(uuid),
  bakery_private.counter_return_settlement(uuid,uuid,uuid,bigint),
  bakery_private.counter_retail_sale_data(uuid), bakery_private.cash_figures(date)
from public, anon, authenticated, service_role;
grant execute on function public.mixed_counter_enabled(), public.save_mixed_counter_enabled(boolean),
  public.place_mixed_counter_order(uuid,jsonb,jsonb,uuid,bigint,bigint,boolean) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002800', 'counter_mixed_tenders', array[$bakery_migration_20261201002800$
-- A mixed sale uses the existing order, stock and item-return transaction.
-- The manual payment row remains the order status carrier. Monetary effects are
-- exclusively recorded as immutable tender legs and their return allocations.
create table bakery_private.counter_mixed_sales (
  order_id uuid primary key references public.orders,
  account_id uuid references bakery_private.shop_credit_accounts,
  cash_received bigint not null check (cash_received >= 0),
  change_due bigint not null check (change_due between 0 and cash_received),
  upi_verified boolean not null
);
create table bakery_private.counter_mixed_tenders (
  order_id uuid not null references bakery_private.counter_mixed_sales,
  method text not null check (method in ('cash', 'upi', 'card', 'udhar', 'store_credit')),
  amount bigint not null check (amount > 0),
  primary key (order_id, method)
);
create table bakery_private.counter_mixed_returns (
  return_id uuid not null references bakery_private.counter_item_returns deferrable initially deferred,
  order_id uuid not null,
  method text not null,
  amount bigint not null check (amount > 0),
  udhar_credit bigint not null default 0
    check (udhar_credit between 0 and amount and (method = 'udhar' or udhar_credit = 0)),
  primary key (return_id, method),
  foreign key (order_id, method) references bakery_private.counter_mixed_tenders
);
create index counter_mixed_returns_order_idx on bakery_private.counter_mixed_returns (order_id, method);
alter table bakery_private.counter_mixed_sales enable row level security;
alter table bakery_private.counter_mixed_tenders enable row level security;
alter table bakery_private.counter_mixed_returns enable row level security;
revoke all on bakery_private.counter_mixed_sales, bakery_private.counter_mixed_tenders,
  bakery_private.counter_mixed_returns from public, anon, authenticated, service_role;

insert into public.store_settings (key, value) values ('mixed_counter', 'false'::jsonb)
on conflict (key) do nothing;

create function public.mixed_counter_enabled()
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  return bakery_private.flag('retail_counter') and bakery_private.flag('mixed_counter');
end;
$$;

create function public.save_mixed_counter_enabled(p_enabled boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('settings');
  if p_enabled is null then
    raise exception 'Choose whether split payments are enabled.' using errcode = '22023';
  end if;
  insert into public.store_settings(key, value) values ('mixed_counter', to_jsonb(p_enabled))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('counter.mixed_setting_saved', null, jsonb_build_object('enabled', p_enabled));
  return p_enabled;
end;
$$;

create function bakery_private.counter_mixed_sale_details(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('tender', 'mixed', 'cash_received', s.cash_received,
    'change_due', s.change_due, 'upi_verified', s.upi_verified,
    'paid_without_cash', coalesce(sum(t.amount) filter (where method in ('udhar', 'store_credit')), 0),
    'payment_due', coalesce(sum(t.amount) filter (where method in ('cash', 'upi', 'card')), 0),
    'tenders', jsonb_agg(jsonb_build_object('method', t.method, 'amount', t.amount) order by t.method))
  from bakery_private.counter_mixed_sales s
  join bakery_private.counter_mixed_tenders t on t.order_id = s.order_id
  where s.order_id = p_order group by s.order_id;
$$;

alter function bakery_private.counter_retail_sale_data(uuid) rename to counter_retail_sale_data_before_mixed;
create function bakery_private.counter_retail_sale_data(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.counter_retail_sale_data_before_mixed(p_order) ||
    coalesce(bakery_private.counter_mixed_sale_details(p_order), '{}'::jsonb);
$$;

create function public.place_mixed_counter_order(
  p_request_id uuid, p_lines jsonb, p_tenders jsonb, p_account_id uuid,
  p_expected_total bigint, p_cash_received bigint, p_upi_verified boolean
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_staff('counter');
  receipt_key text := 'retail-sale:' || p_request_id;
  original bakery_private.counter_retail_orders;
  request jsonb;
  details jsonb;
  order_request jsonb;
  quote jsonb;
  account bakery_private.shop_credit_accounts;
  sale_id uuid;
  cash bigint;
  upi bigint;
  udhar bigint;
  store_credit bigint;
  day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_request_id is null or p_expected_total is null or p_expected_total not between 1 and 10000000000
    or p_cash_received is null or p_cash_received not between 0 and 10000000000
    or p_upi_verified is null or jsonb_typeof(p_tenders) is distinct from 'object'
    or octet_length(p_tenders::text) > 256 or jsonb_typeof(p_lines) is distinct from 'array'
    or octet_length(p_lines::text) > 12000 then
    raise exception 'Enter a valid retail basket and split payment.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_each(p_tenders)) not between 2 and 5
    or exists (
      select 1 from jsonb_each(p_tenders) tender
      where tender.key not in ('cash', 'upi', 'card', 'udhar', 'store_credit')
        or jsonb_typeof(tender.value) <> 'number'
        or tender.value::text !~ '^[1-9][0-9]{0,10}$'
    ) then
    raise exception 'Enter at least two payment amounts in whole paise.' using errcode = '22023';
  end if;
  if (select sum(value::bigint) from jsonb_each_text(p_tenders)) <> p_expected_total then
    raise exception 'Payment amounts must equal the bill total.' using errcode = '22023';
  end if;
  cash := coalesce((p_tenders ->> 'cash')::bigint, 0);
  upi := coalesce((p_tenders ->> 'upi')::bigint, 0);
  udhar := coalesce((p_tenders ->> 'udhar')::bigint, 0);
  store_credit := coalesce((p_tenders ->> 'store_credit')::bigint, 0);
  if p_cash_received < cash or (cash = 0 and p_cash_received <> 0) then
    raise exception 'Cash received must cover the cash portion of the bill.' using errcode = '22023';
  end if;
  if (upi > 0) <> p_upi_verified then
    raise exception 'Verify UPI in the shop bank or merchant app before recording payment.' using errcode = '22023';
  end if;
  if (p_account_id is not null) <> (udhar + store_credit > 0) then
    raise exception 'Choose an active approved customer account.' using errcode = '22023';
  end if;

  request := jsonb_build_object('lines', p_lines, 'tenders', p_tenders,
    'account_id', p_account_id, 'expected_total', p_expected_total,
    'cash_received', p_cash_received, 'upi_verified', p_upi_verified);
  perform pg_advisory_xact_lock(hashtextextended('bakery:retail-order:' || p_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended(clerk::text || ':' || receipt_key, 0));
  select * into original from bakery_private.counter_retail_orders where request_id = p_request_id;
  if found then
    if (original.staff_id, original.request) is distinct from (clerk, request) then
      raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
    end if;
    return bakery_private.counter_retail_sale_data(original.order_id);
  end if;
  if exists (select 1 from public.orders where created_by = clerk and request_id = receipt_key) then
    raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
  end if;
  if not bakery_private.flag('retail_counter') or not bakery_private.flag('mixed_counter') then
    raise exception 'Split payments are disabled.' using errcode = '42501';
  end if;

  if p_account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = p_account_id for update;
    if not found or account.user_id is null then
      raise exception 'Choose an active approved customer account.' using errcode = '22023';
    end if;
    if udhar > 0 and bakery_private.retail_account_balance(p_account_id, false) + udhar > account.credit_limit then
      raise exception 'The sale exceeds the approved Udhar limit.' using errcode = 'PT409';
    end if;
    if store_credit > 0 and bakery_private.retail_account_balance(p_account_id, true) < store_credit then
      raise exception 'The sale exceeds the available store credit.' using errcode = 'PT409';
    end if;
  end if;

  details := bakery_private.counter_convert_units(p_lines);
  -- Use a non-cash legacy marker so the cash-only exchange cannot settle a
  -- split return against a new cash receipt. Split refunds still use item returns.
  order_request := jsonb_build_object('items', details -> 'items', 'fulfillment', 'counter',
    'request_id', receipt_key, 'payment', 'card');
  quote := bakery_private.validate_growth_order(order_request, true, clerk) -> 'quote';
  if ((quote ->> 'subtotal')::bigint + (quote ->> 'delivery')::bigint
      - (quote ->> 'discount')::bigint) is distinct from p_expected_total then
    raise exception 'Retail prices changed. Review the bill before accepting payment.' using errcode = 'PT409';
  end if;

  sale_id := (bakery_private.place_growth_order(order_request, clerk, false) ->> 'id')::uuid;
  insert into bakery_private.counter_retail_orders(request_id, staff_id, order_id, request, units)
  values (p_request_id, clerk, sale_id, request, details -> 'units');
  insert into bakery_private.counter_mixed_sales values (
    sale_id, p_account_id, p_cash_received, p_cash_received - cash, p_upi_verified);
  insert into bakery_private.counter_mixed_tenders (order_id, method, amount)
  select sale_id, key, value::bigint from jsonb_each_text(p_tenders);
  update public.payments set amount = 0 where order_id = sale_id;
  if udhar > 0 then
    insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
    values (gen_random_uuid(), p_account_id, day, udhar, 'Counter sale ' || sale_id, clerk);
  end if;
  if store_credit > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, amount, staff_id)
    values (p_account_id, sale_id, -store_credit, clerk);
  end if;
  perform bakery_private.audit('counter.mixed_sale', sale_id, jsonb_build_object('tenders', p_tenders));
  return bakery_private.counter_retail_sale_data(sale_id);
end;
$$;

alter table bakery_private.counter_item_returns drop constraint counter_item_returns_settlement_check;
alter table bakery_private.counter_item_returns add constraint counter_item_returns_settlement_check
  check (settlement in ('manual', 'store_credit', 'udhar', 'mixed'));

create or replace function bakery_private.guard_legacy_counter_refund()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale_id uuid;
begin
  select order_id into sale_id from public.payments where id = new.payment_id;
  if exists (select 1 from bakery_private.counter_item_returns where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_retail_tenders where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_mixed_sales where order_id = sale_id) then
    raise exception 'Use item returns for this counter receipt.' using errcode = 'PT409';
  end if;
  return new;
end;
$$;

alter function bakery_private.counter_return_settlement(uuid, uuid, uuid, bigint)
  rename to counter_return_settlement_before_mixed;
create function bakery_private.counter_return_settlement(
  p_return uuid, p_order uuid, p_credit_account uuid, p_amount bigint
)
returns text language plpgsql set search_path = '' as $$
declare
  mixed bakery_private.counter_mixed_sales;
  account bakery_private.shop_credit_accounts;
  tender record;
  remaining bigint := p_amount;
  share bigint;
  debt bigint;
  credit bigint := 0;
  credit_from_udhar bigint;
begin
  select * into mixed from bakery_private.counter_mixed_sales where order_id = p_order;
  if not found then
    return bakery_private.counter_return_settlement_before_mixed(p_return, p_order, p_credit_account, p_amount);
  end if;
  if p_credit_account is not null then
    raise exception 'Return split payments to their original methods.' using errcode = '22023';
  end if;
  if mixed.account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = mixed.account_id for update;
    if not found or account.user_id is null then
      raise exception 'The original customer account needs review before returning this payment.' using errcode = 'PT409';
    end if;
  end if;

  -- record_counter_item_return has locked the order. Prior requests leave each
  -- method's unused share available, with a consistent debt-first priority.
  for tender in
    select t.method, t.amount - coalesce((
      select sum(r.amount) from bakery_private.counter_mixed_returns r
      where r.order_id = p_order and r.method = t.method), 0) as available
    from bakery_private.counter_mixed_tenders t where t.order_id = p_order
    order by array_position(array['udhar', 'store_credit', 'card', 'upi', 'cash']::text[], t.method)
  loop
    exit when remaining = 0;
    share := least(remaining, tender.available);
    continue when share <= 0;
    credit_from_udhar := 0;
    if tender.method = 'udhar' then
      debt := least(share, bakery_private.retail_account_balance(mixed.account_id, false));
      if debt > 0 then
        insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
        values (gen_random_uuid(), mixed.account_id, (now() at time zone 'Asia/Kolkata')::date,
          -debt, 'Counter return ' || p_return, auth.uid());
      end if;
      credit_from_udhar := share - debt;
      credit := credit + credit_from_udhar;
    elsif tender.method = 'store_credit' then
      credit := credit + share;
    end if;
    insert into bakery_private.counter_mixed_returns (return_id, order_id, method, amount, udhar_credit)
    values (p_return, p_order, tender.method, share, credit_from_udhar);
    remaining := remaining - share;
  end loop;
  if remaining <> 0 then
    raise exception 'The refund exceeds the remaining payment amounts.' using errcode = 'PT409';
  end if;
  if credit > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, return_id, amount, staff_id)
    values (mixed.account_id, p_order, p_return, credit, auth.uid());
  end if;
  return 'mixed';
end;
$$;

alter function bakery_private.counter_item_return_data(uuid) rename to counter_item_return_data_before_mixed;
create function bakery_private.counter_item_return_data(p_return uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.counter_item_return_data_before_mixed(p_return) ||
    coalesce((select jsonb_build_object('refund_tenders',
      jsonb_agg(jsonb_build_object('method', method, 'amount', total) order by method))
      from (
        select method, sum(amount) as total
        from (
          select method, amount - udhar_credit as amount
          from bakery_private.counter_mixed_returns where return_id = p_return
          union all
          select 'store_credit', udhar_credit
          from bakery_private.counter_mixed_returns where return_id = p_return and udhar_credit > 0
        ) allocations
        where amount > 0 group by method
      ) amounts having count(*) > 0), '{}'::jsonb);
$$;

alter function bakery_private.cash_figures(date) rename to cash_figures_before_mixed;
create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '' as $$
  with bounds as (
    select p_day::timestamp at time zone 'Asia/Kolkata' as start_at,
      (p_day + 1)::timestamp at time zone 'Asia/Kolkata' as end_at
  ), base as (select bakery_private.cash_figures_before_mixed(p_day) as figures),
  paid as (
    select coalesce(sum(t.amount) filter (where t.method = 'cash'), 0) as cash,
      coalesce(sum(t.amount) filter (where t.method = 'upi'), 0) as upi,
      coalesce(sum(t.amount) filter (where t.method = 'card'), 0) as card,
      coalesce(sum(t.amount) filter (where t.method = 'udhar'), 0) as udhar,
      coalesce(sum(t.amount) filter (where t.method = 'store_credit'), 0) as store_credit
    from bakery_private.counter_mixed_tenders t join public.payments p on p.order_id = t.order_id
    cross join bounds b where p.paid_at >= b.start_at and p.paid_at < b.end_at
  ), returned as (
    select coalesce(sum(t.amount) filter (where t.method = 'cash'), 0) as cash,
      coalesce(sum(t.amount) filter (where t.method = 'upi'), 0) as upi,
      coalesce(sum(t.amount) filter (where t.method = 'card'), 0) as card
    from bakery_private.counter_mixed_returns t join bakery_private.counter_item_returns r on r.id = t.return_id
    cross join bounds b where r.created_at >= b.start_at and r.created_at < b.end_at
  )
  select figures || jsonb_build_object(
    'counter_cash', (figures ->> 'counter_cash')::bigint + paid.cash,
    'upi', (figures ->> 'upi')::bigint + paid.upi,
    'card', (figures ->> 'card')::bigint + paid.card,
    'counter_udhar', (figures ->> 'counter_udhar')::bigint + paid.udhar,
    'counter_store_credit', (figures ->> 'counter_store_credit')::bigint + paid.store_credit,
    'cash_refunds', (figures ->> 'cash_refunds')::bigint + returned.cash,
    'upi_item_refunds', (figures ->> 'upi_item_refunds')::bigint + returned.upi,
    'card_item_refunds', (figures ->> 'card_item_refunds')::bigint + returned.card
  ) from base cross join paid cross join returned;
$$;

create or replace function public.get_counter_invoice(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  perform bakery_private.require_cashier_order_scope(p_order);
  return (select details || jsonb_build_object('tender',
    coalesce(t.method, s.payment), 'paid_without_cash', coalesce(t.paid_without_cash, 0))
    || coalesce(bakery_private.counter_mixed_sale_details(p_order), '{}'::jsonb)
    from bakery_private.counter_invoices i join public.orders s on s.id = i.order_id
    left join bakery_private.counter_retail_tenders t on t.order_id = i.order_id
    where i.order_id = p_order);
end;
$$;

revoke all on function public.mixed_counter_enabled(), public.save_mixed_counter_enabled(boolean),
  public.place_mixed_counter_order(uuid,jsonb,jsonb,uuid,bigint,bigint,boolean),
  bakery_private.counter_mixed_sale_details(uuid), bakery_private.counter_item_return_data(uuid),
  bakery_private.counter_return_settlement(uuid,uuid,uuid,bigint),
  bakery_private.counter_retail_sale_data(uuid), bakery_private.cash_figures(date)
from public, anon, authenticated, service_role;
grant execute on function public.mixed_counter_enabled(), public.save_mixed_counter_enabled(boolean),
  public.place_mixed_counter_order(uuid,jsonb,jsonb,uuid,bigint,bigint,boolean) to authenticated;
$bakery_migration_20261201002800$]::text[]);

-- 20261201002810_counter_shortcuts.sql
-- Return the clerk's own recent till receipts and a small product ranking.
-- Neither the accounting ledger nor shop-wide customer data is exposed.
create function public.get_my_counter_shortcuts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_staff('counter');
begin
  return (
    with recent_sales as materialized (
      select o.id from public.orders o where o.created_by = clerk and o.fulfillment = 'counter'
        and o.status in ('delivered', 'refunded')
      order by o.created_at desc, o.id desc limit 8
    ), popular as (
      select items.product_id, count(*) as receipts
      from public.orders o join public.order_items items on items.order_id = o.id
      where o.created_by = clerk and o.fulfillment = 'counter'
        and o.status = 'delivered' and o.created_at >= now() - interval '30 days'
      group by items.product_id order by count(*) desc, items.product_id limit 8
    )
    select jsonb_build_object(
      'recent', coalesce((
        select jsonb_agg(bakery_private.order_data(sale, true) order by sale.created_at desc, sale.id desc)
        from recent_sales r join public.orders sale on sale.id = r.id
      ), '[]'::jsonb),
      'popular_product_ids', coalesce((
        select jsonb_agg(product_id order by receipts desc, product_id) from popular
      ), '[]'::jsonb)
    )
  );
end;
$$;
revoke all on function public.get_my_counter_shortcuts() from public, anon, authenticated, service_role;
grant execute on function public.get_my_counter_shortcuts() to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002810', 'counter_shortcuts', array[$bakery_migration_20261201002810$
-- Return the clerk's own recent till receipts and a small product ranking.
-- Neither the accounting ledger nor shop-wide customer data is exposed.
create function public.get_my_counter_shortcuts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_staff('counter');
begin
  return (
    with recent_sales as materialized (
      select o.id from public.orders o where o.created_by = clerk and o.fulfillment = 'counter'
        and o.status in ('delivered', 'refunded')
      order by o.created_at desc, o.id desc limit 8
    ), popular as (
      select items.product_id, count(*) as receipts
      from public.orders o join public.order_items items on items.order_id = o.id
      where o.created_by = clerk and o.fulfillment = 'counter'
        and o.status = 'delivered' and o.created_at >= now() - interval '30 days'
      group by items.product_id order by count(*) desc, items.product_id limit 8
    )
    select jsonb_build_object(
      'recent', coalesce((
        select jsonb_agg(bakery_private.order_data(sale, true) order by sale.created_at desc, sale.id desc)
        from recent_sales r join public.orders sale on sale.id = r.id
      ), '[]'::jsonb),
      'popular_product_ids', coalesce((
        select jsonb_agg(product_id order by receipts desc, product_id) from popular
      ), '[]'::jsonb)
    )
  );
end;
$$;
revoke all on function public.get_my_counter_shortcuts() from public, anon, authenticated, service_role;
grant execute on function public.get_my_counter_shortcuts() to authenticated;
$bakery_migration_20261201002810$]::text[]);

-- 20261201003000_shop_business_summary.sql
-- Reuse the recognised sales and cash-close facts. Booked sales and
-- collections have different date and tender semantics.
create function public.get_bakery_business_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  report jsonb;
  starts_at timestamptz;
  ends_at timestamptz;
  movement jsonb;
begin
  perform bakery_private.require_staff('reports');
  report := public.get_bakery_owner_day(p_day);
  if report ->> 'enabled' is distinct from 'true' then
    return report;
  end if;

  starts_at := p_day::timestamp at time zone 'Asia/Kolkata';
  ends_at := least(now(), (p_day + 1)::timestamp at time zone 'Asia/Kolkata');
  movement := bakery_private.cash_figures(p_day);

  return report || (
    with settled as materialized (
      select * from bakery_private.analytics_completed_orders(starts_at, ends_at)
      where day = p_day
    ), sales as (
      select coalesce(sum(total), 0) as amount,
        coalesce(sum(total) filter (where fulfillment = 'counter'), 0) as counter,
        coalesce(sum(total) filter (where fulfillment <> 'counter'), 0) as online,
        coalesce(sum(subtotal - discount), 0) as merchandise,
        coalesce(sum(delivery), 0) as fees,
        coalesce(sum(actual_cost), 0) as delivery_cost,
        count(*) filter (where fulfillment in ('delivery', 'society') and actual_cost is null) as missing_cost
      from settled
    ), cost as (
      select coalesce(sum(i.quantity::bigint * i.unit_cost), 0) as amount
      from settled s join public.order_items i on i.order_id = s.id
    ), returns as (
      select coalesce(sum(amount), 0) as total, coalesce(sum(delivery_refund), 0) as fees
      from bakery_private.analytics_refund_events(starts_at, ends_at) where day = p_day
    ), payment_returns as (
      select coalesce(sum(events.amount), 0) as total, count(*) as count
      from (
        select r.amount from public.refunds r
        where r.recorded_at >= starts_at and r.recorded_at <= ends_at
          and (r.recorded_at at time zone 'Asia/Kolkata')::date = p_day
        union all
        select r.amount from bakery_private.counter_item_returns r
        where r.created_at >= starts_at and r.created_at <= ends_at
          and (r.created_at at time zone 'Asia/Kolkata')::date = p_day
      ) events
    ), expenses as (
      select coalesce(sum(amount), 0) as recorded
      from bakery_private.shop_expense_entries where occurred_on = p_day
    ), receivables as (
      select greatest(coalesce(sum(amount), 0), 0) as unpaid
      from bakery_private.shop_credit_entries where occurred_on <= p_day
    ), payable_transactions as (
      select purchase_id, sum(amount) as paid
      from bakery_private.shop_supplier_payment_entries
      where occurred_on <= p_day group by purchase_id
    ), payables as (
      select coalesce(sum(greatest(i.total - coalesce(t.paid, 0), 0)), 0) as unpaid
      from public.inventory_purchases i left join payable_transactions t on t.purchase_id = i.id
      where i.purchased_on <= p_day
    )
    select jsonb_build_object(
      'gross_sales_paise', sales.amount, 'counter_sales_paise', sales.counter, 'online_sales_paise', sales.online,
      'gross_profit_paise', sales.merchandise - (returns.total - returns.fees) - cost.amount,
      'recorded_expenses_paise', expenses.recorded,
      'estimated_operating_profit_paise', case when sales.missing_cost = 0 then
        sales.merchandise + sales.fees - returns.total - cost.amount - sales.delivery_cost - expenses.recorded
      end,
      'cash_collections_paise', (movement ->> 'counter_cash')::bigint + (movement ->> 'order_cash')::bigint,
      'upi_collections_paise', (movement ->> 'upi')::bigint, 'card_collections_paise', (movement ->> 'card')::bigint,
      'udhar_outstanding_paise', receivables.unpaid, 'suppliers_outstanding_paise', payables.unpaid,
      'return_count', payment_returns.count, 'payment_returns_paise', payment_returns.total
    )
    from sales cross join cost cross join returns cross join payment_returns cross join expenses
    cross join receivables cross join payables
  );
end;
$$;

revoke execute on function public.get_bakery_business_day(date) from public, anon, authenticated, service_role;
grant execute on function public.get_bakery_business_day(date) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201003000', 'shop_business_summary', array[$bakery_migration_20261201003000$
-- Reuse the recognised sales and cash-close facts. Booked sales and
-- collections have different date and tender semantics.
create function public.get_bakery_business_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  report jsonb;
  starts_at timestamptz;
  ends_at timestamptz;
  movement jsonb;
begin
  perform bakery_private.require_staff('reports');
  report := public.get_bakery_owner_day(p_day);
  if report ->> 'enabled' is distinct from 'true' then
    return report;
  end if;

  starts_at := p_day::timestamp at time zone 'Asia/Kolkata';
  ends_at := least(now(), (p_day + 1)::timestamp at time zone 'Asia/Kolkata');
  movement := bakery_private.cash_figures(p_day);

  return report || (
    with settled as materialized (
      select * from bakery_private.analytics_completed_orders(starts_at, ends_at)
      where day = p_day
    ), sales as (
      select coalesce(sum(total), 0) as amount,
        coalesce(sum(total) filter (where fulfillment = 'counter'), 0) as counter,
        coalesce(sum(total) filter (where fulfillment <> 'counter'), 0) as online,
        coalesce(sum(subtotal - discount), 0) as merchandise,
        coalesce(sum(delivery), 0) as fees,
        coalesce(sum(actual_cost), 0) as delivery_cost,
        count(*) filter (where fulfillment in ('delivery', 'society') and actual_cost is null) as missing_cost
      from settled
    ), cost as (
      select coalesce(sum(i.quantity::bigint * i.unit_cost), 0) as amount
      from settled s join public.order_items i on i.order_id = s.id
    ), returns as (
      select coalesce(sum(amount), 0) as total, coalesce(sum(delivery_refund), 0) as fees
      from bakery_private.analytics_refund_events(starts_at, ends_at) where day = p_day
    ), payment_returns as (
      select coalesce(sum(events.amount), 0) as total, count(*) as count
      from (
        select r.amount from public.refunds r
        where r.recorded_at >= starts_at and r.recorded_at <= ends_at
          and (r.recorded_at at time zone 'Asia/Kolkata')::date = p_day
        union all
        select r.amount from bakery_private.counter_item_returns r
        where r.created_at >= starts_at and r.created_at <= ends_at
          and (r.created_at at time zone 'Asia/Kolkata')::date = p_day
      ) events
    ), expenses as (
      select coalesce(sum(amount), 0) as recorded
      from bakery_private.shop_expense_entries where occurred_on = p_day
    ), receivables as (
      select greatest(coalesce(sum(amount), 0), 0) as unpaid
      from bakery_private.shop_credit_entries where occurred_on <= p_day
    ), payable_transactions as (
      select purchase_id, sum(amount) as paid
      from bakery_private.shop_supplier_payment_entries
      where occurred_on <= p_day group by purchase_id
    ), payables as (
      select coalesce(sum(greatest(i.total - coalesce(t.paid, 0), 0)), 0) as unpaid
      from public.inventory_purchases i left join payable_transactions t on t.purchase_id = i.id
      where i.purchased_on <= p_day
    )
    select jsonb_build_object(
      'gross_sales_paise', sales.amount, 'counter_sales_paise', sales.counter, 'online_sales_paise', sales.online,
      'gross_profit_paise', sales.merchandise - (returns.total - returns.fees) - cost.amount,
      'recorded_expenses_paise', expenses.recorded,
      'estimated_operating_profit_paise', case when sales.missing_cost = 0 then
        sales.merchandise + sales.fees - returns.total - cost.amount - sales.delivery_cost - expenses.recorded
      end,
      'cash_collections_paise', (movement ->> 'counter_cash')::bigint + (movement ->> 'order_cash')::bigint,
      'upi_collections_paise', (movement ->> 'upi')::bigint, 'card_collections_paise', (movement ->> 'card')::bigint,
      'udhar_outstanding_paise', receivables.unpaid, 'suppliers_outstanding_paise', payables.unpaid,
      'return_count', payment_returns.count, 'payment_returns_paise', payment_returns.total
    )
    from sales cross join cost cross join returns cross join payment_returns cross join expenses
    cross join receivables cross join payables
  );
end;
$$;

revoke execute on function public.get_bakery_business_day(date) from public, anon, authenticated, service_role;
grant execute on function public.get_bakery_business_day(date) to authenticated;
$bakery_migration_20261201003000$]::text[]);

-- 20261201003100_shop_payment_reminders.sql
-- Reminders are locally prepared drafts. A staff member must select the
-- recipient and send the message outside the app, after verifying consent.
create table bakery_private.shop_payment_reminder_schedule (
  party text not null check (party in ('customer', 'supplier')),
  target_id uuid not null,
  due_on date not null check (isfinite(due_on)),
  repeat_days integer not null check (repeat_days between 3 and 90),
  locale text not null check (locale in ('en','gu','hi')),
  manual_opt_in boolean not null default false,
  recorded_by uuid references auth.users on delete set null,
  updated_at timestamptz not null default now(),
  primary key (party, target_id)
);

create table bakery_private.shop_payment_reminder_history (
  request_id uuid primary key,
  party text not null,
  target_id uuid not null,
  due_on date not null,
  outstanding bigint not null check (outstanding > 0),
  locale text not null,
  prepared_by uuid references auth.users on delete set null,
  prepared_at timestamptz not null default now(),
  foreign key (party, target_id) references bakery_private.shop_payment_reminder_schedule (party, target_id)
);
create index shop_payment_reminder_history_target_idx
  on bakery_private.shop_payment_reminder_history (party, target_id, prepared_at desc);

alter table bakery_private.shop_payment_reminder_schedule enable row level security;
alter table bakery_private.shop_payment_reminder_history enable row level security;
revoke all on bakery_private.shop_payment_reminder_schedule, bakery_private.shop_payment_reminder_history
  from public, anon, authenticated, service_role;

create function bakery_private.shop_payment_targets()
returns table (party text, target_id uuid, label text, outstanding bigint)
language sql stable set search_path = '' as $$
  with credit as (
    select account_id, sum(amount)::bigint as amount
    from bakery_private.shop_credit_entries group by account_id
  ), bills as (
    select purchase_id, sum(amount)::bigint as amount
    from bakery_private.shop_supplier_payment_entries group by purchase_id
  )
  select 'customer', a.id, coalesce(nullif(p.name, ''), u.email, 'Customer'),
    greatest(coalesce(c.amount, 0), 0)
  from bakery_private.shop_credit_accounts a
  join auth.users u on u.id = a.user_id
  left join public.profiles p on p.id = a.user_id
  left join credit c on c.account_id = a.id
  union all
  select 'supplier', i.id, s.name || ' · ' || i.invoice_number,
    greatest(i.total - coalesce(b.amount, 0), 0)
  from public.inventory_purchases i join public.suppliers s on s.id = i.supplier_id
  left join bills b on b.purchase_id = i.id;
$$;

create function public.list_shop_payment_reminders()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  perform bakery_private.require_staff('accounting');
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.ready desc, x.due_on nulls last, x.outstanding desc, x.target_id)
    from (
      select t.*, s.due_on, s.repeat_days, s.locale, coalesce(s.manual_opt_in, false) as manual_opt_in,
        case when s.due_on is not null then greatest(today - s.due_on, 0) end as overdue_days,
        last.prepared_at,
        coalesce(s.manual_opt_in and t.outstanding > 0 and s.due_on <= today
          and (last.prepared_at is null or last.prepared_at <= now() - make_interval(days => s.repeat_days)), false) as ready
      from bakery_private.shop_payment_targets() t
      left join bakery_private.shop_payment_reminder_schedule s using (party, target_id)
      left join lateral (
        select h.prepared_at from bakery_private.shop_payment_reminder_history h
        where h.party = t.party and h.target_id = t.target_id
        order by h.prepared_at desc limit 1
      ) last on true
      where t.outstanding > 0 or s.target_id is not null
      order by ready desc, s.due_on nulls last, t.outstanding desc, t.target_id limit 100
    ) x
  ), '[]'::jsonb);
end;
$$;

create function public.get_shop_payment_reminder_history(p_party text, p_target uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  target record;
begin
  perform bakery_private.require_staff('accounting');
  select * into target from bakery_private.shop_payment_targets() t
  where t.party = p_party and t.target_id = p_target;
  if not found then
    raise exception 'Choose an existing account or supplier invoice.' using errcode = '22023';
  end if;

  return jsonb_build_object(
    'outstanding', target.outstanding,
    'payments', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.occurred_on desc, x.id)
      from (
        select e.id, e.occurred_on, -e.amount as amount from bakery_private.shop_credit_entries e
        where p_party = 'customer' and e.account_id = p_target and e.amount < 0
        union all
        select e.id, e.occurred_on, e.amount from bakery_private.shop_supplier_payment_entries e
        where p_party = 'supplier' and e.purchase_id = p_target
        order by occurred_on desc, id limit 20
      ) x
    ), '[]'::jsonb),
    'drafts', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.prepared_at desc)
      from (
        select h.prepared_at, h.outstanding, h.locale from bakery_private.shop_payment_reminder_history h
        where h.party = p_party and h.target_id = p_target order by h.prepared_at desc limit 20
      ) x
    ), '[]'::jsonb)
  );
end;
$$;

create function public.configure_shop_payment_reminder(
  p_party text, p_target uuid, p_due_on date, p_repeat_days integer, p_locale text, p_manual_opt_in boolean
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := bakery_private.require_staff('accounting');
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_due_on is null or not isfinite(p_due_on) or p_due_on not between date '2000-01-01' and today + 730
    or p_repeat_days is null or p_repeat_days not between 3 and 90
    or p_locale is null or p_locale not in ('en','gu','hi') or p_manual_opt_in is null
    or not exists (select 1 from bakery_private.shop_payment_targets() t where t.party = p_party and t.target_id = p_target) then
    raise exception 'Choose a valid account, due date, language and reminder interval.' using errcode = '22023';
  end if;
  insert into bakery_private.shop_payment_reminder_schedule (party,target_id,due_on,repeat_days,locale,manual_opt_in,recorded_by)
  values (p_party,p_target,p_due_on,p_repeat_days,p_locale,p_manual_opt_in,actor)
  on conflict (party,target_id) do update set due_on = excluded.due_on, repeat_days = excluded.repeat_days,
    locale = excluded.locale, manual_opt_in = excluded.manual_opt_in, recorded_by = excluded.recorded_by, updated_at = now();
  perform bakery_private.audit('reminder.configured', p_target, jsonb_build_object('party', p_party));
end;
$$;

create function public.prepare_shop_payment_reminder(p_party text, p_target uuid, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := bakery_private.require_staff('accounting');
  today date := (now() at time zone 'Asia/Kolkata')::date;
  schedule bakery_private.shop_payment_reminder_schedule;
  prior bakery_private.shop_payment_reminder_history;
  balance bigint;
begin
  if p_request_id is null or p_target is null or p_party is null or p_party not in ('customer','supplier') then
    raise exception 'Choose a valid reminder.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text, 99114));
  select * into schedule from bakery_private.shop_payment_reminder_schedule s
  where s.party = p_party and s.target_id = p_target for update;
  if not found or not schedule.manual_opt_in or schedule.due_on > today then
    raise exception 'Reminder consent or due-date requirements are not met.' using errcode = '22023';
  end if;

  -- Match the target-row locking used by the financial ledger writers.
  if p_party = 'customer' then
    perform 1 from bakery_private.shop_credit_accounts a where a.id = p_target for update;
  else
    perform 1 from public.inventory_purchases i where i.id = p_target for update;
  end if;
  select t.outstanding into balance from bakery_private.shop_payment_targets() t
  where t.party = p_party and t.target_id = p_target;
  if balance is null or balance <= 0 then
    raise exception 'There is no outstanding balance for this reminder.' using errcode = '22023';
  end if;

  select * into prior from bakery_private.shop_payment_reminder_history h where h.request_id = p_request_id;
  if found then
    if (prior.party, prior.target_id, prior.prepared_by, prior.outstanding, prior.locale, prior.due_on)
        is distinct from (p_party, p_target, actor, balance, schedule.locale, schedule.due_on) then
      raise exception 'The reminder request or balance has changed.' using errcode = 'PT409';
    end if;
  else
    if exists (
      select 1 from bakery_private.shop_payment_reminder_history h
      where h.party = p_party and h.target_id = p_target
        and h.prepared_at > now() - make_interval(days => schedule.repeat_days)
    ) then
      raise exception 'A reminder was already prepared during this interval.' using errcode = 'PT409';
    end if;
    insert into bakery_private.shop_payment_reminder_history
      (request_id, party, target_id, due_on, outstanding, locale, prepared_by)
      values (p_request_id, p_party, p_target, schedule.due_on, balance, schedule.locale, actor)
      returning * into prior;
    perform bakery_private.audit('reminder.draft_prepared',p_target,jsonb_build_object('party',p_party));
  end if;
  return jsonb_build_object('due_on', prior.due_on, 'outstanding', prior.outstanding,
    'locale', prior.locale, 'overdue_days', greatest(today - prior.due_on, 0),
    'prepared_at', prior.prepared_at);
end;
$$;

revoke execute on function bakery_private.shop_payment_targets(), public.list_shop_payment_reminders(),
  public.get_shop_payment_reminder_history(text,uuid),
  public.configure_shop_payment_reminder(text,uuid,date,integer,text,boolean),
  public.prepare_shop_payment_reminder(text,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.list_shop_payment_reminders(), public.get_shop_payment_reminder_history(text,uuid),
  public.configure_shop_payment_reminder(text,uuid,date,integer,text,boolean),
  public.prepare_shop_payment_reminder(text,uuid,uuid) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201003100', 'shop_payment_reminders', array[$bakery_migration_20261201003100$
-- Reminders are locally prepared drafts. A staff member must select the
-- recipient and send the message outside the app, after verifying consent.
create table bakery_private.shop_payment_reminder_schedule (
  party text not null check (party in ('customer', 'supplier')),
  target_id uuid not null,
  due_on date not null check (isfinite(due_on)),
  repeat_days integer not null check (repeat_days between 3 and 90),
  locale text not null check (locale in ('en','gu','hi')),
  manual_opt_in boolean not null default false,
  recorded_by uuid references auth.users on delete set null,
  updated_at timestamptz not null default now(),
  primary key (party, target_id)
);

create table bakery_private.shop_payment_reminder_history (
  request_id uuid primary key,
  party text not null,
  target_id uuid not null,
  due_on date not null,
  outstanding bigint not null check (outstanding > 0),
  locale text not null,
  prepared_by uuid references auth.users on delete set null,
  prepared_at timestamptz not null default now(),
  foreign key (party, target_id) references bakery_private.shop_payment_reminder_schedule (party, target_id)
);
create index shop_payment_reminder_history_target_idx
  on bakery_private.shop_payment_reminder_history (party, target_id, prepared_at desc);

alter table bakery_private.shop_payment_reminder_schedule enable row level security;
alter table bakery_private.shop_payment_reminder_history enable row level security;
revoke all on bakery_private.shop_payment_reminder_schedule, bakery_private.shop_payment_reminder_history
  from public, anon, authenticated, service_role;

create function bakery_private.shop_payment_targets()
returns table (party text, target_id uuid, label text, outstanding bigint)
language sql stable set search_path = '' as $$
  with credit as (
    select account_id, sum(amount)::bigint as amount
    from bakery_private.shop_credit_entries group by account_id
  ), bills as (
    select purchase_id, sum(amount)::bigint as amount
    from bakery_private.shop_supplier_payment_entries group by purchase_id
  )
  select 'customer', a.id, coalesce(nullif(p.name, ''), u.email, 'Customer'),
    greatest(coalesce(c.amount, 0), 0)
  from bakery_private.shop_credit_accounts a
  join auth.users u on u.id = a.user_id
  left join public.profiles p on p.id = a.user_id
  left join credit c on c.account_id = a.id
  union all
  select 'supplier', i.id, s.name || ' · ' || i.invoice_number,
    greatest(i.total - coalesce(b.amount, 0), 0)
  from public.inventory_purchases i join public.suppliers s on s.id = i.supplier_id
  left join bills b on b.purchase_id = i.id;
$$;

create function public.list_shop_payment_reminders()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  perform bakery_private.require_staff('accounting');
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.ready desc, x.due_on nulls last, x.outstanding desc, x.target_id)
    from (
      select t.*, s.due_on, s.repeat_days, s.locale, coalesce(s.manual_opt_in, false) as manual_opt_in,
        case when s.due_on is not null then greatest(today - s.due_on, 0) end as overdue_days,
        last.prepared_at,
        coalesce(s.manual_opt_in and t.outstanding > 0 and s.due_on <= today
          and (last.prepared_at is null or last.prepared_at <= now() - make_interval(days => s.repeat_days)), false) as ready
      from bakery_private.shop_payment_targets() t
      left join bakery_private.shop_payment_reminder_schedule s using (party, target_id)
      left join lateral (
        select h.prepared_at from bakery_private.shop_payment_reminder_history h
        where h.party = t.party and h.target_id = t.target_id
        order by h.prepared_at desc limit 1
      ) last on true
      where t.outstanding > 0 or s.target_id is not null
      order by ready desc, s.due_on nulls last, t.outstanding desc, t.target_id limit 100
    ) x
  ), '[]'::jsonb);
end;
$$;

create function public.get_shop_payment_reminder_history(p_party text, p_target uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  target record;
begin
  perform bakery_private.require_staff('accounting');
  select * into target from bakery_private.shop_payment_targets() t
  where t.party = p_party and t.target_id = p_target;
  if not found then
    raise exception 'Choose an existing account or supplier invoice.' using errcode = '22023';
  end if;

  return jsonb_build_object(
    'outstanding', target.outstanding,
    'payments', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.occurred_on desc, x.id)
      from (
        select e.id, e.occurred_on, -e.amount as amount from bakery_private.shop_credit_entries e
        where p_party = 'customer' and e.account_id = p_target and e.amount < 0
        union all
        select e.id, e.occurred_on, e.amount from bakery_private.shop_supplier_payment_entries e
        where p_party = 'supplier' and e.purchase_id = p_target
        order by occurred_on desc, id limit 20
      ) x
    ), '[]'::jsonb),
    'drafts', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.prepared_at desc)
      from (
        select h.prepared_at, h.outstanding, h.locale from bakery_private.shop_payment_reminder_history h
        where h.party = p_party and h.target_id = p_target order by h.prepared_at desc limit 20
      ) x
    ), '[]'::jsonb)
  );
end;
$$;

create function public.configure_shop_payment_reminder(
  p_party text, p_target uuid, p_due_on date, p_repeat_days integer, p_locale text, p_manual_opt_in boolean
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := bakery_private.require_staff('accounting');
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_due_on is null or not isfinite(p_due_on) or p_due_on not between date '2000-01-01' and today + 730
    or p_repeat_days is null or p_repeat_days not between 3 and 90
    or p_locale is null or p_locale not in ('en','gu','hi') or p_manual_opt_in is null
    or not exists (select 1 from bakery_private.shop_payment_targets() t where t.party = p_party and t.target_id = p_target) then
    raise exception 'Choose a valid account, due date, language and reminder interval.' using errcode = '22023';
  end if;
  insert into bakery_private.shop_payment_reminder_schedule (party,target_id,due_on,repeat_days,locale,manual_opt_in,recorded_by)
  values (p_party,p_target,p_due_on,p_repeat_days,p_locale,p_manual_opt_in,actor)
  on conflict (party,target_id) do update set due_on = excluded.due_on, repeat_days = excluded.repeat_days,
    locale = excluded.locale, manual_opt_in = excluded.manual_opt_in, recorded_by = excluded.recorded_by, updated_at = now();
  perform bakery_private.audit('reminder.configured', p_target, jsonb_build_object('party', p_party));
end;
$$;

create function public.prepare_shop_payment_reminder(p_party text, p_target uuid, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := bakery_private.require_staff('accounting');
  today date := (now() at time zone 'Asia/Kolkata')::date;
  schedule bakery_private.shop_payment_reminder_schedule;
  prior bakery_private.shop_payment_reminder_history;
  balance bigint;
begin
  if p_request_id is null or p_target is null or p_party is null or p_party not in ('customer','supplier') then
    raise exception 'Choose a valid reminder.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text, 99114));
  select * into schedule from bakery_private.shop_payment_reminder_schedule s
  where s.party = p_party and s.target_id = p_target for update;
  if not found or not schedule.manual_opt_in or schedule.due_on > today then
    raise exception 'Reminder consent or due-date requirements are not met.' using errcode = '22023';
  end if;

  -- Match the target-row locking used by the financial ledger writers.
  if p_party = 'customer' then
    perform 1 from bakery_private.shop_credit_accounts a where a.id = p_target for update;
  else
    perform 1 from public.inventory_purchases i where i.id = p_target for update;
  end if;
  select t.outstanding into balance from bakery_private.shop_payment_targets() t
  where t.party = p_party and t.target_id = p_target;
  if balance is null or balance <= 0 then
    raise exception 'There is no outstanding balance for this reminder.' using errcode = '22023';
  end if;

  select * into prior from bakery_private.shop_payment_reminder_history h where h.request_id = p_request_id;
  if found then
    if (prior.party, prior.target_id, prior.prepared_by, prior.outstanding, prior.locale, prior.due_on)
        is distinct from (p_party, p_target, actor, balance, schedule.locale, schedule.due_on) then
      raise exception 'The reminder request or balance has changed.' using errcode = 'PT409';
    end if;
  else
    if exists (
      select 1 from bakery_private.shop_payment_reminder_history h
      where h.party = p_party and h.target_id = p_target
        and h.prepared_at > now() - make_interval(days => schedule.repeat_days)
    ) then
      raise exception 'A reminder was already prepared during this interval.' using errcode = 'PT409';
    end if;
    insert into bakery_private.shop_payment_reminder_history
      (request_id, party, target_id, due_on, outstanding, locale, prepared_by)
      values (p_request_id, p_party, p_target, schedule.due_on, balance, schedule.locale, actor)
      returning * into prior;
    perform bakery_private.audit('reminder.draft_prepared',p_target,jsonb_build_object('party',p_party));
  end if;
  return jsonb_build_object('due_on', prior.due_on, 'outstanding', prior.outstanding,
    'locale', prior.locale, 'overdue_days', greatest(today - prior.due_on, 0),
    'prepared_at', prior.prepared_at);
end;
$$;

revoke execute on function bakery_private.shop_payment_targets(), public.list_shop_payment_reminders(),
  public.get_shop_payment_reminder_history(text,uuid),
  public.configure_shop_payment_reminder(text,uuid,date,integer,text,boolean),
  public.prepare_shop_payment_reminder(text,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.list_shop_payment_reminders(), public.get_shop_payment_reminder_history(text,uuid),
  public.configure_shop_payment_reminder(text,uuid,date,integer,text,boolean),
  public.prepare_shop_payment_reminder(text,uuid,uuid) to authenticated;
$bakery_migration_20261201003100$]::text[]);

-- 20261201003200_catalogue_intelligence.sql
create sequence bakery_private.product_sku_sequence;

create table bakery_private.product_inventory_details (
  product_id uuid primary key references public.products on delete cascade,
  sku text not null unique default (
    'MB-' || nextval('bakery_private.product_sku_sequence')::text
  ),
  shelf text not null default '' check (length(shelf) <= 80),
  rack text not null default '' check (length(rack) <= 80),
  storage_location text not null default '' check (length(storage_location) <= 120),
  margin_threshold_bps integer not null default 0 check (margin_threshold_bps between 0 and 10000),
  revision uuid not null default gen_random_uuid()
);

-- A single registry enforces uniqueness across primary and alternate codes.
create table bakery_private.product_barcode_registry (
  barcode text primary key check (length(barcode) between 1 and 80),
  product_id uuid not null references public.products on delete cascade,
  is_primary boolean not null default false
);
create index product_barcode_registry_product_idx on bakery_private.product_barcode_registry (product_id);
create unique index product_barcode_registry_primary_idx
  on bakery_private.product_barcode_registry (product_id) where is_primary;

create table bakery_private.product_price_history (
  id bigint generated always as identity primary key,
  product_id uuid not null,
  price integer not null,
  mrp integer not null,
  unit_cost integer not null,
  actor_id uuid,
  actor_name text,
  effective_at timestamptz not null default clock_timestamp(),
  origin text not null check (origin in ('baseline','created','changed'))
);
create index product_price_history_product_idx
  on bakery_private.product_price_history (product_id, id desc);
create index inventory_purchase_items_product_idx
  on public.inventory_purchase_items (product_id, purchase_id);

alter table bakery_private.product_inventory_details enable row level security;
alter table bakery_private.product_barcode_registry enable row level security;
alter table bakery_private.product_price_history enable row level security;
revoke all on bakery_private.product_inventory_details, bakery_private.product_barcode_registry,
  bakery_private.product_price_history from public, anon, authenticated, service_role;
revoke all on sequence bakery_private.product_sku_sequence from public, anon, authenticated, service_role;

-- Existing catalogue amounts are recorded as a starting point. They have no known historical actor.
insert into bakery_private.product_inventory_details (product_id)
select id from public.products order by id;
insert into bakery_private.product_barcode_registry (barcode, product_id, is_primary)
select barcode, id, true from public.products where barcode <> '';
insert into bakery_private.product_price_history (product_id, price, mrp, unit_cost, origin)
select id, price, mrp, cost, 'baseline' from public.products;

create function bakery_private.capture_product_inventory_details()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    insert into bakery_private.product_inventory_details (product_id)
    values (new.id);
  elsif new is distinct from old then
    update bakery_private.product_inventory_details set revision = gen_random_uuid()
    where product_id = new.id;
  end if;

  if tg_op = 'INSERT' or new.barcode is distinct from old.barcode then
    delete from bakery_private.product_barcode_registry
    where product_id = new.id and is_primary;
    if new.barcode <> '' then
      insert into bakery_private.product_barcode_registry (barcode, product_id, is_primary)
      values (new.barcode, new.id, true)
      on conflict (barcode) do update set is_primary = true
        where bakery_private.product_barcode_registry.product_id = excluded.product_id;
      if not found then
        raise exception 'This barcode already belongs to another product.' using errcode = '23505';
      end if;
    end if;
  end if;

  if tg_op = 'INSERT' or (new.price,new.mrp,new.cost) is distinct from (old.price,old.mrp,old.cost) then
    insert into bakery_private.product_price_history
      (product_id, price, mrp, unit_cost, actor_id, actor_name, origin)
    values (new.id, new.price, new.mrp, new.cost, v_actor,
      (select nullif(trim(name),'') from public.profiles where id = v_actor),
      case when tg_op = 'INSERT' then 'created' else 'changed' end);
  end if;
  return new;
end;
$$;

create trigger product_inventory_details_captured
after insert or update on public.products
for each row execute function bakery_private.capture_product_inventory_details();

create function bakery_private.catalogue_match_text(p_text text)
returns text immutable language sql set search_path = '' as $$
  select lower(trim(regexp_replace(coalesce(p_text, ''), '[[:space:]]+', ' ', 'g')));
$$;

create function public.list_counter_catalogue_codes()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_inventory boolean := public.staff_can('inventory');
begin
  if not v_inventory and not public.staff_can('counter') then
    raise exception 'Staff access required.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('product_id', p.id, 'sku', d.sku,
      'barcodes', coalesce((
        select jsonb_agg(b.barcode order by b.is_primary desc,b.barcode)
        from bakery_private.product_barcode_registry b where b.product_id = p.id
      ), '[]'::jsonb)) || case when v_inventory then jsonb_build_object(
        'shelf',d.shelf,'rack',d.rack,'storage_location',d.storage_location)
        else '{}'::jsonb end order by p.id)
    from public.products p join bakery_private.product_inventory_details d on d.product_id = p.id
    where p.active or v_inventory
  ), '[]'::jsonb);
end;
$$;

create function public.get_product_inventory_details(p_product_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('inventory');
  if p_product_id is null then return '{}'::jsonb; end if;

  return (
    select to_jsonb(d) || jsonb_build_object('product', to_jsonb(p),
      'additional_barcodes', coalesce((
        select jsonb_agg(b.barcode order by b.barcode)
        from bakery_private.product_barcode_registry b
        where b.product_id = d.product_id and not b.is_primary
      ), '[]'::jsonb),
      'price_history', coalesce((
        select jsonb_agg(to_jsonb(h) || jsonb_build_object('margin_bps',
          case when h.unit_cost > 0 then (h.price - h.unit_cost)::bigint * 10000 / h.price end)
          order by h.id desc)
        from (
          select id, price, mrp, unit_cost, actor_id, actor_name, effective_at, origin
          from bakery_private.product_price_history
          where product_id = d.product_id order by id desc limit 30
        ) h
      ), '[]'::jsonb),
      'purchase_costs', coalesce((
        select jsonb_agg(to_jsonb(c) order by c.purchased_on desc, c.recorded_at desc, c.line_number)
        from (
          select r.purchased_on, r.created_at as recorded_at, r.created_by as actor_id,
            nullif(trim(staff.name),'') as actor_name, i.line_number, i.quantity, i.unit_cost
          from public.inventory_purchase_items i
          join public.inventory_purchases r on r.id = i.purchase_id
          left join public.profiles staff on staff.id = r.created_by
          where i.product_id = d.product_id
          order by r.purchased_on desc, r.created_at desc, i.line_number limit 30
        ) c
      ), '[]'::jsonb)
    )
    from bakery_private.product_inventory_details d join public.products p on p.id = d.product_id
    where d.product_id = p_product_id
  );
end;
$$;

create function public.save_inventory_product(
  p_product jsonb, p_details jsonb, p_accept_margin_warning boolean default false
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(nullif(p_product ->> 'id', '')::uuid, gen_random_uuid());
  v_existing public.products;
  v_previous bakery_private.product_inventory_details;
  v_primary text := trim(coalesce(p_product ->> 'barcode', ''));
  v_shelf text := trim(coalesce(p_details ->> 'shelf', ''));
  v_rack text := trim(coalesce(p_details ->> 'rack', ''));
  v_location text := trim(coalesce(p_details ->> 'storage_location', ''));
  v_threshold integer := coalesce((p_details ->> 'margin_threshold_bps')::integer, 0);
  v_price integer := (p_product ->> 'price')::integer;
  v_cost integer := coalesce((p_product ->> 'cost')::integer, 0);
  v_codes text[];
begin
  perform bakery_private.require_staff('inventory');
  if jsonb_typeof(p_product) is distinct from 'object' or octet_length(p_product::text) > 25000
      or jsonb_typeof(p_details) is distinct from 'object' or octet_length(p_details::text) > 5000
      or jsonb_typeof(p_details -> 'additional_barcodes') is distinct from 'array'
      or jsonb_array_length(p_details -> 'additional_barcodes') > 12
      or v_threshold not between 0 and 10000 or length(v_shelf) > 80 or length(v_rack) > 80
      or length(v_location) > 120 or (v_shelf || v_rack || v_location) ~ '[[:cntrl:]]' then
    raise exception 'Check product storage details, margin target and barcodes.' using errcode = '22023';
  end if;

  select coalesce(array_agg(trim(value)), '{}') into v_codes
  from jsonb_array_elements_text(p_details -> 'additional_barcodes') b(value);
  if exists (
    select 1 from unnest(v_codes) barcode
    where barcode is null or barcode !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' or barcode = v_primary
  ) or (select count(distinct barcode) from unnest(v_codes) barcode) <> cardinality(v_codes) then
    raise exception 'Enter each valid barcode once.' using errcode = '22023';
  end if;

  -- Catalogue editor and bulk create share this lock for duplicate detection.
  perform pg_advisory_xact_lock(hashtextextended('bakery-product-catalogue-identity',0));
  select * into v_existing from public.products where id = v_id for update;
  if v_existing.id is not null then
    select * into strict v_previous from bakery_private.product_inventory_details where product_id = v_id;
    if (p_details ->> 'revision')::uuid is distinct from v_previous.revision then
      raise exception 'Product details changed. Reopen the product and try again.' using errcode = 'PT409';
    end if;
  end if;

  if v_primary is distinct from coalesce(v_existing.barcode,'') and v_primary <> ''
      and v_primary !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' then
    raise exception 'Enter a valid primary barcode.' using errcode = '22023';
  end if;
  if (v_existing.category_id, bakery_private.catalogue_match_text(v_existing.name),
      bakery_private.catalogue_match_text(v_existing.brand), bakery_private.catalogue_match_text(v_existing.size))
      is distinct from ((p_product ->> 'category_id')::uuid,
      bakery_private.catalogue_match_text(p_product ->> 'name'),
      bakery_private.catalogue_match_text(p_product ->> 'brand'),
      bakery_private.catalogue_match_text(p_product ->> 'size'))
      and exists (
        select 1 from public.products p
        where p.id <> v_id and p.category_id = (p_product ->> 'category_id')::uuid
          and bakery_private.catalogue_match_text(p.name) = bakery_private.catalogue_match_text(p_product ->> 'name')
          and bakery_private.catalogue_match_text(p.brand) = bakery_private.catalogue_match_text(p_product ->> 'brand')
          and bakery_private.catalogue_match_text(p.size) = bakery_private.catalogue_match_text(p_product ->> 'size')
      ) then
    raise exception 'A product with this name, brand, pack size and category already exists.'
      using errcode = '23505';
  end if;

  if ((v_existing.price,v_existing.cost,v_previous.margin_threshold_bps)
      is distinct from (v_price,v_cost,v_threshold)
      or (not v_existing.active and coalesce((p_product ->> 'active')::boolean,true)))
      and v_cost > 0 and (v_price - v_cost)::bigint * 10000 < v_price::bigint * v_threshold
      and p_accept_margin_warning is distinct from true then
    raise exception 'Confirm the below-cost or low-margin product price.' using errcode = 'PT409';
  end if;

  perform public.save_product(p_product || jsonb_build_object('id',v_id));
  delete from bakery_private.product_barcode_registry
    where product_id = v_id and not is_primary and barcode <> all(v_codes);
  insert into bakery_private.product_barcode_registry (barcode, product_id)
    select code,v_id from unnest(v_codes) code
    where not exists (
      select 1 from bakery_private.product_barcode_registry
      where barcode = code and product_id = v_id and not is_primary
    ) order by code;
  update bakery_private.product_inventory_details set shelf = v_shelf, rack = v_rack,
    storage_location = v_location, margin_threshold_bps = v_threshold, revision = gen_random_uuid()
    where product_id = v_id;
  if p_accept_margin_warning is true and v_cost > 0
      and (v_price - v_cost)::bigint * 10000 < v_price::bigint * v_threshold then
    perform bakery_private.audit('product.margin_warning_accepted', v_id,
      jsonb_build_object('price',v_price,'cost',v_cost,'margin_threshold_bps',v_threshold));
  end if;
  return v_id;
end;
$$;

create function public.get_inventory_reorder_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_expiry_days integer;
begin
  perform bakery_private.require_staff('inventory');
  v_expiry_days := coalesce((public.get_storefront_settings() ->> 'expiry_alert_days')::integer,7);
  return coalesce((select jsonb_agg(to_jsonb(items) order by items.suggested_units desc, items.product) from (
    select p.id as product_id, p.name as product, d.sku,
      totals.available, totals.expiring,
      greatest(p.low_stock - (totals.available - totals.expiring),0) as suggested_units
    from public.products p join bakery_private.product_inventory_details d on d.product_id = p.id
    cross join lateral (
      select coalesce(sum(b.quantity),0) as available,
        coalesce(sum(b.quantity) filter (where b.expires_at <= now() + make_interval(days => v_expiry_days)),0) as expiring
      from public.inventory_batches b where b.product_id = p.id and b.quantity > 0
        and (b.expires_at is null or b.expires_at > now())
    ) totals
    where p.active and (totals.available <= p.low_stock or totals.expiring > 0)
    order by suggested_units desc, p.name, p.id limit 100
  ) items), '[]'::jsonb);
end;
$$;

create function public.bulk_assign_product_barcodes(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
  v_inserted integer;
begin
  perform bakery_private.require_staff('inventory');
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 200
      or octet_length(p_rows::text) > 25000 then
    raise exception 'Enter 1 to 200 SKU and barcode pairs.' using errcode = '22023';
  end if;
  v_count := jsonb_array_length(p_rows);
  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    where jsonb_typeof(row) is distinct from 'object'
      or jsonb_typeof(row -> 'sku') is distinct from 'string'
      or jsonb_typeof(row -> 'barcode') is distinct from 'string'
      or row ->> 'barcode' !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$'
      or not exists (
        select 1 from bakery_private.product_inventory_details d where d.sku = row ->> 'sku'
      )
  ) or (select count(distinct row ->> 'barcode') from jsonb_array_elements(p_rows) row) <> v_count then
    raise exception 'Use a valid SKU and one unique barcode per row.' using errcode = '22023';
  end if;

  perform p.id from public.products p
    join bakery_private.product_inventory_details d on d.product_id = p.id
    where d.sku in (select row ->> 'sku' from jsonb_array_elements(p_rows) row)
    order by p.id for update of p;
  with added as (
    insert into bakery_private.product_barcode_registry (barcode, product_id)
    select row ->> 'barcode', d.product_id
    from jsonb_array_elements(p_rows) row
    join bakery_private.product_inventory_details d on d.sku = row ->> 'sku'
    order by row ->> 'barcode'
    on conflict (barcode) do nothing
    returning product_id
  ), refreshed as (
    update bakery_private.product_inventory_details
    set revision = gen_random_uuid()
    where product_id in (select product_id from added)
  )
  select count(*)::integer into v_inserted from added;

  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    join bakery_private.product_inventory_details d on d.sku = row ->> 'sku'
    join bakery_private.product_barcode_registry b on b.barcode = row ->> 'barcode'
    where b.product_id <> d.product_id
  ) then
    raise exception 'A barcode already belongs to another product.' using errcode = '23505';
  end if;
  if exists (
    select 1 from bakery_private.product_barcode_registry b
    join bakery_private.product_inventory_details d on d.product_id = b.product_id
    where not b.is_primary and d.sku in (select row ->> 'sku' from jsonb_array_elements(p_rows) row)
    group by b.product_id having count(*) > 12
  ) then
    raise exception 'Use at most 12 additional barcodes per product.' using errcode = '22023';
  end if;
  if v_inserted > 0 then
    perform bakery_private.audit('products.barcodes_assigned',null,jsonb_build_object('count',v_inserted));
  end if;
  return v_count;
end;
$$;

revoke execute on function bakery_private.capture_product_inventory_details(),
  bakery_private.catalogue_match_text(text), public.list_counter_catalogue_codes(),
  public.get_product_inventory_details(uuid), public.save_inventory_product(jsonb,jsonb,boolean),
  public.bulk_assign_product_barcodes(jsonb), public.get_inventory_reorder_list()
  from public, anon, authenticated, service_role;
grant execute on function public.list_counter_catalogue_codes(),
  public.get_product_inventory_details(uuid), public.save_inventory_product(jsonb,jsonb,boolean),
  public.bulk_assign_product_barcodes(jsonb), public.get_inventory_reorder_list() to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201003200', 'catalogue_intelligence', array[$bakery_migration_20261201003200$
create sequence bakery_private.product_sku_sequence;

create table bakery_private.product_inventory_details (
  product_id uuid primary key references public.products on delete cascade,
  sku text not null unique default (
    'MB-' || nextval('bakery_private.product_sku_sequence')::text
  ),
  shelf text not null default '' check (length(shelf) <= 80),
  rack text not null default '' check (length(rack) <= 80),
  storage_location text not null default '' check (length(storage_location) <= 120),
  margin_threshold_bps integer not null default 0 check (margin_threshold_bps between 0 and 10000),
  revision uuid not null default gen_random_uuid()
);

-- A single registry enforces uniqueness across primary and alternate codes.
create table bakery_private.product_barcode_registry (
  barcode text primary key check (length(barcode) between 1 and 80),
  product_id uuid not null references public.products on delete cascade,
  is_primary boolean not null default false
);
create index product_barcode_registry_product_idx on bakery_private.product_barcode_registry (product_id);
create unique index product_barcode_registry_primary_idx
  on bakery_private.product_barcode_registry (product_id) where is_primary;

create table bakery_private.product_price_history (
  id bigint generated always as identity primary key,
  product_id uuid not null,
  price integer not null,
  mrp integer not null,
  unit_cost integer not null,
  actor_id uuid,
  actor_name text,
  effective_at timestamptz not null default clock_timestamp(),
  origin text not null check (origin in ('baseline','created','changed'))
);
create index product_price_history_product_idx
  on bakery_private.product_price_history (product_id, id desc);
create index inventory_purchase_items_product_idx
  on public.inventory_purchase_items (product_id, purchase_id);

alter table bakery_private.product_inventory_details enable row level security;
alter table bakery_private.product_barcode_registry enable row level security;
alter table bakery_private.product_price_history enable row level security;
revoke all on bakery_private.product_inventory_details, bakery_private.product_barcode_registry,
  bakery_private.product_price_history from public, anon, authenticated, service_role;
revoke all on sequence bakery_private.product_sku_sequence from public, anon, authenticated, service_role;

-- Existing catalogue amounts are recorded as a starting point. They have no known historical actor.
insert into bakery_private.product_inventory_details (product_id)
select id from public.products order by id;
insert into bakery_private.product_barcode_registry (barcode, product_id, is_primary)
select barcode, id, true from public.products where barcode <> '';
insert into bakery_private.product_price_history (product_id, price, mrp, unit_cost, origin)
select id, price, mrp, cost, 'baseline' from public.products;

create function bakery_private.capture_product_inventory_details()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    insert into bakery_private.product_inventory_details (product_id)
    values (new.id);
  elsif new is distinct from old then
    update bakery_private.product_inventory_details set revision = gen_random_uuid()
    where product_id = new.id;
  end if;

  if tg_op = 'INSERT' or new.barcode is distinct from old.barcode then
    delete from bakery_private.product_barcode_registry
    where product_id = new.id and is_primary;
    if new.barcode <> '' then
      insert into bakery_private.product_barcode_registry (barcode, product_id, is_primary)
      values (new.barcode, new.id, true)
      on conflict (barcode) do update set is_primary = true
        where bakery_private.product_barcode_registry.product_id = excluded.product_id;
      if not found then
        raise exception 'This barcode already belongs to another product.' using errcode = '23505';
      end if;
    end if;
  end if;

  if tg_op = 'INSERT' or (new.price,new.mrp,new.cost) is distinct from (old.price,old.mrp,old.cost) then
    insert into bakery_private.product_price_history
      (product_id, price, mrp, unit_cost, actor_id, actor_name, origin)
    values (new.id, new.price, new.mrp, new.cost, v_actor,
      (select nullif(trim(name),'') from public.profiles where id = v_actor),
      case when tg_op = 'INSERT' then 'created' else 'changed' end);
  end if;
  return new;
end;
$$;

create trigger product_inventory_details_captured
after insert or update on public.products
for each row execute function bakery_private.capture_product_inventory_details();

create function bakery_private.catalogue_match_text(p_text text)
returns text immutable language sql set search_path = '' as $$
  select lower(trim(regexp_replace(coalesce(p_text, ''), '[[:space:]]+', ' ', 'g')));
$$;

create function public.list_counter_catalogue_codes()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_inventory boolean := public.staff_can('inventory');
begin
  if not v_inventory and not public.staff_can('counter') then
    raise exception 'Staff access required.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('product_id', p.id, 'sku', d.sku,
      'barcodes', coalesce((
        select jsonb_agg(b.barcode order by b.is_primary desc,b.barcode)
        from bakery_private.product_barcode_registry b where b.product_id = p.id
      ), '[]'::jsonb)) || case when v_inventory then jsonb_build_object(
        'shelf',d.shelf,'rack',d.rack,'storage_location',d.storage_location)
        else '{}'::jsonb end order by p.id)
    from public.products p join bakery_private.product_inventory_details d on d.product_id = p.id
    where p.active or v_inventory
  ), '[]'::jsonb);
end;
$$;

create function public.get_product_inventory_details(p_product_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('inventory');
  if p_product_id is null then return '{}'::jsonb; end if;

  return (
    select to_jsonb(d) || jsonb_build_object('product', to_jsonb(p),
      'additional_barcodes', coalesce((
        select jsonb_agg(b.barcode order by b.barcode)
        from bakery_private.product_barcode_registry b
        where b.product_id = d.product_id and not b.is_primary
      ), '[]'::jsonb),
      'price_history', coalesce((
        select jsonb_agg(to_jsonb(h) || jsonb_build_object('margin_bps',
          case when h.unit_cost > 0 then (h.price - h.unit_cost)::bigint * 10000 / h.price end)
          order by h.id desc)
        from (
          select id, price, mrp, unit_cost, actor_id, actor_name, effective_at, origin
          from bakery_private.product_price_history
          where product_id = d.product_id order by id desc limit 30
        ) h
      ), '[]'::jsonb),
      'purchase_costs', coalesce((
        select jsonb_agg(to_jsonb(c) order by c.purchased_on desc, c.recorded_at desc, c.line_number)
        from (
          select r.purchased_on, r.created_at as recorded_at, r.created_by as actor_id,
            nullif(trim(staff.name),'') as actor_name, i.line_number, i.quantity, i.unit_cost
          from public.inventory_purchase_items i
          join public.inventory_purchases r on r.id = i.purchase_id
          left join public.profiles staff on staff.id = r.created_by
          where i.product_id = d.product_id
          order by r.purchased_on desc, r.created_at desc, i.line_number limit 30
        ) c
      ), '[]'::jsonb)
    )
    from bakery_private.product_inventory_details d join public.products p on p.id = d.product_id
    where d.product_id = p_product_id
  );
end;
$$;

create function public.save_inventory_product(
  p_product jsonb, p_details jsonb, p_accept_margin_warning boolean default false
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(nullif(p_product ->> 'id', '')::uuid, gen_random_uuid());
  v_existing public.products;
  v_previous bakery_private.product_inventory_details;
  v_primary text := trim(coalesce(p_product ->> 'barcode', ''));
  v_shelf text := trim(coalesce(p_details ->> 'shelf', ''));
  v_rack text := trim(coalesce(p_details ->> 'rack', ''));
  v_location text := trim(coalesce(p_details ->> 'storage_location', ''));
  v_threshold integer := coalesce((p_details ->> 'margin_threshold_bps')::integer, 0);
  v_price integer := (p_product ->> 'price')::integer;
  v_cost integer := coalesce((p_product ->> 'cost')::integer, 0);
  v_codes text[];
begin
  perform bakery_private.require_staff('inventory');
  if jsonb_typeof(p_product) is distinct from 'object' or octet_length(p_product::text) > 25000
      or jsonb_typeof(p_details) is distinct from 'object' or octet_length(p_details::text) > 5000
      or jsonb_typeof(p_details -> 'additional_barcodes') is distinct from 'array'
      or jsonb_array_length(p_details -> 'additional_barcodes') > 12
      or v_threshold not between 0 and 10000 or length(v_shelf) > 80 or length(v_rack) > 80
      or length(v_location) > 120 or (v_shelf || v_rack || v_location) ~ '[[:cntrl:]]' then
    raise exception 'Check product storage details, margin target and barcodes.' using errcode = '22023';
  end if;

  select coalesce(array_agg(trim(value)), '{}') into v_codes
  from jsonb_array_elements_text(p_details -> 'additional_barcodes') b(value);
  if exists (
    select 1 from unnest(v_codes) barcode
    where barcode is null or barcode !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' or barcode = v_primary
  ) or (select count(distinct barcode) from unnest(v_codes) barcode) <> cardinality(v_codes) then
    raise exception 'Enter each valid barcode once.' using errcode = '22023';
  end if;

  -- Catalogue editor and bulk create share this lock for duplicate detection.
  perform pg_advisory_xact_lock(hashtextextended('bakery-product-catalogue-identity',0));
  select * into v_existing from public.products where id = v_id for update;
  if v_existing.id is not null then
    select * into strict v_previous from bakery_private.product_inventory_details where product_id = v_id;
    if (p_details ->> 'revision')::uuid is distinct from v_previous.revision then
      raise exception 'Product details changed. Reopen the product and try again.' using errcode = 'PT409';
    end if;
  end if;

  if v_primary is distinct from coalesce(v_existing.barcode,'') and v_primary <> ''
      and v_primary !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' then
    raise exception 'Enter a valid primary barcode.' using errcode = '22023';
  end if;
  if (v_existing.category_id, bakery_private.catalogue_match_text(v_existing.name),
      bakery_private.catalogue_match_text(v_existing.brand), bakery_private.catalogue_match_text(v_existing.size))
      is distinct from ((p_product ->> 'category_id')::uuid,
      bakery_private.catalogue_match_text(p_product ->> 'name'),
      bakery_private.catalogue_match_text(p_product ->> 'brand'),
      bakery_private.catalogue_match_text(p_product ->> 'size'))
      and exists (
        select 1 from public.products p
        where p.id <> v_id and p.category_id = (p_product ->> 'category_id')::uuid
          and bakery_private.catalogue_match_text(p.name) = bakery_private.catalogue_match_text(p_product ->> 'name')
          and bakery_private.catalogue_match_text(p.brand) = bakery_private.catalogue_match_text(p_product ->> 'brand')
          and bakery_private.catalogue_match_text(p.size) = bakery_private.catalogue_match_text(p_product ->> 'size')
      ) then
    raise exception 'A product with this name, brand, pack size and category already exists.'
      using errcode = '23505';
  end if;

  if ((v_existing.price,v_existing.cost,v_previous.margin_threshold_bps)
      is distinct from (v_price,v_cost,v_threshold)
      or (not v_existing.active and coalesce((p_product ->> 'active')::boolean,true)))
      and v_cost > 0 and (v_price - v_cost)::bigint * 10000 < v_price::bigint * v_threshold
      and p_accept_margin_warning is distinct from true then
    raise exception 'Confirm the below-cost or low-margin product price.' using errcode = 'PT409';
  end if;

  perform public.save_product(p_product || jsonb_build_object('id',v_id));
  delete from bakery_private.product_barcode_registry
    where product_id = v_id and not is_primary and barcode <> all(v_codes);
  insert into bakery_private.product_barcode_registry (barcode, product_id)
    select code,v_id from unnest(v_codes) code
    where not exists (
      select 1 from bakery_private.product_barcode_registry
      where barcode = code and product_id = v_id and not is_primary
    ) order by code;
  update bakery_private.product_inventory_details set shelf = v_shelf, rack = v_rack,
    storage_location = v_location, margin_threshold_bps = v_threshold, revision = gen_random_uuid()
    where product_id = v_id;
  if p_accept_margin_warning is true and v_cost > 0
      and (v_price - v_cost)::bigint * 10000 < v_price::bigint * v_threshold then
    perform bakery_private.audit('product.margin_warning_accepted', v_id,
      jsonb_build_object('price',v_price,'cost',v_cost,'margin_threshold_bps',v_threshold));
  end if;
  return v_id;
end;
$$;

create function public.get_inventory_reorder_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_expiry_days integer;
begin
  perform bakery_private.require_staff('inventory');
  v_expiry_days := coalesce((public.get_storefront_settings() ->> 'expiry_alert_days')::integer,7);
  return coalesce((select jsonb_agg(to_jsonb(items) order by items.suggested_units desc, items.product) from (
    select p.id as product_id, p.name as product, d.sku,
      totals.available, totals.expiring,
      greatest(p.low_stock - (totals.available - totals.expiring),0) as suggested_units
    from public.products p join bakery_private.product_inventory_details d on d.product_id = p.id
    cross join lateral (
      select coalesce(sum(b.quantity),0) as available,
        coalesce(sum(b.quantity) filter (where b.expires_at <= now() + make_interval(days => v_expiry_days)),0) as expiring
      from public.inventory_batches b where b.product_id = p.id and b.quantity > 0
        and (b.expires_at is null or b.expires_at > now())
    ) totals
    where p.active and (totals.available <= p.low_stock or totals.expiring > 0)
    order by suggested_units desc, p.name, p.id limit 100
  ) items), '[]'::jsonb);
end;
$$;

create function public.bulk_assign_product_barcodes(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
  v_inserted integer;
begin
  perform bakery_private.require_staff('inventory');
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 200
      or octet_length(p_rows::text) > 25000 then
    raise exception 'Enter 1 to 200 SKU and barcode pairs.' using errcode = '22023';
  end if;
  v_count := jsonb_array_length(p_rows);
  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    where jsonb_typeof(row) is distinct from 'object'
      or jsonb_typeof(row -> 'sku') is distinct from 'string'
      or jsonb_typeof(row -> 'barcode') is distinct from 'string'
      or row ->> 'barcode' !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$'
      or not exists (
        select 1 from bakery_private.product_inventory_details d where d.sku = row ->> 'sku'
      )
  ) or (select count(distinct row ->> 'barcode') from jsonb_array_elements(p_rows) row) <> v_count then
    raise exception 'Use a valid SKU and one unique barcode per row.' using errcode = '22023';
  end if;

  perform p.id from public.products p
    join bakery_private.product_inventory_details d on d.product_id = p.id
    where d.sku in (select row ->> 'sku' from jsonb_array_elements(p_rows) row)
    order by p.id for update of p;
  with added as (
    insert into bakery_private.product_barcode_registry (barcode, product_id)
    select row ->> 'barcode', d.product_id
    from jsonb_array_elements(p_rows) row
    join bakery_private.product_inventory_details d on d.sku = row ->> 'sku'
    order by row ->> 'barcode'
    on conflict (barcode) do nothing
    returning product_id
  ), refreshed as (
    update bakery_private.product_inventory_details
    set revision = gen_random_uuid()
    where product_id in (select product_id from added)
  )
  select count(*)::integer into v_inserted from added;

  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    join bakery_private.product_inventory_details d on d.sku = row ->> 'sku'
    join bakery_private.product_barcode_registry b on b.barcode = row ->> 'barcode'
    where b.product_id <> d.product_id
  ) then
    raise exception 'A barcode already belongs to another product.' using errcode = '23505';
  end if;
  if exists (
    select 1 from bakery_private.product_barcode_registry b
    join bakery_private.product_inventory_details d on d.product_id = b.product_id
    where not b.is_primary and d.sku in (select row ->> 'sku' from jsonb_array_elements(p_rows) row)
    group by b.product_id having count(*) > 12
  ) then
    raise exception 'Use at most 12 additional barcodes per product.' using errcode = '22023';
  end if;
  if v_inserted > 0 then
    perform bakery_private.audit('products.barcodes_assigned',null,jsonb_build_object('count',v_inserted));
  end if;
  return v_count;
end;
$$;

revoke execute on function bakery_private.capture_product_inventory_details(),
  bakery_private.catalogue_match_text(text), public.list_counter_catalogue_codes(),
  public.get_product_inventory_details(uuid), public.save_inventory_product(jsonb,jsonb,boolean),
  public.bulk_assign_product_barcodes(jsonb), public.get_inventory_reorder_list()
  from public, anon, authenticated, service_role;
grant execute on function public.list_counter_catalogue_codes(),
  public.get_product_inventory_details(uuid), public.save_inventory_product(jsonb,jsonb,boolean),
  public.bulk_assign_product_barcodes(jsonb), public.get_inventory_reorder_list() to authenticated;
$bakery_migration_20261201003200$]::text[]);

-- 20261201003210_catalogue_import_validation.sql
alter function bakery_private.checked_shop_products(jsonb)
  rename to checked_shop_products_legacy;

create function bakery_private.checked_shop_products(p_rows jsonb)
returns table(product_name text, category_id uuid, barcode text, price integer, mrp integer, unit_cost integer)
language plpgsql stable set search_path = '' as $$
declare
  v_name_keys text[] := '{}';
  v_key text;
  v_row record;
  v_line integer := 1;
begin
  for v_row in select * from bakery_private.checked_shop_products_legacy(p_rows) loop
    v_line := v_line + 1;
    v_key := v_row.category_id::text || ':' || bakery_private.catalogue_match_text(v_row.product_name);
    if v_key = any(v_name_keys) or exists (
      select 1 from public.products p where p.category_id = v_row.category_id and p.brand = '' and p.size = ''
        and bakery_private.catalogue_match_text(p.name) = bakery_private.catalogue_match_text(v_row.product_name)
    ) then
      raise exception 'Product row % repeats a catalogue name in this category.', v_line using errcode = '23505';
    end if;
    if exists (
      select 1 from bakery_private.product_barcode_registry b where b.barcode = v_row.barcode
    ) then
      raise exception 'Product row % repeats an assigned barcode.', v_line using errcode = '23505';
    end if;
    v_name_keys := array_append(v_name_keys, v_key);
    return query select v_row.product_name, v_row.category_id, v_row.barcode, v_row.price, v_row.mrp, v_row.unit_cost;
  end loop;
end;
$$;

create or replace function public.preview_shop_products(p_rows jsonb)
returns integer language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('inventory');
  return (select count(*)::integer from bakery_private.checked_shop_products(p_rows));
end;
$$;

create or replace function public.import_shop_products(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
begin
  perform bakery_private.require_staff('inventory');
  perform pg_advisory_xact_lock(hashtextextended('bakery-product-catalogue-identity',0));
  insert into public.products (name, category_id, barcode, price, mrp, cost, active)
  select x.product_name, x.category_id, x.barcode, x.price, x.mrp, x.unit_cost, false
    from bakery_private.checked_shop_products(p_rows) x;
  get diagnostics v_count = row_count;
  perform bakery_private.audit('products.imported', null, jsonb_build_object('count', v_count));
  return v_count;
end;
$$;

revoke execute on function bakery_private.checked_shop_products(jsonb),
  bakery_private.checked_shop_products_legacy(jsonb), public.preview_shop_products(jsonb),
  public.import_shop_products(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.preview_shop_products(jsonb), public.import_shop_products(jsonb) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201003210', 'catalogue_import_validation', array[$bakery_migration_20261201003210$
alter function bakery_private.checked_shop_products(jsonb)
  rename to checked_shop_products_legacy;

create function bakery_private.checked_shop_products(p_rows jsonb)
returns table(product_name text, category_id uuid, barcode text, price integer, mrp integer, unit_cost integer)
language plpgsql stable set search_path = '' as $$
declare
  v_name_keys text[] := '{}';
  v_key text;
  v_row record;
  v_line integer := 1;
begin
  for v_row in select * from bakery_private.checked_shop_products_legacy(p_rows) loop
    v_line := v_line + 1;
    v_key := v_row.category_id::text || ':' || bakery_private.catalogue_match_text(v_row.product_name);
    if v_key = any(v_name_keys) or exists (
      select 1 from public.products p where p.category_id = v_row.category_id and p.brand = '' and p.size = ''
        and bakery_private.catalogue_match_text(p.name) = bakery_private.catalogue_match_text(v_row.product_name)
    ) then
      raise exception 'Product row % repeats a catalogue name in this category.', v_line using errcode = '23505';
    end if;
    if exists (
      select 1 from bakery_private.product_barcode_registry b where b.barcode = v_row.barcode
    ) then
      raise exception 'Product row % repeats an assigned barcode.', v_line using errcode = '23505';
    end if;
    v_name_keys := array_append(v_name_keys, v_key);
    return query select v_row.product_name, v_row.category_id, v_row.barcode, v_row.price, v_row.mrp, v_row.unit_cost;
  end loop;
end;
$$;

create or replace function public.preview_shop_products(p_rows jsonb)
returns integer language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('inventory');
  return (select count(*)::integer from bakery_private.checked_shop_products(p_rows));
end;
$$;

create or replace function public.import_shop_products(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
begin
  perform bakery_private.require_staff('inventory');
  perform pg_advisory_xact_lock(hashtextextended('bakery-product-catalogue-identity',0));
  insert into public.products (name, category_id, barcode, price, mrp, cost, active)
  select x.product_name, x.category_id, x.barcode, x.price, x.mrp, x.unit_cost, false
    from bakery_private.checked_shop_products(p_rows) x;
  get diagnostics v_count = row_count;
  perform bakery_private.audit('products.imported', null, jsonb_build_object('count', v_count));
  return v_count;
end;
$$;

revoke execute on function bakery_private.checked_shop_products(jsonb),
  bakery_private.checked_shop_products_legacy(jsonb), public.preview_shop_products(jsonb),
  public.import_shop_products(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.preview_shop_products(jsonb), public.import_shop_products(jsonb) to authenticated;
$bakery_migration_20261201003210$]::text[]);

notify pgrst, 'reload schema';
commit;

select 'Mamadev Bakery staging upgraded' as result,
       (select count(*) from supabase_migrations.schema_migrations) as migrations_applied;
