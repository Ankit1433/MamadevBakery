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
