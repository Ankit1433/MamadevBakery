-- Mamadev Bakery 1.1.0 staging upgrade, source integration commit 09c16c3.
-- Use only after taking a restorable backup and confirming the first 14 migration versions.
-- This applies the seven incremental migrations in a transaction without running the sample seed.
-- This does not deploy Edge Functions or configure provider secrets.

begin;

do $bakery_upgrade$
begin
  if (select array_agg(version order by version) from supabase_migrations.schema_migrations) is distinct from array[
    '20261201000100',
    '20261201000200',
    '20261201000300',
    '20261201000400',
    '20261201000500',
    '20261201000600',
    '20261201000610',
    '20261201000620',
    '20261201000630',
    '20261201000640',
    '20261201000700',
    '20261201000800',
    '20261201000810',
    '20261201000900'
  ]::text[] then
    raise exception 'Unexpected migration history. The staging upgrade requires the original 14 versions, and applies once.';
  end if;
end
$bakery_upgrade$;

-- 20261201001000_customer_account_deletion.sql
create function public.customer_account_deletion_available()
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and not public.is_admin()
    and exists (select 1 from auth.users where id = auth.uid());
$$;

create function public.delete_customer_account(p_account_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_customer uuid := auth.uid();
  v_methods jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb -> 'amr';
  v_now numeric := extract(epoch from statement_timestamp());
begin
  if v_customer is null or v_customer is distinct from p_account_id then
    raise exception 'Account deletion is only available to customers.' using errcode = '42501';
  end if;

  -- Checkout and staff grants must reference this Auth row. Serializing on it
  -- makes a just-committed order visible before deciding whether to delete.
  perform 1 from auth.users where id = v_customer for update;
  if not found or public.is_admin() then
    raise exception 'Account deletion is only available to customers.' using errcode = '42501';
  end if;

  -- Use the provider's signed authentication method timestamp. A refreshed
  -- access token does not turn a previous password login into reauthentication.
  if not exists (
    select 1 from jsonb_array_elements(
      case when jsonb_typeof(v_methods) = 'array' then v_methods else '[]'::jsonb end
    ) method
    where method ->> 'method' = 'password'
      and case when jsonb_typeof(method -> 'timestamp') = 'number'
        then (method ->> 'timestamp')::numeric between v_now - 120 and v_now
        else false end
  ) then
    raise exception 'Confirm your password again to delete your account.' using errcode = 'PT422';
  end if;

  if exists (
    select 1 from public.orders o
    left join public.payments p on p.order_id = o.id
    left join bakery_private.razorpay_refund_jobs r on r.payment_id = p.id
    where (o.user_id = v_customer or o.created_by = v_customer)
      and (o.status not in ('delivered', 'cancelled', 'refunded')
        or (o.status = 'delivered' and not o.paid)
        or (o.status = 'cancelled' and o.paid)
        or r.state in ('queued', 'submitted', 'failed'))
  ) then
    raise exception 'Resolve open orders and payments before deleting your account.' using errcode = 'PT409';
  end if;

  update public.deliveries d set contact = '', proof_path = null
  from public.orders o where o.id = d.order_id
    and (o.user_id = v_customer or o.created_by = v_customer);
  update bakery_private.razorpay_reservations r set checkout_token_hash = null,
    checkout_token_expires_at = null
  from public.orders o where o.id = r.order_id
    and (o.user_id = v_customer or o.created_by = v_customer);
  update public.orders
  set customer = '', address = '', phone = '', instructions = '',
    address_id = null, request_payload = '{}'::jsonb
  where user_id = v_customer or created_by = v_customer;
  update public.bulk_order_requests
  set status = 'closed', message = 'Customer account removed', contact = '', staff_note = '',
    needed_on = null, updated_at = now()
  where user_id = v_customer;

  -- Foreign keys remove the profile, preferences, addresses, saved plans and
  -- push registrations, and detach the retained financial and audit records.
  delete from auth.users where id = v_customer;
end;
$$;

revoke execute on function public.customer_account_deletion_available(),
  public.delete_customer_account(uuid) from public, anon, authenticated;
grant execute on function public.customer_account_deletion_available(),
  public.delete_customer_account(uuid) to authenticated;


-- 20261201001100_growth_personalization.sql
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


-- 20261201001110_growth_promotions.sql
-- Keep the original stock locks, quote validation and price snapshots. Check
-- margins from those exact server-priced lines for cash, Razorpay and recurring orders.
alter function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  rename to validate_growth_order_snapshot;
revoke all on function bakery_private.validate_growth_order_snapshot(jsonb, boolean, uuid)
  from public, anon, authenticated, service_role;

create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_result jsonb := bakery_private.validate_growth_order_snapshot(p_request, p_lock, p_customer_id);
  v_discount bigint := (v_result #>> '{quote,discount}')::bigint;
  v_cost bigint;
  v_underpriced_combo boolean;
begin
  select sum(line.quantity * line.unit_cost),
    coalesce(bool_or(combo.id is not null and line.unit_price < line.unit_cost), false)
  into v_cost, v_underpriced_combo
  from jsonb_to_recordset(v_result -> 'lines') as line(
    product_id uuid, quantity bigint, unit_cost bigint, unit_price bigint
  )
  left join public.combos combo on combo.product_id = line.product_id;

  if v_underpriced_combo then
    raise exception 'A combo in the basket is temporarily unavailable.' using errcode = '22023';
  end if;
  if v_discount > 0 and (v_result #>> '{quote,subtotal}')::bigint - v_discount < v_cost then
    raise exception 'This coupon is unavailable for the basket.' using errcode = '22023';
  end if;
  return v_result;
end;
$$;
revoke all on function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  from public, anon, authenticated, service_role;

alter function public.save_growth_combo(jsonb) set schema bakery_private;
alter function bakery_private.save_growth_combo(jsonb) rename to save_growth_combo_recipe;
revoke all on function bakery_private.save_growth_combo_recipe(jsonb)
  from public, anon, authenticated, service_role;

create function public.save_growth_combo(p_combo jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.save_growth_combo_recipe(p_combo);
  if exists (
    select 1 from public.combos combo join public.products product on product.id = combo.product_id
    where combo.product_id = (p_combo ->> 'product_id')::uuid and combo.active
      and product.price < bakery_private.combo_cost(combo.id)
  ) then
    raise exception 'Set the combo selling price at or above its total component cost.'
      using errcode = '22023';
  end if;
end;
$$;
revoke all on function public.save_growth_combo(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.save_growth_combo(jsonb) to authenticated;

alter table public.bulk_order_requests drop constraint bulk_order_requests_kind_check;
alter table public.bulk_order_requests add constraint bulk_order_requests_kind_check
  check (kind in ('bulk', 'office', 'celebration', 'birthday', 'festival'));

create or replace function public.submit_growth_bulk(p_kind text, p_message text, p_contact text, p_needed_on date)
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
  if p_kind is null or p_kind not in ('bulk', 'office', 'celebration', 'birthday', 'festival')
    or length(trim(coalesce(p_message, ''))) not between 8 and 2000
    or v_contact !~ '^[0-9+() -]{10,20}$'
    or length(regexp_replace(v_contact, '[^0-9]', '', 'g')) not between 10 and 15
    or (p_needed_on is not null and p_needed_on not between v_today and v_today + 365)
    or (p_kind in ('birthday', 'festival') and p_needed_on is null) then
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


-- 20261201001200_shop_purchase_orders.sql
create table bakery_private.shop_purchase_orders (
  id uuid primary key,
  supplier_id uuid not null references public.suppliers,
  lines jsonb not null,
  status text not null default 'ordered' check (status in ('ordered', 'received', 'cancelled')),
  receipt_id uuid unique references public.inventory_purchases,
  created_at timestamptz not null default now(),
  created_by uuid references auth.users on delete set null,
  check ((status = 'received') = (receipt_id is not null))
);

create index shop_purchase_orders_recency_idx
  on bakery_private.shop_purchase_orders (created_at desc, id desc);

alter table bakery_private.shop_purchase_orders enable row level security;
revoke all on bakery_private.shop_purchase_orders from public, anon, authenticated, service_role;

create function public.create_shop_purchase_order(p_request jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_id uuid := (p_request ->> 'request_id')::uuid;
  v_supplier uuid := (p_request ->> 'supplier_id')::uuid;
  v_lines jsonb := p_request -> 'lines';
  v_existing bakery_private.shop_purchase_orders;
begin
  if jsonb_typeof(p_request) is distinct from 'object'
      or octet_length(p_request::text) > 100000 or v_id is null
      or jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'Enter a supplier and valid purchase order lines.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_lines) not between 1 and 100 then
    raise exception 'Enter 1 to 100 purchase lines.' using errcode = '22023';
  end if;

  -- Canonicalize the input to the fields that define the order.
  select jsonb_agg(jsonb_build_object('product_id', (line ->> 'product_id')::uuid,
    'quantity', (line ->> 'quantity')::integer, 'unit_cost', (line ->> 'unit_cost')::integer)
    order by line_number)
  into v_lines
  from jsonb_array_elements(v_lines) with ordinality input(line, line_number);

  perform pg_advisory_xact_lock(hashtextextended('bakery:purchase-order:' || v_id, 0));
  select * into v_existing from bakery_private.shop_purchase_orders where id = v_id;
  if found then
    if v_existing.supplier_id is distinct from v_supplier or v_existing.lines is distinct from v_lines then
      raise exception 'Purchase order retry does not match the saved request.' using errcode = '22023';
    end if;
    return v_id;
  end if;

  perform 1 from public.suppliers where id = v_supplier and active for share;
  if not found then
    raise exception 'Choose an active supplier.' using errcode = '22023';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(v_lines) as i(product_id uuid, quantity integer, unit_cost integer)
    left join public.products p on p.id = i.product_id
    where p.id is null or i.quantity is null or i.quantity not between 1 and 100000
      or i.unit_cost is null or i.unit_cost not between 0 and 100000000
  ) then
    raise exception 'Check the product, quantity and cost on each purchase line.' using errcode = '22023';
  end if;

  insert into bakery_private.shop_purchase_orders (id, supplier_id, lines, created_by)
  values (v_id, v_supplier, v_lines, v_actor);
  perform bakery_private.audit('purchase_order.created', v_id);
  return v_id;
end;
$$;

create function public.receive_shop_purchase_order(p_id uuid, p_receipt jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_order bakery_private.shop_purchase_orders;
  v_request jsonb;
  v_expiries jsonb := p_receipt -> 'expiries';
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_receipt) is distinct from 'object' or octet_length(p_receipt::text) > 10000
      or jsonb_typeof(v_expiries) is distinct from 'array' then
    raise exception 'Enter the invoice and batch expiry dates.' using errcode = '22023';
  end if;

  select * into v_order from bakery_private.shop_purchase_orders where id = p_id for update;
  if not found or v_order.status = 'cancelled' then
    raise exception 'The purchase order is unavailable for receiving.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_expiries) <> jsonb_array_length(v_order.lines)
      or exists (
        select 1 from jsonb_array_elements(v_expiries) expiry
        where jsonb_typeof(expiry) not in ('null', 'string')
      ) then
    raise exception 'Provide an expiry date or no expiry for each line.' using errcode = '22023';
  end if;

  select jsonb_build_object(
    'request_id', v_order.id,
    'purchase_order_id', v_order.id,
    'supplier_id', v_order.supplier_id,
    'invoice_number', trim(coalesce(p_receipt ->> 'invoice_number', '')),
    'purchased_on', (p_receipt ->> 'purchased_on')::date,
    'lines', jsonb_agg(line || jsonb_build_object('expires_on', (v_expiries ->> ((line_number - 1)::int))::date)
      order by line_number)
  ) into v_request
  from jsonb_array_elements(v_order.lines) with ordinality input(line, line_number);

  -- The shared receiving transaction owns quantity, invoice, stock and cost checks.
  v_id := public.receive_shop_purchase(v_request);
  if v_order.status = 'ordered' then
    update bakery_private.shop_purchase_orders set status = 'received', receipt_id = v_id
    where id = p_id;
    perform bakery_private.audit('purchase_order.received', p_id, jsonb_build_object('receipt_id', v_id));
  end if;
  return v_id;
end;
$$;

create function public.cancel_shop_purchase_order(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_status text;
begin
  perform bakery_private.require_admin();
  select status into v_status from bakery_private.shop_purchase_orders where id = p_id for update;
  if v_status = 'cancelled' then
    return;
  end if;
  if v_status is distinct from 'ordered' then
    raise exception 'Only a pending purchase order can be cancelled.' using errcode = '22023';
  end if;
  update bakery_private.shop_purchase_orders set status = 'cancelled' where id = p_id;
  perform bakery_private.audit('purchase_order.cancelled', p_id);
end;
$$;

create function public.list_shop_purchase_orders()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', po.id, 'supplier', s.name, 'status', po.status,
      'created_at', po.created_at, 'receipt_id', po.receipt_id,
      'lines', (select jsonb_agg(line || jsonb_build_object('product', coalesce(p.name, 'Unavailable product'))
                        order by line_number)
                from jsonb_array_elements(po.lines) with ordinality input(line, line_number)
                left join public.products p on p.id = (line ->> 'product_id')::uuid)
    ) order by (po.status <> 'ordered'), po.created_at desc, po.id desc)
    from (
      select * from bakery_private.shop_purchase_orders
      order by (status <> 'ordered'), created_at desc, id desc limit 100
    ) po
    join public.suppliers s on s.id = po.supplier_id
  ), '[]'::jsonb);
end;
$$;

revoke execute on function public.create_shop_purchase_order(jsonb),
  public.receive_shop_purchase_order(uuid, jsonb), public.cancel_shop_purchase_order(uuid),
  public.list_shop_purchase_orders() from public, anon, authenticated, service_role;
grant execute on function public.create_shop_purchase_order(jsonb),
  public.receive_shop_purchase_order(uuid, jsonb), public.cancel_shop_purchase_order(uuid),
  public.list_shop_purchase_orders() to authenticated;


-- 20261201001210_shop_inventory_disposal.sql
create table bakery_private.stock_disposals (
  request_id uuid primary key,
  batch_id uuid not null references public.inventory_batches,
  quantity integer not null check (quantity between 1 and 1000000),
  reason text not null check (reason in ('damaged', 'expired')),
  note text not null check (length(note) <= 150),
  created_at timestamptz not null default now()
);

alter table bakery_private.stock_disposals enable row level security;
revoke all on bakery_private.stock_disposals from public, anon, authenticated, service_role;

create function public.discard_shop_inventory(
  p_request_id uuid, p_batch_id uuid, p_quantity integer, p_reason text, p_note text default ''
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_note text := trim(coalesce(p_note, ''));
  v_batch public.inventory_batches;
  v_previous bakery_private.stock_disposals;
begin
  if p_request_id is null or p_batch_id is null or p_quantity is null
      or p_quantity not between 1 and 1000000 or p_reason is null
      or p_reason not in ('damaged', 'expired') or length(v_note) > 150 then
    raise exception 'Enter a valid stock count and disposal reason.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('bakery:disposal:' || p_request_id, 0));
  select * into v_previous from bakery_private.stock_disposals where request_id = p_request_id;
  if found then
    if (v_previous.batch_id, v_previous.quantity, v_previous.reason, v_previous.note)
        is distinct from (p_batch_id, p_quantity, p_reason, v_note) then
      raise exception 'Stock disposal retry does not match the saved request.' using errcode = '22023';
    end if;
    return;
  end if;

  -- Checkout, cancellation, receiving and disposal all serialize on the product first.
  perform p.id from public.products p
    join public.inventory_batches b on b.product_id = p.id where b.id = p_batch_id
    for update of p;
  select * into v_batch from public.inventory_batches where id = p_batch_id for update;
  if not found or v_batch.quantity < p_quantity then
    raise exception 'This batch no longer has that many units.' using errcode = '22023';
  end if;
  if p_reason = 'expired' and (v_batch.expires_at is null or v_batch.expires_at > now()) then
    raise exception 'This batch has not expired.' using errcode = '22023';
  end if;

  update public.inventory_batches set quantity = quantity - p_quantity where id = p_batch_id;
  insert into bakery_private.stock_disposals (request_id, batch_id, quantity, reason, note)
    values (p_request_id, p_batch_id, p_quantity, p_reason, v_note);
  insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (p_batch_id, v_batch.product_id, v_actor, -p_quantity, 'adjustment',
      initcap(p_reason) || ' stock disposal' || case when v_note <> '' then ' · ' || v_note else '' end);
  perform bakery_private.audit('inventory.discarded', v_batch.product_id, jsonb_build_object(
    'batch_id', p_batch_id, 'quantity', p_quantity, 'reason', p_reason
  ));
end;
$$;

create function public.list_shop_inventory_batches(p_product_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'batch_id', b.id, 'product_id', p.id, 'product', p.name, 'barcode', p.barcode,
      'category', c.name, 'active', p.active, 'quantity', coalesce(b.quantity, 0),
      'expired', coalesce(b.expires_at <= now(), false), 'expires_at', b.expires_at,
      'received_at', b.created_at, 'invoice_number', purchase.invoice_number,
      'low_stock', p.low_stock
    ) order by lower(p.name), p.id, b.expires_at nulls last, b.created_at, b.id)
    from public.products p
    join public.categories c on c.id = p.category_id
    left join public.inventory_batches b on b.product_id = p.id and b.quantity > 0
    left join public.inventory_purchase_items line on line.batch_id = b.id
    left join public.inventory_purchases purchase on purchase.id = line.purchase_id
    where p_product_id is null or (p.id = p_product_id and b.id is not null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function public.discard_shop_inventory(uuid, uuid, integer, text, text),
  public.list_shop_inventory_batches(uuid) from public, anon, authenticated, service_role;
grant execute on function public.discard_shop_inventory(uuid, uuid, integer, text, text),
  public.list_shop_inventory_batches(uuid) to authenticated;


-- 20261201001300_bakery_delivery_operations.sql
alter table public.deliveries
  add column proof_method text
    check (proof_method in ('recipient', 'authorized_handoff', 'safe_place')),
  add column proof_recorded_at timestamptz,
  add constraint delivery_proof_complete
    check ((proof_method is null) = (proof_recorded_at is null));

create index orders_dispatch_queue_idx on public.orders (status, created_at, id)
  where fulfillment in ('delivery', 'society')
    and status in ('packed', 'out_for_delivery');

create index deliveries_recent_proof_idx on public.deliveries (proof_recorded_at desc)
  where proof_recorded_at is not null;

-- Limit the proof to a delivery method and server timestamp. The existing
-- customer order history reports the transition to delivered.
create function public.list_delivery_operations()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (
    with queued as (
      select o.id, o.fulfillment, o.status, o.created_at, o.address, o.slot,
        o.delivery_slot_id, o.rider, o.courier_reference, s.name as society,
        row_number() over (partition by o.status order by o.created_at, o.id) as position
      from public.orders o
      join public.deliveries d on d.order_id = o.id and d.provider = 'manual'
      left join public.delivery_slots w on w.id = o.delivery_slot_id
      left join public.societies s on s.id = w.society_id
      where o.fulfillment in ('delivery', 'society')
        and o.status in ('packed', 'out_for_delivery')
    ),
    proofs as (
      select d.order_id, d.proof_method, d.proof_recorded_at
      from public.deliveries d
      where d.proof_recorded_at >= now() - interval '30 days'
      order by d.proof_recorded_at desc, d.order_id
      limit 20
    )
    select jsonb_build_object(
      'queue', coalesce((
        select jsonb_agg(to_jsonb(queue) - 'position' order by queue.created_at, queue.id)
        from queued queue where queue.position <= 100
      ), '[]'::jsonb),
      'has_more', exists (select 1 from queued where position > 100),
      'proofs', coalesce((
        select jsonb_agg(to_jsonb(proof) order by proof.proof_recorded_at desc, proof.order_id)
        from proofs proof
      ), '[]'::jsonb)
    )
  );
end;
$$;

create function public.dispatch_manual_deliveries(
  p_order_ids uuid[], p_rider text, p_reference text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_order public.orders;
  v_slot uuid;
  v_size integer := coalesce(cardinality(p_order_ids), 0);
  v_rider text := trim(coalesce(p_rider, ''));
  v_reference text := trim(coalesce(p_reference, ''));
begin
  perform bakery_private.require_admin();
  if v_size not between 1 and 100
    or v_size <> (select count(distinct candidate) from unnest(p_order_ids) candidate) then
    raise exception 'Select between 1 and 100 distinct deliveries.' using errcode = '22023';
  end if;
  if length(v_rider) > 120 or length(v_reference) > 200
    or (v_rider = '' and v_reference = '') then
    raise exception 'Enter a delivery rider or booking reference.' using errcode = '22023';
  end if;

  -- Use a consistent order when locking multiple orders. These are the same
  -- row locks used by cancellation, assignment, payment and status changes.
  for v_id in select candidate from unnest(p_order_ids) candidate order by candidate loop
    select o.* into v_order from public.orders o
      join public.deliveries d on d.order_id = o.id and d.provider = 'manual'
      where o.id = v_id for update of o;
    if not found or v_order.fulfillment not in ('delivery', 'society')
      or v_order.status not in ('packed', 'out_for_delivery') then
      raise exception 'One or more orders are unavailable for dispatch.' using errcode = '22023';
    end if;
    if v_size > 1 then
      if v_order.fulfillment <> 'society' or v_order.delivery_slot_id is null
        or (v_slot is not null and v_slot <> v_order.delivery_slot_id) then
        raise exception 'A dispatch batch must belong to one society delivery window.'
          using errcode = '22023';
      end if;
      v_slot := v_order.delivery_slot_id;
    end if;
    if v_order.status = 'packed' then
      perform public.assign_delivery(v_id, v_rider, v_reference);
      perform public.update_order(v_id, 'out_for_delivery');
    elsif v_order.rider <> v_rider or v_order.courier_reference <> v_reference then
      raise exception 'An order was already dispatched with a different assignment.'
        using errcode = '22023';
    end if;
  end loop;
end;
$$;

create function public.complete_manual_delivery(p_order_id uuid, p_proof_method text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_service public.deliveries;
begin
  perform bakery_private.require_admin();
  if p_proof_method is null
    or p_proof_method not in ('recipient', 'authorized_handoff', 'safe_place') then
    raise exception 'Select a delivery proof method.' using errcode = '22023';
  end if;
  select * into v_order from public.orders where id = p_order_id for update;
  if not found or v_order.fulfillment not in ('delivery', 'society') then
    raise exception 'Order is unavailable for proof of delivery.' using errcode = '22023';
  end if;
  select * into v_service from public.deliveries
    where order_id = p_order_id and provider = 'manual';
  if not found then
    raise exception 'Order is unavailable for proof of delivery.' using errcode = '22023';
  end if;
  if v_order.status = 'delivered' and v_service.proof_method = p_proof_method then
    return;
  end if;
  if v_order.status <> 'out_for_delivery' then
    raise exception 'An order must be out for delivery to record proof.' using errcode = '22023';
  end if;

  update public.deliveries
    set proof_method = p_proof_method, proof_recorded_at = now()
    where order_id = p_order_id;
  perform public.update_order(p_order_id, 'delivered');
  perform bakery_private.audit('delivery.proof_recorded', p_order_id,
    jsonb_build_object('method', p_proof_method));
end;
$$;

revoke execute on function public.list_delivery_operations(),
  public.dispatch_manual_deliveries(uuid[], text, text),
  public.complete_manual_delivery(uuid, text)
  from public, anon, authenticated;
grant execute on function public.list_delivery_operations(),
  public.dispatch_manual_deliveries(uuid[], text, text),
  public.complete_manual_delivery(uuid, text)
  to authenticated;


-- 20261201001400_bakery_promotional_notifications.sql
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

insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001000', 'customer_account_deletion', '{"create function public.customer_account_deletion_available()
returns boolean language sql stable security definer set search_path = '''' as $$
  select auth.uid() is not null and not public.is_admin()
    and exists (select 1 from auth.users where id = auth.uid());
$$","create function public.delete_customer_account(p_account_id uuid)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_customer uuid := auth.uid();
  v_methods jsonb := nullif(current_setting(''request.jwt.claims'', true), '''')::jsonb -> ''amr'';
  v_now numeric := extract(epoch from statement_timestamp());
begin
  if v_customer is null or v_customer is distinct from p_account_id then
    raise exception ''Account deletion is only available to customers.'' using errcode = ''42501'';
  end if;

  -- Checkout and staff grants must reference this Auth row. Serializing on it
  -- makes a just-committed order visible before deciding whether to delete.
  perform 1 from auth.users where id = v_customer for update;
  if not found or public.is_admin() then
    raise exception ''Account deletion is only available to customers.'' using errcode = ''42501'';
  end if;

  -- Use the provider''s signed authentication method timestamp. A refreshed
  -- access token does not turn a previous password login into reauthentication.
  if not exists (
    select 1 from jsonb_array_elements(
      case when jsonb_typeof(v_methods) = ''array'' then v_methods else ''[]''::jsonb end
    ) method
    where method ->> ''method'' = ''password''
      and case when jsonb_typeof(method -> ''timestamp'') = ''number''
        then (method ->> ''timestamp'')::numeric between v_now - 120 and v_now
        else false end
  ) then
    raise exception ''Confirm your password again to delete your account.'' using errcode = ''PT422'';
  end if;

  if exists (
    select 1 from public.orders o
    left join public.payments p on p.order_id = o.id
    left join bakery_private.razorpay_refund_jobs r on r.payment_id = p.id
    where (o.user_id = v_customer or o.created_by = v_customer)
      and (o.status not in (''delivered'', ''cancelled'', ''refunded'')
        or (o.status = ''delivered'' and not o.paid)
        or (o.status = ''cancelled'' and o.paid)
        or r.state in (''queued'', ''submitted'', ''failed''))
  ) then
    raise exception ''Resolve open orders and payments before deleting your account.'' using errcode = ''PT409'';
  end if;

  update public.deliveries d set contact = '''', proof_path = null
  from public.orders o where o.id = d.order_id
    and (o.user_id = v_customer or o.created_by = v_customer);
  update bakery_private.razorpay_reservations r set checkout_token_hash = null,
    checkout_token_expires_at = null
  from public.orders o where o.id = r.order_id
    and (o.user_id = v_customer or o.created_by = v_customer);
  update public.orders
  set customer = '''', address = '''', phone = '''', instructions = '''',
    address_id = null, request_payload = ''{}''::jsonb
  where user_id = v_customer or created_by = v_customer;
  update public.bulk_order_requests
  set status = ''closed'', message = ''Customer account removed'', contact = '''', staff_note = '''',
    needed_on = null, updated_at = now()
  where user_id = v_customer;

  -- Foreign keys remove the profile, preferences, addresses, saved plans and
  -- push registrations, and detach the retained financial and audit records.
  delete from auth.users where id = v_customer;
end;
$$","revoke execute on function public.customer_account_deletion_available(),
  public.delete_customer_account(uuid) from public, anon, authenticated","grant execute on function public.customer_account_deletion_available(),
  public.delete_customer_account(uuid) to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001100', 'growth_personalization', E'{"insert into public.store_settings (key, value) values
  (''personalized_catalogue'', ''true''), (''birthday_reminders'', ''false'')
on conflict (key) do nothing","create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''referrals'',
    ''recurring_orders'', ''bulk_orders'', ''personalized_catalogue'', ''birthday_reminders''
  ]) as flag(key);
$$","create or replace function public.save_growth_flags(p_flags jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_flag record;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_flags) is distinct from ''object'' then
    raise exception ''Feature settings must be an object.'' using errcode = ''22023'';
  end if;
  for v_flag in select key, value from jsonb_each(p_flags) order by key loop
    if v_flag.key not in (
      ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''referrals'',
      ''recurring_orders'', ''bulk_orders'', ''personalized_catalogue'', ''birthday_reminders''
    ) or jsonb_typeof(v_flag.value) <> ''boolean'' then
      raise exception ''Invalid growth feature setting.'' using errcode = ''22023'';
    end if;
    if v_flag.key = ''combos'' then
      perform pg_advisory_xact_lock(hashtextextended(''bakery-combo-recipes'', 0));
    end if;
    insert into public.store_settings (key, value) values (v_flag.key, v_flag.value)
    on conflict (key) do update set value = excluded.value;
  end loop;
  perform bakery_private.audit(''growth.flags_saved'', null, p_flags);
end;
$$","create index orders_paid_purchase_history_idx on public.orders (user_id, created_at desc, id)
where paid and status = ''delivered'' and fulfillment <> ''counter''","create function public.growth_purchase_suggestions()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_combos boolean := bakery_private.flag(''combos'');
begin
  if not bakery_private.flag(''personalized_catalogue'') then
    return ''{\\"frequent_ids\\":[],\\"recommended_ids\\":[]}''::jsonb;
  end if;

  return (
    with recent_orders as materialized (
      select id, created_at from public.orders
      where user_id = v_user and status = ''delivered'' and paid and fulfillment <> ''counter''
        and created_at >= now() - interval ''1 year''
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
      ''frequent_ids'', coalesce((
        select jsonb_agg(product_id order by orders desc, units desc, latest desc, product_id)
        from frequent
      ), ''[]''::jsonb),
      ''recommended_ids'', coalesce((
        select jsonb_agg(id order by preference desc, featured desc, id) from recommended
      ), ''[]''::jsonb)
    )
  );
end;
$$","create table bakery_private.birthday_preferences (
  user_id uuid primary key references public.customers (user_id) on delete cascade,
  reminder_on date check (reminder_on between date ''2000-01-01'' and date ''2000-12-31''),
  last_reminded_year integer
)","create index birthday_preferences_reminder_idx on bakery_private.birthday_preferences (reminder_on)
where reminder_on is not null","alter table bakery_private.birthday_preferences enable row level security","revoke all on bakery_private.birthday_preferences from public, anon, authenticated","revoke update (birthday_reminders_opt_in) on public.customers from authenticated","alter table public.notifications
  add column notification_kind text not null default ''order'',
  add constraint notifications_kind_check check (notification_kind in (''order'', ''birthday''))","create function public.growth_birthday_preferences()
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_build_object(
    ''enabled'', coalesce(c.birthday_reminders_opt_in and b.reminder_on is not null, false),
    ''month'', extract(month from b.reminder_on)::integer,
    ''day'', extract(day from b.reminder_on)::integer
  )
  from (select bakery_private.growth_actor() as user_id) actor
  left join public.customers c using (user_id)
  left join bakery_private.birthday_preferences b using (user_id);
$$","create function public.save_growth_birthday_preferences(p_enabled boolean, p_month integer, p_day integer)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_date date;
  v_previous date;
begin
  if p_enabled is null then
    raise exception ''Choose whether to receive birthday reminders.'' using errcode = ''22023'';
  end if;
  if p_enabled then
    if not bakery_private.flag(''birthday_reminders'') then
      raise exception ''Birthday reminders are currently unavailable.'' using errcode = ''22023'';
    end if;
    if p_month is null or p_day is null then
      raise exception ''Choose a valid birthday month and day.'' using errcode = ''22023'';
    end if;
    begin
      v_date := make_date(2000, p_month, p_day);
    exception when datetime_field_overflow then
      raise exception ''Choose a valid birthday month and day.'' using errcode = ''22023'';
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
    set discarded_at = now(), lease_id = null, leased_until = null, last_error = ''PREFERENCE_CHANGED''
    from public.notifications notification
    where notification.id = delivery.notification_id
      and notification.user_id = v_user and notification.notification_kind = ''birthday''
      and delivery.sent_at is null and delivery.discarded_at is null;
  end if;
end;
$$","create function public.queue_growth_birthday_reminders(p_limit integer default 100)
returns integer language plpgsql security definer set search_path = '''' as $$
declare
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
  v_preference record;
  v_notification uuid;
  v_count integer := 0;
begin
  if not bakery_private.flag(''birthday_reminders'') then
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
      select date ''2000-02-29'', extract(year from on_date)::integer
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
    values (v_preference.user_id, ''Birthday reminder'',
      ''A birthday you saved is coming up this week.'', ''birthday'')
    returning id into v_notification;

    if bakery_private.flag(''notifications'') then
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
$$","revoke all on function public.growth_purchase_suggestions(), public.growth_birthday_preferences(),
  public.save_growth_birthday_preferences(boolean, integer, integer),
  public.queue_growth_birthday_reminders(integer) from public, anon, authenticated, service_role","grant execute on function public.growth_purchase_suggestions(), public.growth_birthday_preferences(),
  public.save_growth_birthday_preferences(boolean, integer, integer) to authenticated","grant execute on function public.queue_growth_birthday_reminders(integer) to service_role"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001110', 'growth_promotions', '{"-- Keep the original stock locks, quote validation and price snapshots. Check
-- margins from those exact server-priced lines for cash, Razorpay and recurring orders.
alter function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  rename to validate_growth_order_snapshot","revoke all on function bakery_private.validate_growth_order_snapshot(jsonb, boolean, uuid)
  from public, anon, authenticated, service_role","create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '''' as $$
declare
  v_result jsonb := bakery_private.validate_growth_order_snapshot(p_request, p_lock, p_customer_id);
  v_discount bigint := (v_result #>> ''{quote,discount}'')::bigint;
  v_cost bigint;
  v_underpriced_combo boolean;
begin
  select sum(line.quantity * line.unit_cost),
    coalesce(bool_or(combo.id is not null and line.unit_price < line.unit_cost), false)
  into v_cost, v_underpriced_combo
  from jsonb_to_recordset(v_result -> ''lines'') as line(
    product_id uuid, quantity bigint, unit_cost bigint, unit_price bigint
  )
  left join public.combos combo on combo.product_id = line.product_id;

  if v_underpriced_combo then
    raise exception ''A combo in the basket is temporarily unavailable.'' using errcode = ''22023'';
  end if;
  if v_discount > 0 and (v_result #>> ''{quote,subtotal}'')::bigint - v_discount < v_cost then
    raise exception ''This coupon is unavailable for the basket.'' using errcode = ''22023'';
  end if;
  return v_result;
end;
$$","revoke all on function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  from public, anon, authenticated, service_role","alter function public.save_growth_combo(jsonb) set schema bakery_private","alter function bakery_private.save_growth_combo(jsonb) rename to save_growth_combo_recipe","revoke all on function bakery_private.save_growth_combo_recipe(jsonb)
  from public, anon, authenticated, service_role","create function public.save_growth_combo(p_combo jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.save_growth_combo_recipe(p_combo);
  if exists (
    select 1 from public.combos combo join public.products product on product.id = combo.product_id
    where combo.product_id = (p_combo ->> ''product_id'')::uuid and combo.active
      and product.price < bakery_private.combo_cost(combo.id)
  ) then
    raise exception ''Set the combo selling price at or above its total component cost.''
      using errcode = ''22023'';
  end if;
end;
$$","revoke all on function public.save_growth_combo(jsonb) from public, anon, authenticated, service_role","grant execute on function public.save_growth_combo(jsonb) to authenticated","alter table public.bulk_order_requests drop constraint bulk_order_requests_kind_check","alter table public.bulk_order_requests add constraint bulk_order_requests_kind_check
  check (kind in (''bulk'', ''office'', ''celebration'', ''birthday'', ''festival''))","create or replace function public.submit_growth_bulk(p_kind text, p_message text, p_contact text, p_needed_on date)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_contact text := trim(coalesce(p_contact, ''''));
  v_id uuid;
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
begin
  if not bakery_private.flag(''bulk_orders'') then
    raise exception ''Special order requests are currently unavailable.'' using errcode = ''22023'';
  end if;
  if p_kind is null or p_kind not in (''bulk'', ''office'', ''celebration'', ''birthday'', ''festival'')
    or length(trim(coalesce(p_message, ''''))) not between 8 and 2000
    or v_contact !~ ''^[0-9+() -]{10,20}$''
    or length(regexp_replace(v_contact, ''[^0-9]'', '''', ''g'')) not between 10 and 15
    or (p_needed_on is not null and p_needed_on not between v_today and v_today + 365)
    or (p_kind in (''birthday'', ''festival'') and p_needed_on is null) then
    raise exception ''Enter the contact number, order details and requested future date.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery-bulk:'' || v_user::text, 0));
  if (select count(*) from public.bulk_order_requests
    where user_id = v_user and created_at >= now() - interval ''24 hours'') >= 10 then
    raise exception ''Too many special order requests today.'' using errcode = ''P0001'';
  end if;
  insert into public.bulk_order_requests (user_id, kind, message, contact, needed_on)
  values (v_user, p_kind, trim(p_message), v_contact, p_needed_on) returning id into v_id;
  return v_id;
end;
$$"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001200', 'shop_purchase_orders', '{"create table bakery_private.shop_purchase_orders (
  id uuid primary key,
  supplier_id uuid not null references public.suppliers,
  lines jsonb not null,
  status text not null default ''ordered'' check (status in (''ordered'', ''received'', ''cancelled'')),
  receipt_id uuid unique references public.inventory_purchases,
  created_at timestamptz not null default now(),
  created_by uuid references auth.users on delete set null,
  check ((status = ''received'') = (receipt_id is not null))
)","create index shop_purchase_orders_recency_idx
  on bakery_private.shop_purchase_orders (created_at desc, id desc)","alter table bakery_private.shop_purchase_orders enable row level security","revoke all on bakery_private.shop_purchase_orders from public, anon, authenticated, service_role","create function public.create_shop_purchase_order(p_request jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_id uuid := (p_request ->> ''request_id'')::uuid;
  v_supplier uuid := (p_request ->> ''supplier_id'')::uuid;
  v_lines jsonb := p_request -> ''lines'';
  v_existing bakery_private.shop_purchase_orders;
begin
  if jsonb_typeof(p_request) is distinct from ''object''
      or octet_length(p_request::text) > 100000 or v_id is null
      or jsonb_typeof(v_lines) is distinct from ''array'' then
    raise exception ''Enter a supplier and valid purchase order lines.'' using errcode = ''22023'';
  end if;
  if jsonb_array_length(v_lines) not between 1 and 100 then
    raise exception ''Enter 1 to 100 purchase lines.'' using errcode = ''22023'';
  end if;

  -- Canonicalize the input to the fields that define the order.
  select jsonb_agg(jsonb_build_object(''product_id'', (line ->> ''product_id'')::uuid,
    ''quantity'', (line ->> ''quantity'')::integer, ''unit_cost'', (line ->> ''unit_cost'')::integer)
    order by line_number)
  into v_lines
  from jsonb_array_elements(v_lines) with ordinality input(line, line_number);

  perform pg_advisory_xact_lock(hashtextextended(''bakery:purchase-order:'' || v_id, 0));
  select * into v_existing from bakery_private.shop_purchase_orders where id = v_id;
  if found then
    if v_existing.supplier_id is distinct from v_supplier or v_existing.lines is distinct from v_lines then
      raise exception ''Purchase order retry does not match the saved request.'' using errcode = ''22023'';
    end if;
    return v_id;
  end if;

  perform 1 from public.suppliers where id = v_supplier and active for share;
  if not found then
    raise exception ''Choose an active supplier.'' using errcode = ''22023'';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(v_lines) as i(product_id uuid, quantity integer, unit_cost integer)
    left join public.products p on p.id = i.product_id
    where p.id is null or i.quantity is null or i.quantity not between 1 and 100000
      or i.unit_cost is null or i.unit_cost not between 0 and 100000000
  ) then
    raise exception ''Check the product, quantity and cost on each purchase line.'' using errcode = ''22023'';
  end if;

  insert into bakery_private.shop_purchase_orders (id, supplier_id, lines, created_by)
  values (v_id, v_supplier, v_lines, v_actor);
  perform bakery_private.audit(''purchase_order.created'', v_id);
  return v_id;
end;
$$","create function public.receive_shop_purchase_order(p_id uuid, p_receipt jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_order bakery_private.shop_purchase_orders;
  v_request jsonb;
  v_expiries jsonb := p_receipt -> ''expiries'';
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_receipt) is distinct from ''object'' or octet_length(p_receipt::text) > 10000
      or jsonb_typeof(v_expiries) is distinct from ''array'' then
    raise exception ''Enter the invoice and batch expiry dates.'' using errcode = ''22023'';
  end if;

  select * into v_order from bakery_private.shop_purchase_orders where id = p_id for update;
  if not found or v_order.status = ''cancelled'' then
    raise exception ''The purchase order is unavailable for receiving.'' using errcode = ''22023'';
  end if;
  if jsonb_array_length(v_expiries) <> jsonb_array_length(v_order.lines)
      or exists (
        select 1 from jsonb_array_elements(v_expiries) expiry
        where jsonb_typeof(expiry) not in (''null'', ''string'')
      ) then
    raise exception ''Provide an expiry date or no expiry for each line.'' using errcode = ''22023'';
  end if;

  select jsonb_build_object(
    ''request_id'', v_order.id,
    ''purchase_order_id'', v_order.id,
    ''supplier_id'', v_order.supplier_id,
    ''invoice_number'', trim(coalesce(p_receipt ->> ''invoice_number'', '''')),
    ''purchased_on'', (p_receipt ->> ''purchased_on'')::date,
    ''lines'', jsonb_agg(line || jsonb_build_object(''expires_on'', (v_expiries ->> ((line_number - 1)::int))::date)
      order by line_number)
  ) into v_request
  from jsonb_array_elements(v_order.lines) with ordinality input(line, line_number);

  -- The shared receiving transaction owns quantity, invoice, stock and cost checks.
  v_id := public.receive_shop_purchase(v_request);
  if v_order.status = ''ordered'' then
    update bakery_private.shop_purchase_orders set status = ''received'', receipt_id = v_id
    where id = p_id;
    perform bakery_private.audit(''purchase_order.received'', p_id, jsonb_build_object(''receipt_id'', v_id));
  end if;
  return v_id;
end;
$$","create function public.cancel_shop_purchase_order(p_id uuid)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_status text;
begin
  perform bakery_private.require_admin();
  select status into v_status from bakery_private.shop_purchase_orders where id = p_id for update;
  if v_status = ''cancelled'' then
    return;
  end if;
  if v_status is distinct from ''ordered'' then
    raise exception ''Only a pending purchase order can be cancelled.'' using errcode = ''22023'';
  end if;
  update bakery_private.shop_purchase_orders set status = ''cancelled'' where id = p_id;
  perform bakery_private.audit(''purchase_order.cancelled'', p_id);
end;
$$","create function public.list_shop_purchase_orders()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      ''id'', po.id, ''supplier'', s.name, ''status'', po.status,
      ''created_at'', po.created_at, ''receipt_id'', po.receipt_id,
      ''lines'', (select jsonb_agg(line || jsonb_build_object(''product'', coalesce(p.name, ''Unavailable product''))
                        order by line_number)
                from jsonb_array_elements(po.lines) with ordinality input(line, line_number)
                left join public.products p on p.id = (line ->> ''product_id'')::uuid)
    ) order by (po.status <> ''ordered''), po.created_at desc, po.id desc)
    from (
      select * from bakery_private.shop_purchase_orders
      order by (status <> ''ordered''), created_at desc, id desc limit 100
    ) po
    join public.suppliers s on s.id = po.supplier_id
  ), ''[]''::jsonb);
end;
$$","revoke execute on function public.create_shop_purchase_order(jsonb),
  public.receive_shop_purchase_order(uuid, jsonb), public.cancel_shop_purchase_order(uuid),
  public.list_shop_purchase_orders() from public, anon, authenticated, service_role","grant execute on function public.create_shop_purchase_order(jsonb),
  public.receive_shop_purchase_order(uuid, jsonb), public.cancel_shop_purchase_order(uuid),
  public.list_shop_purchase_orders() to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001210', 'shop_inventory_disposal', '{"create table bakery_private.stock_disposals (
  request_id uuid primary key,
  batch_id uuid not null references public.inventory_batches,
  quantity integer not null check (quantity between 1 and 1000000),
  reason text not null check (reason in (''damaged'', ''expired'')),
  note text not null check (length(note) <= 150),
  created_at timestamptz not null default now()
)","alter table bakery_private.stock_disposals enable row level security","revoke all on bakery_private.stock_disposals from public, anon, authenticated, service_role","create function public.discard_shop_inventory(
  p_request_id uuid, p_batch_id uuid, p_quantity integer, p_reason text, p_note text default ''''
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_note text := trim(coalesce(p_note, ''''));
  v_batch public.inventory_batches;
  v_previous bakery_private.stock_disposals;
begin
  if p_request_id is null or p_batch_id is null or p_quantity is null
      or p_quantity not between 1 and 1000000 or p_reason is null
      or p_reason not in (''damaged'', ''expired'') or length(v_note) > 150 then
    raise exception ''Enter a valid stock count and disposal reason.'' using errcode = ''22023'';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(''bakery:disposal:'' || p_request_id, 0));
  select * into v_previous from bakery_private.stock_disposals where request_id = p_request_id;
  if found then
    if (v_previous.batch_id, v_previous.quantity, v_previous.reason, v_previous.note)
        is distinct from (p_batch_id, p_quantity, p_reason, v_note) then
      raise exception ''Stock disposal retry does not match the saved request.'' using errcode = ''22023'';
    end if;
    return;
  end if;

  -- Checkout, cancellation, receiving and disposal all serialize on the product first.
  perform p.id from public.products p
    join public.inventory_batches b on b.product_id = p.id where b.id = p_batch_id
    for update of p;
  select * into v_batch from public.inventory_batches where id = p_batch_id for update;
  if not found or v_batch.quantity < p_quantity then
    raise exception ''This batch no longer has that many units.'' using errcode = ''22023'';
  end if;
  if p_reason = ''expired'' and (v_batch.expires_at is null or v_batch.expires_at > now()) then
    raise exception ''This batch has not expired.'' using errcode = ''22023'';
  end if;

  update public.inventory_batches set quantity = quantity - p_quantity where id = p_batch_id;
  insert into bakery_private.stock_disposals (request_id, batch_id, quantity, reason, note)
    values (p_request_id, p_batch_id, p_quantity, p_reason, v_note);
  insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (p_batch_id, v_batch.product_id, v_actor, -p_quantity, ''adjustment'',
      initcap(p_reason) || '' stock disposal'' || case when v_note <> '''' then '' · '' || v_note else '''' end);
  perform bakery_private.audit(''inventory.discarded'', v_batch.product_id, jsonb_build_object(
    ''batch_id'', p_batch_id, ''quantity'', p_quantity, ''reason'', p_reason
  ));
end;
$$","create function public.list_shop_inventory_batches(p_product_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      ''batch_id'', b.id, ''product_id'', p.id, ''product'', p.name, ''barcode'', p.barcode,
      ''category'', c.name, ''active'', p.active, ''quantity'', coalesce(b.quantity, 0),
      ''expired'', coalesce(b.expires_at <= now(), false), ''expires_at'', b.expires_at,
      ''received_at'', b.created_at, ''invoice_number'', purchase.invoice_number,
      ''low_stock'', p.low_stock
    ) order by lower(p.name), p.id, b.expires_at nulls last, b.created_at, b.id)
    from public.products p
    join public.categories c on c.id = p.category_id
    left join public.inventory_batches b on b.product_id = p.id and b.quantity > 0
    left join public.inventory_purchase_items line on line.batch_id = b.id
    left join public.inventory_purchases purchase on purchase.id = line.purchase_id
    where p_product_id is null or (p.id = p_product_id and b.id is not null)
  ), ''[]''::jsonb);
end;
$$","revoke execute on function public.discard_shop_inventory(uuid, uuid, integer, text, text),
  public.list_shop_inventory_batches(uuid) from public, anon, authenticated, service_role","grant execute on function public.discard_shop_inventory(uuid, uuid, integer, text, text),
  public.list_shop_inventory_batches(uuid) to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001300', 'bakery_delivery_operations', '{"alter table public.deliveries
  add column proof_method text
    check (proof_method in (''recipient'', ''authorized_handoff'', ''safe_place'')),
  add column proof_recorded_at timestamptz,
  add constraint delivery_proof_complete
    check ((proof_method is null) = (proof_recorded_at is null))","create index orders_dispatch_queue_idx on public.orders (status, created_at, id)
  where fulfillment in (''delivery'', ''society'')
    and status in (''packed'', ''out_for_delivery'')","create index deliveries_recent_proof_idx on public.deliveries (proof_recorded_at desc)
  where proof_recorded_at is not null","-- Limit the proof to a delivery method and server timestamp. The existing
-- customer order history reports the transition to delivered.
create function public.list_delivery_operations()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return (
    with queued as (
      select o.id, o.fulfillment, o.status, o.created_at, o.address, o.slot,
        o.delivery_slot_id, o.rider, o.courier_reference, s.name as society,
        row_number() over (partition by o.status order by o.created_at, o.id) as position
      from public.orders o
      join public.deliveries d on d.order_id = o.id and d.provider = ''manual''
      left join public.delivery_slots w on w.id = o.delivery_slot_id
      left join public.societies s on s.id = w.society_id
      where o.fulfillment in (''delivery'', ''society'')
        and o.status in (''packed'', ''out_for_delivery'')
    ),
    proofs as (
      select d.order_id, d.proof_method, d.proof_recorded_at
      from public.deliveries d
      where d.proof_recorded_at >= now() - interval ''30 days''
      order by d.proof_recorded_at desc, d.order_id
      limit 20
    )
    select jsonb_build_object(
      ''queue'', coalesce((
        select jsonb_agg(to_jsonb(queue) - ''position'' order by queue.created_at, queue.id)
        from queued queue where queue.position <= 100
      ), ''[]''::jsonb),
      ''has_more'', exists (select 1 from queued where position > 100),
      ''proofs'', coalesce((
        select jsonb_agg(to_jsonb(proof) order by proof.proof_recorded_at desc, proof.order_id)
        from proofs proof
      ), ''[]''::jsonb)
    )
  );
end;
$$","create function public.dispatch_manual_deliveries(
  p_order_ids uuid[], p_rider text, p_reference text
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid;
  v_order public.orders;
  v_slot uuid;
  v_size integer := coalesce(cardinality(p_order_ids), 0);
  v_rider text := trim(coalesce(p_rider, ''''));
  v_reference text := trim(coalesce(p_reference, ''''));
begin
  perform bakery_private.require_admin();
  if v_size not between 1 and 100
    or v_size <> (select count(distinct candidate) from unnest(p_order_ids) candidate) then
    raise exception ''Select between 1 and 100 distinct deliveries.'' using errcode = ''22023'';
  end if;
  if length(v_rider) > 120 or length(v_reference) > 200
    or (v_rider = '''' and v_reference = '''') then
    raise exception ''Enter a delivery rider or booking reference.'' using errcode = ''22023'';
  end if;

  -- Use a consistent order when locking multiple orders. These are the same
  -- row locks used by cancellation, assignment, payment and status changes.
  for v_id in select candidate from unnest(p_order_ids) candidate order by candidate loop
    select o.* into v_order from public.orders o
      join public.deliveries d on d.order_id = o.id and d.provider = ''manual''
      where o.id = v_id for update of o;
    if not found or v_order.fulfillment not in (''delivery'', ''society'')
      or v_order.status not in (''packed'', ''out_for_delivery'') then
      raise exception ''One or more orders are unavailable for dispatch.'' using errcode = ''22023'';
    end if;
    if v_size > 1 then
      if v_order.fulfillment <> ''society'' or v_order.delivery_slot_id is null
        or (v_slot is not null and v_slot <> v_order.delivery_slot_id) then
        raise exception ''A dispatch batch must belong to one society delivery window.''
          using errcode = ''22023'';
      end if;
      v_slot := v_order.delivery_slot_id;
    end if;
    if v_order.status = ''packed'' then
      perform public.assign_delivery(v_id, v_rider, v_reference);
      perform public.update_order(v_id, ''out_for_delivery'');
    elsif v_order.rider <> v_rider or v_order.courier_reference <> v_reference then
      raise exception ''An order was already dispatched with a different assignment.''
        using errcode = ''22023'';
    end if;
  end loop;
end;
$$","create function public.complete_manual_delivery(p_order_id uuid, p_proof_method text)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_order public.orders;
  v_service public.deliveries;
begin
  perform bakery_private.require_admin();
  if p_proof_method is null
    or p_proof_method not in (''recipient'', ''authorized_handoff'', ''safe_place'') then
    raise exception ''Select a delivery proof method.'' using errcode = ''22023'';
  end if;
  select * into v_order from public.orders where id = p_order_id for update;
  if not found or v_order.fulfillment not in (''delivery'', ''society'') then
    raise exception ''Order is unavailable for proof of delivery.'' using errcode = ''22023'';
  end if;
  select * into v_service from public.deliveries
    where order_id = p_order_id and provider = ''manual'';
  if not found then
    raise exception ''Order is unavailable for proof of delivery.'' using errcode = ''22023'';
  end if;
  if v_order.status = ''delivered'' and v_service.proof_method = p_proof_method then
    return;
  end if;
  if v_order.status <> ''out_for_delivery'' then
    raise exception ''An order must be out for delivery to record proof.'' using errcode = ''22023'';
  end if;

  update public.deliveries
    set proof_method = p_proof_method, proof_recorded_at = now()
    where order_id = p_order_id;
  perform public.update_order(p_order_id, ''delivered'');
  perform bakery_private.audit(''delivery.proof_recorded'', p_order_id,
    jsonb_build_object(''method'', p_proof_method));
end;
$$","revoke execute on function public.list_delivery_operations(),
  public.dispatch_manual_deliveries(uuid[], text, text),
  public.complete_manual_delivery(uuid, text)
  from public, anon, authenticated","grant execute on function public.list_delivery_operations(),
  public.dispatch_manual_deliveries(uuid[], text, text),
  public.complete_manual_delivery(uuid, text)
  to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001400', 'bakery_promotional_notifications', '{"create table bakery_private.offer_announcements (
  id uuid primary key default gen_random_uuid(),
  coupon_code text not null,
  coupon_starts_at timestamptz not null,
  created_at timestamptz not null default now(),
  unique (coupon_code, coupon_starts_at)
)","alter table bakery_private.offer_announcements enable row level security","revoke all on bakery_private.offer_announcements from public, anon, authenticated, service_role","create index offer_announcements_created_idx on bakery_private.offer_announcements (created_at desc)","alter table public.notifications
  add column offer_announcement_id uuid references bakery_private.offer_announcements,
  add column offer_code text,
  drop constraint notifications_kind_check,
  add constraint notifications_kind_check
    check (notification_kind in (''order'', ''birthday'', ''promotion'')),
  add constraint notifications_offer_check check (
    (notification_kind = ''promotion'' and offer_announcement_id is not null
      and offer_code is not null and offer_code ~ ''^[A-Z0-9_-]{2,32}$'' and order_id is null)
    or (notification_kind <> ''promotion'' and offer_announcement_id is null and offer_code is null)
  )","create index notifications_offer_announcement_idx on public.notifications (offer_announcement_id)
  where offer_announcement_id is not null","create function bakery_private.marketing_notifications_available()
returns boolean language sql stable set search_path = '''' as $$
  select bakery_private.flag(''notifications'') and bakery_private.flag(''marketing'');
$$","create or replace function public.bakery_push_preferences(p_installation uuid)
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_build_object(
    ''available'', bakery_private.flag(''notifications''),
    ''registered'', exists (
      select 1 from bakery_private.notification_devices
      where installation_id = p_installation and user_id = auth.uid()
    ),
    ''birthday_available'', bakery_private.flag(''birthday_reminders''),
    ''offers_available'', bakery_private.marketing_notifications_available(),
    ''offers_enabled'', coalesce((
      select marketing_opt_in from public.customers where user_id = auth.uid()
    ), false)
  );
$$","revoke update (marketing_opt_in) on public.customers from authenticated","create function public.set_bakery_offer_consent(p_enabled boolean)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  if auth.uid() is null or p_enabled is null
    or (p_enabled and not bakery_private.marketing_notifications_available()) then
    raise exception ''Offer notifications are unavailable.'' using errcode = ''42501'';
  end if;
  update public.customers set marketing_opt_in = p_enabled, updated_at = now()
    where user_id = auth.uid();
  if not found then
    raise exception ''Customer account is unavailable.'' using errcode = ''42501'';
  end if;
  if not p_enabled then
    update bakery_private.notification_outbox q set
      discarded_at = now(), lease_id = null, leased_until = null, last_error = ''CONSENT_WITHDRAWN''
      from public.notifications n
      where n.id = q.notification_id and n.user_id = auth.uid()
        and n.notification_kind = ''promotion'' and q.sent_at is null and q.discarded_at is null;
  end if;
end;
$$","-- Offers are tied to a live coupon occurrence rather than arbitrary texts or
-- destinations. The staff dashboard never reads subscriber identities or tokens.
create function public.get_bakery_offer_announcements()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    ''enabled'', bakery_private.marketing_notifications_available() and bakery_private.flag(''coupons''),
    ''codes'', (
      select coalesce(jsonb_agg(code order by code), ''[]''::jsonb)
      from public.coupons c where c.active and c.starts_at <= now()
        and (c.ends_at is null or c.ends_at > now())
        and not exists (
          select 1 from bakery_private.offer_announcements a
          where a.coupon_code = c.code and a.coupon_starts_at = c.starts_at
        )
    ),
    ''recent'', (
      select coalesce(jsonb_agg(to_jsonb(stats) order by stats.created_at desc), ''[]''::jsonb)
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
$$","create function public.enqueue_bakery_offer_announcement(p_coupon_code text)
returns integer language plpgsql security definer set search_path = '''' as $$
declare
  v_coupon public.coupons;
  v_campaign uuid;
  v_devices integer;
begin
  perform bakery_private.require_admin();
  if not bakery_private.marketing_notifications_available() or not bakery_private.flag(''coupons'') then
    raise exception ''Offer announcements are disabled.'' using errcode = ''55000'';
  end if;
  perform pg_advisory_xact_lock(20261201, 1400);
  select * into v_coupon from public.coupons
    where code = upper(trim(p_coupon_code)) and active and starts_at <= now()
      and (ends_at is null or ends_at > now()) for share;
  if not found then
    raise exception ''Choose an active coupon.'' using errcode = ''22023'';
  end if;
  if exists (
    select 1 from bakery_private.offer_announcements
    where coupon_code = v_coupon.code and coupon_starts_at = v_coupon.starts_at
  ) then
    return 0;
  end if;
  if exists (
    select 1 from bakery_private.offer_announcements
    where created_at > now() - interval ''1 day''
  ) then
    raise exception ''The shop can send one offer announcement every 24 hours.'' using errcode = ''55000'';
  end if;

  insert into bakery_private.offer_announcements (coupon_code, coupon_starts_at)
  values (v_coupon.code, v_coupon.starts_at) returning id into v_campaign;
  with notices as (
    insert into public.notifications
      (user_id, title, body, notification_kind, offer_announcement_id, offer_code)
    select c.user_id, ''Bakery offer'', ''Check the bakery app for an offer.'',
      ''promotion'', v_campaign, v_coupon.code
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
  perform bakery_private.audit(''notifications.offer_queued'', v_campaign,
    jsonb_build_object(''code'', v_coupon.code, ''devices'', v_devices));
  return v_devices;
end;
$$","create function bakery_private.queued_offer_is_current(p_announcement uuid)
returns boolean language sql stable set search_path = '''' as $$
  select exists (
    select 1 from bakery_private.offer_announcements a
    join public.coupons c on c.code = a.coupon_code and c.starts_at = a.coupon_starts_at
    where a.id = p_announcement and a.created_at > now() - interval ''1 day''
      and c.active and c.starts_at <= now() and (c.ends_at is null or c.ends_at > now())
  );
$$","create function bakery_private.notification_delivery_allowed(p_notification public.notifications)
returns boolean language sql stable set search_path = '''' as $$
  select case p_notification.notification_kind
    when ''order'' then true
    when ''birthday'' then bakery_private.flag(''birthday_reminders'')
      and p_notification.created_at > now() - interval ''7 days'' and exists (
      select 1 from public.customers c
      where c.user_id = p_notification.user_id and c.birthday_reminders_opt_in
    )
    when ''promotion'' then bakery_private.flag(''marketing'') and bakery_private.flag(''coupons'')
      and bakery_private.queued_offer_is_current(p_notification.offer_announcement_id)
      and exists (
        select 1 from public.customers c
        where c.user_id = p_notification.user_id and c.marketing_opt_in
      )
    else false
  end;
$$","create or replace function public.claim_bakery_notification_deliveries(p_limit integer default 20)
returns table (
  id bigint, lease_id uuid, token text, language text, user_id uuid,
  order_id uuid, notification_id uuid, order_status text
)
language plpgsql security definer set search_path = '''' as $$
begin
  if not bakery_private.flag(''notifications'') then
    return;
  end if;
  update bakery_private.notification_outbox x set
    discarded_at = now(), lease_id = null, leased_until = null, last_error = ''ATTEMPTS_EXHAUSTED''
  where x.sent_at is null and x.discarded_at is null and x.attempts >= 8
    and (x.leased_until is null or x.leased_until <= now());

  update bakery_private.notification_outbox x set
    discarded_at = now(), lease_id = null, leased_until = null, last_error = ''NOTICE_EXPIRED''
  from public.notifications n
  where n.id = x.notification_id and x.sent_at is null and x.discarded_at is null
    and (x.leased_until is null or x.leased_until <= now())
    and (
      (n.notification_kind = ''promotion'' and not bakery_private.queued_offer_is_current(n.offer_announcement_id))
      or (n.notification_kind = ''birthday'' and n.created_at <= now() - interval ''7 days'')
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
        leased_until = now() + interval ''3 minutes''
      from ready where x.id = ready.id
      returning x.id, x.lease_id, x.notification_id, x.installation_id
    )
    select c.id, c.lease_id, d.token, d.language, d.user_id, n.order_id, n.id,
      case when n.notification_kind = ''order'' then n.order_status else n.notification_kind end
    from claimed c
    join bakery_private.notification_devices d on d.installation_id = c.installation_id
    join public.notifications n on n.id = c.notification_id and n.user_id = d.user_id;
end;
$$","create or replace function public.bakery_notification_delivery_active(
  p_delivery bigint, p_lease uuid, p_token text
)
returns boolean language sql stable security definer set search_path = '''' as $$
  select bakery_private.flag(''notifications'') and exists (
    select 1 from bakery_private.notification_outbox x
    join bakery_private.notification_devices d on d.installation_id = x.installation_id
    join public.notifications n on n.id = x.notification_id and n.user_id = d.user_id
    where x.id = p_delivery and x.lease_id = p_lease and x.leased_until > now()
      and x.sent_at is null and x.discarded_at is null and d.token = p_token
      and bakery_private.notification_delivery_allowed(n)
  );
$$","revoke all on function bakery_private.marketing_notifications_available(),
  bakery_private.queued_offer_is_current(uuid),
  bakery_private.notification_delivery_allowed(public.notifications),
  public.set_bakery_offer_consent(boolean), public.get_bakery_offer_announcements(),
  public.enqueue_bakery_offer_announcement(text) from public, anon, authenticated, service_role","grant execute on function public.set_bakery_offer_consent(boolean),
  public.get_bakery_offer_announcements(), public.enqueue_bakery_offer_announcement(text) to authenticated"}');

notify pgrst, 'reload schema';
commit;

select 'Mamadev Bakery staging upgraded' as result,
  (select count(*) from supabase_migrations.schema_migrations) as migrations_applied;
