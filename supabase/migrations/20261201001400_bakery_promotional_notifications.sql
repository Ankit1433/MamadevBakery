create table bakery_private.offer_announcements (
  id uuid primary key default gen_random_uuid(),
  coupon_code text not null,
  coupon_starts_at timestamptz not null,
  created_at timestamptz not null default now(),
  unique (coupon_code, coupon_starts_at)
);
alter table bakery_private.offer_announcements enable row level security;
revoke all on bakery_private.offer_announcements from public, anon, authenticated, service_role;
create index offer_announcements_created_idx on bakery_private.offer_announcements (created_at desc);

alter table public.notifications
  add column offer_announcement_id uuid references bakery_private.offer_announcements,
  add column offer_code text,
  drop constraint notifications_kind_check,
  add constraint notifications_kind_check
    check (notification_kind in ('order', 'birthday', 'promotion')),
  add constraint notifications_offer_check check (
    (notification_kind = 'promotion' and offer_announcement_id is not null
      and offer_code is not null and offer_code ~ '^[A-Z0-9_-]{2,32}$' and order_id is null)
    or (notification_kind <> 'promotion' and offer_announcement_id is null and offer_code is null)
  );
create index notifications_offer_announcement_idx on public.notifications (offer_announcement_id)
  where offer_announcement_id is not null;

create function bakery_private.marketing_notifications_available()
returns boolean language sql stable set search_path = '' as $$
  select bakery_private.flag('notifications') and bakery_private.flag('marketing');
$$;

create or replace function public.bakery_push_preferences(p_installation uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'available', bakery_private.flag('notifications'),
    'registered', exists (
      select 1 from bakery_private.notification_devices
      where installation_id = p_installation and user_id = auth.uid()
    ),
    'birthday_available', bakery_private.flag('birthday_reminders'),
    'offers_available', bakery_private.marketing_notifications_available(),
    'offers_enabled', coalesce((
      select marketing_opt_in from public.customers where user_id = auth.uid()
    ), false)
  );
$$;

revoke update (marketing_opt_in) on public.customers from authenticated;

create function public.set_bakery_offer_consent(p_enabled boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or p_enabled is null
    or (p_enabled and not bakery_private.marketing_notifications_available()) then
    raise exception 'Offer notifications are unavailable.' using errcode = '42501';
  end if;
  update public.customers set marketing_opt_in = p_enabled, updated_at = now()
    where user_id = auth.uid();
  if not found then
    raise exception 'Customer account is unavailable.' using errcode = '42501';
  end if;
  if not p_enabled then
    update bakery_private.notification_outbox q set
      discarded_at = now(), lease_id = null, leased_until = null, last_error = 'CONSENT_WITHDRAWN'
      from public.notifications n
      where n.id = q.notification_id and n.user_id = auth.uid()
        and n.notification_kind = 'promotion' and q.sent_at is null and q.discarded_at is null;
  end if;
end;
$$;

-- Offers are tied to a live coupon occurrence rather than arbitrary texts or
-- destinations. The staff dashboard never reads subscriber identities or tokens.
create function public.get_bakery_offer_announcements()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'enabled', bakery_private.marketing_notifications_available() and bakery_private.flag('coupons'),
    'codes', (
      select coalesce(jsonb_agg(code order by code), '[]'::jsonb)
      from public.coupons c where c.active and c.starts_at <= now()
        and (c.ends_at is null or c.ends_at > now())
        and not exists (
          select 1 from bakery_private.offer_announcements a
          where a.coupon_code = c.code and a.coupon_starts_at = c.starts_at
        )
    ),
    'recent', (
      select coalesce(jsonb_agg(to_jsonb(stats) order by stats.created_at desc), '[]'::jsonb)
      from (
        select a.coupon_code, a.created_at,
          count(distinct n.id) as recipients, count(q.id) filter (where q.sent_at is not null) as sent,
          count(q.id) filter (where q.discarded_at is not null) as discarded,
          count(q.id) filter (where q.sent_at is null and q.discarded_at is null) as pending
        from (
          select id, coupon_code, created_at
          from bakery_private.offer_announcements order by created_at desc limit 10
        ) a
        left join public.notifications n on n.offer_announcement_id = a.id
        left join bakery_private.notification_outbox q on q.notification_id = n.id
        group by a.id, a.coupon_code, a.created_at
      ) stats
    )
  );
end;
$$;

create function public.enqueue_bakery_offer_announcement(p_coupon_code text)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_coupon public.coupons;
  v_campaign uuid;
  v_devices integer;
begin
  perform bakery_private.require_admin();
  if not bakery_private.marketing_notifications_available() or not bakery_private.flag('coupons') then
    raise exception 'Offer announcements are disabled.' using errcode = '55000';
  end if;
  perform pg_advisory_xact_lock(20261201, 1400);
  select * into v_coupon from public.coupons
    where code = upper(trim(p_coupon_code)) and active and starts_at <= now()
      and (ends_at is null or ends_at > now()) for share;
  if not found then
    raise exception 'Choose an active coupon.' using errcode = '22023';
  end if;
  if exists (
    select 1 from bakery_private.offer_announcements
    where coupon_code = v_coupon.code and coupon_starts_at = v_coupon.starts_at
  ) then
    return 0;
  end if;
  if exists (
    select 1 from bakery_private.offer_announcements
    where created_at > now() - interval '1 day'
  ) then
    raise exception 'The shop can send one offer announcement every 24 hours.' using errcode = '55000';
  end if;

  insert into bakery_private.offer_announcements (coupon_code, coupon_starts_at)
  values (v_coupon.code, v_coupon.starts_at) returning id into v_campaign;
  with notices as (
    insert into public.notifications
      (user_id, title, body, notification_kind, offer_announcement_id, offer_code)
    select c.user_id, 'Bakery offer', 'Check the bakery app for an offer.',
      'promotion', v_campaign, v_coupon.code
    from public.customers c
    where c.marketing_opt_in and exists (
      select 1 from bakery_private.notification_devices d where d.user_id = c.user_id
    )
    for share of c
    returning id, user_id
  )
  insert into bakery_private.notification_outbox (notification_id, installation_id)
  select n.id, d.installation_id from notices n
  join bakery_private.notification_devices d on d.user_id = n.user_id
  for key share of d;
  get diagnostics v_devices = row_count;
  if v_devices = 0 then
    -- A no-recipient attempt may be retried when a subscriber signs up.
    delete from public.notifications where offer_announcement_id = v_campaign;
    delete from bakery_private.offer_announcements where id = v_campaign;
    return 0;
  end if;
  perform bakery_private.audit('notifications.offer_queued', v_campaign,
    jsonb_build_object('code', v_coupon.code, 'devices', v_devices));
  return v_devices;
end;
$$;

create function bakery_private.queued_offer_is_current(p_announcement uuid)
returns boolean language sql stable set search_path = '' as $$
  select exists (
    select 1 from bakery_private.offer_announcements a
    join public.coupons c on c.code = a.coupon_code and c.starts_at = a.coupon_starts_at
    where a.id = p_announcement and a.created_at > now() - interval '1 day'
      and c.active and c.starts_at <= now() and (c.ends_at is null or c.ends_at > now())
  );
$$;

create function bakery_private.notification_delivery_allowed(p_notification public.notifications)
returns boolean language sql stable set search_path = '' as $$
  select case p_notification.notification_kind
    when 'order' then true
    when 'birthday' then bakery_private.flag('birthday_reminders')
      and p_notification.created_at > now() - interval '7 days' and exists (
      select 1 from public.customers c
      where c.user_id = p_notification.user_id and c.birthday_reminders_opt_in
    )
    when 'promotion' then bakery_private.flag('marketing') and bakery_private.flag('coupons')
      and bakery_private.queued_offer_is_current(p_notification.offer_announcement_id)
      and exists (
        select 1 from public.customers c
        where c.user_id = p_notification.user_id and c.marketing_opt_in
      )
    else false
  end;
$$;

create or replace function public.claim_bakery_notification_deliveries(p_limit integer default 20)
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

  update bakery_private.notification_outbox x set
    discarded_at = now(), lease_id = null, leased_until = null, last_error = 'NOTICE_EXPIRED'
  from public.notifications n
  where n.id = x.notification_id and x.sent_at is null and x.discarded_at is null
    and (x.leased_until is null or x.leased_until <= now())
    and (
      (n.notification_kind = 'promotion' and not bakery_private.queued_offer_is_current(n.offer_announcement_id))
      or (n.notification_kind = 'birthday' and n.created_at <= now() - interval '7 days')
    );

  return query
    with ready as (
      select x.id
      from bakery_private.notification_outbox x
      join public.notifications n on n.id = x.notification_id
      where x.sent_at is null and x.discarded_at is null and x.attempts < 8
        and x.available_at <= now() and (x.leased_until is null or x.leased_until <= now())
        and bakery_private.notification_delivery_allowed(n)
      order by x.available_at, x.id
      limit least(greatest(coalesce(p_limit, 20), 1), 50)
      for update of x skip locked
    ), claimed as (
      update bakery_private.notification_outbox x set
        attempts = x.attempts + 1, lease_id = gen_random_uuid(),
        leased_until = now() + interval '3 minutes'
      from ready where x.id = ready.id
      returning x.id, x.lease_id, x.notification_id, x.installation_id
    )
    select c.id, c.lease_id, d.token, d.language, d.user_id, n.order_id, n.id,
      case when n.notification_kind = 'order' then n.order_status else n.notification_kind end
    from claimed c
    join bakery_private.notification_devices d on d.installation_id = c.installation_id
    join public.notifications n on n.id = c.notification_id and n.user_id = d.user_id;
end;
$$;

create or replace function public.bakery_notification_delivery_active(
  p_delivery bigint, p_lease uuid, p_token text
)
returns boolean language sql stable security definer set search_path = '' as $$
  select bakery_private.flag('notifications') and exists (
    select 1 from bakery_private.notification_outbox x
    join bakery_private.notification_devices d on d.installation_id = x.installation_id
    join public.notifications n on n.id = x.notification_id and n.user_id = d.user_id
    where x.id = p_delivery and x.lease_id = p_lease and x.leased_until > now()
      and x.sent_at is null and x.discarded_at is null and d.token = p_token
      and bakery_private.notification_delivery_allowed(n)
  );
$$;

revoke all on function bakery_private.marketing_notifications_available(),
  bakery_private.queued_offer_is_current(uuid),
  bakery_private.notification_delivery_allowed(public.notifications),
  public.set_bakery_offer_consent(boolean), public.get_bakery_offer_announcements(),
  public.enqueue_bakery_offer_announcement(text) from public, anon, authenticated, service_role;
grant execute on function public.set_bakery_offer_consent(boolean),
  public.get_bakery_offer_announcements(), public.enqueue_bakery_offer_announcement(text) to authenticated;
