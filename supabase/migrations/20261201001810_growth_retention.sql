insert into public.store_settings (key, value) values
  ('growth_memberships', 'false'), ('growth_feedback', 'false'), ('growth_campaigns', 'false')
on conflict (key) do nothing;

create table bakery_private.growth_membership_programs (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(title) between 2 and 80),
  details text not null check (length(details) between 2 and 400),
  active boolean not null default false,
  created_at timestamptz not null default now()
);

create table bakery_private.growth_memberships (
  user_id uuid primary key references auth.users on delete cascade,
  program_id uuid not null references bakery_private.growth_membership_programs,
  joined_at timestamptz not null default now()
);

create table bakery_private.growth_feedback (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  order_id uuid references public.orders on delete set null,
  kind text not null check (kind in ('feedback', 'complaint')),
  rating int not null check (rating between 1 and 5),
  message text not null check (length(message) between 8 and 800),
  response text not null default '' check (length(response) <= 800),
  resolved_at timestamptz,
  created_at timestamptz not null default now()
);
create index growth_feedback_user_idx on bakery_private.growth_feedback (user_id, created_at desc);
create index growth_feedback_queue_idx on bakery_private.growth_feedback (created_at desc);
create unique index growth_feedback_order_idx on bakery_private.growth_feedback (user_id, order_id, kind)
where order_id is not null;

create table bakery_private.growth_campaigns (
  id uuid primary key default gen_random_uuid(),
  coupon_code text not null references public.coupons(code) on update cascade,
  title_en text not null check (length(title_en) between 2 and 80),
  title_gu text not null check (length(title_gu) between 2 and 80),
  title_hi text not null check (length(title_hi) between 2 and 80),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  active boolean not null default false,
  check (ends_at > starts_at and ends_at <= starts_at + interval '90 days')
);

alter table bakery_private.growth_membership_programs enable row level security;
alter table bakery_private.growth_memberships enable row level security;
alter table bakery_private.growth_feedback enable row level security;
alter table bakery_private.growth_campaigns enable row level security;
revoke all on bakery_private.growth_membership_programs, bakery_private.growth_memberships,
  bakery_private.growth_feedback, bakery_private.growth_campaigns
from public, anon, authenticated, service_role;

create function public.save_growth_membership(p_id uuid, p_title text, p_details text, p_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(p_id, gen_random_uuid());
begin
  perform bakery_private.require_admin();
  if length(trim(coalesce(p_title, ''))) not between 2 and 80
      or length(trim(coalesce(p_details, ''))) not between 2 and 400 or p_active is null then
    raise exception 'Enter a membership name and its benefits.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_membership_programs (id, title, details, active)
  values (v_id, trim(p_title), trim(p_details), p_active)
  on conflict (id) do update set title = excluded.title, details = excluded.details, active = excluded.active;
  perform bakery_private.audit('growth.membership_saved', v_id);
  return v_id;
end;
$$;

create function public.set_my_growth_membership(p_program_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  if p_program_id is null then
    delete from bakery_private.growth_memberships where user_id = v_user;
    return;
  end if;
  if not bakery_private.flag('growth_memberships') then
    raise exception 'Membership is currently unavailable.' using errcode = '22023';
  end if;
  perform 1 from bakery_private.growth_membership_programs where id = p_program_id and active for share;
  if not found then
    raise exception 'This membership is currently unavailable.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_memberships (user_id, program_id)
  values (v_user, p_program_id)
  on conflict (user_id) do update set program_id = excluded.program_id, joined_at = now()
  where growth_memberships.program_id is distinct from excluded.program_id;
end;
$$;

create function public.submit_growth_feedback(p_kind text, p_rating int, p_message text, p_order_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
begin
  if not bakery_private.flag('growth_feedback') or p_kind is null
    or p_kind not in ('feedback','complaint') or p_rating is null or p_rating not between 1 and 5
    or length(trim(coalesce(p_message, ''))) not between 8 and 800 then
    raise exception 'Choose feedback or a complaint and enter a rating and message.' using errcode = '22023';
  end if;
  if p_order_id is not null and not exists (
    select 1 from public.orders where id = p_order_id and user_id = v_user
  ) then
    raise exception 'This order is unavailable.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-feedback:' || v_user::text, 0));
  if (select count(*) from bakery_private.growth_feedback
    where user_id = v_user and created_at > now() - interval '24 hours') >= 5 then
    raise exception 'Wait before sending more feedback.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_feedback (user_id, order_id, kind, rating, message)
  values (v_user, p_order_id, p_kind, p_rating, trim(p_message))
  on conflict do nothing returning id into v_id;
  if v_id is null then
    raise exception 'You already sent this kind of feedback for the order.' using errcode = '22023';
  end if;
  return v_id;
end;
$$;

create function public.resolve_growth_feedback(p_id uuid, p_response text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if length(trim(coalesce(p_response, ''))) not between 2 and 800 then
    raise exception 'Enter a response before resolving feedback.' using errcode = '22023';
  end if;
  update bakery_private.growth_feedback set response = trim(p_response), resolved_at = now()
  where id = p_id and resolved_at is null;
  if not found then
    raise exception 'This feedback is unavailable or already resolved.' using errcode = '22023';
  end if;
  perform bakery_private.audit('growth.feedback_resolved', p_id);
end;
$$;

create function public.save_growth_campaign(p_campaign jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(nullif(p_campaign ->> 'id', '')::uuid, gen_random_uuid());
  v_code text := upper(trim(coalesce(p_campaign ->> 'coupon_code', '')));
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_campaign) is distinct from 'object' or octet_length(p_campaign::text) > 6000 then
    raise exception 'Enter valid festival campaign details.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.coupons where code = v_code) then
    raise exception 'Choose an existing coupon for this campaign.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_campaigns
    (id, coupon_code, title_en, title_gu, title_hi, starts_at, ends_at, active)
  values (v_id, v_code, trim(p_campaign ->> 'title_en'), trim(p_campaign ->> 'title_gu'), trim(p_campaign ->> 'title_hi'),
    (p_campaign ->> 'starts_at')::timestamptz, (p_campaign ->> 'ends_at')::timestamptz,
    coalesce((p_campaign ->> 'active')::boolean, false))
  on conflict (id) do update set
    coupon_code = excluded.coupon_code, title_en = excluded.title_en, title_gu = excluded.title_gu,
    title_hi = excluded.title_hi, starts_at = excluded.starts_at, ends_at = excluded.ends_at, active = excluded.active;
  perform bakery_private.audit('growth.campaign_saved', v_id);
  return v_id;
exception when check_violation or not_null_violation or data_exception then
  raise exception 'Enter titles in English, Gujarati and Hindi and a valid campaign period of up to 90 days.'
    using errcode = '22023';
end;
$$;

create function public.list_growth_campaigns()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', campaign.id, 'coupon_code', campaign.coupon_code, 'title_en', campaign.title_en,
    'title_gu', campaign.title_gu, 'title_hi', campaign.title_hi,
    'ends_at', least(campaign.ends_at, coalesce(coupon.ends_at, campaign.ends_at))
  ) order by campaign.ends_at, campaign.id), '[]'::jsonb)
  from (
    select c.* from bakery_private.growth_campaigns c
    where c.active and c.starts_at <= now() and c.ends_at > now()
      and bakery_private.flag('growth_campaigns') and bakery_private.flag('coupons')
    order by c.ends_at, c.id limit 30
  ) campaign
  join public.coupons coupon on coupon.code = campaign.coupon_code and coupon.active
    and coupon.starts_at <= now() and (coupon.ends_at is null or coupon.ends_at > now())
    and (coupon.global_limit is null or coupon.global_limit > (
      select count(*) from public.coupon_redemptions redemption
      where redemption.coupon_code = coupon.code and redemption.released_at is null
    ));
$$;

create function public.get_growth_retention()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  return jsonb_build_object(
    'programs', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.title, p.id) from (
        select id, title, details from bakery_private.growth_membership_programs
        where active and bakery_private.flag('growth_memberships')
        order by title, id limit 30
      ) p
    ), '[]'::jsonb),
    'membership', (select jsonb_build_object('id', p.id, 'title', p.title, 'details', p.details, 'active', p.active)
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

create function public.get_growth_retention_admin()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'programs', coalesce((
      select jsonb_agg(to_jsonb(p) || jsonb_build_object('member_count', (
        select count(*) from bakery_private.growth_memberships m where m.program_id = p.id
      )) order by p.title, p.id)
      from (select * from bakery_private.growth_membership_programs order by title, id limit 100) p
    ), '[]'::jsonb),
    'feedback', coalesce((
      select jsonb_agg((to_jsonb(f) - 'user_id') || jsonb_build_object('open', f.resolved_at is null)
        order by f.resolved_at is not null, f.created_at desc, f.id)
      from (select * from bakery_private.growth_feedback
        order by resolved_at is not null, created_at desc, id limit 100) f
    ), '[]'::jsonb),
    'campaigns', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.starts_at desc, c.id)
      from (select * from bakery_private.growth_campaigns order by starts_at desc, id limit 100) c
    ), '[]'::jsonb)
  );
end;
$$;

create index growth_memberships_program_idx on bakery_private.growth_memberships (program_id);

revoke all on function public.save_growth_membership(uuid, text, text, boolean), public.set_my_growth_membership(uuid),
  public.submit_growth_feedback(text, integer, text, uuid), public.resolve_growth_feedback(uuid, text),
  public.save_growth_campaign(jsonb), public.list_growth_campaigns(),
  public.get_growth_retention(), public.get_growth_retention_admin() from public, anon, authenticated, service_role;
grant execute on function public.save_growth_membership(uuid, text, text, boolean), public.set_my_growth_membership(uuid),
  public.submit_growth_feedback(text, integer, text, uuid), public.resolve_growth_feedback(uuid, text),
  public.save_growth_campaign(jsonb), public.get_growth_retention(), public.get_growth_retention_admin() to authenticated;
grant execute on function public.list_growth_campaigns() to anon, authenticated;

create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns'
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
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns'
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
