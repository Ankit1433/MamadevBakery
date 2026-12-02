alter table public.notifications
  add column order_id uuid references public.orders on delete cascade,
  add column order_event_id bigint unique references public.order_status_history on delete cascade,
  add column order_status text,
  add constraint notification_has_order_event check (
    (order_id is null and order_event_id is null and order_status is null)
    or (order_id is not null and order_event_id is not null and order_status is not null)
  );

grant select on public.notifications to authenticated;
create policy notification_owner_read on public.notifications
  for select to authenticated using (user_id = (select auth.uid()));

create table bakery_private.notification_devices (
  installation_id uuid primary key,
  user_id uuid not null references auth.users on delete cascade,
  token text not null unique check (length(token) between 24 and 4096),
  platform text not null check (platform in ('android', 'ios', 'web')),
  language text not null check (language in ('en', 'gu', 'hi')),
  consented_at timestamptz not null default now(),
  refreshed_at timestamptz not null default now()
);
create index notification_devices_user_idx on bakery_private.notification_devices (user_id);

create table bakery_private.notification_outbox (
  id bigint generated always as identity primary key,
  notification_id uuid not null references public.notifications on delete cascade,
  installation_id uuid not null references bakery_private.notification_devices on delete cascade,
  attempts integer not null default 0 check (attempts between 0 and 8),
  available_at timestamptz not null default now(),
  lease_id uuid,
  leased_until timestamptz,
  sent_at timestamptz,
  discarded_at timestamptz,
  provider_id text check (length(provider_id) <= 500),
  last_error text check (length(last_error) <= 100),
  unique (notification_id, installation_id),
  check ((lease_id is null) = (leased_until is null)),
  check (sent_at is null or discarded_at is null)
);
create index notification_outbox_ready_idx
  on bakery_private.notification_outbox (available_at, id)
  where sent_at is null and discarded_at is null;
alter table bakery_private.notification_devices enable row level security;
alter table bakery_private.notification_outbox enable row level security;
revoke all on bakery_private.notification_devices, bakery_private.notification_outbox
  from public, anon, authenticated, service_role;

create function public.bakery_push_preferences(p_installation uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'available', bakery_private.flag('notifications'),
    'registered', exists (
      select 1 from bakery_private.notification_devices
      where installation_id = p_installation and user_id = auth.uid()
    )
  );
$$;

create function public.enable_bakery_push(
  p_installation uuid, p_user uuid, p_token text, p_platform text, p_language text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or v_user is distinct from p_user or not bakery_private.flag('notifications') then
    raise exception 'Order push notifications are unavailable.' using errcode = '42501';
  end if;
  if p_installation is null or p_token is null or p_token <> trim(p_token)
    or length(p_token) not between 24 and 4096
    or p_platform is null or p_platform not in ('android', 'ios', 'web')
    or p_language is null or p_language not in ('en', 'gu', 'hi') then
    raise exception 'Notification registration is invalid.' using errcode = '22023';
  end if;

  -- A token belongs to one physical app/browser registration. Taking it over
  -- on sign-in removes every event queued for the previous account.
  perform pg_catalog.pg_advisory_xact_lock(20261201, 900);
  if exists (
    select 1 from bakery_private.notification_devices
    where installation_id = p_installation and user_id <> v_user and token <> p_token
  ) then
    raise exception 'Sign out of the previous device session first.' using errcode = '42501';
  end if;
  delete from bakery_private.notification_devices
  where token = p_token
    and (installation_id <> p_installation or user_id <> v_user);
  insert into bakery_private.notification_devices (installation_id, user_id, token, platform, language)
  values (p_installation, v_user, p_token, p_platform, p_language)
  on conflict (installation_id) do update set
    token = excluded.token, platform = excluded.platform,
    language = excluded.language, refreshed_at = now()
  where bakery_private.notification_devices.user_id = excluded.user_id;
end;
$$;

create function public.refresh_bakery_push(
  p_installation uuid, p_user uuid, p_token text, p_language text
)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or auth.uid() is distinct from p_user
    or not bakery_private.flag('notifications') then
    return false;
  end if;
  if p_token is null or p_token <> trim(p_token) or length(p_token) not between 24 and 4096
    or p_language is null or p_language not in ('en', 'gu', 'hi') then
    return false;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(20261201, 900);
  update bakery_private.notification_devices
    set token = p_token, language = p_language, refreshed_at = now()
    where installation_id = p_installation and user_id = p_user
      and not exists (
        select 1 from bakery_private.notification_devices d
        where d.token = p_token and d.installation_id <> p_installation
      );
  return found;
end;
$$;

create function public.disable_bakery_push(p_installation uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(20261201, 900);
  delete from bakery_private.notification_devices
  where installation_id = p_installation and user_id = auth.uid();
end;
$$;

create function public.mark_bakery_notification_read(p_id uuid)
returns void language sql security definer set search_path = '' as $$
  update public.notifications
  set read_at = coalesce(read_at, now())
  where id = p_id and user_id = auth.uid();
$$;

revoke all on function public.bakery_push_preferences(uuid),
  public.enable_bakery_push(uuid, uuid, text, text, text),
  public.refresh_bakery_push(uuid, uuid, text, text), public.disable_bakery_push(uuid),
  public.mark_bakery_notification_read(uuid) from public, anon, authenticated, service_role;
grant execute on function public.bakery_push_preferences(uuid),
  public.enable_bakery_push(uuid, uuid, text, text, text),
  public.refresh_bakery_push(uuid, uuid, text, text), public.disable_bakery_push(uuid),
  public.mark_bakery_notification_read(uuid) to authenticated;

create function bakery_private.queue_notification_for_order()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
  v_notification uuid;
begin
  if not bakery_private.flag('notifications')
    or new.status = 'awaiting_confirmation'
    or not exists (select 1 from public.order_status_history where id = new.id) then
    return new;
  end if;
  select user_id into v_user from public.orders where id = new.order_id;
  if v_user is null then
    return new;
  end if;

  insert into public.notifications (user_id, title, body, order_id, order_event_id, order_status)
  values (v_user, 'Bakery order update', 'Open the bakery app to see your order.',
          new.order_id, new.id, new.status)
  on conflict (order_event_id) do nothing
  returning id into v_notification;
  if v_notification is not null then
    insert into bakery_private.notification_outbox (notification_id, installation_id)
    select v_notification, d.installation_id
    from bakery_private.notification_devices d where d.user_id = v_user
    for key share
    on conflict do nothing;
  end if;
  return new;
end;
$$;
revoke all on function bakery_private.queue_notification_for_order() from public, anon, authenticated;
-- Online checkout may replace its provisional history inside the order transaction.
create constraint trigger bakery_order_notification
  after insert on public.order_status_history
  deferrable initially deferred for each row
  execute function bakery_private.queue_notification_for_order();

create function public.claim_bakery_notification_deliveries(p_limit integer default 20)
returns table (
  id bigint, lease_id uuid, token text, language text, user_id uuid,
  order_id uuid, notification_id uuid, order_status text
)
language plpgsql security definer set search_path = '' as $$
begin
  if not bakery_private.flag('notifications') then
    return;
  end if;
  update bakery_private.notification_outbox x set
    discarded_at = now(), lease_id = null, leased_until = null, last_error = 'ATTEMPTS_EXHAUSTED'
  where x.sent_at is null and x.discarded_at is null and x.attempts >= 8
    and (x.leased_until is null or x.leased_until <= now());

  return query
    with ready as (
      select x.id
      from bakery_private.notification_outbox x
      where x.sent_at is null and x.discarded_at is null and x.attempts < 8
        and x.available_at <= now() and (x.leased_until is null or x.leased_until <= now())
      order by x.available_at, x.id
      limit least(greatest(coalesce(p_limit, 20), 1), 50)
      for update skip locked
    ), claimed as (
      update bakery_private.notification_outbox x set
        attempts = x.attempts + 1, lease_id = gen_random_uuid(),
        leased_until = now() + interval '3 minutes'
      from ready where x.id = ready.id
      returning x.id, x.lease_id, x.notification_id, x.installation_id
    )
    select c.id, c.lease_id, d.token, d.language, d.user_id, n.order_id, n.id, n.order_status
    from claimed c
    join bakery_private.notification_devices d on d.installation_id = c.installation_id
    join public.notifications n on n.id = c.notification_id and n.user_id = d.user_id;
end;
$$;

create function public.bakery_notification_delivery_active(
  p_delivery bigint, p_lease uuid, p_token text
)
returns boolean language sql stable security definer set search_path = '' as $$
  select bakery_private.flag('notifications') and exists (
    select 1 from bakery_private.notification_outbox x
    join bakery_private.notification_devices d on d.installation_id = x.installation_id
    join public.notifications n on n.id = x.notification_id and n.user_id = d.user_id
    where x.id = p_delivery and x.lease_id = p_lease and x.leased_until > now()
      and x.sent_at is null and x.discarded_at is null and d.token = p_token
  );
$$;

create function public.finish_bakery_notification_delivery(
  p_delivery bigint, p_lease uuid, p_result text,
  p_detail text default null, p_token text default null
)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_device uuid;
begin
  if p_result is null or p_result not in ('sent', 'retry', 'discard', 'invalid_token') then
    raise exception 'Invalid notification result.' using errcode = '22023';
  end if;

  if p_result = 'invalid_token' then
    perform pg_catalog.pg_advisory_xact_lock(20261201, 900);
  end if;

  update bakery_private.notification_outbox x set
    sent_at = case when p_result = 'sent' then now() else null end,
    discarded_at = case
      when p_result in ('discard', 'invalid_token') or (p_result = 'retry' and x.attempts >= 8)
        then now() else null end,
    provider_id = case when p_result = 'sent' then left(p_detail, 500) else null end,
    last_error = case when p_result <> 'sent' then left(p_detail, 100) else null end,
    available_at = case when p_result = 'retry'
      then now() + interval '1 minute' * power(2, least(x.attempts, 6))
      else x.available_at end,
    lease_id = null,
    leased_until = null
  where x.id = p_delivery and x.lease_id = p_lease
    and x.sent_at is null and x.discarded_at is null
  returning x.installation_id into v_device;
  if not found then
    return false;
  end if;
  if p_result = 'invalid_token' then
    delete from bakery_private.notification_devices d
      where d.installation_id = v_device and d.token = p_token;
  end if;
  return true;
end;
$$;

revoke all on function public.claim_bakery_notification_deliveries(integer),
  public.bakery_notification_delivery_active(bigint, uuid, text),
  public.finish_bakery_notification_delivery(bigint, uuid, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.claim_bakery_notification_deliveries(integer),
  public.bakery_notification_delivery_active(bigint, uuid, text),
  public.finish_bakery_notification_delivery(bigint, uuid, text, text, text) to service_role;
