insert into public.store_settings (key, value) values
  ('personalized_catalogue', 'true'), ('birthday_reminders', 'false')
on conflict (key) do nothing;

create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders'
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
      'coupons', 'combos', 'society_delivery', 'loyalty', 'referrals',
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders'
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

create index orders_paid_purchase_history_idx on public.orders (user_id, created_at desc, id)
where paid and status = 'delivered' and fulfillment <> 'counter';

create function public.growth_purchase_suggestions()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_combos boolean := bakery_private.flag('combos');
begin
  if not bakery_private.flag('personalized_catalogue') then
    return '{"frequent_ids":[],"recommended_ids":[]}'::jsonb;
  end if;

  return (
    with recent_orders as materialized (
      select id, created_at from public.orders
      where user_id = v_user and status = 'delivered' and paid and fulfillment <> 'counter'
        and created_at >= now() - interval '1 year'
      order by created_at desc, id
      limit 100
    ), purchased as materialized (
      select item.product_id, count(*) as orders, sum(item.quantity) as units,
        max(recent_orders.created_at) as latest
      from recent_orders join public.order_items item on item.order_id = recent_orders.id
      group by item.product_id
    ), categories as (
      select product.category_id, sum(purchased.orders) as preference
      from purchased join public.products product on product.id = purchased.product_id
      group by product.category_id
    ), frequent as (
      select p.product_id, p.orders, p.units, p.latest
      from purchased p
      join public.products product on product.id = p.product_id
      left join public.combos combo on combo.product_id = product.id
      where product.active
        and case when combo.id is null then bakery_private.available_quantity(product.id) > 0
          else v_combos and combo.active and bakery_private.combo_stock(combo.id) > 0 end
      order by p.orders desc, p.units desc, p.latest desc, p.product_id
      limit 4
    ), recommended as (
      select product.id, categories.preference, product.featured
      from categories
      join public.products product on product.category_id = categories.category_id
      left join public.combos combo on combo.product_id = product.id
      where product.active and not exists (select 1 from purchased p where p.product_id = product.id)
        and case when combo.id is null then bakery_private.available_quantity(product.id) > 0
          else v_combos and combo.active and bakery_private.combo_stock(combo.id) > 0 end
      order by categories.preference desc, product.featured desc, product.id
      limit 4
    )
    select jsonb_build_object(
      'frequent_ids', coalesce((
        select jsonb_agg(product_id order by orders desc, units desc, latest desc, product_id)
        from frequent
      ), '[]'::jsonb),
      'recommended_ids', coalesce((
        select jsonb_agg(id order by preference desc, featured desc, id) from recommended
      ), '[]'::jsonb)
    )
  );
end;
$$;

create table bakery_private.birthday_preferences (
  user_id uuid primary key references public.customers (user_id) on delete cascade,
  reminder_on date check (reminder_on between date '2000-01-01' and date '2000-12-31'),
  last_reminded_year integer
);
create index birthday_preferences_reminder_idx on bakery_private.birthday_preferences (reminder_on)
where reminder_on is not null;
alter table bakery_private.birthday_preferences enable row level security;
revoke all on bakery_private.birthday_preferences from public, anon, authenticated;
revoke update (birthday_reminders_opt_in) on public.customers from authenticated;

alter table public.notifications
  add column notification_kind text not null default 'order',
  add constraint notifications_kind_check check (notification_kind in ('order', 'birthday'));

create function public.growth_birthday_preferences()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'enabled', coalesce(c.birthday_reminders_opt_in and b.reminder_on is not null, false),
    'month', extract(month from b.reminder_on)::integer,
    'day', extract(day from b.reminder_on)::integer
  )
  from (select bakery_private.growth_actor() as user_id) actor
  left join public.customers c using (user_id)
  left join bakery_private.birthday_preferences b using (user_id);
$$;

create function public.save_growth_birthday_preferences(p_enabled boolean, p_month integer, p_day integer)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_date date;
  v_previous date;
begin
  if p_enabled is null then
    raise exception 'Choose whether to receive birthday reminders.' using errcode = '22023';
  end if;
  if p_enabled then
    if not bakery_private.flag('birthday_reminders') then
      raise exception 'Birthday reminders are currently unavailable.' using errcode = '22023';
    end if;
    if p_month is null or p_day is null then
      raise exception 'Choose a valid birthday month and day.' using errcode = '22023';
    end if;
    begin
      v_date := make_date(2000, p_month, p_day);
    exception when datetime_field_overflow then
      raise exception 'Choose a valid birthday month and day.' using errcode = '22023';
    end;
  end if;

  -- Lock the same preference row the scheduler locks before enqueuing a delivery.
  insert into bakery_private.birthday_preferences (user_id) values (v_user)
  on conflict (user_id) do nothing;
  select reminder_on into v_previous from bakery_private.birthday_preferences
    where user_id = v_user for update;
  update bakery_private.birthday_preferences set reminder_on = v_date where user_id = v_user;
  update public.customers set birthday_reminders_opt_in = p_enabled, updated_at = now()
    where user_id = v_user;

  if not p_enabled or v_date is distinct from v_previous then
    update bakery_private.notification_outbox delivery
    set discarded_at = now(), lease_id = null, leased_until = null, last_error = 'PREFERENCE_CHANGED'
    from public.notifications notification
    where notification.id = delivery.notification_id
      and notification.user_id = v_user and notification.notification_kind = 'birthday'
      and delivery.sent_at is null and delivery.discarded_at is null;
  end if;
end;
$$;

create function public.queue_growth_birthday_reminders(p_limit integer default 100)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_preference record;
  v_notification uuid;
  v_count integer := 0;
begin
  if not bakery_private.flag('birthday_reminders') then
    return 0;
  end if;
  for v_preference in
    with days as (
      select v_today + offset_days as on_date from generate_series(0, 7) offsets(offset_days)
    ), due as (
      select make_date(2000, extract(month from on_date)::integer,
          extract(day from on_date)::integer) as month_day,
        extract(year from on_date)::integer as reminder_year
      from days
      union all
      select date '2000-02-29', extract(year from on_date)::integer
      from days
      where extract(month from on_date) = 2 and extract(day from on_date) = 28
        and extract(month from on_date + 1) = 3
    )
    select b.user_id, due.reminder_year
    from due
    join bakery_private.birthday_preferences b on b.reminder_on = due.month_day
    join public.customers c on c.user_id = b.user_id and c.birthday_reminders_opt_in
    where b.last_reminded_year is null or b.last_reminded_year < due.reminder_year
    order by due.reminder_year, due.month_day, b.user_id
    limit least(greatest(coalesce(p_limit, 100), 1), 200)
    for update of b skip locked
  loop
    insert into public.notifications (user_id, title, body, notification_kind)
    values (v_preference.user_id, 'Birthday reminder',
      'A birthday you saved is coming up this week.', 'birthday')
    returning id into v_notification;

    if bakery_private.flag('notifications') then
      insert into bakery_private.notification_outbox (notification_id, installation_id)
      select v_notification, d.installation_id from bakery_private.notification_devices d
      where d.user_id = v_preference.user_id
      for key share
      on conflict do nothing;
    end if;

    update bakery_private.birthday_preferences set last_reminded_year = v_preference.reminder_year
      where user_id = v_preference.user_id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.growth_purchase_suggestions(), public.growth_birthday_preferences(),
  public.save_growth_birthday_preferences(boolean, integer, integer),
  public.queue_growth_birthday_reminders(integer) from public, anon, authenticated, service_role;
grant execute on function public.growth_purchase_suggestions(), public.growth_birthday_preferences(),
  public.save_growth_birthday_preferences(boolean, integer, integer) to authenticated;
grant execute on function public.queue_growth_birthday_reminders(integer) to service_role;
