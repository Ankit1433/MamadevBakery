insert into public.store_settings (key, value)
values ('growth_cart_reminders', 'false') on conflict (key) do nothing;

alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
  check (notification_kind in ('order', 'birthday', 'promotion', 'cart'));

create table bakery_private.growth_cart_reminders (
  user_id uuid primary key references auth.users on delete cascade,
  opt_in_at timestamptz not null default now(),
  last_cart_activity timestamptz,
  last_queued_at timestamptz
);
create index growth_cart_reminder_activity_idx on bakery_private.growth_cart_reminders (last_cart_activity)
  where last_cart_activity is not null;
alter table bakery_private.growth_cart_reminders enable row level security;
revoke all on bakery_private.growth_cart_reminders from public, anon, authenticated, service_role;

create function public.my_growth_cart_reminders()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from bakery_private.growth_cart_reminders where user_id = auth.uid());
$$;

create function public.set_my_growth_cart_reminders(p_enabled boolean, p_has_items boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  if p_enabled is null or p_has_items is null then
    raise exception 'Choose whether to receive cart reminders.' using errcode = '22023';
  end if;
  if not p_enabled then
    delete from bakery_private.growth_cart_reminders where user_id = v_user;
    delete from public.notifications where user_id = v_user and notification_kind = 'cart';
    return;
  end if;
  if not bakery_private.flag('growth_cart_reminders') then
    raise exception 'Cart reminders are unavailable.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_cart_reminders (user_id, last_cart_activity)
  values (v_user, case when p_has_items then now() end)
  on conflict (user_id) do nothing;
end;
$$;

create function public.record_my_growth_cart_activity(p_has_items boolean)
returns void language sql security definer set search_path = '' as $$
  update bakery_private.growth_cart_reminders
  set last_cart_activity = case when p_has_items then now() end
  where user_id = auth.uid() and p_has_items is not null and bakery_private.flag('growth_cart_reminders');
$$;

create function bakery_private.clear_placed_growth_cart()
returns trigger language plpgsql set search_path = '' as $$
begin
  update bakery_private.growth_cart_reminders set last_cart_activity = null where user_id = new.user_id;
  return new;
end;
$$;
create trigger clear_placed_growth_cart after insert on public.orders
  for each row execute function bakery_private.clear_placed_growth_cart();

create function public.queue_growth_cart_reminders(p_limit integer default 100)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
  v_count int := 0;
begin
  if not bakery_private.flag('growth_cart_reminders') then return 0; end if;
  for v_user in
    select r.user_id from bakery_private.growth_cart_reminders r
    where r.last_cart_activity between now() - interval '7 days' and now() - interval '24 hours'
      and (r.last_queued_at is null or r.last_queued_at <= now() - interval '7 days')
    order by r.last_cart_activity, r.user_id
    limit least(greatest(coalesce(p_limit, 100), 1), 200)
    for update skip locked
  loop
    insert into public.notifications (user_id, title, body, notification_kind)
    values (v_user, 'Cart reminder', 'Your bakery cart may still have items.', 'cart');
    update bakery_private.growth_cart_reminders
    set last_queued_at = now(), last_cart_activity = null where user_id = v_user;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function bakery_private.clear_placed_growth_cart(), public.my_growth_cart_reminders(),
  public.set_my_growth_cart_reminders(boolean, boolean), public.record_my_growth_cart_activity(boolean),
  public.queue_growth_cart_reminders(integer) from public, anon, authenticated, service_role;
grant execute on function public.my_growth_cart_reminders(), public.set_my_growth_cart_reminders(boolean, boolean),
  public.record_my_growth_cart_activity(boolean) to authenticated;
grant execute on function public.queue_growth_cart_reminders(integer) to service_role;
