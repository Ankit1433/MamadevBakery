-- MamadevBakery staging setup. Run the entire file in the Supabase SQL Editor.
-- For a new, empty project. Includes sample products and stock for test orders.
-- Source revision a3882f2. Payment and push activation require separate setup.
begin;

create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (
  version text primary key,
  statements text[],
  name text
);

do $bakery_bootstrap$
begin
  if to_regclass('public.products') is not null
    or exists (select 1 from supabase_migrations.schema_migrations)
  then
    raise exception 'Setup requires an empty project. No changes have been applied.';
  end if;
end
$bakery_bootstrap$;

-- 20261201000100_bakery_schema.sql
-- Amounts are integral paise. Calendar and delivery timestamps are timezone-aware.
create schema bakery_private;
revoke all on schema bakery_private from public, anon, authenticated;

create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  name text not null default '' check (length(name) <= 120),
  created_at timestamptz not null default now()
);

create table public.roles (
  user_id uuid not null references auth.users on delete cascade,
  role text not null check (role in ('admin')),
  primary key (user_id, role)
);

create table public.customers (
  user_id uuid primary key references auth.users on delete cascade,
  marketing_opt_in boolean not null default false,
  birthday_reminders_opt_in boolean not null default false,
  updated_at timestamptz not null default now()
);

create table public.categories (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  image text not null default '' check (length(image) <= 2048)
);
create unique index categories_name_idx on public.categories (lower(trim(name)));

create table public.products (
  id uuid primary key default gen_random_uuid(),
  category_id uuid not null references public.categories,
  name text not null check (length(trim(name)) between 1 and 140),
  price integer not null check (price between 1 and 100000000),
  mrp integer not null check (mrp between price and 100000000),
  cost integer not null default 0 check (cost between 0 and 100000000),
  low_stock integer not null default 5 check (low_stock between 0 and 999999),
  description text not null default '' check (length(description) <= 4000),
  brand text not null default '' check (length(brand) <= 120),
  size text not null default '' check (length(size) <= 120),
  image text not null default '' check (length(image) <= 2048),
  ingredients text not null default '' check (length(ingredients) <= 2000),
  allergens text not null default '' check (length(allergens) <= 1000),
  barcode text not null default '' check (length(barcode) <= 80),
  vegetarian boolean not null default true,
  active boolean not null default true,
  featured boolean not null default false
);
create index products_category_idx on public.products (category_id);
create unique index products_barcode_idx on public.products (barcode) where barcode <> '';

create table public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products,
  name text not null check (length(trim(name)) between 1 and 120),
  price integer not null check (price between 1 and 100000000),
  barcode text,
  active boolean not null default true,
  unique (product_id, name)
);

create table public.inventory_batches (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products,
  quantity integer not null check (quantity >= 0),
  expires_at timestamptz,
  created_at timestamptz not null default now()
);
create index inventory_open_batches_idx
  on public.inventory_batches (product_id, expires_at, created_at, id) where quantity > 0;

create table public.delivery_zones (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  minimum integer not null default 0 check (minimum between 0 and 100000000),
  fee integer not null default 0 check (fee between 0 and 100000000),
  areas text not null check (length(trim(areas)) between 1 and 1000),
  active boolean not null default true,
  preorder_only boolean not null default false,
  free_delivery_threshold integer check (free_delivery_threshold between 0 and 100000000),
  unique (name)
);

create table public.customer_addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  label text not null check (length(trim(label)) between 1 and 80),
  line text not null check (length(trim(line)) between 8 and 500),
  phone text not null check (phone ~ '^[0-9+() -]{10,20}$'),
  zone_id uuid not null references public.delivery_zones,
  created_at timestamptz not null default now()
);
create index customer_addresses_user_idx on public.customer_addresses (user_id);

create table public.societies (
  id uuid primary key default gen_random_uuid(),
  zone_id uuid not null references public.delivery_zones,
  name text not null,
  active boolean not null default true,
  unique (zone_id, name)
);

create table public.delivery_slots (
  id uuid primary key default gen_random_uuid(),
  zone_id uuid not null references public.delivery_zones,
  society_id uuid references public.societies,
  starts_at timestamptz not null,
  ends_at timestamptz not null check (ends_at > starts_at),
  capacity integer not null check (capacity > 0),
  active boolean not null default true
);
create index delivery_slots_zone_idx on public.delivery_slots (zone_id, starts_at);

create table public.coupons (
  code text primary key check (code ~ '^[A-Z0-9_-]{2,32}$'),
  minimum integer not null default 0 check (minimum >= 0),
  amount integer not null check (amount > 0),
  active boolean not null default true,
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  check (ends_at is null or ends_at > starts_at)
);

create table public.carts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users on delete cascade,
  updated_at timestamptz not null default now()
);

create table public.cart_items (
  cart_id uuid not null references public.carts on delete cascade,
  product_id uuid not null references public.products,
  quantity integer not null check (quantity between 1 and 99),
  primary key (cart_id, product_id)
);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users on delete set null,
  created_by uuid references auth.users on delete set null,
  request_id text not null check (length(request_id) between 1 and 120),
  request_payload jsonb not null check (jsonb_typeof(request_payload) = 'object'),
  fulfillment text not null check (fulfillment in ('pickup', 'delivery', 'society', 'counter')),
  status text not null check (status in (
    'placed', 'awaiting_confirmation', 'confirmed', 'preparing', 'packed',
    'ready_for_pickup', 'out_for_delivery', 'delivered', 'cancelled', 'refunded'
  )),
  payment text not null check (payment in ('cash', 'upi', 'card')),
  paid boolean not null default false,
  subtotal bigint not null check (subtotal > 0),
  delivery integer not null default 0 check (delivery >= 0),
  discount bigint not null default 0 check (discount between 0 and subtotal),
  total bigint generated always as (subtotal + delivery - discount) stored,
  customer text not null default '',
  address text not null default '',
  phone text not null default '',
  instructions text not null default '' check (length(instructions) <= 500),
  slot text not null default '' check (length(slot) <= 120),
  delivery_slot_id uuid references public.delivery_slots,
  zone_id uuid references public.delivery_zones,
  address_id uuid references public.customer_addresses on delete set null,
  coupon_code text references public.coupons,
  rider text not null default '',
  courier_reference text not null default '',
  created_at timestamptz not null default now(),
  unique (created_by, request_id)
);
create index orders_user_created_idx on public.orders (user_id, created_at desc);
create index orders_created_idx on public.orders (created_at desc);
create index orders_status_idx on public.orders (status, created_at desc);

create table public.order_items (
  order_id uuid not null references public.orders,
  product_id uuid not null references public.products,
  name text not null,
  quantity integer not null check (quantity between 1 and 99),
  unit_price integer not null check (unit_price > 0),
  unit_cost integer not null check (unit_cost >= 0),
  primary key (order_id, product_id)
);

create table public.order_status_history (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders,
  status text not null,
  updated_by uuid references auth.users on delete set null,
  at timestamptz not null default now()
);
create index order_status_history_order_idx on public.order_status_history (order_id, id);

create table public.inventory_movements (
  id bigint generated always as identity primary key,
  batch_id uuid not null references public.inventory_batches,
  product_id uuid not null references public.products,
  order_id uuid references public.orders,
  actor_id uuid references auth.users on delete set null,
  delta integer not null check (delta <> 0),
  kind text not null check (kind in ('adjustment', 'sale', 'restore')),
  reason text not null check (length(trim(reason)) between 1 and 200),
  created_at timestamptz not null default now()
);
create index inventory_movements_product_idx
  on public.inventory_movements (product_id, created_at desc);
create index inventory_movements_order_idx
  on public.inventory_movements (order_id, id) where order_id is not null;

create table public.payments (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references public.orders,
  provider text not null check (provider in ('manual', 'razorpay')),
  method text not null check (method in ('cash', 'upi', 'card')),
  status text not null check (status in ('pending', 'paid', 'refunded')),
  amount bigint not null check (amount >= 0),
  currency text not null default 'INR' check (currency = 'INR'),
  provider_order_id text unique,
  provider_payment_id text unique,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  check (provider <> 'manual' or (provider_order_id is null and provider_payment_id is null))
);

create table public.refunds (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null unique references public.payments,
  recorded_by uuid references auth.users on delete set null,
  amount bigint not null check (amount >= 0),
  provider_reference text unique,
  recorded_at timestamptz not null default now()
);

create table public.deliveries (
  order_id uuid primary key references public.orders,
  provider text not null default 'manual',
  rider text not null default '',
  courier_reference text not null default '',
  contact text not null default '',
  proof_path text,
  status text not null default 'pending'
    check (status in ('pending', 'assigned', 'out_for_delivery', 'delivered', 'cancelled')),
  updated_at timestamptz not null default now()
);

create table public.coupon_redemptions (
  order_id uuid primary key references public.orders,
  coupon_code text not null references public.coupons,
  user_id uuid references auth.users on delete set null,
  discount bigint not null check (discount > 0),
  created_at timestamptz not null default now()
);
create index coupon_redemptions_coupon_idx on public.coupon_redemptions (coupon_code, created_at);

create table public.combos (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null unique references public.products,
  active boolean not null default false
);

create table public.combo_items (
  combo_id uuid not null references public.combos on delete cascade,
  product_id uuid not null references public.products,
  quantity integer not null check (quantity between 1 and 99),
  primary key (combo_id, product_id)
);

create table public.loyalty_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  order_id uuid references public.orders,
  points integer not null check (points <> 0),
  created_at timestamptz not null default now()
);
create index loyalty_transactions_user_idx on public.loyalty_transactions (user_id, created_at);

create table public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  address_id uuid references public.customer_addresses on delete set null,
  schedule jsonb not null,
  items jsonb not null,
  active boolean not null default false
);
create index subscriptions_user_idx on public.subscriptions (user_id);

create table public.bulk_order_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users on delete set null,
  message text not null check (length(trim(message)) between 8 and 2000),
  status text not null default 'pending' check (status in ('pending', 'in_progress', 'closed')),
  created_at timestamptz not null default now()
);
create index bulk_order_requests_user_idx on public.bulk_order_requests (user_id, created_at);

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  title text not null,
  body text not null,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index notifications_user_idx on public.notifications (user_id, created_at desc);

create table public.audit_logs (
  id bigint generated always as identity primary key,
  actor_id uuid references auth.users on delete set null,
  action text not null,
  entity_id uuid,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index audit_logs_entity_idx on public.audit_logs (entity_id, created_at desc);

create table public.store_settings (
  key text primary key,
  value jsonb not null
);

insert into public.store_settings (key, value) values
  ('offline_billing', 'true'),
  ('coupons', 'false'),
  ('razorpay', 'false'),
  ('society_delivery', 'false'),
  ('loyalty', 'false'),
  ('recurring_orders', 'false'),
  ('notifications', 'false'),
  ('marketing', 'false');

create function bakery_private.create_profile()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, name)
  values (new.id, left(trim(coalesce(new.raw_user_meta_data ->> 'name', '')), 120));
  insert into public.customers (user_id) values (new.id);
  return new;
end;
$$;

create trigger bakery_create_profile
after insert on auth.users
for each row execute function bakery_private.create_profile();

-- Backfill accounts already present when this migration is applied.
insert into public.profiles (id, name)
select id, left(trim(coalesce(raw_user_meta_data ->> 'name', '')), 120) from auth.users
on conflict (id) do nothing;
insert into public.customers (user_id)
select id from auth.users on conflict (user_id) do nothing;

create function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.roles where user_id = (select auth.uid()) and role = 'admin'
  );
$$;
revoke execute on function public.is_admin() from public, anon, authenticated;
grant execute on function public.is_admin() to anon, authenticated;

create function bakery_private.require_admin()
returns uuid language plpgsql stable set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Staff access is required.' using errcode = '42501';
  end if;
  return auth.uid();
end;
$$;

create function bakery_private.flag(p_key text)
returns boolean language sql stable set search_path = '' as $$
  select coalesce((select value = 'true'::jsonb from public.store_settings where key = p_key), false);
$$;

do $$
declare
  v_table text;
begin
  -- Supabase applies default grants to new public tables. Remove them explicitly.
  foreach v_table in array array[
    'profiles', 'roles', 'customers', 'customer_addresses', 'categories',
    'products', 'product_variants', 'inventory_batches', 'inventory_movements',
    'carts', 'cart_items', 'orders', 'order_items', 'order_status_history',
    'payments', 'refunds', 'delivery_zones', 'delivery_slots', 'deliveries',
    'societies', 'coupons', 'coupon_redemptions', 'combos', 'combo_items',
    'loyalty_transactions', 'subscriptions', 'bulk_order_requests',
    'notifications', 'audit_logs', 'store_settings'
  ] loop
    execute format('alter table public.%I enable row level security', v_table);
    execute format('revoke all on table public.%I from public, anon, authenticated', v_table);
  end loop;

  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.orders;
  end if;
end;
$$;

grant select on public.categories, public.delivery_zones to anon, authenticated;
grant select, update (name) on public.profiles to authenticated;
grant select, update (marketing_opt_in, birthday_reminders_opt_in) on public.customers to authenticated;
grant select on public.roles, public.orders to authenticated;
grant select, insert, update, delete on public.customer_addresses to authenticated;

create policy categories_read on public.categories for select to anon, authenticated using (true);
create policy delivery_zones_read on public.delivery_zones for select to anon, authenticated
  using (active or (select public.is_admin()));
create policy profile_read on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.is_admin()));
create policy profile_update on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));
create policy customer_read on public.customers for select to authenticated
  using (user_id = (select auth.uid()));
create policy customer_update on public.customers for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy role_read on public.roles for select to authenticated
  using (user_id = (select auth.uid()));
create policy addresses_owner on public.customer_addresses for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy orders_read on public.orders for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'product-images', 'product-images', true, 5242880,
  array['image/jpeg', 'image/png', 'image/webp', 'image/avif']
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create policy product_images_staff_select on storage.objects for select to authenticated
  using (bucket_id = 'product-images' and (select public.is_admin()));
create policy product_images_staff_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'product-images' and (select public.is_admin()));
create policy product_images_staff_update on storage.objects for update to authenticated
  using (bucket_id = 'product-images' and (select public.is_admin()))
  with check (bucket_id = 'product-images' and (select public.is_admin()));
create policy product_images_staff_delete on storage.objects for delete to authenticated
  using (bucket_id = 'product-images' and (select public.is_admin()));


-- 20261201000200_bakery_orders.sql
create function bakery_private.available_quantity(p_product_id uuid)
returns bigint language sql stable set search_path = '' as $$
  select coalesce(sum(quantity), 0)
  from public.inventory_batches
  where product_id = p_product_id and quantity > 0
    and (expires_at is null or expires_at > now());
$$;

create function bakery_private.audit(p_action text, p_id uuid, p_details jsonb default '{}')
returns void language sql set search_path = '' as $$
  insert into public.audit_logs (actor_id, action, entity_id, details)
  values (auth.uid(), p_action, p_id, p_details);
$$;

create function public.list_products(p_include_inactive boolean default false)
returns jsonb language sql stable security definer set search_path = '' as $$
  with access as (select public.is_admin() as admin)
  select coalesce(jsonb_agg(
    (to_jsonb(p) - 'cost') || jsonb_build_object(
      'stock', stock.quantity,
      'expires_at', stock.earliest_expiry,
      'cost', case when a.admin then p.cost else 0 end
    ) order by p.featured desc, p.name, p.id
  ), '[]'::jsonb)
  from public.products p cross join access a
  cross join lateral (
    select
      coalesce(sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()), 0) as quantity,
      min(b.expires_at) filter (where a.admin or b.expires_at > now()) as earliest_expiry
    from public.inventory_batches b
    where b.product_id = p.id and b.quantity > 0
  ) stock
  where p.active or (p_include_inactive and a.admin);
$$;

create function bakery_private.match_area(p_address text, p_areas text)
returns integer language sql immutable set search_path = '' as $$
  with candidates as (
    select trim(regexp_replace(lower(trim(area)), '[^[:alnum:]]+', ' ', 'g')) as area
    from regexp_split_to_table(p_areas, ',') as area
  )
  select coalesce(max(length(area)), 0)
  from candidates
  where length(area) >= 3
    and strpos(
      ' ' || trim(regexp_replace(lower(trim(p_address)), '[^[:alnum:]]+', ' ', 'g')) || ' ',
      ' ' || area || ' '
    ) > 0;
$$;

create function bakery_private.order_data(p_order public.orders, p_show_cost boolean)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'id', p_order.id, 'created_at', p_order.created_at, 'fulfillment', p_order.fulfillment,
    'status', p_order.status, 'customer', p_order.customer, 'address', p_order.address,
    'phone', p_order.phone, 'instructions', p_order.instructions, 'slot', p_order.slot,
    'rider', p_order.rider, 'courier_reference', p_order.courier_reference,
    'payment', p_order.payment, 'paid', p_order.paid,
    'quote', jsonb_build_object(
      'subtotal', p_order.subtotal, 'delivery', p_order.delivery, 'discount', p_order.discount
    ),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'product_id', line.product_id, 'name', line.name, 'quantity', line.quantity,
        'unit_price', line.unit_price, 'unit_cost', case when p_show_cost then line.unit_cost else 0 end
      ) order by line.name, line.product_id)
      from public.order_items line where line.order_id = p_order.id
    ), '[]'::jsonb),
    'history', coalesce((
      select jsonb_agg(jsonb_build_object('status', h.status, 'at', h.at) order by h.id)
      from public.order_status_history h where h.order_id = p_order.id
    ), '[]'::jsonb)
  );
$$;

create function public.list_orders(p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null then
    raise exception 'Sign in to view orders.' using errcode = '42501';
  end if;
  if p_all then
    perform bakery_private.require_admin();
  end if;
  return coalesce((
    select jsonb_agg(bakery_private.order_data(o, p_all) order by o.created_at desc, o.id)
    from public.orders o where p_all or o.user_id = v_user
  ), '[]'::jsonb);
end;
$$;

create function bakery_private.validate_order(p_request jsonb, p_lock boolean)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_fulfillment text := coalesce(p_request ->> 'fulfillment', '');
  v_payment text := coalesce(p_request ->> 'payment', 'cash');
  v_instructions text := trim(coalesce(p_request ->> 'instructions', ''));
  v_slot_label text := trim(coalesce(p_request ->> 'slot', ''));
  v_coupon_code text := upper(trim(coalesce(p_request ->> 'coupon', '')));
  v_address_id uuid;
  v_address text := '';
  v_phone text := '';
  v_zone_id uuid;
  v_zone public.delivery_zones;
  v_slot public.delivery_slots;
  v_match integer;
  v_item record;
  v_product public.products;
  v_lines jsonb := '[]'::jsonb;
  v_quantity integer;
  v_subtotal bigint := 0;
  v_fee integer := 0;
  v_discount bigint := 0;
  v_coupon public.coupons;
  v_items_count integer;
begin
  if jsonb_typeof(p_request) is distinct from 'object'
    or octet_length(p_request::text) > 32000
    or jsonb_typeof(p_request -> 'items') is distinct from 'object' then
    raise exception 'Invalid basket.' using errcode = '22023';
  end if;
  select count(*) into v_items_count from jsonb_object_keys(p_request -> 'items');
  if v_items_count not between 1 and 50 then
    raise exception 'Add between 1 and 50 different items.' using errcode = '22023';
  end if;
  if length(v_instructions) > 500 or length(v_slot_label) > 120 or length(v_coupon_code) > 32 then
    raise exception 'Checkout details are too long.' using errcode = '22023';
  end if;
  if v_fulfillment not in ('pickup', 'delivery', 'society', 'counter') then
    raise exception 'Choose pickup or delivery.' using errcode = '22023';
  end if;
  if v_fulfillment = 'counter' then
    perform bakery_private.require_admin();
    if not bakery_private.flag('offline_billing') then
      raise exception 'Counter billing is currently unavailable.' using errcode = '22023';
    end if;
    if v_payment not in ('cash', 'upi', 'card') then
      raise exception 'Choose a valid counter payment method.' using errcode = '22023';
    end if;
  elsif v_payment <> 'cash' then
    raise exception 'Online payment is currently unavailable.' using errcode = '22023';
  end if;
  if v_fulfillment = 'society' and not bakery_private.flag('society_delivery') then
    raise exception 'Society delivery is currently unavailable.' using errcode = '22023';
  end if;

  if v_fulfillment in ('delivery', 'society') then
    v_address_id := nullif(coalesce(nullif(p_request ->> 'address_id', ''), p_request #>> '{address,id}'), '')::uuid;
    if v_address_id is not null then
      if p_lock then
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = auth.uid()
        for share;
      else
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = auth.uid();
      end if;
      if not found then
        raise exception 'Saved address is unavailable.' using errcode = '22023';
      end if;
    else
      v_address := trim(coalesce(p_request #>> '{address,line}', ''));
      v_phone := trim(coalesce(p_request #>> '{address,phone}', ''));
      v_zone_id := nullif(p_request #>> '{address,zone_id}', '')::uuid;
    end if;
    if v_zone_id is null or length(v_address) not between 8 and 500
      or v_phone !~ '^[0-9+() -]{10,20}$'
      or length(regexp_replace(v_phone, '[^0-9]', '', 'g')) not between 10 and 15 then
      raise exception 'Provide an address, delivery area and valid phone number.' using errcode = '22023';
    end if;

    if p_lock then
      select * into v_zone from public.delivery_zones where id = v_zone_id for share;
    else
      select * into v_zone from public.delivery_zones where id = v_zone_id;
    end if;
    if v_zone.id is null or not v_zone.active
      or (v_zone.preorder_only and v_fulfillment <> 'society') then
      raise exception 'Delivery is unavailable for this area.' using errcode = '22023';
    end if;
    v_match := bakery_private.match_area(v_address, v_zone.areas);
    if v_match = 0 or exists (
      select 1 from public.delivery_zones other
      where other.active and other.id <> v_zone_id
        and bakery_private.match_area(v_address, other.areas) >= v_match
    ) then
      raise exception 'Include the correct listed locality in your delivery address.' using errcode = '22023';
    end if;
    v_fee := v_zone.fee;

    if v_slot_label ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' or v_fulfillment = 'society' then
      if v_slot_label !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
        raise exception 'Choose an available society delivery slot.' using errcode = '22023';
      end if;
      if p_lock then
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid for update;
      else
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid;
      end if;
      if v_slot.id is null or not v_slot.active or v_slot.zone_id <> v_zone_id
        or v_slot.starts_at <= now()
        or (v_fulfillment = 'society' and not exists (
          select 1 from public.societies s
          where s.id = v_slot.society_id and s.active and s.zone_id = v_zone_id
        ))
        or (v_fulfillment = 'delivery' and v_slot.society_id is not null)
        or (
          select count(*) from public.orders
          where delivery_slot_id = v_slot.id and status not in ('cancelled', 'refunded')
        ) >= v_slot.capacity then
        raise exception 'This delivery slot is no longer available.' using errcode = '22023';
      end if;
      v_slot_label := to_char(v_slot.starts_at at time zone 'Asia/Kolkata', 'DD Mon, HH24:MI')
        || '–' || to_char(v_slot.ends_at at time zone 'Asia/Kolkata', 'HH24:MI') || ' IST';
    end if;
  else
    v_slot_label := '';
  end if;

  -- Every stock-mutating path locks its product rows in UUID order before batch updates.
  for v_item in select key, value from jsonb_each(p_request -> 'items') order by key loop
    if v_item.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_item.value) is distinct from 'number'
      or v_item.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
    v_quantity := v_item.value::text::int;
    if p_lock then
      select * into v_product from public.products where id = v_item.key::uuid for update;
    else
      select * into v_product from public.products where id = v_item.key::uuid;
    end if;
    if v_product.id is null or not v_product.active then
      raise exception 'A product is no longer available.' using errcode = '22023';
    end if;
    if bakery_private.available_quantity(v_product.id) < v_quantity then
      raise exception 'Insufficient stock for %.', v_product.name using errcode = 'P0001';
    end if;
    v_subtotal := v_subtotal + v_quantity::bigint * v_product.price;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_product.id, 'name', v_product.name, 'quantity', v_quantity,
      'unit_price', v_product.price, 'unit_cost', v_product.cost
    ));
  end loop;

  if v_zone_id is not null then
    if v_subtotal < v_zone.minimum then
      raise exception 'The basket is below the delivery minimum for this area.' using errcode = '22023';
    end if;
    if v_zone.free_delivery_threshold is not null and v_subtotal >= v_zone.free_delivery_threshold then
      v_fee := 0;
    end if;
  end if;

  if v_coupon_code <> '' then
    if not bakery_private.flag('coupons') or v_fulfillment = 'counter' then
      raise exception 'Coupons are currently unavailable.' using errcode = '22023';
    end if;
    if p_lock then
      select * into v_coupon from public.coupons where code = v_coupon_code for share;
    else
      select * into v_coupon from public.coupons where code = v_coupon_code;
    end if;
    if v_coupon.code is null or not v_coupon.active or now() < v_coupon.starts_at
      or (v_coupon.ends_at is not null and now() >= v_coupon.ends_at)
      or v_subtotal < v_coupon.minimum then
      raise exception 'This coupon is unavailable for the basket.' using errcode = '22023';
    end if;
    v_discount := least(v_coupon.amount, v_subtotal);
  end if;

  return jsonb_build_object(
    'quote', jsonb_build_object('subtotal', v_subtotal, 'delivery', v_fee, 'discount', v_discount),
    'lines', v_lines, 'fulfillment', v_fulfillment, 'payment', v_payment, 'address', v_address,
    'phone', v_phone, 'instructions', v_instructions, 'slot', v_slot_label,
    'address_id', v_address_id, 'zone_id', v_zone_id, 'slot_id', v_slot.id, 'coupon_code', v_coupon.code
  );
exception
  when invalid_text_representation then
    raise exception 'An order detail is invalid.' using errcode = '22023';
end;
$$;

create function public.quote_order(p_request jsonb)
returns jsonb language sql security definer set search_path = '' as $$
  select bakery_private.validate_order(p_request, false) -> 'quote';
$$;

create function bakery_private.consume_stock(
  p_product_id uuid, p_quantity integer, p_reason text, p_order uuid,
  p_expiry timestamptz default null
)
returns void language plpgsql set search_path = '' as $$
declare
  v_batch public.inventory_batches;
  v_remaining integer := p_quantity;
  v_take integer;
begin
  for v_batch in
    select * from public.inventory_batches
    where product_id = p_product_id and quantity > 0 and (
      (p_expiry is not null and expires_at = p_expiry)
      or (p_expiry is null and (expires_at is null or expires_at > now()))
    ) order by expires_at asc nulls last, created_at, id
    for update
  loop
    v_take := least(v_remaining, v_batch.quantity);
    update public.inventory_batches set quantity = quantity - v_take where id = v_batch.id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (
      v_batch.id, p_product_id, p_order, auth.uid(), -v_take,
      case when p_order is null then 'adjustment' else 'sale' end, p_reason
    );
    v_remaining := v_remaining - v_take;
    exit when v_remaining = 0;
  end loop;
  if v_remaining <> 0 then
    raise exception 'Insufficient stock for %.', (
      select name from public.products where id = p_product_id
    ) using errcode = 'P0001';
  end if;
end;
$$;

create function public.place_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
  v_order public.orders;
  v_result jsonb;
  v_payload jsonb;
  v_line record;
  v_counter boolean;
begin
  if v_user is null then
    raise exception 'Sign in to place an order.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_request) is distinct from 'object' or octet_length(p_request::text) > 32000
    or length(v_key) not between 1 and 120 then
    raise exception 'A valid request ID is required.' using errcode = '22023';
  end if;
  v_payload := jsonb_strip_nulls(jsonb_build_object(
    'items', p_request -> 'items', 'fulfillment', p_request ->> 'fulfillment',
    'payment', coalesce(p_request ->> 'payment', 'cash'),
    'instructions', trim(coalesce(p_request ->> 'instructions', '')),
    'slot', trim(coalesce(p_request ->> 'slot', '')),
    'coupon', upper(trim(coalesce(p_request ->> 'coupon', ''))),
    'address_id', p_request ->> 'address_id', 'address', p_request -> 'address'
  ));
  -- Serialize retries without locking the rest of a customer's purchases.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || v_key, 0));
  select * into v_order from public.orders where created_by = v_user and request_id = v_key;
  if found then
    if v_order.request_payload <> v_payload then
      raise exception 'This request ID has already been used for a different basket.' using errcode = '22023';
    end if;
    if v_order.fulfillment = 'counter' then
      perform bakery_private.require_admin();
    end if;
    return bakery_private.order_data(v_order, v_order.fulfillment = 'counter');
  end if;

  if (p_request ->> 'fulfillment') in ('pickup', 'delivery', 'society') then
    perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
    if (
      select count(*) from public.orders
      where user_id = v_user and created_at >= now() - interval '10 minutes'
    ) >= 5 then
      raise exception 'Too many orders recently. Please wait before placing another order.'
        using errcode = 'P0001';
    end if;
  end if;

  v_result := bakery_private.validate_order(p_request, true);
  v_counter := v_result ->> 'fulfillment' = 'counter';
  insert into public.orders (
    user_id, created_by, request_id, request_payload, fulfillment, status, payment, paid,
    subtotal, delivery, discount, customer, address, phone, instructions,
    slot, delivery_slot_id, zone_id, address_id, coupon_code
  ) values (
    case when v_counter then null else v_user end, v_user, v_key, v_payload, v_result ->> 'fulfillment',
    case when v_counter then 'delivered' else 'placed' end, v_result ->> 'payment', v_counter,
    (v_result #>> '{quote,subtotal}')::bigint, (v_result #>> '{quote,delivery}')::int,
    (v_result #>> '{quote,discount}')::bigint,
    case when v_counter then 'Counter sale' else (
      select coalesce(nullif(p.name, ''), u.email, '')
      from auth.users u left join public.profiles p on p.id = u.id where u.id = v_user
    ) end,
    v_result ->> 'address', v_result ->> 'phone', v_result ->> 'instructions', v_result ->> 'slot',
    (v_result ->> 'slot_id')::uuid, (v_result ->> 'zone_id')::uuid, (v_result ->> 'address_id')::uuid,
    v_result ->> 'coupon_code'
  ) returning * into v_order;

  for v_line in select * from jsonb_to_recordset(v_result -> 'lines')
    as line(product_id uuid, name text, quantity int, unit_price int, unit_cost int)
  loop
    perform bakery_private.consume_stock(v_line.product_id, v_line.quantity, 'Order stock', v_order.id);
    insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
    values (v_order.id, v_line.product_id, v_line.name, v_line.quantity, v_line.unit_price, v_line.unit_cost);
  end loop;
  insert into public.order_status_history (order_id, status, updated_by)
  values (v_order.id, v_order.status, v_user);
  insert into public.payments (order_id, provider, method, status, amount, paid_at)
  values (
    v_order.id, 'manual', v_order.payment, case when v_counter then 'paid' else 'pending' end,
    v_order.total, case when v_counter then now() end
  );
  if v_order.fulfillment in ('delivery', 'society') then
    insert into public.deliveries (order_id, contact) values (v_order.id, v_order.phone);
  end if;
  if v_order.coupon_code is not null then
    insert into public.coupon_redemptions (order_id, coupon_code, user_id, discount)
    values (v_order.id, v_order.coupon_code, v_user, v_order.discount);
  end if;
  perform bakery_private.audit('order.created', v_order.id, jsonb_build_object('fulfillment', v_order.fulfillment));
  return bakery_private.order_data(v_order, v_counter);
end;
$$;

revoke execute on function public.list_products(boolean), public.list_orders(boolean),
  public.quote_order(jsonb), public.place_order(jsonb) from public, anon, authenticated;
grant execute on function public.list_products(boolean), public.quote_order(jsonb) to anon, authenticated;
grant execute on function public.list_orders(boolean), public.place_order(jsonb) to authenticated;


-- 20261201000300_bakery_operations.sql
create function public.save_category(p_category jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_category ->> 'id', '')::uuid, gen_random_uuid());
  insert into public.categories (id, name, image)
  values (v_id, trim(p_category ->> 'name'), coalesce(p_category ->> 'image', ''))
  on conflict (id) do update set name = excluded.name, image = excluded.image;
  perform bakery_private.audit('category.saved', v_id);
end;
$$;

create function public.save_product(p_product jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_product ->> 'id', '')::uuid, gen_random_uuid());
  insert into public.products (
    id, category_id, name, price, mrp, cost, low_stock, description, brand, size,
    image, ingredients, allergens, barcode, vegetarian, active, featured
  ) values (
    v_id, (p_product ->> 'category_id')::uuid, trim(p_product ->> 'name'),
    (p_product ->> 'price')::integer, (p_product ->> 'mrp')::integer,
    coalesce((p_product ->> 'cost')::integer, 0),
    coalesce((p_product ->> 'low_stock')::integer, 5),
    coalesce(p_product ->> 'description', ''), coalesce(p_product ->> 'brand', ''),
    coalesce(p_product ->> 'size', ''), coalesce(p_product ->> 'image', ''),
    coalesce(p_product ->> 'ingredients', ''), coalesce(p_product ->> 'allergens', ''),
    trim(coalesce(p_product ->> 'barcode', '')), coalesce((p_product ->> 'vegetarian')::boolean, true),
    coalesce((p_product ->> 'active')::boolean, true),
    coalesce((p_product ->> 'featured')::boolean, false)
  )
  on conflict (id) do update set
    category_id = excluded.category_id, name = excluded.name, price = excluded.price,
    mrp = excluded.mrp, cost = excluded.cost, low_stock = excluded.low_stock,
    description = excluded.description, brand = excluded.brand, size = excluded.size,
    image = excluded.image, ingredients = excluded.ingredients, allergens = excluded.allergens,
    barcode = excluded.barcode, vegetarian = excluded.vegetarian, active = excluded.active,
    featured = excluded.featured;
  perform bakery_private.audit('product.saved', v_id);
end;
$$;

create function public.adjust_stock(
  p_product_id uuid, p_delta integer, p_reason text, p_expires_at timestamptz default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_batch_id uuid;
begin
  if p_delta is null or p_delta = 0 or p_delta not between -1000000 and 1000000
    or length(trim(coalesce(p_reason, ''))) not between 1 and 200 then
    raise exception 'Enter a non-zero stock adjustment and a reason.' using errcode = '22023';
  end if;
  perform 1 from public.products where id = p_product_id for update;
  if not found then
    raise exception 'Product is unavailable.' using errcode = '22023';
  end if;

  if p_delta > 0 then
    insert into public.inventory_batches (product_id, quantity, expires_at)
    values (p_product_id, p_delta, p_expires_at) returning id into v_batch_id;
    insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (v_batch_id, p_product_id, v_actor, p_delta, 'adjustment', trim(p_reason));
  else
    perform bakery_private.consume_stock(p_product_id, -p_delta, trim(p_reason), null, p_expires_at);
  end if;
  perform bakery_private.audit('inventory.adjusted', p_product_id, jsonb_build_object(
    'delta', p_delta, 'reason', trim(p_reason), 'expires_at', p_expires_at
  ));
end;
$$;

create function public.save_zone(p_zone jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_areas text := trim(p_zone ->> 'areas');
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_zone ->> 'id', '')::uuid, gen_random_uuid());
  if not exists (
    select 1 from regexp_split_to_table(v_areas, ',') area
    where bakery_private.match_area(area, area) >= 3
  ) then
    raise exception 'Enter comma-separated service localities.' using errcode = '22023';
  end if;
  insert into public.delivery_zones (
    id, name, minimum, fee, areas, active, preorder_only, free_delivery_threshold
  ) values (
    v_id, trim(p_zone ->> 'name'), (p_zone ->> 'minimum')::int, (p_zone ->> 'fee')::int, v_areas,
    coalesce((p_zone ->> 'active')::bool, true),
    coalesce((p_zone ->> 'preorder_only')::bool, false),
    (p_zone ->> 'free_delivery_threshold')::int
  )
  on conflict (id) do update set
    name = excluded.name, minimum = excluded.minimum, fee = excluded.fee,
    areas = excluded.areas, active = excluded.active, preorder_only = excluded.preorder_only,
    free_delivery_threshold = case when p_zone ? 'free_delivery_threshold'
      then excluded.free_delivery_threshold else delivery_zones.free_delivery_threshold end;

  perform bakery_private.audit('zone.saved', v_id);
end;
$$;

create function bakery_private.restore_order_stock(p_order_id uuid)
returns void language plpgsql set search_path = '' as $$
declare
  v_sale public.inventory_movements;
begin
  perform 1
  from public.products p join public.order_items line on line.product_id = p.id
  where line.order_id = p_order_id
  order by p.id for update of p;

  for v_sale in
    select * from public.inventory_movements
    where order_id = p_order_id and kind = 'sale'
    order by product_id, id
  loop
    update public.inventory_batches set quantity = quantity - v_sale.delta where id = v_sale.batch_id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (v_sale.batch_id, v_sale.product_id, p_order_id, auth.uid(), -v_sale.delta, 'restore', 'Order cancelled');
  end loop;
end;
$$;

create function public.update_order(p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_order public.orders;
  v_payment public.payments;
  v_allowed text[];
begin
  select * into v_order from public.orders where id = p_id for update;
  if not found then
    raise exception 'Order is unavailable.' using errcode = '22023';
  end if;
  if p_status = v_order.status then
    return;
  end if;
  v_allowed := case v_order.status
    when 'placed' then array['confirmed', 'cancelled']
    when 'awaiting_confirmation' then array['confirmed', 'cancelled']
    when 'confirmed' then array['preparing', 'cancelled']
    when 'preparing' then array['packed', 'cancelled']
    when 'packed' then case when v_order.fulfillment = 'pickup'
      then array['ready_for_pickup', 'cancelled'] else array['out_for_delivery', 'cancelled'] end
    when 'ready_for_pickup' then array['delivered', 'cancelled']
    when 'out_for_delivery' then array['delivered', 'cancelled']
    when 'delivered' then case when v_order.paid then array['refunded'] else array[]::text[] end
    when 'cancelled' then case when v_order.paid then array['refunded'] else array[]::text[] end
    else array[]::text[]
  end;
  if p_status is null or not (p_status = any(v_allowed)) then
    raise exception 'This order status change is unavailable.' using errcode = '22023';
  end if;
  if p_status = 'cancelled' then
    perform bakery_private.restore_order_stock(p_id);
  end if;
  if p_status = 'refunded' then
    select * into v_payment from public.payments where order_id = p_id for update;
    if v_payment.status <> 'paid' or v_payment.provider <> 'manual' then
      raise exception 'Only collected manual payments can be marked refunded here.' using errcode = '22023';
    end if;
    insert into public.refunds (payment_id, recorded_by, amount)
    values (v_payment.id, v_actor, v_payment.amount);
    update public.payments set status = 'refunded' where id = v_payment.id;
  end if;

  update public.orders set status = p_status, paid = paid and p_status <> 'refunded' where id = p_id;
  insert into public.order_status_history (order_id, status, updated_by) values (p_id, p_status, v_actor);
  if p_status in ('out_for_delivery', 'delivered', 'cancelled') then
    update public.deliveries set status = p_status, updated_at = now() where order_id = p_id;
  end if;
  perform bakery_private.audit('order.status_changed', p_id, jsonb_build_object(
    'from', v_order.status, 'to', p_status
  ));
end;
$$;

create function public.mark_paid(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
begin
  perform bakery_private.require_admin();
  select * into v_order from public.orders where id = p_id for update;
  if not found or v_order.status in ('cancelled', 'refunded') then
    raise exception 'Order cannot be marked paid.' using errcode = '22023';
  end if;
  if v_order.paid then
    return;
  end if;
  update public.payments set status = 'paid', paid_at = now()
    where order_id = p_id and provider = 'manual' and status = 'pending';
  if not found then
    raise exception 'Only manual payments can be marked paid here.' using errcode = '22023';
  end if;
  update public.orders set paid = true where id = p_id;
  perform bakery_private.audit('payment.collected', p_id);
end;
$$;

create function public.assign_delivery(p_id uuid, p_rider text, p_reference text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_rider text := trim(coalesce(p_rider, ''));
  v_reference text := trim(coalesce(p_reference, ''));
begin
  perform bakery_private.require_admin();
  if length(v_rider) > 120 or length(v_reference) > 200 or (v_rider = '' and v_reference = '') then
    raise exception 'Enter a delivery rider or booking reference.' using errcode = '22023';
  end if;
  select * into v_order from public.orders where id = p_id for update;
  if not found or v_order.fulfillment not in ('delivery', 'society')
    or v_order.status in ('cancelled', 'delivered', 'refunded') then
    raise exception 'Order is unavailable for dispatch.' using errcode = '22023';
  end if;
  update public.deliveries set rider = v_rider, courier_reference = v_reference,
    status = case when status = 'pending' then 'assigned' else status end, updated_at = now()
    where order_id = p_id;
  update public.orders set rider = v_rider, courier_reference = v_reference where id = p_id;
  perform bakery_private.audit('delivery.assigned', p_id);
end;
$$;

revoke execute on function public.save_category(jsonb), public.save_product(jsonb),
  public.adjust_stock(uuid, integer, text, timestamptz), public.save_zone(jsonb),
  public.update_order(uuid, text), public.mark_paid(uuid), public.assign_delivery(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.save_category(jsonb), public.save_product(jsonb),
  public.adjust_stock(uuid, integer, text, timestamptz), public.save_zone(jsonb),
  public.update_order(uuid, text), public.mark_paid(uuid), public.assign_delivery(uuid, text, text)
  to authenticated;


-- 20261201000400_bakery_payment_capture.sql
-- Server-only capture receiver. The store flag stays disabled until a payment
-- order creator and checkout UI are configured.
create table public.payment_webhook_events (
  event_id text primary key,
  order_id uuid not null references public.orders,
  provider_order_id text not null,
  provider_payment_id text not null,
  amount bigint not null check (amount > 0),
  currency text not null check (currency = 'INR'),
  received_at timestamptz not null default now()
);
alter table public.payment_webhook_events enable row level security;
revoke all on public.payment_webhook_events from public, anon, authenticated;

create function public.confirm_razorpay_capture(
  p_event_id text, p_provider_order_id text, p_provider_payment_id text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_event public.payment_webhook_events;
  v_order public.orders;
  v_payment public.payments;
  v_order_id uuid;
begin
  if not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;
  if coalesce(p_event_id, '') !~ '^[A-Za-z0-9_-]{1,120}$'
    or coalesce(p_provider_order_id, '') !~ '^order_[A-Za-z0-9]{1,80}$'
    or coalesce(p_provider_payment_id, '') !~ '^pay_[A-Za-z0-9]{1,80}$'
    or coalesce(p_amount, 0) <= 0 or p_currency is distinct from 'INR' then
    raise exception 'Invalid gateway capture details.' using errcode = '22023';
  end if;

  -- Order before payment matches the lock order used by staff operations.
  select order_id into v_order_id from public.payments
    where provider = 'razorpay' and provider_order_id = p_provider_order_id;
  if not found then
    raise exception 'Gateway order is not registered.' using errcode = 'P0001';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments
    where order_id = v_order_id and provider = 'razorpay' and provider_order_id = p_provider_order_id
    for update;
  if not found or v_payment.amount <> p_amount or v_order.total <> p_amount
    or v_payment.currency <> p_currency then
    raise exception 'Gateway capture does not match the order total.' using errcode = '22023';
  end if;

  insert into public.payment_webhook_events (
    event_id, order_id, provider_order_id, provider_payment_id, amount, currency
  ) values (p_event_id, v_order_id, p_provider_order_id, p_provider_payment_id, p_amount, p_currency)
  on conflict (event_id) do nothing;
  if not found then
    select * into v_event from public.payment_webhook_events where event_id = p_event_id;
    if v_event.provider_order_id is distinct from p_provider_order_id
      or v_event.provider_payment_id is distinct from p_provider_payment_id
      or v_event.amount is distinct from p_amount or v_event.currency is distinct from p_currency then
      raise exception 'Gateway event has already been used for a different capture.' using errcode = '22023';
    end if;
    return;
  end if;

  if v_payment.status = 'paid' and v_payment.provider_payment_id = p_provider_payment_id then
    return;
  end if;
  if v_payment.status <> 'pending' or v_order.status in ('cancelled', 'refunded') then
    raise exception 'Order is unavailable for capture.' using errcode = '22023';
  end if;

  update public.payments set status = 'paid', paid_at = now(), provider_payment_id = p_provider_payment_id
    where id = v_payment.id;
  update public.orders set paid = true where id = v_order_id;
  perform bakery_private.audit('payment.gateway_captured', v_order_id);
end;
$$;
revoke execute on function public.confirm_razorpay_capture(text, text, text, bigint, text)
  from public, anon, authenticated;
grant execute on function public.confirm_razorpay_capture(text, text, text, bigint, text)
  to service_role;


-- 20261201000500_bakery_inventory_history.sql
create function public.list_inventory_movements(p_product_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'delta', recent.delta,
      'kind', recent.kind,
      'reason', recent.reason,
      'created_at', recent.created_at,
      'expires_at', batch.expires_at,
      'order_id', recent.order_id
    ) order by recent.created_at desc, recent.id desc)
    from (
      select id, batch_id, delta, kind, reason, created_at, order_id
      from public.inventory_movements
      where product_id = p_product_id
      order by created_at desc, id desc
      limit 100
    ) recent
    left join public.inventory_batches batch on batch.id = recent.batch_id
  ), '[]'::jsonb);
end;
$$;

revoke execute on function public.list_inventory_movements(uuid) from public, anon, authenticated, service_role;
grant execute on function public.list_inventory_movements(uuid) to authenticated;


-- 20261201000600_growth_schema.sql
insert into public.store_settings (key, value) values
  ('combos', 'false'), ('referrals', 'false'), ('bulk_orders', 'false'),
  ('loyalty_paise_per_point', '1000'), ('referral_bonus_points', '50')
on conflict (key) do nothing;

alter table public.coupons
  add column global_limit integer check (global_limit > 0),
  add column per_user_limit integer check (per_user_limit > 0);
alter table public.coupon_redemptions add column released_at timestamptz;
update public.coupon_redemptions r set released_at = o.created_at
from public.orders o where o.id = r.order_id and o.status in ('cancelled', 'refunded');
create index coupon_active_redemptions_idx
  on public.coupon_redemptions (coupon_code, user_id) where released_at is null;
create index orders_live_slot_idx
  on public.orders (delivery_slot_id)
  where delivery_slot_id is not null and status not in ('cancelled', 'refunded');
create index combo_items_component_idx on public.combo_items (product_id);

alter table public.loyalty_transactions add column kind text not null default 'manual'
  check (kind in ('manual', 'order_earn', 'order_reversal', 'referral_earn', 'referral_reversal'));
create unique index loyalty_order_event_idx
  on public.loyalty_transactions (user_id, order_id, kind) where kind <> 'manual';

create table public.referral_codes (
  user_id uuid primary key references auth.users on delete cascade,
  code text not null unique check (code ~ '^[A-Z0-9]{12}$')
);
create table public.referrals (
  referred_id uuid primary key references auth.users on delete cascade,
  referrer_id uuid not null references auth.users on delete cascade,
  awarded_order_id uuid unique references public.orders,
  created_at timestamptz not null default now(),
  check (referred_id <> referrer_id)
);
create index referrals_referrer_idx on public.referrals (referrer_id);
alter table public.referral_codes enable row level security;
alter table public.referrals enable row level security;
revoke all on public.referral_codes, public.referrals from public, anon, authenticated;

alter table public.subscriptions
  add column next_on date,
  add column last_order_id uuid references public.orders,
  add column approved boolean not null default false,
  add column updated_at timestamptz not null default now();
create index subscriptions_due_idx on public.subscriptions (next_on) where active and approved;
alter table public.bulk_order_requests
  add column kind text not null default 'bulk' check (kind in ('bulk', 'office', 'celebration')),
  add column contact text not null default '' check (length(contact) <= 20),
  add column needed_on date,
  add column staff_note text not null default '' check (length(staff_note) <= 1000),
  add column updated_at timestamptz not null default now();

create function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'referrals', 'recurring_orders', 'bulk_orders'
  ]) as flag(key);
$$;
revoke execute on function public.growth_flags() from public, anon, authenticated;
grant execute on function public.growth_flags() to anon, authenticated;

-- Checkout takes the shared recipe lock before reading component IDs.
-- Recipe changes take the exclusive lock before changing products or components.
create function bakery_private.growth_stock(p_items jsonb, p_combos boolean)
returns table(product_id uuid, quantity integer)
language sql stable set search_path = '' as $$
  with selling as (
    select key::uuid as id, value::text::integer as quantity from jsonb_each(p_items)
  )
  select coalesce(i.product_id, s.id), sum(s.quantity * coalesce(i.quantity, 1))::integer
  from selling s
  left join public.combos c on c.product_id = s.id and c.active and p_combos
  left join public.combo_items i on i.combo_id = c.id
  group by coalesce(i.product_id, s.id)
  order by coalesce(i.product_id, s.id);
$$;

create function bakery_private.combo_stock(p_combo_id uuid)
returns bigint language sql stable set search_path = '' as $$
  select coalesce(min(
    case when p.active then bakery_private.available_quantity(p.id) / item.quantity else 0 end
  ), 0)
  from public.combo_items item join public.products p on p.id = item.product_id
  where item.combo_id = p_combo_id;
$$;

create function bakery_private.combo_cost(p_combo_id uuid)
returns integer language sql stable set search_path = '' as $$
  select coalesce(sum(p.cost::bigint * item.quantity), 0)::integer
  from public.combo_items item join public.products p on p.id = item.product_id
  where item.combo_id = p_combo_id;
$$;

create or replace function public.list_products(p_include_inactive boolean default false)
returns jsonb language sql stable security definer set search_path = '' as $$
  with access as (
    select public.is_admin() as admin, bakery_private.flag('combos') as combos_on
  )
  select coalesce(jsonb_agg(
    (to_jsonb(p) - 'cost') || jsonb_build_object(
      'active', p.active,
      'stock', case when c.id is null then stock.quantity
        when c.active and a.combos_on then bakery_private.combo_stock(c.id) else 0 end,
      'expires_at', case when c.id is null then stock.earliest_expiry end,
      'cost', case when not a.admin then 0 when c.id is null then p.cost
        else bakery_private.combo_cost(c.id) end
    ) order by p.featured desc, p.name, p.id
  ), '[]'::jsonb)
  from public.products p cross join access a
  left join public.combos c on c.product_id = p.id
  cross join lateral (
    select
      coalesce(sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()), 0) as quantity,
      min(b.expires_at) filter (where a.admin or b.expires_at > now()) as earliest_expiry
    from public.inventory_batches b
    where b.product_id = p.id and b.quantity > 0
  ) stock
  where (p.active and (c.id is null or (c.active and a.combos_on))) or (p_include_inactive and a.admin);
$$;


-- 20261201000610_growth_checkout.sql
create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_fulfillment text := coalesce(p_request ->> 'fulfillment', '');
  v_payment text := coalesce(p_request ->> 'payment', 'cash');
  v_instructions text := trim(coalesce(p_request ->> 'instructions', ''));
  v_slot_label text := trim(coalesce(p_request ->> 'slot', ''));
  v_coupon_code text := upper(trim(coalesce(p_request ->> 'coupon', '')));
  v_address_id uuid;
  v_address text := '';
  v_phone text := '';
  v_zone_id uuid;
  v_zone public.delivery_zones;
  v_slot public.delivery_slots;
  v_match integer;
  v_item record;
  v_product public.products;
  v_combo public.combos;
  v_cost integer;
  v_combos boolean;
  v_allocation record;
  v_stock jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_quantity integer;
  v_subtotal bigint := 0;
  v_fee integer := 0;
  v_discount bigint := 0;
  v_coupon public.coupons;
  v_items_count integer;
begin
  if jsonb_typeof(p_request) is distinct from 'object'
    or octet_length(p_request::text) > 32000
    or jsonb_typeof(p_request -> 'items') is distinct from 'object' then
    raise exception 'Invalid basket.' using errcode = '22023';
  end if;
  select count(*) into v_items_count from jsonb_object_keys(p_request -> 'items');
  if v_items_count not between 1 and 50 then
    raise exception 'Add between 1 and 50 different items.' using errcode = '22023';
  end if;
  if length(v_instructions) > 500 or length(v_slot_label) > 120 or length(v_coupon_code) > 32 then
    raise exception 'Checkout details are too long.' using errcode = '22023';
  end if;
  if v_fulfillment not in ('pickup', 'delivery', 'society', 'counter') then
    raise exception 'Choose pickup or delivery.' using errcode = '22023';
  end if;
  if v_fulfillment <> 'counter' and exists (
    select 1 from public.store_settings
    where key = 'storefront' and value -> 'accepting_orders' = 'false'::jsonb
  ) then
    raise exception 'The bakery is currently pausing orders.' using errcode = '22023';
  end if;
  if v_fulfillment = 'counter' then
    perform bakery_private.require_admin();
    if not bakery_private.flag('offline_billing') then
      raise exception 'Counter billing is currently unavailable.' using errcode = '22023';
    end if;
    if v_payment not in ('cash', 'upi', 'card') then
      raise exception 'Choose a valid counter payment method.' using errcode = '22023';
    end if;
  elsif v_payment <> 'cash' then
    raise exception 'Online payment is currently unavailable.' using errcode = '22023';
  end if;
  if v_fulfillment = 'society' and not bakery_private.flag('society_delivery') then
    raise exception 'Society delivery is currently unavailable.' using errcode = '22023';
  end if;

  if v_fulfillment in ('delivery', 'society') then
    v_address_id := nullif(coalesce(nullif(p_request ->> 'address_id', ''), p_request #>> '{address,id}'), '')::uuid;
    if v_address_id is not null then
      if p_lock then
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = p_customer_id
        for share;
      else
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = p_customer_id;
      end if;
      if not found then
        raise exception 'Saved address is unavailable.' using errcode = '22023';
      end if;
    else
      v_address := trim(coalesce(p_request #>> '{address,line}', ''));
      v_phone := trim(coalesce(p_request #>> '{address,phone}', ''));
      v_zone_id := nullif(p_request #>> '{address,zone_id}', '')::uuid;
    end if;
    if v_zone_id is null or length(v_address) not between 8 and 500
      or v_phone !~ '^[0-9+() -]{10,20}$'
      or length(regexp_replace(v_phone, '[^0-9]', '', 'g')) not between 10 and 15 then
      raise exception 'Provide an address, delivery area and valid phone number.' using errcode = '22023';
    end if;

    if p_lock then
      select * into v_zone from public.delivery_zones where id = v_zone_id for share;
    else
      select * into v_zone from public.delivery_zones where id = v_zone_id;
    end if;
    if v_zone.id is null or not v_zone.active
      or (v_zone.preorder_only and v_fulfillment <> 'society') then
      raise exception 'Delivery is unavailable for this area.' using errcode = '22023';
    end if;
    v_match := bakery_private.match_area(v_address, v_zone.areas);
    if v_match = 0 or exists (
      select 1 from public.delivery_zones other
      where other.active and other.id <> v_zone_id
        and bakery_private.match_area(v_address, other.areas) >= v_match
    ) then
      raise exception 'Include the correct listed locality in your delivery address.' using errcode = '22023';
    end if;
    v_fee := v_zone.fee;

    if v_slot_label ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' or v_fulfillment = 'society' then
      if v_slot_label !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
        raise exception 'Choose an available society delivery slot.' using errcode = '22023';
      end if;
      if p_lock then
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid for update;
      else
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid;
      end if;
      if v_slot.id is null or not v_slot.active or v_slot.zone_id <> v_zone_id
        or v_slot.starts_at <= now()
        or (v_fulfillment = 'society' and not exists (
          select 1 from public.societies s
          where s.id = v_slot.society_id and s.active and s.zone_id = v_zone_id
            and bakery_private.match_area(v_address, s.name) > 0
        ))
        or (v_fulfillment = 'delivery' and v_slot.society_id is not null)
        or (
          select count(*) from public.orders
          where delivery_slot_id = v_slot.id and status not in ('cancelled', 'refunded')
        ) >= v_slot.capacity then
        raise exception 'This delivery slot is no longer available.' using errcode = '22023';
      end if;
      v_slot_label := to_char(v_slot.starts_at at time zone 'Asia/Kolkata', 'DD Mon, HH24:MI')
        || '–' || to_char(v_slot.ends_at at time zone 'Asia/Kolkata', 'HH24:MI') || ' IST';
      if v_slot.society_id is not null then
        select left(v_slot_label || ' · ' || name, 120) into v_slot_label
        from public.societies where id = v_slot.society_id;
      end if;
    end if;
  else
    v_slot_label := '';
  end if;

  for v_item in select key, value from jsonb_each(p_request -> 'items') loop
    if v_item.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_item.value) is distinct from 'number'
      or v_item.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
  end loop;

  if p_lock then
    perform pg_advisory_xact_lock_shared(hashtextextended('bakery-combo-recipes', 0));
  end if;
  v_combos := bakery_private.flag('combos');

  -- Direct goods and components share the same ascending product locks.
  if p_lock then
    perform 1 from public.products p
    where p.id in (
      select key::uuid from jsonb_object_keys(p_request -> 'items') keys(key)
      union select product_id from bakery_private.growth_stock(p_request -> 'items', v_combos)
    ) order by p.id for update of p;
  end if;
  for v_item in select key, value from jsonb_each(p_request -> 'items') order by key loop
    select * into v_product from public.products where id = v_item.key::uuid;
    if v_product.id is null or not v_product.active then
      raise exception 'A product is no longer available.' using errcode = '22023';
    end if;
    select * into v_combo from public.combos where product_id = v_product.id;
    v_cost := v_product.cost;
    if v_combo.id is not null then
      if not v_combos or not v_combo.active
        or not exists (select 1 from public.combo_items where combo_id = v_combo.id) then
        raise exception 'This combo is currently unavailable.' using errcode = '22023';
      end if;
      v_cost := bakery_private.combo_cost(v_combo.id);
    end if;
    v_quantity := v_item.value::text::int;
    v_subtotal := v_subtotal + v_quantity::bigint * v_product.price;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_product.id, 'name', v_product.name, 'quantity', v_quantity,
      'unit_price', v_product.price, 'unit_cost', v_cost
    ));
  end loop;

  for v_allocation in select * from bakery_private.growth_stock(p_request -> 'items', v_combos) loop
    select * into v_product from public.products where id = v_allocation.product_id;
    if not v_product.active or bakery_private.available_quantity(v_product.id) < v_allocation.quantity then
      raise exception 'Insufficient stock for %.', v_product.name using errcode = 'P0001';
    end if;
    v_stock := v_stock || jsonb_build_array(jsonb_build_object(
      'product_id', v_allocation.product_id, 'quantity', v_allocation.quantity
    ));
  end loop;

  if v_zone_id is not null then
    if v_subtotal < v_zone.minimum then
      raise exception 'The basket is below the delivery minimum for this area.' using errcode = '22023';
    end if;
    if v_zone.free_delivery_threshold is not null and v_subtotal >= v_zone.free_delivery_threshold then
      v_fee := 0;
    end if;
  end if;

  if v_coupon_code <> '' then
    if not bakery_private.flag('coupons') or v_fulfillment = 'counter' then
      raise exception 'Coupons are currently unavailable.' using errcode = '22023';
    end if;
    if p_lock then
      select * into v_coupon from public.coupons where code = v_coupon_code for update;
    else
      select * into v_coupon from public.coupons where code = v_coupon_code;
    end if;
    if v_coupon.code is null or not v_coupon.active or now() < v_coupon.starts_at
      or (v_coupon.ends_at is not null and now() >= v_coupon.ends_at)
      or v_subtotal < v_coupon.minimum then
      raise exception 'This coupon is unavailable for the basket.' using errcode = '22023';
    end if;
    if v_coupon.per_user_limit is not null and p_customer_id is null then
      raise exception 'Sign in to apply this coupon.' using errcode = '42501';
    end if;
    if (
      v_coupon.global_limit is not null and (
        select count(*) from public.coupon_redemptions
        where coupon_code = v_coupon_code and released_at is null
      ) >= v_coupon.global_limit
    ) or (
      v_coupon.per_user_limit is not null and (
        select count(*) from public.coupon_redemptions
        where coupon_code = v_coupon_code and user_id = p_customer_id and released_at is null
      ) >= v_coupon.per_user_limit
    ) then
      raise exception 'This coupon has reached its redemption limit.' using errcode = '22023';
    end if;
    v_discount := least(v_coupon.amount, v_subtotal);
  end if;

  return jsonb_build_object(
    'quote', jsonb_build_object('subtotal', v_subtotal, 'delivery', v_fee, 'discount', v_discount),
    'lines', v_lines, 'stock', v_stock, 'fulfillment', v_fulfillment, 'payment', v_payment, 'address', v_address,
    'phone', v_phone, 'instructions', v_instructions, 'slot', v_slot_label,
    'address_id', v_address_id, 'zone_id', v_zone_id, 'slot_id', v_slot.id, 'coupon_code', v_coupon.code
  );
exception
  when invalid_text_representation then
    raise exception 'An order detail is invalid.' using errcode = '22023';
end;
$$;

create or replace function bakery_private.validate_order(p_request jsonb, p_lock boolean)
returns jsonb language sql set search_path = '' as $$
  select bakery_private.validate_growth_order(p_request, p_lock, auth.uid());
$$;

create function bakery_private.place_growth_order(p_request jsonb, v_user uuid, p_recurring boolean)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
  v_order public.orders;
  v_result jsonb;
  v_payload jsonb;
  v_line record;
  v_allocation record;
  v_counter boolean;
begin
  if v_user is null then
    raise exception 'Sign in to place an order.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_request) is distinct from 'object' or octet_length(p_request::text) > 32000
    or length(v_key) not between 1 and 120 or (not p_recurring and v_key like 'recurring:%') then
    raise exception 'A valid request ID is required.' using errcode = '22023';
  end if;
  v_payload := jsonb_strip_nulls(jsonb_build_object(
    'items', p_request -> 'items', 'fulfillment', p_request ->> 'fulfillment',
    'payment', coalesce(p_request ->> 'payment', 'cash'),
    'instructions', trim(coalesce(p_request ->> 'instructions', '')),
    'slot', trim(coalesce(p_request ->> 'slot', '')),
    'coupon', upper(trim(coalesce(p_request ->> 'coupon', ''))),
    'address_id', p_request ->> 'address_id', 'address', p_request -> 'address'
  ));
  -- Serialize retries without locking the rest of a customer's purchases.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || v_key, 0));
  select * into v_order from public.orders where created_by = v_user and request_id = v_key;
  if found then
    if v_order.request_payload <> v_payload then
      raise exception 'This request ID has already been used for a different basket.' using errcode = '22023';
    end if;
    if v_order.fulfillment = 'counter' then
      perform bakery_private.require_admin();
    end if;
    return bakery_private.order_data(v_order, v_order.fulfillment = 'counter');
  end if;

  if not p_recurring and (p_request ->> 'fulfillment') in ('pickup', 'delivery', 'society') then
    perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
    if (
      select count(*) from public.orders
      where user_id = v_user and created_at >= now() - interval '10 minutes'
    ) >= 5 then
      raise exception 'Too many orders recently. Please wait before placing another order.'
        using errcode = 'P0001';
    end if;
  end if;

  v_result := bakery_private.validate_growth_order(p_request, true, v_user);
  v_counter := v_result ->> 'fulfillment' = 'counter';
  insert into public.orders (
    user_id, created_by, request_id, request_payload, fulfillment, status, payment, paid,
    subtotal, delivery, discount, customer, address, phone, instructions,
    slot, delivery_slot_id, zone_id, address_id, coupon_code
  ) values (
    case when v_counter then null else v_user end, v_user, v_key, v_payload, v_result ->> 'fulfillment',
    case when v_counter then 'delivered' else 'placed' end, v_result ->> 'payment', v_counter,
    (v_result #>> '{quote,subtotal}')::bigint, (v_result #>> '{quote,delivery}')::int,
    (v_result #>> '{quote,discount}')::bigint,
    case when v_counter then 'Counter sale' else (
      select coalesce(nullif(p.name, ''), u.email, '')
      from auth.users u left join public.profiles p on p.id = u.id where u.id = v_user
    ) end,
    v_result ->> 'address', v_result ->> 'phone', v_result ->> 'instructions', v_result ->> 'slot',
    (v_result ->> 'slot_id')::uuid, (v_result ->> 'zone_id')::uuid, (v_result ->> 'address_id')::uuid,
    v_result ->> 'coupon_code'
  ) returning * into v_order;

  for v_allocation in select * from jsonb_to_recordset(v_result -> 'stock')
    as item(product_id uuid, quantity int) order by product_id
  loop
    perform bakery_private.consume_stock(v_allocation.product_id, v_allocation.quantity, 'Order stock', v_order.id);
  end loop;
  for v_line in select * from jsonb_to_recordset(v_result -> 'lines')
    as line(product_id uuid, name text, quantity int, unit_price int, unit_cost int)
  loop
    insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
    values (v_order.id, v_line.product_id, v_line.name, v_line.quantity, v_line.unit_price, v_line.unit_cost);
  end loop;
  insert into public.order_status_history (order_id, status, updated_by)
  values (v_order.id, v_order.status, auth.uid());
  insert into public.payments (order_id, provider, method, status, amount, paid_at)
  values (
    v_order.id, 'manual', v_order.payment, case when v_counter then 'paid' else 'pending' end,
    v_order.total, case when v_counter then now() end
  );
  if v_order.fulfillment in ('delivery', 'society') then
    insert into public.deliveries (order_id, contact) values (v_order.id, v_order.phone);
  end if;
  if v_order.coupon_code is not null then
    insert into public.coupon_redemptions (order_id, coupon_code, user_id, discount)
    values (v_order.id, v_order.coupon_code, v_user, v_order.discount);
  end if;
  perform bakery_private.audit('order.created', v_order.id, jsonb_build_object('fulfillment', v_order.fulfillment));
  return bakery_private.order_data(v_order, v_counter);
end;
$$;

create or replace function public.place_order(p_request jsonb)
returns jsonb language sql security definer set search_path = '' as $$
  select bakery_private.place_growth_order(p_request, auth.uid(), false);
$$;

create or replace function bakery_private.restore_order_stock(p_order_id uuid)
returns void language plpgsql set search_path = '' as $$
declare
  v_sale public.inventory_movements;
begin
  perform 1
  from public.products p
  where p.id in (
    select product_id from public.inventory_movements
    where order_id = p_order_id and kind = 'sale'
  ) order by p.id for update of p;

  for v_sale in
    select * from public.inventory_movements
    where order_id = p_order_id and kind = 'sale'
    order by product_id, id
  loop
    update public.inventory_batches set quantity = quantity - v_sale.delta where id = v_sale.batch_id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (v_sale.batch_id, v_sale.product_id, p_order_id, auth.uid(), -v_sale.delta, 'restore', 'Order cancelled');
  end loop;
end;
$$;


-- 20261201000620_growth_configuration.sql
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


-- 20261201000630_growth_workflows.sql
create function bakery_private.growth_actor()
returns uuid language plpgsql stable set search_path = '' as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  return auth.uid();
end;
$$;

create function bakery_private.growth_order_event()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_points int;
  v_referrer uuid;
begin
  if new.status in ('cancelled', 'refunded') then
    if new.coupon_code is not null then
      perform 1 from public.coupons where code = new.coupon_code for update;
      update public.coupon_redemptions set released_at = now()
      where order_id = new.id and released_at is null;
    end if;
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points,
      case when kind = 'order_earn' then 'order_reversal' else 'referral_reversal' end
    from public.loyalty_transactions
    where order_id = new.id and kind in ('order_earn', 'referral_earn')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> 'delivered' or not new.paid
    or (old.status = 'delivered' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || new.user_id::text, 0));
  if bakery_private.flag('loyalty') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = 'loyalty_paise_per_point'
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind)
      values (new.user_id, new.id, v_points, 'order_earn')
      on conflict do nothing;
    end if;
  end if;
  if bakery_private.flag('referrals') then
    if not exists (
      select 1 from public.orders
      where user_id = new.user_id and status = 'delivered' and paid and id <> new.id
    ) then
      update public.referrals set awarded_order_id = new.id
      where referred_id = new.user_id and awarded_order_id is null
      returning referrer_id into v_referrer;
    end if;
    if v_referrer is not null then
      v_points := coalesce((
        select value::integer from public.store_settings where key = 'referral_bonus_points'
      ), 50);
      if v_points > 0 then
        insert into public.loyalty_transactions (user_id, order_id, points, kind)
        values (new.user_id, new.id, v_points, 'referral_earn'),
          (v_referrer, new.id, v_points, 'referral_earn') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$;

create trigger bakery_growth_order_event
after update of status, paid on public.orders
for each row when (old.status is distinct from new.status or old.paid is distinct from new.paid)
execute function bakery_private.growth_order_event();

create function public.claim_growth_referral(p_code text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_other uuid;
begin
  if not bakery_private.flag('referrals') then
    raise exception 'Referrals are currently unavailable.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || v_user::text, 0));
  select user_id into v_other from public.referral_codes where code = upper(trim(p_code));
  if v_other is null or v_other = v_user then
    raise exception 'This referral code is unavailable for your account.' using errcode = '22023';
  end if;
  if exists (select 1 from public.orders where user_id = v_user and status = 'delivered' and paid)
    or exists (select 1 from public.order_status_history h join public.orders o on o.id = h.order_id
      where o.user_id = v_user and h.status = 'refunded' and exists (
        select 1 from public.order_status_history delivered
        where delivered.order_id = o.id and delivered.status = 'delivered'
      )) then
    raise exception 'Apply a referral code before your first completed order.' using errcode = '22023';
  end if;
  insert into public.referrals (referred_id, referrer_id) values (v_user, v_other)
  on conflict (referred_id) do nothing;
  if not found then
    raise exception 'Your account already has a referral.' using errcode = '22023';
  end if;
end;
$$;

create function public.submit_growth_bulk(p_kind text, p_message text, p_contact text, p_needed_on date)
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
  if p_kind is null or p_kind not in ('bulk', 'office', 'celebration')
    or length(trim(coalesce(p_message, ''))) not between 8 and 2000
    or v_contact !~ '^[0-9+() -]{10,20}$'
    or length(regexp_replace(v_contact, '[^0-9]', '', 'g')) not between 10 and 15
    or (p_needed_on is not null and p_needed_on not between v_today and v_today + 365) then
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

create function public.review_growth_bulk(p_id uuid, p_status text, p_staff_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_status is null or p_status not in ('pending', 'in_progress', 'closed')
    or length(coalesce(p_staff_note, '')) > 1000 then
    raise exception 'Choose a valid enquiry status and note.' using errcode = '22023';
  end if;
  update public.bulk_order_requests
  set status = p_status, staff_note = trim(coalesce(p_staff_note, '')), updated_at = now()
  where id = p_id;
  if not found then
    raise exception 'Enquiry not found.' using errcode = '22023';
  end if;
  perform bakery_private.audit('growth.enquiry_updated', p_id, jsonb_build_object('status', p_status));
end;
$$;

create function public.submit_growth_recurring(p_plan jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
  v_address uuid;
  v_next date := (p_plan ->> 'next_on')::date;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_fulfillment text := p_plan ->> 'fulfillment';
  v_items jsonb := p_plan -> 'items';
  v_recurrence record;
begin
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  if p_plan -> 'consent' is distinct from 'true'::jsonb
    or v_next is null or v_next not between v_today and v_today + 90
    or v_fulfillment is null or v_fulfillment not in ('pickup', 'delivery')
    or jsonb_typeof(v_items) is distinct from 'object'
    or octet_length(v_items::text) > 2048 then
    raise exception 'Choose a valid first date and agree to weekly recurring orders.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_object_keys(v_items)) not between 1 and 20 then
    raise exception 'Choose between 1 and 20 products for the plan.' using errcode = '22023';
  end if;
  for v_recurrence in select key, value from jsonb_each(v_items) loop
    if v_recurrence.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_recurrence.value) <> 'number'
      or v_recurrence.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
    if not exists (select 1 from public.products where id = v_recurrence.key::uuid and active) then
      raise exception 'A selected product is unavailable.' using errcode = '22023';
    end if;
  end loop;
  if v_fulfillment = 'delivery' then
    v_address := (p_plan ->> 'address_id')::uuid;
    if not exists (
      select 1 from public.customer_addresses a
      join public.delivery_zones z on z.id = a.zone_id and z.active and not z.preorder_only
      where a.id = v_address and a.user_id = v_user
    ) then
      raise exception 'Choose one of your regular delivery addresses.' using errcode = '22023';
    end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-recurring:' || v_user::text, 0));
  if (select count(*) from public.subscriptions where user_id = v_user and active) >= 5 then
    raise exception 'Your account can have up to five recurring plans.' using errcode = '22023';
  end if;
  insert into public.subscriptions (user_id, address_id, schedule, items, active, next_on)
  values (v_user, v_address, jsonb_build_object(
    'fulfillment', v_fulfillment, 'weekday_iso', extract(isodow from v_next)
  ), v_items, true, v_next) returning id into v_id;
  return v_id;
end;
$$;

create function public.cancel_growth_recurring(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  update public.subscriptions set active = false, approved = false, updated_at = now()
  where id = p_id and user_id = v_user;
  if not found then
    raise exception 'Recurring plan not found.' using errcode = '22023';
  end if;
end;
$$;

create function public.review_growth_recurring(p_id uuid, p_approved boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_approved is null then
    raise exception 'Choose whether to approve the plan.' using errcode = '22023';
  end if;
  update public.subscriptions set approved = p_approved, updated_at = now()
  where id = p_id and active;
  if not found then
    raise exception 'Recurring plan is unavailable.' using errcode = '22023';
  end if;
  perform bakery_private.audit('growth.recurring_reviewed', p_id, jsonb_build_object('approved', p_approved));
end;
$$;

create function public.generate_growth_recurring(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_plan public.subscriptions;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_order jsonb;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  select * into v_plan from public.subscriptions where id = p_id and active and approved for update;
  if not found or v_plan.next_on is null or v_plan.next_on > v_today
    or coalesce(v_plan.schedule ->> 'fulfillment', '') not in ('pickup', 'delivery') then
    raise exception 'This recurring plan has no approved order due.' using errcode = '22023';
  end if;
  v_order := bakery_private.place_growth_order(jsonb_build_object(
    'request_id', 'recurring:' || p_id::text || ':' || v_plan.next_on::text,
    'items', v_plan.items, 'fulfillment', v_plan.schedule ->> 'fulfillment',
    'address_id', v_plan.address_id, 'payment', 'cash', 'instructions', 'Weekly recurring order'
  ), v_plan.user_id, true);
  update public.subscriptions
  set last_order_id = (v_order ->> 'id')::uuid, next_on = v_today + (7 - ((v_today - v_plan.next_on) % 7)),
    updated_at = now()
  where id = p_id;
  perform bakery_private.audit('growth.recurring_generated', p_id, jsonb_build_object('order_id', v_order -> 'id'));
  return v_order;
end;
$$;

create function public.growth_customer_data()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_code text;
  v_attempt integer;
begin
  if bakery_private.flag('referrals') then
    select code into v_code from public.referral_codes where user_id = v_user;
    for v_attempt in 1..4 loop
      exit when v_code is not null;
      insert into public.referral_codes (user_id, code)
      values (v_user, upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12)))
      on conflict do nothing;
      select code into v_code from public.referral_codes where user_id = v_user;
    end loop;
  end if;
  return jsonb_build_object(
    'loyalty_points', coalesce((select sum(points) from public.loyalty_transactions where user_id = v_user), 0),
    'referral_code', v_code,
    'referral_claimed', exists(select 1 from public.referrals where referred_id = v_user),
    'plans', coalesce((
      select jsonb_agg(to_jsonb(sub) - 'user_id' order by sub.next_on, sub.id)
      from (select * from public.subscriptions where user_id = v_user and active order by next_on limit 10) sub
    ), '[]'::jsonb),
    'enquiries', coalesce((
      select jsonb_agg(to_jsonb(req) - 'user_id' - 'staff_note' order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests where user_id = v_user order by created_at desc limit 20) req
    ), '[]'::jsonb)
  );
end;
$$;

create function public.growth_admin_data()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'coupons', coalesce((select jsonb_agg(to_jsonb(c) order by c.active desc, c.code)
      from public.coupons c), '[]'::jsonb),
    'combos', coalesce((
      select jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'name', p.name, 'components', coalesce((
          select jsonb_object_agg(product_id, quantity) from public.combo_items where combo_id = c.id
        ), '{}'::jsonb)) order by p.name, c.id)
      from public.combos c join public.products p on p.id = c.product_id
    ), '[]'::jsonb),
    'zones', coalesce((select jsonb_agg(to_jsonb(z) order by z.name, z.id)
      from public.delivery_zones z), '[]'::jsonb),
    'societies', coalesce((select jsonb_agg(to_jsonb(s) order by s.name, s.id)
      from public.societies s), '[]'::jsonb),
    'slots', coalesce((
      select jsonb_agg(to_jsonb(s) || jsonb_build_object(
        'booked', bakery_private.slot_bookings(s.id), 'society', coalesce(soc.name, '')
      ) order by s.starts_at, s.id)
      from (select * from public.delivery_slots where ends_at >= now() - interval '7 days'
        order by starts_at limit 200) s left join public.societies soc on soc.id = s.society_id
    ), '[]'::jsonb),
    'plans', coalesce((
      select jsonb_agg(to_jsonb(sub) || jsonb_build_object('customer', coalesce(p.name, ''))
        order by sub.next_on, sub.id)
      from (select * from public.subscriptions where active order by next_on nulls last limit 200) sub
      left join public.profiles p on p.id = sub.user_id
    ), '[]'::jsonb),
    'enquiries', coalesce((
      select jsonb_agg(to_jsonb(req) || jsonb_build_object('customer', coalesce(p.name, ''))
        order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests order by created_at desc limit 200) req
      left join public.profiles p on p.id = req.user_id
    ), '[]'::jsonb)
  );
end;
$$;

revoke execute on function public.claim_growth_referral(text),
  public.submit_growth_bulk(text, text, text, date), public.review_growth_bulk(uuid, text, text),
  public.submit_growth_recurring(jsonb), public.cancel_growth_recurring(uuid), public.review_growth_recurring(uuid, boolean),
  public.generate_growth_recurring(uuid), public.growth_customer_data(), public.growth_admin_data()
  from public, anon, authenticated;
grant execute on function public.claim_growth_referral(text),
  public.submit_growth_bulk(text, text, text, date), public.review_growth_bulk(uuid, text, text),
  public.submit_growth_recurring(jsonb), public.cancel_growth_recurring(uuid), public.review_growth_recurring(uuid, boolean),
  public.generate_growth_recurring(uuid), public.growth_customer_data(), public.growth_admin_data()
  to authenticated;


-- 20261201000640_growth_automation.sql
alter table public.subscriptions
  add column consented_at timestamptz,
  add column next_attempt_at timestamptz;

-- Rows with this schedule shape were created by the consent-checked 00630 RPC.
update public.subscriptions set consented_at = updated_at
where next_on is not null and schedule ? 'weekday_iso'
  and schedule ->> 'fulfillment' in ('pickup', 'delivery');

create or replace function public.submit_growth_recurring(p_plan jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
  v_address uuid;
  v_next date := (p_plan ->> 'next_on')::date;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_fulfillment text := p_plan ->> 'fulfillment';
  v_items jsonb := p_plan -> 'items';
  v_recurrence record;
begin
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  if p_plan -> 'consent' is distinct from 'true'::jsonb
    or v_next is null or v_next not between v_today and v_today + 90
    or v_fulfillment is null or v_fulfillment not in ('pickup', 'delivery')
    or jsonb_typeof(v_items) is distinct from 'object'
    or octet_length(v_items::text) > 2048 then
    raise exception 'Choose a valid first date and agree to weekly recurring orders.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_object_keys(v_items)) not between 1 and 20 then
    raise exception 'Choose between 1 and 20 products for the plan.' using errcode = '22023';
  end if;
  for v_recurrence in select key, value from jsonb_each(v_items) loop
    if v_recurrence.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_recurrence.value) <> 'number'
      or v_recurrence.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
    if not exists (select 1 from public.products where id = v_recurrence.key::uuid and active) then
      raise exception 'A selected product is unavailable.' using errcode = '22023';
    end if;
  end loop;
  if v_fulfillment = 'delivery' then
    v_address := (p_plan ->> 'address_id')::uuid;
    if not exists (
      select 1 from public.customer_addresses a
      join public.delivery_zones z on z.id = a.zone_id and z.active and not z.preorder_only
      where a.id = v_address and a.user_id = v_user
    ) then
      raise exception 'Choose one of your regular delivery addresses.' using errcode = '22023';
    end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-recurring:' || v_user::text, 0));
  if (select count(*) from public.subscriptions where user_id = v_user and active) >= 5 then
    raise exception 'Your account can have up to five recurring plans.' using errcode = '22023';
  end if;
  insert into public.subscriptions (user_id, address_id, schedule, items, active, next_on, consented_at)
  values (v_user, v_address, jsonb_build_object(
    'fulfillment', v_fulfillment, 'weekday_iso', extract(isodow from v_next)
  ), v_items, true, v_next, now()) returning id into v_id;
  return v_id;
end;
$$;

create function bakery_private.generate_growth_plan(p_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_plan public.subscriptions;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_order jsonb;
begin
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  select * into v_plan from public.subscriptions where id = p_id and active and approved and consented_at is not null for update;
  if not found or v_plan.next_on is null or v_plan.next_on > v_today
    or coalesce(v_plan.schedule ->> 'fulfillment', '') not in ('pickup', 'delivery') then
    raise exception 'This recurring plan has no approved order due.' using errcode = '22023';
  end if;
  v_order := bakery_private.place_growth_order(jsonb_build_object(
    'request_id', 'recurring:' || p_id::text || ':' || v_plan.next_on::text,
    'items', v_plan.items, 'fulfillment', v_plan.schedule ->> 'fulfillment',
    'address_id', v_plan.address_id, 'payment', 'cash', 'instructions', 'Weekly recurring order'
  ), v_plan.user_id, true);
  update public.subscriptions
  set last_order_id = (v_order ->> 'id')::uuid, next_on = v_today + (7 - ((v_today - v_plan.next_on) % 7)),
    next_attempt_at = null, updated_at = now()
  where id = p_id;
  perform bakery_private.audit('growth.recurring_generated', p_id, jsonb_build_object('order_id', v_order -> 'id'));
  return v_order;
end;
$$;

create or replace function public.generate_growth_recurring(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.generate_growth_plan(p_id);
end;
$$;

create function public.generate_due_growth_recurring(p_limit integer default 20)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_plan_id uuid;
  v_order jsonb;
  v_results jsonb := '[]'::jsonb;
begin
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'Process between 1 and 50 plans per run.' using errcode = '22023';
  end if;
  if not bakery_private.flag('recurring_orders') then
    return v_results;
  end if;

  -- A run holds locks for already-created orders until commit. Back off
  -- promptly for a contended product so other checkout sessions can proceed.
  perform set_config('lock_timeout', '200ms', true);

  for v_plan_id in
    select id from public.subscriptions
    where active and approved and consented_at is not null and next_on <= v_today
      and (next_attempt_at is null or next_attempt_at <= now())
    order by next_on, id
    limit p_limit
    for update skip locked
  loop
    begin
      v_order := bakery_private.generate_growth_plan(v_plan_id);
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'plan_id', v_plan_id, 'order_id', v_order -> 'id', 'result', 'created'
      ));
    exception when others then
      update public.subscriptions set next_attempt_at = now() + interval '1 hour'
      where id = v_plan_id;
      perform bakery_private.audit('growth.recurring_retry', v_plan_id, jsonb_build_object('sqlstate', sqlstate));
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'plan_id', v_plan_id, 'result', 'retry', 'sqlstate', sqlstate
      ));
    end;
  end loop;
  return v_results;
end;
$$;

revoke execute on function public.generate_due_growth_recurring(integer) from public, anon, authenticated, service_role;
grant execute on function public.generate_due_growth_recurring(integer) to service_role;


-- 20261201000700_bakery_online_payments.sql
-- The original order transaction remains the only source of price and stock.
-- Online checkout changes its result into an unpaid reservation in the same transaction.
create table bakery_private.razorpay_reservations (
  order_id uuid primary key references public.orders,
  receipt text not null unique,
  expires_at timestamptz not null,
  creation_attempted_at timestamptz,
  last_checked_at timestamptz,
  checkout_token_hash bytea unique,
  checkout_token_expires_at timestamptz
);
create index razorpay_reservations_expiry_idx
  on bakery_private.razorpay_reservations (expires_at);

create table bakery_private.razorpay_refund_jobs (
  payment_id uuid primary key references public.payments,
  requested_by uuid references auth.users on delete set null,
  receipt text not null unique,
  provider_refund_id text unique,
  state text not null default 'queued' check (state in ('queued', 'submitted', 'processed', 'failed')),
  creation_attempted_at timestamptz,
  last_checked_at timestamptz,
  created_at timestamptz not null default now()
);
alter table bakery_private.razorpay_reservations enable row level security;
alter table bakery_private.razorpay_refund_jobs enable row level security;

create function public.razorpay_enabled()
returns boolean language sql stable security definer set search_path = '' as $$
  select bakery_private.flag('razorpay')
$$;

create function public.reserve_razorpay_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_request_id text := p_request ->> 'request_id';
  v_method text := p_request ->> 'payment';
  v_cash jsonb;
  v_result jsonb;
  v_order public.orders;
begin
  if v_user is null then
    raise exception 'Sign in before starting online payment.' using errcode = '42501';
  end if;
  if not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;
  if jsonb_typeof(p_request) is distinct from 'object'
    or octet_length(p_request::text) > 32000
    or coalesce(v_request_id, '') !~ '^[A-Za-z0-9_-]{1,90}$'
    or coalesce(v_method, '') not in ('card', 'upi')
    or coalesce(p_request ->> 'fulfillment', '') not in ('pickup', 'delivery', 'society') then
    raise exception 'Invalid online checkout request.' using errcode = '22023';
  end if;

  v_request_id := 'rzp:' || v_request_id;
  v_cash := p_request || jsonb_build_object('payment', 'cash', 'request_id', v_request_id);
  -- Match the existing checkout lock order. This also closes a race with a
  -- direct cash-order call using the reserved request ID prefix.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || v_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
  select * into v_order from public.orders
    where created_by = v_user and request_id = v_request_id;
  if found then
    if v_order.payment <> v_method or not exists (
      select 1 from bakery_private.razorpay_reservations where order_id = v_order.id
    ) then
      raise exception 'This checkout reference has already been used.' using errcode = '22023';
    end if;
    -- Reuse the existing canonical request comparison on retries.
    perform public.place_order(v_cash);
    return jsonb_build_object('order_id', v_order.id);
  end if;

  if exists (
    select 1 from bakery_private.razorpay_reservations r
    join public.orders o on o.id = r.order_id
    where o.user_id = v_user and o.status = 'awaiting_confirmation'
      and not o.paid
  ) then
    raise exception 'You already have a pending online payment. Open Orders to resume it.'
      using errcode = '55000';
  end if;

  v_result := public.place_order(v_cash);
  select * into strict v_order from public.orders where id = (v_result ->> 'id')::uuid;
  if v_order.total <= 0 then
    raise exception 'Choose cash checkout for a zero-total order.' using errcode = '22023';
  end if;

  insert into bakery_private.razorpay_reservations(order_id, receipt, expires_at)
    values (v_order.id, 'b' || replace(v_order.id::text, '-', ''), now() + interval '15 minutes');
  update public.payments set provider = 'razorpay', method = v_method
    where order_id = v_order.id;
  update public.orders set payment = v_method, status = 'awaiting_confirmation'
    where id = v_order.id;
  update public.order_status_history set status = 'awaiting_confirmation'
    where order_id = v_order.id and status = 'placed';
  perform bakery_private.audit('payment.stock_reserved', v_order.id);
  return jsonb_build_object('order_id', v_order.id);
end;
$$;

create function bakery_private.guard_online_order_progress()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.fulfillment <> 'counter' and old.payment in ('upi', 'card')
    and not old.paid and not new.paid and new.status is distinct from old.status
    and new.status not in ('cancelled', 'refunded') then
    raise exception 'Wait for verified online payment before fulfilling this order.'
      using errcode = '55000';
  end if;
  return new;
end;
$$;

create trigger guard_online_order_progress
  before update of status on public.orders
  for each row execute function bakery_private.guard_online_order_progress();

-- All mutating online-payment RPCs use order -> payment -> gateway job lock order.
create function public.claim_razorpay_order(p_order_id uuid, p_customer uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_payment public.payments;
  v_res bakery_private.razorpay_reservations;
  v_create boolean;
begin
  if not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;
  select * into v_order from public.orders where id = p_order_id and user_id = p_customer for update;
  if not found then
    raise exception 'Online order is unavailable.' using errcode = 'P0002';
  end if;
  select * into v_payment from public.payments where order_id = p_order_id and provider = 'razorpay' for update;
  if not found then
    raise exception 'Online order is unavailable.' using errcode = 'P0002';
  end if;
  select * into strict v_res from bakery_private.razorpay_reservations where order_id = p_order_id for update;
  if v_order.status <> 'awaiting_confirmation' or v_order.paid or v_res.expires_at <= clock_timestamp() then
    return jsonb_build_object('state', case when v_order.paid then 'paid' else 'closed' end);
  end if;
  v_create := v_payment.provider_order_id is null and v_res.creation_attempted_at is null;
  if v_create then
    update bakery_private.razorpay_reservations set creation_attempted_at = clock_timestamp()
      where order_id = p_order_id;
  end if;
  return jsonb_build_object(
    'state', 'pending', 'order_id', p_order_id, 'receipt', v_res.receipt,
    'expires_at', v_res.expires_at, 'amount', v_payment.amount, 'method', v_payment.method,
    'provider_order_id', v_payment.provider_order_id, 'create_allowed', v_create
  );
end;
$$;

create function public.bind_razorpay_order(
  p_order_id uuid, p_provider_order_id text, p_receipt text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_payment public.payments;
begin
  perform 1 from public.orders where id = p_order_id for update;
  select * into v_payment from public.payments where order_id = p_order_id and provider = 'razorpay' for update;
  if not found or coalesce(p_provider_order_id, '') !~ '^order_[A-Za-z0-9]{1,80}$'
    or v_payment.amount is distinct from p_amount or p_currency is distinct from v_payment.currency
    or not exists (
      select 1 from bakery_private.razorpay_reservations
      where order_id = p_order_id and receipt = p_receipt and creation_attempted_at is not null
    )
    or (v_payment.provider_order_id is not null and v_payment.provider_order_id <> p_provider_order_id) then
    raise exception 'The gateway order does not match the reservation.' using errcode = '22023';
  end if;
  update public.payments set provider_order_id = p_provider_order_id
    where id = v_payment.id and provider_order_id is null;
end;
$$;

create function public.create_razorpay_checkout_ticket(p_order_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  perform 1 from public.orders
    where id = p_order_id and status = 'awaiting_confirmation' and not paid for update;
  if not found or not bakery_private.flag('razorpay') then
    raise exception 'This payment reservation has closed.' using errcode = '55000';
  end if;
  update bakery_private.razorpay_reservations r
    set checkout_token_hash = sha256(convert_to(v_token, 'UTF8')),
        checkout_token_expires_at = least(r.expires_at, clock_timestamp() + interval '5 minutes')
    where r.order_id = p_order_id and r.expires_at > clock_timestamp()
      and exists (
        select 1 from public.payments p
        where p.order_id = p_order_id and p.provider = 'razorpay'
          and p.status = 'pending' and p.provider_order_id is not null
      );
  if not found then
    raise exception 'This payment reservation has closed.' using errcode = '55000';
  end if;
  return v_token;
end;
$$;

create function public.resolve_razorpay_checkout_ticket(p_ticket text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'provider_order_id', p.provider_order_id, 'amount', p.amount, 'method', p.method,
    'expires_at', r.expires_at
  )
  from bakery_private.razorpay_reservations r
  join public.orders o on o.id = r.order_id
  join public.payments p on p.order_id = r.order_id
  where p_ticket ~ '^[a-f0-9]{64}$'
    and r.checkout_token_hash = sha256(convert_to(p_ticket, 'UTF8'))
    and r.checkout_token_expires_at > now() and r.expires_at > now()
    and o.status = 'awaiting_confirmation' and not o.paid
    and p.status = 'pending' and p.provider_order_id is not null
    and bakery_private.flag('razorpay')
$$;

create function bakery_private.release_razorpay_order(p_order_id uuid)
returns boolean language plpgsql set search_path = '' as $$
declare
  v_order public.orders;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found or v_order.paid or v_order.status <> 'awaiting_confirmation' then
    return false;
  end if;
  if not exists (
    select 1 from bakery_private.razorpay_reservations
    where order_id = p_order_id and expires_at <= clock_timestamp()
  ) then
    return false;
  end if;
  perform bakery_private.restore_order_stock(p_order_id);
  update public.orders set status = 'cancelled' where id = p_order_id;
  insert into public.order_status_history(order_id, status) values (p_order_id, 'cancelled');
  update public.deliveries set status = 'cancelled', updated_at = now() where order_id = p_order_id;
  perform bakery_private.audit('payment.reservation_expired', p_order_id);
  return true;
end;
$$;

create function public.expire_razorpay_order(p_order_id uuid)
returns boolean language sql security definer set search_path = '' as $$
  select bakery_private.release_razorpay_order(p_order_id)
$$;

create or replace function public.confirm_razorpay_capture(
  p_event_id text, p_provider_order_id text, p_provider_payment_id text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_event public.payment_webhook_events;
  v_order public.orders;
  v_payment public.payments;
  v_order_id uuid;
  v_reservation boolean;
begin
  if coalesce(p_event_id, '') !~ '^[A-Za-z0-9_-]{1,120}$'
    or coalesce(p_provider_order_id, '') !~ '^order_[A-Za-z0-9]{1,80}$'
    or coalesce(p_provider_payment_id, '') !~ '^pay_[A-Za-z0-9]{1,80}$'
    or coalesce(p_amount, 0) <= 0 or p_currency is distinct from 'INR' then
    raise exception 'Invalid gateway capture details.' using errcode = '22023';
  end if;

  select order_id into v_order_id from public.payments
    where provider = 'razorpay' and provider_order_id = p_provider_order_id;
  if not found then
    raise exception 'Gateway order is not registered.' using errcode = 'P0001';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments
    where order_id = v_order_id and provider = 'razorpay' and provider_order_id = p_provider_order_id for update;
  if not found or v_payment.amount <> p_amount or v_order.total <> p_amount
    or v_payment.currency <> p_currency then
    raise exception 'Gateway capture does not match the order total.' using errcode = '22023';
  end if;
  v_reservation := exists (
    select 1 from bakery_private.razorpay_reservations where order_id = v_order_id
  );
  -- Existing held payments can be settled or refunded after intake is disabled.
  if not v_reservation and not bakery_private.flag('razorpay') then
    raise exception 'Online payments are not configured.' using errcode = '55000';
  end if;

  insert into public.payment_webhook_events (
    event_id, order_id, provider_order_id, provider_payment_id, amount, currency
  ) values (p_event_id, v_order_id, p_provider_order_id, p_provider_payment_id, p_amount, p_currency)
  on conflict (event_id) do nothing;
  if not found then
    select * into v_event from public.payment_webhook_events where event_id = p_event_id;
    if v_event.provider_order_id is distinct from p_provider_order_id
      or v_event.provider_payment_id is distinct from p_provider_payment_id
      or v_event.amount is distinct from p_amount or v_event.currency is distinct from p_currency then
      raise exception 'Gateway event has already been used for a different capture.' using errcode = '22023';
    end if;
    return;
  end if;

  if v_payment.status in ('paid', 'refunded') and v_payment.provider_payment_id = p_provider_payment_id then
    return;
  end if;
  if v_payment.status <> 'pending' or v_order.status = 'refunded'
    or (not v_reservation and v_order.status = 'cancelled') then
    raise exception 'Order is unavailable for capture.' using errcode = '22023';
  end if;

  if v_reservation and bakery_private.release_razorpay_order(v_order_id) then
    v_order.status := 'cancelled';
  end if;
  update public.payments set status = 'paid', paid_at = now(), provider_payment_id = p_provider_payment_id
    where id = v_payment.id;
  if v_order.status = 'cancelled' then
    insert into bakery_private.razorpay_refund_jobs(payment_id, receipt)
      values (v_payment.id, 'r' || replace(v_payment.id::text, '-', ''))
      on conflict (payment_id) do nothing;
    perform bakery_private.audit('payment.late_capture_refund_queued', v_order_id);
    return;
  end if;

  update public.orders set paid = true,
    status = case when v_reservation then 'placed' else status end
    where id = v_order_id;
  if v_reservation then
    insert into public.order_status_history(order_id, status) values (v_order_id, 'placed');
  end if;
  perform bakery_private.audit('payment.gateway_captured', v_order_id);
end;
$$;

create function public.request_razorpay_refund(p_order_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_admin uuid := bakery_private.require_admin();
  v_order public.orders;
  v_payment public.payments;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  select * into v_payment from public.payments where order_id = p_order_id and provider = 'razorpay' for update;
  if not found or v_order.status not in ('cancelled', 'delivered', 'refunded') or v_payment.status = 'pending' then
    raise exception 'Close the order before requesting a refund for a captured payment.' using errcode = '22023';
  end if;
  if v_payment.status = 'paid' then
    insert into bakery_private.razorpay_refund_jobs(payment_id, requested_by, receipt)
      values (v_payment.id, v_admin, 'r' || replace(v_payment.id::text, '-', ''))
      on conflict (payment_id) do nothing;
    if found then
      perform bakery_private.audit('payment.gateway_refund_requested', p_order_id);
    end if;
  end if;
  return v_payment.id;
end;
$$;

create function public.claim_razorpay_refund(p_payment_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order_id uuid;
  v_payment public.payments;
  v_job bakery_private.razorpay_refund_jobs;
  v_create boolean;
begin
  select order_id into v_order_id from public.payments where id = p_payment_id;
  perform 1 from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments where id = p_payment_id and provider = 'razorpay' for update;
  select * into v_job from bakery_private.razorpay_refund_jobs where payment_id = p_payment_id for update;
  if not found or v_payment.id is null or v_payment.provider_payment_id is null then
    raise exception 'Gateway refund is unavailable.' using errcode = 'P0002';
  end if;
  v_create := v_job.state = 'queued' and v_job.creation_attempted_at is null;
  if v_create then
    update bakery_private.razorpay_refund_jobs set creation_attempted_at = clock_timestamp()
      where payment_id = p_payment_id;
  end if;
  return jsonb_build_object(
    'payment_id', p_payment_id, 'provider_payment_id', v_payment.provider_payment_id,
    'provider_refund_id', v_job.provider_refund_id, 'receipt', v_job.receipt,
    'amount', v_payment.amount, 'state', v_job.state, 'create_allowed', v_create
  );
end;
$$;

create function public.record_razorpay_refund(
  p_provider_payment_id text, p_provider_refund_id text, p_receipt text, p_amount bigint, p_status text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order_id uuid;
  v_order public.orders;
  v_payment public.payments;
  v_job bakery_private.razorpay_refund_jobs;
begin
  select order_id into v_order_id from public.payments
    where provider = 'razorpay' and provider_payment_id = p_provider_payment_id;
  if not found then
    raise exception 'Gateway refund is not registered.' using errcode = 'P0002';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments where order_id = v_order_id for update;
  select * into v_job from bakery_private.razorpay_refund_jobs where payment_id = v_payment.id for update;
  if not found or (v_job.receipt is distinct from p_receipt
    and v_job.provider_refund_id is distinct from p_provider_refund_id)
    or (v_job.provider_refund_id is not null and v_job.provider_refund_id <> p_provider_refund_id)
    or coalesce(p_provider_refund_id, '') !~ '^rfnd_[A-Za-z0-9]{1,80}$'
    or p_amount is distinct from v_payment.amount
    or coalesce(p_status, '') not in ('pending', 'processed', 'failed')
    or v_payment.status not in ('paid', 'refunded')
    or v_order.status not in ('cancelled', 'delivered', 'refunded') then
    raise exception 'Gateway refund does not match this order.' using errcode = '22023';
  end if;
  if v_job.state = 'processed' then return; end if;

  update bakery_private.razorpay_refund_jobs
    set provider_refund_id = p_provider_refund_id,
        state = case when p_status = 'pending' then 'submitted' else p_status end
    where payment_id = v_payment.id;
  if p_status = 'processed' then
    insert into public.refunds(payment_id, recorded_by, amount, provider_reference)
      values (v_payment.id, v_job.requested_by, p_amount, p_provider_refund_id);
    update public.payments set status = 'refunded' where id = v_payment.id;
    update public.orders set status = 'refunded', paid = false where id = v_order_id;
    insert into public.order_status_history(order_id, status, updated_by)
      values (v_order_id, 'refunded', v_job.requested_by);
    perform bakery_private.audit('payment.gateway_refunded', v_order_id);
  end if;
end;
$$;

-- A bad or inconclusive provider response must not leave expired stock held.
-- Check bounded batches in oldest-check-first order to prevent backlog starvation.
create function public.list_razorpay_reconciliation()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_orders jsonb; v_refunds jsonb;
begin
  with due as (
    select r.order_id, r.receipt, r.expires_at, p.provider_order_id,
      p.amount, o.status, r.creation_attempted_at
    from bakery_private.razorpay_reservations r
    join public.payments p using (order_id)
    join public.orders o on o.id = r.order_id
    where p.status = 'pending'
      and (o.status = 'awaiting_confirmation'
        or (o.status = 'cancelled' and r.creation_attempted_at is not null
          and r.expires_at > now() - interval '24 hours'))
      and (r.last_checked_at is null or r.last_checked_at < now() - interval '45 seconds')
    order by r.expires_at <= now() and o.status = 'awaiting_confirmation' desc,
      r.last_checked_at asc nulls first, r.expires_at
    limit 30 for update of r skip locked
  ), checked as (
    update bakery_private.razorpay_reservations r set last_checked_at = clock_timestamp()
      from due where r.order_id = due.order_id returning due.*
  )
  select coalesce(jsonb_agg(to_jsonb(checked)), '[]'::jsonb) into v_orders from checked;

  with due as (
    select payment_id
    from bakery_private.razorpay_refund_jobs
    where state in ('queued', 'submitted')
      and (last_checked_at is null or last_checked_at < now() - interval '45 seconds')
    order by last_checked_at asc nulls first, created_at
    limit 30 for update skip locked
  ), checked as (
    update bakery_private.razorpay_refund_jobs j set last_checked_at = clock_timestamp()
      from due where j.payment_id = due.payment_id returning j.payment_id
  )
  select coalesce(jsonb_agg(checked.payment_id), '[]'::jsonb) into v_refunds from checked;
  return jsonb_build_object('orders', v_orders, 'refunds', v_refunds);
end;
$$;

revoke execute on function public.razorpay_enabled(), public.reserve_razorpay_order(jsonb),
  public.request_razorpay_refund(uuid), public.claim_razorpay_order(uuid,uuid),
  public.bind_razorpay_order(uuid,text,text,bigint,text), public.expire_razorpay_order(uuid),
  public.claim_razorpay_refund(uuid), public.record_razorpay_refund(text,text,text,bigint,text),
  public.list_razorpay_reconciliation(), public.create_razorpay_checkout_ticket(uuid),
  public.resolve_razorpay_checkout_ticket(text) from public, anon, authenticated, service_role;
grant execute on function public.razorpay_enabled(), public.reserve_razorpay_order(jsonb),
  public.request_razorpay_refund(uuid) to authenticated;
grant execute on function public.claim_razorpay_order(uuid,uuid),
  public.bind_razorpay_order(uuid,text,text,bigint,text), public.expire_razorpay_order(uuid),
  public.claim_razorpay_refund(uuid), public.record_razorpay_refund(text,text,text,bigint,text),
  public.list_razorpay_reconciliation(), public.create_razorpay_checkout_ticket(uuid),
  public.resolve_razorpay_checkout_ticket(text) to service_role;


-- 20261201000800_bakery_shop_operations.sql
create table public.suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  phone text not null default '' check (length(phone) <= 40),
  note text not null default '' check (length(note) <= 400),
  active boolean not null default true
);
create unique index suppliers_name_idx on public.suppliers (lower(name));

create table public.inventory_purchases (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  request_payload jsonb not null,
  supplier_id uuid not null references public.suppliers,
  invoice_number text not null check (length(invoice_number) between 1 and 120),
  purchased_on date not null,
  total bigint not null check (total >= 0),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
create unique index purchases_supplier_invoice_idx
  on public.inventory_purchases (supplier_id, lower(invoice_number));
create index purchases_date_idx on public.inventory_purchases (purchased_on desc, created_at desc);

create table public.inventory_purchase_items (
  purchase_id uuid not null references public.inventory_purchases,
  line_number integer not null check (line_number between 1 and 100),
  product_id uuid not null references public.products,
  batch_id uuid not null unique references public.inventory_batches,
  quantity integer not null check (quantity between 1 and 100000),
  unit_cost integer not null check (unit_cost between 0 and 100000000),
  primary key (purchase_id, line_number)
);

alter table public.suppliers enable row level security;
alter table public.inventory_purchases enable row level security;
alter table public.inventory_purchase_items enable row level security;
revoke all on public.suppliers, public.inventory_purchases,
  public.inventory_purchase_items from public, anon, authenticated, service_role;

create function public.list_shop_suppliers()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce(
    (select jsonb_agg(to_jsonb(s) order by not s.active, lower(s.name), s.id) from public.suppliers s),
    '[]'::jsonb
  );
end;
$$;

create function public.save_shop_supplier(p_supplier jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(nullif(p_supplier ->> 'id', '')::uuid, gen_random_uuid());
begin
  perform bakery_private.require_admin();
  insert into public.suppliers (id, name, phone, note, active)
    values (v_id, trim(p_supplier ->> 'name'), trim(coalesce(p_supplier ->> 'phone', '')),
      trim(coalesce(p_supplier ->> 'note', '')), coalesce((p_supplier ->> 'active')::boolean, true))
    on conflict (id) do update set name = excluded.name, phone = excluded.phone,
      note = excluded.note, active = excluded.active;
  perform bakery_private.audit('supplier.saved', v_id);
  return v_id;
end;
$$;

create function public.receive_shop_purchase(p_request jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_request_id uuid;
  v_supplier_id uuid;
  v_date date;
  v_invoice text;
  v_rows jsonb;
  v_total bigint := 0;
  v_existing public.inventory_purchases;
  v_id uuid := gen_random_uuid();
  v_line record;
  v_batch_id uuid;
  v_locked integer;
begin
  if jsonb_typeof(p_request) is distinct from 'object' or octet_length(p_request::text) > 100000 then
    raise exception 'Enter a valid purchase.' using errcode = '22023';
  end if;
  v_request_id := (p_request ->> 'request_id')::uuid;
  v_supplier_id := (p_request ->> 'supplier_id')::uuid;
  v_date := (p_request ->> 'purchased_on')::date;
  v_invoice := trim(coalesce(p_request ->> 'invoice_number', ''));
  v_rows := p_request -> 'lines';
  if v_request_id is null then
    raise exception 'Purchase request ID is required.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:receipt:' || v_request_id, 0));
  select * into v_existing from public.inventory_purchases where request_id = v_request_id;
  if found then
    if v_existing.request_payload is distinct from p_request then
      raise exception 'Purchase retry does not match the saved request.' using errcode = '22023';
    end if;
    return v_existing.id;
  end if;
  if v_date is null or not isfinite(v_date) or v_date > (now() at time zone 'Asia/Kolkata')::date
      or length(v_invoice) not between 1 and 120
      or jsonb_typeof(v_rows) is distinct from 'array' then
    raise exception 'Enter a supplier, invoice, purchase date and stock lines.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_rows) not between 1 and 100 then
    raise exception 'Enter 1 to 100 purchase lines.' using errcode = '22023';
  end if;
  perform 1 from public.suppliers where id = v_supplier_id and active for share;
  if not found then
    raise exception 'Choose an active supplier.' using errcode = '22023';
  end if;
  for v_line in select * from jsonb_to_recordset(v_rows)
      as x(product_id uuid, quantity integer, unit_cost integer, expires_on date)
  loop
    if v_line.product_id is null or v_line.quantity is null or v_line.unit_cost is null
        or v_line.quantity not between 1 and 100000
        or v_line.unit_cost not between 0 and 100000000
        or (v_line.expires_on is not null and (not isfinite(v_line.expires_on)
          or v_line.expires_on < v_date or v_line.expires_on > v_date + 36525)) then
      raise exception 'Check the product, quantity, cost and expiry on each purchase line.' using errcode = '22023';
    end if;
    v_total := v_total + v_line.unit_cost::bigint * v_line.quantity;
  end loop;

  -- Checkout and stock adjustments lock these product rows before touching batches.
  perform p.id from public.products p
  where p.id in (select (value ->> 'product_id')::uuid from jsonb_array_elements(v_rows))
  order by p.id for update;
  get diagnostics v_locked = row_count;
  if v_locked <> (
    select count(distinct (value ->> 'product_id')::uuid) from jsonb_array_elements(v_rows)
  ) then
    raise exception 'One of the purchased products is unavailable.' using errcode = '22023';
  end if;

  insert into public.inventory_purchases
    (id, request_id, request_payload, supplier_id, invoice_number, purchased_on, total, created_by)
  values (v_id, v_request_id, p_request, v_supplier_id, v_invoice, v_date, v_total, v_actor);
  for v_line in
    select ordinality as line_number, (value ->> 'product_id')::uuid as product_id,
      (value ->> 'quantity')::integer as quantity, (value ->> 'unit_cost')::integer as unit_cost,
      (value ->> 'expires_on')::date::timestamp at time zone 'UTC' as expires_at
    from jsonb_array_elements(v_rows) with ordinality
  loop
    insert into public.inventory_batches (product_id, quantity, expires_at)
    values (v_line.product_id, v_line.quantity, v_line.expires_at)
    returning id into v_batch_id;
    insert into public.inventory_purchase_items
      (purchase_id, line_number, product_id, batch_id, quantity, unit_cost)
    values (v_id, v_line.line_number, v_line.product_id, v_batch_id, v_line.quantity, v_line.unit_cost);
    insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (v_batch_id, v_line.product_id, v_actor, v_line.quantity, 'adjustment', 'Purchase ' || v_invoice);
  end loop;
  perform bakery_private.audit('purchase.received', v_id, jsonb_build_object('total', v_total, 'supplier_id', v_supplier_id));
  return v_id;
end;
$$;

create function public.list_shop_purchases()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce(
    (select jsonb_agg(to_jsonb(x) order by x.purchased_on desc, x.created_at desc, x.id)
    from (
      select p.id, p.invoice_number, p.purchased_on, p.total, p.created_at, s.name as supplier,
        (select jsonb_agg(jsonb_build_object('product', pr.name, 'quantity', i.quantity,
          'unit_cost', i.unit_cost, 'expires_on', ((b.expires_at at time zone 'UTC')::date))
          order by i.line_number)
          from public.inventory_purchase_items i
          join public.products pr on pr.id = i.product_id
          join public.inventory_batches b on b.id = i.batch_id
          where i.purchase_id = p.id) as lines
      from public.inventory_purchases p join public.suppliers s on s.id = p.supplier_id
      order by p.purchased_on desc, p.created_at desc, p.id limit 100
    ) x), '[]'::jsonb
  );
end;
$$;

create function public.import_shop_products(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_row record;
  v_category uuid;
  v_count integer := 0;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_rows) is distinct from 'array' or octet_length(p_rows::text) > 250000 then
    raise exception 'Invalid product import.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 200 then
    raise exception 'Import 1 to 200 products per file.' using errcode = '22023';
  end if;
  for v_row in select * from jsonb_to_recordset(p_rows)
      as x(name text, category text, barcode text, price integer, mrp integer, cost integer)
  loop
    v_count := v_count + 1;
    select id into v_category from public.categories where lower(trim(name)) = lower(trim(v_row.category));
    if v_category is null or trim(coalesce(v_row.name, '')) = ''
      or trim(coalesce(v_row.barcode, '')) !~ '^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$'
      or v_row.price is null or v_row.mrp is null or v_row.cost is null
      or v_row.price not between 1 and 100000000 or v_row.mrp not between v_row.price and 100000000
      or v_row.cost not between 0 and 100000000 then
      raise exception 'Product row % has an invalid category, product name, barcode or price.', v_count using errcode = '22023';
    end if;
    -- Create-only: CSV data never overwrites existing catalogue or stock.
    insert into public.products (name, category_id, barcode, price, mrp, cost, active)
    values (trim(v_row.name), v_category, trim(v_row.barcode), v_row.price, v_row.mrp, v_row.cost, false);
  end loop;
  perform bakery_private.audit('products.imported', null, jsonb_build_object('count', v_count));
  return v_count;
exception when unique_violation then
  raise exception 'Product row % repeats an existing or imported barcode.', v_count using errcode = '23505';
end;
$$;

create function public.get_storefront_settings()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'name', coalesce(value ->> 'name', ''), 'whatsapp', coalesce(value ->> 'whatsapp', ''),
    'address', coalesce(value ->> 'address', ''), 'hours', coalesce(value ->> 'hours', ''),
    'accepting_orders', coalesce((value ->> 'accepting_orders')::boolean, true),
    'expiry_alert_days', coalesce((value ->> 'expiry_alert_days')::integer, 7)
  )
  from (select (select value from public.store_settings where key = 'storefront') as value) config;
$$;

create function public.save_storefront_settings(p_settings jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_name text := trim(coalesce(p_settings ->> 'name', ''));
  v_phone text := trim(coalesce(p_settings ->> 'whatsapp', ''));
  v_address text := trim(coalesce(p_settings ->> 'address', ''));
  v_hours text := trim(coalesce(p_settings ->> 'hours', ''));
  v_expiry_days integer;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_settings) is distinct from 'object' or length(v_name) > 120
      or (v_phone <> '' and v_phone !~ '^[1-9][0-9]{6,14}$')
      or length(v_address) > 400 or length(v_hours) > 300
      or jsonb_typeof(p_settings -> 'accepting_orders') is distinct from 'boolean' then
    raise exception 'Check the storefront settings and enter an international WhatsApp number using digits.' using errcode = '22023';
  end if;
  if p_settings ? 'expiry_alert_days' then
    if jsonb_typeof(p_settings -> 'expiry_alert_days') <> 'number'
        or (p_settings ->> 'expiry_alert_days') !~ '^([1-9]|[1-8][0-9]|90)$' then
      raise exception 'Choose an expiry alert window from 1 to 90 days.' using errcode = '22023';
    end if;
    v_expiry_days := (p_settings ->> 'expiry_alert_days')::integer;
  else
    v_expiry_days := (public.get_storefront_settings() ->> 'expiry_alert_days')::integer;
  end if;
  insert into public.store_settings (key, value)
  values ('storefront', jsonb_build_object('name', v_name, 'whatsapp', v_phone,
    'address', v_address, 'hours', v_hours, 'accepting_orders', p_settings -> 'accepting_orders',
    'expiry_alert_days', v_expiry_days))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('storefront.settings_saved', null);
end;
$$;

create function bakery_private.require_storefront_open()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.fulfillment <> 'counter'
      and public.get_storefront_settings() -> 'accepting_orders' = 'false'::jsonb then
    raise exception 'The bakery is temporarily closed for online orders.' using errcode = '22023';
  end if;
  return new;
end;
$$;

create trigger require_storefront_open before insert on public.orders
  for each row execute function bakery_private.require_storefront_open();

revoke execute on function public.list_shop_suppliers(), public.save_shop_supplier(jsonb),
  public.receive_shop_purchase(jsonb), public.list_shop_purchases(), public.import_shop_products(jsonb),
  public.get_storefront_settings(), public.save_storefront_settings(jsonb),
  bakery_private.require_storefront_open()
from public, anon, authenticated, service_role;
grant execute on function public.get_storefront_settings() to anon, authenticated;
grant execute on function public.list_shop_suppliers(), public.save_shop_supplier(jsonb),
  public.receive_shop_purchase(jsonb), public.list_shop_purchases(), public.import_shop_products(jsonb),
  public.save_storefront_settings(jsonb) to authenticated;


-- 20261201000810_bakery_reconciliation.sql
create table public.cash_movements (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  business_date date not null,
  direction text not null check (direction in ('in', 'out')),
  amount bigint not null check (amount between 1 and 10000000000),
  reason text not null check (length(reason) between 1 and 240),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
create index cash_movements_day_idx on public.cash_movements (business_date, created_at desc);

create table public.cash_closings (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  business_date date not null,
  version integer not null check (version > 0),
  opening_cash bigint not null check (opening_cash between 0 and 10000000000),
  counted_cash bigint not null check (counted_cash between 0 and 10000000000),
  expected_cash bigint not null,
  variance bigint generated always as (counted_cash - expected_cash) stored,
  figures jsonb not null check (jsonb_typeof(figures) = 'object'),
  note text not null check (length(note) <= 400),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  unique (business_date, version)
);

alter table public.cash_movements enable row level security;
alter table public.cash_closings enable row level security;
revoke all on public.cash_movements, public.cash_closings from public, anon, authenticated, service_role;

create index payments_collection_date_idx on public.payments (paid_at) where paid_at is not null;
create index refunds_recorded_date_idx on public.refunds (recorded_at);

create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '' as $$
  with bounds as (
    select p_day::timestamp at time zone 'Asia/Kolkata' as starts_at,
      (p_day + 1)::timestamp at time zone 'Asia/Kolkata' as ends_at
  ), collected as (
    select coalesce(sum(p.amount) filter (where p.method = 'cash' and o.fulfillment = 'counter'), 0) as counter_cash,
      coalesce(sum(p.amount) filter (where p.method = 'cash' and o.fulfillment <> 'counter'), 0) as order_cash,
      coalesce(sum(p.amount) filter (where p.method = 'upi'), 0) as upi,
      coalesce(sum(p.amount) filter (where p.method = 'card'), 0) as card
    from public.payments p join public.orders o on o.id = p.order_id cross join bounds b
    where p.paid_at >= b.starts_at and p.paid_at < b.ends_at
  ), refunded as (
    select coalesce(sum(r.amount) filter (where p.method = 'cash'), 0) as cash_refunds
    from public.refunds r join public.payments p on p.id = r.payment_id cross join bounds b
    where r.recorded_at >= b.starts_at and r.recorded_at < b.ends_at
  ), moved as (
    select coalesce(sum(amount) filter (where direction = 'in'), 0) as cash_in,
      coalesce(sum(amount) filter (where direction = 'out'), 0) as cash_out
    from public.cash_movements where business_date = p_day
  )
  select to_jsonb(collected) || to_jsonb(refunded) || to_jsonb(moved)
  from collected cross join refunded cross join moved;
$$;

create function public.get_shop_cash_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_day is null or not isfinite(p_day) or p_day > (now() at time zone 'Asia/Kolkata')::date then
    raise exception 'Choose today or an earlier business date.' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'day', p_day, 'figures', bakery_private.cash_figures(p_day),
    'closings', coalesce((select jsonb_agg(to_jsonb(c) - 'request_id' - 'created_by' order by c.version desc)
      from (select * from public.cash_closings where business_date = p_day order by version desc limit 30) c), '[]'::jsonb),
    'movements', coalesce((select jsonb_agg(to_jsonb(m) - 'request_id' - 'created_by' order by m.created_at desc, m.id)
      from (select * from public.cash_movements where business_date = p_day order by created_at desc, id limit 100) m), '[]'::jsonb)
  );
end;
$$;

create function public.record_shop_cash_movement(
  p_request_id uuid, p_day date, p_direction text, p_amount bigint, p_reason text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reason text := trim(coalesce(p_reason, ''));
  v_previous public.cash_movements;
  v_id uuid;
begin
  if p_request_id is null then
    raise exception 'Cash movement request ID is required.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:cash-movement:' || p_request_id, 0));
  select * into v_previous from public.cash_movements where request_id = p_request_id;
  if found then
    if (v_previous.business_date, v_previous.direction, v_previous.amount, v_previous.reason)
        is distinct from (p_day, p_direction, p_amount, v_reason) then
      raise exception 'Cash movement retry does not match the saved request.' using errcode = '22023';
    end if;
    return v_previous.id;
  end if;
  if p_day is null or not isfinite(p_day) or p_day > (now() at time zone 'Asia/Kolkata')::date
    or p_direction is null or p_direction not in ('in', 'out') or p_amount is null or p_amount <= 0
    or length(v_reason) not between 1 and 240 then
    raise exception 'Enter a direction, cash amount and reason.' using errcode = '22023';
  end if;
  insert into public.cash_movements (request_id, business_date, direction, amount, reason, created_by)
    values (p_request_id, p_day, p_direction, p_amount, v_reason, v_actor) returning id into v_id;
  perform bakery_private.audit('cash.movement', v_id, jsonb_build_object('day', p_day, 'direction', p_direction, 'amount', p_amount));
  return v_id;
end;
$$;

create function public.close_shop_cash_day(
  p_request_id uuid, p_day date, p_opening bigint, p_counted bigint, p_note text,
  p_previous uuid default null, p_expected bigint default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_latest public.cash_closings;
  v_existing public.cash_closings;
  v_figures jsonb;
  v_expected bigint;
  v_note text := trim(coalesce(p_note, ''));
  v_id uuid;
begin
  if p_request_id is null or p_day is null or not isfinite(p_day)
      or p_day > (now() at time zone 'Asia/Kolkata')::date
      or p_opening is null or p_opening not between 0 and 10000000000
      or p_counted is null or p_counted not between 0 and 10000000000 or length(v_note) > 400 then
    raise exception 'Enter the opening float and counted cash.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:cash-closing-request:' || p_request_id, 0));
  select * into v_existing from public.cash_closings where request_id = p_request_id;
  if found then
    if (v_existing.business_date, v_existing.opening_cash, v_existing.counted_cash, v_existing.note)
        is distinct from (p_day, p_opening, p_counted, v_note)
      or (p_expected is not null and p_expected is distinct from v_existing.expected_cash) then
      raise exception 'Cash close retry does not match the saved request.' using errcode = '22023';
    end if;
    return v_existing.id;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:cash-day:' || p_day, 0));
  select * into v_latest from public.cash_closings where business_date = p_day order by version desc limit 1;
  if p_previous is distinct from v_latest.id then
    raise exception 'The closing changed. Reload the cash day before saving.' using errcode = '40001';
  end if;
  v_figures := bakery_private.cash_figures(p_day);
  v_expected := p_opening + (v_figures ->> 'counter_cash')::bigint + (v_figures ->> 'order_cash')::bigint
    - (v_figures ->> 'cash_refunds')::bigint + (v_figures ->> 'cash_in')::bigint - (v_figures ->> 'cash_out')::bigint;
  if p_expected is not null and p_expected is distinct from v_expected then
    raise exception 'Cash activity changed. Reload the cash day before saving.' using errcode = '40001';
  end if;
  if v_note = '' and (v_expected <> p_counted or v_latest.id is not null) then
    raise exception 'Add a reason for a variance or correction.' using errcode = '22023';
  end if;
  insert into public.cash_closings
    (request_id, business_date, version, opening_cash, counted_cash, expected_cash, figures, note, created_by)
  values (p_request_id, p_day, coalesce(v_latest.version, 0) + 1, p_opening, p_counted,
    v_expected, v_figures, v_note, v_actor) returning id into v_id;
  perform bakery_private.audit('cash.closed', v_id,
    jsonb_build_object('day', p_day, 'expected', v_expected, 'counted', p_counted));
  return v_id;
end;
$$;

alter table public.deliveries add column actual_cost integer check (actual_cost between 0 and 100000000);

create function public.record_delivery_cost(p_order_id uuid, p_cost integer)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_cost is null or p_cost not between 0 and 100000000 then
    raise exception 'Enter a delivery cost in paise.' using errcode = '22023';
  end if;
  update public.deliveries set actual_cost = p_cost, updated_at = now() where order_id = p_order_id;
  if not found then
    raise exception 'No delivery is linked to this order.' using errcode = '22023';
  end if;
  perform bakery_private.audit('delivery.cost_recorded', p_order_id, jsonb_build_object('cost', p_cost));
end;
$$;

create function public.get_delivery_cost(p_order_id uuid)
returns integer language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (select actual_cost from public.deliveries where order_id = p_order_id);
end;
$$;

create function public.get_shop_delivery_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to - p_from > 90 then
    raise exception 'Select a reporting range of up to 91 days.' using errcode = '22023';
  end if;
  return (
    with delivered as (
      select o.id, case when o.status = 'refunded' then 0 else o.delivery end as fee,
        s.at as completed_at, d.actual_cost
      from public.order_status_history s join public.orders o on o.id = s.order_id
      join public.deliveries d on d.order_id = o.id
      where s.status = 'delivered' and o.status in ('delivered', 'refunded')
        and s.at >= p_from::timestamp at time zone 'Asia/Kolkata'
        and s.at < (p_to + 1)::timestamp at time zone 'Asia/Kolkata'
    )
    select jsonb_build_object(
      'count', count(*), 'priced_count', count(actual_cost),
      'fees', coalesce(sum(fee), 0), 'actual_costs', coalesce(sum(actual_cost), 0),
      'contribution', coalesce(sum(fee - actual_cost), 0),
      'rows', coalesce(jsonb_agg(jsonb_build_object(
        'order_id', id, 'completed_at', completed_at, 'fee', fee, 'actual_cost', actual_cost)
        order by completed_at desc, id), '[]'::jsonb))
    from delivered
  );
end;
$$;

create index order_history_delivered_time_idx on public.order_status_history (at, order_id)
  where status = 'delivered';

revoke execute on function bakery_private.cash_figures(date), public.get_shop_cash_day(date),
  public.record_shop_cash_movement(uuid, date, text, bigint, text),
  public.close_shop_cash_day(uuid, date, bigint, bigint, text, uuid, bigint),
  public.record_delivery_cost(uuid, integer), public.get_delivery_cost(uuid),
  public.get_shop_delivery_report(date, date)
from public, anon, authenticated, service_role;

grant execute on function public.get_shop_cash_day(date),
  public.record_shop_cash_movement(uuid, date, text, bigint, text),
  public.close_shop_cash_day(uuid, date, bigint, bigint, text, uuid, bigint),
  public.record_delivery_cost(uuid, integer), public.get_delivery_cost(uuid),
  public.get_shop_delivery_report(date, date)
to authenticated;


-- 20261201000900_bakery_notifications.sql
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

-- Sample catalogue for local development. Replace products, prices and areas before going live.
insert into public.categories (id, name, image) values
  ('10000000-0000-0000-0000-000000000001', 'Bread & buns', 'assets/images/bread.webp'),
  ('10000000-0000-0000-0000-000000000002', 'Biscuits & cookies', 'assets/images/cookies.webp'),
  ('10000000-0000-0000-0000-000000000003', 'Khari & toast', 'assets/images/khari.webp'),
  ('10000000-0000-0000-0000-000000000004', 'Cakes & pastries', 'assets/images/cake.webp'),
  ('10000000-0000-0000-0000-000000000005', 'Namkeen', 'assets/images/namkeen.webp'),
  ('10000000-0000-0000-0000-000000000006', 'Chocolates', 'assets/images/chocolate.webp'),
  ('10000000-0000-0000-0000-000000000007', 'Cold drinks', 'assets/images/drinks.webp'),
  ('10000000-0000-0000-0000-000000000008', 'Packaged snacks', 'assets/images/toast.webp'),
  ('10000000-0000-0000-0000-000000000009', 'Celebration essentials', 'assets/images/celebration.webp'),
  ('10000000-0000-0000-0000-000000000010', 'Combos & offers', 'assets/images/combos.webp')
on conflict (id) do nothing;

insert into public.delivery_zones (id, name, minimum, fee, areas, preorder_only) values
  ('30000000-0000-0000-0000-000000000001', 'Zone A · 0–1 km', 19900, 3000, 'Udhna Teen Rasta, Udhna Gam', false),
  ('30000000-0000-0000-0000-000000000002', 'Zone B · 1–2 km', 29900, 4500, 'Bamroli Road, Pandesara', false),
  ('30000000-0000-0000-0000-000000000003', 'Zone C · Bulk preorder', 49900, 6000, 'Bhestan, Althan', true)
on conflict (id) do nothing;

insert into public.products (
  id, category_id, name, price, mrp, cost, low_stock, description, brand, size,
  image, ingredients, allergens, vegetarian, featured
) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001',
   'Fresh milk bread', 4500, 5000, 3000, 8,
   'A soft golden loaf for morning toast and everyday sandwiches.', 'House Bakery', '400 g',
   'assets/images/bread.webp', 'Wheat flour, milk, sugar, yeast, salt', 'Wheat, milk', true, true),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002',
   'Jeera butter cookies', 9500, 11000, 5500, 6,
   'Crisp, buttery cookies with a pinch of roasted cumin.', 'House Bakery', '200 g',
   'assets/images/cookies.webp', 'Wheat flour, butter, sugar, cumin', 'Wheat, milk', true, true),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000003',
   'Classic butter khari', 8500, 9900, 5000, 6,
   'Flaky puff pastry twists made for dunking in a hot cup of chai.', 'House Bakery', '200 g',
   'assets/images/khari.webp', 'Wheat flour, butter, salt', 'Wheat, milk', true, true),
  ('20000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-000000000004',
   'Chocolate truffle cake', 49900, 54900, 31000, 3,
   'Eggless chocolate sponge layered with rich chocolate ganache.', 'House Bakery', '500 g',
   'assets/images/cake.webp', 'Wheat flour, cream, cocoa, chocolate, sugar', 'Wheat, milk, soy', true, true),
  ('20000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000005',
   'Surti masala chevdo', 10500, 11500, 6200, 5,
   'A crunchy Surti-style mix with mild spices and roasted peanuts.', 'House Bakery', '250 g',
   'assets/images/namkeen.webp', 'Rice flakes, gram flour, peanuts, spices', 'Peanuts', true, false),
  ('20000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000006',
   'Almond dark chocolate', 12000, 13000, 7700, 5,
   'Roasted almond pieces in a smooth, dark chocolate bar.', 'House Bakery', '80 g',
   'assets/images/chocolate.webp', 'Cocoa, sugar, almonds', 'Almonds, milk, soy', true, false),
  ('20000000-0000-0000-0000-000000000007', '10000000-0000-0000-0000-000000000007',
   'Lime soda', 3500, 3500, 2600, 10,
   'A chilled, sparkling lime drink to have with your snacks.', 'Bakery Select', '300 ml',
   'assets/images/drinks.webp', 'Carbonated water, sugar, lime flavour', '', true, false),
  ('20000000-0000-0000-0000-000000000008', '10000000-0000-0000-0000-000000000010',
   'Family chai-time box', 28900, 33000, 18000, 4,
   'A pre-packed assortment of khari, cumin cookies and savoury chevdo for evening chai.',
   'House Bakery', '3 packs',
   'assets/images/combos.webp', '', 'Wheat, milk, peanuts', true, true),
  ('20000000-0000-0000-0000-000000000009', '10000000-0000-0000-0000-000000000001',
   'Soft pav buns', 4000, 4500, 2600, 6,
   'Pillowy pav buns for bhaji, vada pav or a swipe of butter.', 'House Bakery', '6 pieces',
   'assets/images/buns.webp', 'Wheat flour, yeast, milk, sugar, salt', 'Wheat, milk', true, false),
  ('20000000-0000-0000-0000-000000000010', '10000000-0000-0000-0000-000000000004',
   'Black forest pastry', 8500, 9500, 4900, 4,
   'Chocolate sponge and whipped cream finished with a cherry.', 'House Bakery', '1 piece',
   'assets/images/pastry.webp', 'Wheat flour, cream, cocoa, cherry, sugar', 'Wheat, milk', true, false),
  ('20000000-0000-0000-0000-000000000011', '10000000-0000-0000-0000-000000000008',
   'Cardamom tea rusk', 7500, 8000, 4200, 5,
   'Twice-baked crisp toast with fragrant cardamom.', 'Bakery Select', '250 g',
   'assets/images/toast.webp', 'Wheat flour, milk, sugar, cardamom', 'Wheat, milk', true, false),
  ('20000000-0000-0000-0000-000000000012', '10000000-0000-0000-0000-000000000009',
   'Birthday candle set', 6900, 7900, 3300, 5,
   'Colourful birthday candles to add to a celebration cake.', 'Bakery Select', '12 pieces',
   'assets/images/celebration.webp', '', '', true, false)
on conflict (id) do nothing;

with fixture(suffix, quantity, shelf_days) as (
  values ('000000000001', 32, 3), ('000000000002', 45, 40), ('000000000003', 50, 14),
    ('000000000004', 8, 3), ('000000000005', 17, 21), ('000000000006', 20, 90),
    ('000000000007', 28, 60), ('000000000008', 9, 10), ('000000000009', 24, 2),
    ('000000000010', 7, 2), ('000000000011', 15, 45), ('000000000012', 12, null)
), inserted as (
  insert into public.inventory_batches (id, product_id, quantity, expires_at)
  select ('40000000-0000-0000-0000-' || suffix)::uuid,
    ('20000000-0000-0000-0000-' || suffix)::uuid, quantity,
    date_trunc('day', now(), 'Asia/Kolkata') + make_interval(days => shelf_days)
  from fixture on conflict (id) do nothing
  returning id, product_id, quantity
)
insert into public.inventory_movements (batch_id, product_id, delta, kind, reason)
select id, product_id, quantity, 'adjustment', 'Sample opening stock' from inserted;

insert into public.coupons (code, minimum, amount)
values ('CHAITIME', 25000, 2500) on conflict (code) do nothing;

insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000100', 'bakery_schema', '{"-- Amounts are integral paise. Calendar and delivery timestamps are timezone-aware.
create schema bakery_private","revoke all on schema bakery_private from public, anon, authenticated","create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  name text not null default '''' check (length(name) <= 120),
  created_at timestamptz not null default now()
)","create table public.roles (
  user_id uuid not null references auth.users on delete cascade,
  role text not null check (role in (''admin'')),
  primary key (user_id, role)
)","create table public.customers (
  user_id uuid primary key references auth.users on delete cascade,
  marketing_opt_in boolean not null default false,
  birthday_reminders_opt_in boolean not null default false,
  updated_at timestamptz not null default now()
)","create table public.categories (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  image text not null default '''' check (length(image) <= 2048)
)","create unique index categories_name_idx on public.categories (lower(trim(name)))","create table public.products (
  id uuid primary key default gen_random_uuid(),
  category_id uuid not null references public.categories,
  name text not null check (length(trim(name)) between 1 and 140),
  price integer not null check (price between 1 and 100000000),
  mrp integer not null check (mrp between price and 100000000),
  cost integer not null default 0 check (cost between 0 and 100000000),
  low_stock integer not null default 5 check (low_stock between 0 and 999999),
  description text not null default '''' check (length(description) <= 4000),
  brand text not null default '''' check (length(brand) <= 120),
  size text not null default '''' check (length(size) <= 120),
  image text not null default '''' check (length(image) <= 2048),
  ingredients text not null default '''' check (length(ingredients) <= 2000),
  allergens text not null default '''' check (length(allergens) <= 1000),
  barcode text not null default '''' check (length(barcode) <= 80),
  vegetarian boolean not null default true,
  active boolean not null default true,
  featured boolean not null default false
)","create index products_category_idx on public.products (category_id)","create unique index products_barcode_idx on public.products (barcode) where barcode <> ''''","create table public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products,
  name text not null check (length(trim(name)) between 1 and 120),
  price integer not null check (price between 1 and 100000000),
  barcode text,
  active boolean not null default true,
  unique (product_id, name)
)","create table public.inventory_batches (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products,
  quantity integer not null check (quantity >= 0),
  expires_at timestamptz,
  created_at timestamptz not null default now()
)","create index inventory_open_batches_idx
  on public.inventory_batches (product_id, expires_at, created_at, id) where quantity > 0","create table public.delivery_zones (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  minimum integer not null default 0 check (minimum between 0 and 100000000),
  fee integer not null default 0 check (fee between 0 and 100000000),
  areas text not null check (length(trim(areas)) between 1 and 1000),
  active boolean not null default true,
  preorder_only boolean not null default false,
  free_delivery_threshold integer check (free_delivery_threshold between 0 and 100000000),
  unique (name)
)","create table public.customer_addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  label text not null check (length(trim(label)) between 1 and 80),
  line text not null check (length(trim(line)) between 8 and 500),
  phone text not null check (phone ~ ''^[0-9+() -]{10,20}$''),
  zone_id uuid not null references public.delivery_zones,
  created_at timestamptz not null default now()
)","create index customer_addresses_user_idx on public.customer_addresses (user_id)","create table public.societies (
  id uuid primary key default gen_random_uuid(),
  zone_id uuid not null references public.delivery_zones,
  name text not null,
  active boolean not null default true,
  unique (zone_id, name)
)","create table public.delivery_slots (
  id uuid primary key default gen_random_uuid(),
  zone_id uuid not null references public.delivery_zones,
  society_id uuid references public.societies,
  starts_at timestamptz not null,
  ends_at timestamptz not null check (ends_at > starts_at),
  capacity integer not null check (capacity > 0),
  active boolean not null default true
)","create index delivery_slots_zone_idx on public.delivery_slots (zone_id, starts_at)","create table public.coupons (
  code text primary key check (code ~ ''^[A-Z0-9_-]{2,32}$''),
  minimum integer not null default 0 check (minimum >= 0),
  amount integer not null check (amount > 0),
  active boolean not null default true,
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  check (ends_at is null or ends_at > starts_at)
)","create table public.carts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users on delete cascade,
  updated_at timestamptz not null default now()
)","create table public.cart_items (
  cart_id uuid not null references public.carts on delete cascade,
  product_id uuid not null references public.products,
  quantity integer not null check (quantity between 1 and 99),
  primary key (cart_id, product_id)
)","create table public.orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users on delete set null,
  created_by uuid references auth.users on delete set null,
  request_id text not null check (length(request_id) between 1 and 120),
  request_payload jsonb not null check (jsonb_typeof(request_payload) = ''object''),
  fulfillment text not null check (fulfillment in (''pickup'', ''delivery'', ''society'', ''counter'')),
  status text not null check (status in (
    ''placed'', ''awaiting_confirmation'', ''confirmed'', ''preparing'', ''packed'',
    ''ready_for_pickup'', ''out_for_delivery'', ''delivered'', ''cancelled'', ''refunded''
  )),
  payment text not null check (payment in (''cash'', ''upi'', ''card'')),
  paid boolean not null default false,
  subtotal bigint not null check (subtotal > 0),
  delivery integer not null default 0 check (delivery >= 0),
  discount bigint not null default 0 check (discount between 0 and subtotal),
  total bigint generated always as (subtotal + delivery - discount) stored,
  customer text not null default '''',
  address text not null default '''',
  phone text not null default '''',
  instructions text not null default '''' check (length(instructions) <= 500),
  slot text not null default '''' check (length(slot) <= 120),
  delivery_slot_id uuid references public.delivery_slots,
  zone_id uuid references public.delivery_zones,
  address_id uuid references public.customer_addresses on delete set null,
  coupon_code text references public.coupons,
  rider text not null default '''',
  courier_reference text not null default '''',
  created_at timestamptz not null default now(),
  unique (created_by, request_id)
)","create index orders_user_created_idx on public.orders (user_id, created_at desc)","create index orders_created_idx on public.orders (created_at desc)","create index orders_status_idx on public.orders (status, created_at desc)","create table public.order_items (
  order_id uuid not null references public.orders,
  product_id uuid not null references public.products,
  name text not null,
  quantity integer not null check (quantity between 1 and 99),
  unit_price integer not null check (unit_price > 0),
  unit_cost integer not null check (unit_cost >= 0),
  primary key (order_id, product_id)
)","create table public.order_status_history (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders,
  status text not null,
  updated_by uuid references auth.users on delete set null,
  at timestamptz not null default now()
)","create index order_status_history_order_idx on public.order_status_history (order_id, id)","create table public.inventory_movements (
  id bigint generated always as identity primary key,
  batch_id uuid not null references public.inventory_batches,
  product_id uuid not null references public.products,
  order_id uuid references public.orders,
  actor_id uuid references auth.users on delete set null,
  delta integer not null check (delta <> 0),
  kind text not null check (kind in (''adjustment'', ''sale'', ''restore'')),
  reason text not null check (length(trim(reason)) between 1 and 200),
  created_at timestamptz not null default now()
)","create index inventory_movements_product_idx
  on public.inventory_movements (product_id, created_at desc)","create index inventory_movements_order_idx
  on public.inventory_movements (order_id, id) where order_id is not null","create table public.payments (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references public.orders,
  provider text not null check (provider in (''manual'', ''razorpay'')),
  method text not null check (method in (''cash'', ''upi'', ''card'')),
  status text not null check (status in (''pending'', ''paid'', ''refunded'')),
  amount bigint not null check (amount >= 0),
  currency text not null default ''INR'' check (currency = ''INR''),
  provider_order_id text unique,
  provider_payment_id text unique,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  check (provider <> ''manual'' or (provider_order_id is null and provider_payment_id is null))
)","create table public.refunds (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null unique references public.payments,
  recorded_by uuid references auth.users on delete set null,
  amount bigint not null check (amount >= 0),
  provider_reference text unique,
  recorded_at timestamptz not null default now()
)","create table public.deliveries (
  order_id uuid primary key references public.orders,
  provider text not null default ''manual'',
  rider text not null default '''',
  courier_reference text not null default '''',
  contact text not null default '''',
  proof_path text,
  status text not null default ''pending''
    check (status in (''pending'', ''assigned'', ''out_for_delivery'', ''delivered'', ''cancelled'')),
  updated_at timestamptz not null default now()
)","create table public.coupon_redemptions (
  order_id uuid primary key references public.orders,
  coupon_code text not null references public.coupons,
  user_id uuid references auth.users on delete set null,
  discount bigint not null check (discount > 0),
  created_at timestamptz not null default now()
)","create index coupon_redemptions_coupon_idx on public.coupon_redemptions (coupon_code, created_at)","create table public.combos (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null unique references public.products,
  active boolean not null default false
)","create table public.combo_items (
  combo_id uuid not null references public.combos on delete cascade,
  product_id uuid not null references public.products,
  quantity integer not null check (quantity between 1 and 99),
  primary key (combo_id, product_id)
)","create table public.loyalty_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  order_id uuid references public.orders,
  points integer not null check (points <> 0),
  created_at timestamptz not null default now()
)","create index loyalty_transactions_user_idx on public.loyalty_transactions (user_id, created_at)","create table public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  address_id uuid references public.customer_addresses on delete set null,
  schedule jsonb not null,
  items jsonb not null,
  active boolean not null default false
)","create index subscriptions_user_idx on public.subscriptions (user_id)","create table public.bulk_order_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users on delete set null,
  message text not null check (length(trim(message)) between 8 and 2000),
  status text not null default ''pending'' check (status in (''pending'', ''in_progress'', ''closed'')),
  created_at timestamptz not null default now()
)","create index bulk_order_requests_user_idx on public.bulk_order_requests (user_id, created_at)","create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  title text not null,
  body text not null,
  read_at timestamptz,
  created_at timestamptz not null default now()
)","create index notifications_user_idx on public.notifications (user_id, created_at desc)","create table public.audit_logs (
  id bigint generated always as identity primary key,
  actor_id uuid references auth.users on delete set null,
  action text not null,
  entity_id uuid,
  details jsonb not null default ''{}''::jsonb,
  created_at timestamptz not null default now()
)","create index audit_logs_entity_idx on public.audit_logs (entity_id, created_at desc)","create table public.store_settings (
  key text primary key,
  value jsonb not null
)","insert into public.store_settings (key, value) values
  (''offline_billing'', ''true''),
  (''coupons'', ''false''),
  (''razorpay'', ''false''),
  (''society_delivery'', ''false''),
  (''loyalty'', ''false''),
  (''recurring_orders'', ''false''),
  (''notifications'', ''false''),
  (''marketing'', ''false'')","create function bakery_private.create_profile()
returns trigger language plpgsql security definer set search_path = '''' as $$
begin
  insert into public.profiles (id, name)
  values (new.id, left(trim(coalesce(new.raw_user_meta_data ->> ''name'', '''')), 120));
  insert into public.customers (user_id) values (new.id);
  return new;
end;
$$","create trigger bakery_create_profile
after insert on auth.users
for each row execute function bakery_private.create_profile()","-- Backfill accounts already present when this migration is applied.
insert into public.profiles (id, name)
select id, left(trim(coalesce(raw_user_meta_data ->> ''name'', '''')), 120) from auth.users
on conflict (id) do nothing","insert into public.customers (user_id)
select id from auth.users on conflict (user_id) do nothing","create function public.is_admin()
returns boolean language sql stable security definer set search_path = '''' as $$
  select exists (
    select 1 from public.roles where user_id = (select auth.uid()) and role = ''admin''
  );
$$","revoke execute on function public.is_admin() from public, anon, authenticated","grant execute on function public.is_admin() to anon, authenticated","create function bakery_private.require_admin()
returns uuid language plpgsql stable set search_path = '''' as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception ''Staff access is required.'' using errcode = ''42501'';
  end if;
  return auth.uid();
end;
$$","create function bakery_private.flag(p_key text)
returns boolean language sql stable set search_path = '''' as $$
  select coalesce((select value = ''true''::jsonb from public.store_settings where key = p_key), false);
$$","do $$
declare
  v_table text;
begin
  -- Supabase applies default grants to new public tables. Remove them explicitly.
  foreach v_table in array array[
    ''profiles'', ''roles'', ''customers'', ''customer_addresses'', ''categories'',
    ''products'', ''product_variants'', ''inventory_batches'', ''inventory_movements'',
    ''carts'', ''cart_items'', ''orders'', ''order_items'', ''order_status_history'',
    ''payments'', ''refunds'', ''delivery_zones'', ''delivery_slots'', ''deliveries'',
    ''societies'', ''coupons'', ''coupon_redemptions'', ''combos'', ''combo_items'',
    ''loyalty_transactions'', ''subscriptions'', ''bulk_order_requests'',
    ''notifications'', ''audit_logs'', ''store_settings''
  ] loop
    execute format(''alter table public.%I enable row level security'', v_table);
    execute format(''revoke all on table public.%I from public, anon, authenticated'', v_table);
  end loop;

  if exists (select 1 from pg_publication where pubname = ''supabase_realtime'') then
    alter publication supabase_realtime add table public.orders;
  end if;
end;
$$","grant select on public.categories, public.delivery_zones to anon, authenticated","grant select, update (name) on public.profiles to authenticated","grant select, update (marketing_opt_in, birthday_reminders_opt_in) on public.customers to authenticated","grant select on public.roles, public.orders to authenticated","grant select, insert, update, delete on public.customer_addresses to authenticated","create policy categories_read on public.categories for select to anon, authenticated using (true)","create policy delivery_zones_read on public.delivery_zones for select to anon, authenticated
  using (active or (select public.is_admin()))","create policy profile_read on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.is_admin()))","create policy profile_update on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()))","create policy customer_read on public.customers for select to authenticated
  using (user_id = (select auth.uid()))","create policy customer_update on public.customers for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()))","create policy role_read on public.roles for select to authenticated
  using (user_id = (select auth.uid()))","create policy addresses_owner on public.customer_addresses for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()))","create policy orders_read on public.orders for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()))","insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  ''product-images'', ''product-images'', true, 5242880,
  array[''image/jpeg'', ''image/png'', ''image/webp'', ''image/avif'']
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types","create policy product_images_staff_select on storage.objects for select to authenticated
  using (bucket_id = ''product-images'' and (select public.is_admin()))","create policy product_images_staff_insert on storage.objects for insert to authenticated
  with check (bucket_id = ''product-images'' and (select public.is_admin()))","create policy product_images_staff_update on storage.objects for update to authenticated
  using (bucket_id = ''product-images'' and (select public.is_admin()))
  with check (bucket_id = ''product-images'' and (select public.is_admin()))","create policy product_images_staff_delete on storage.objects for delete to authenticated
  using (bucket_id = ''product-images'' and (select public.is_admin()))"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000200', 'bakery_orders', '{"create function bakery_private.available_quantity(p_product_id uuid)
returns bigint language sql stable set search_path = '''' as $$
  select coalesce(sum(quantity), 0)
  from public.inventory_batches
  where product_id = p_product_id and quantity > 0
    and (expires_at is null or expires_at > now());
$$","create function bakery_private.audit(p_action text, p_id uuid, p_details jsonb default ''{}'')
returns void language sql set search_path = '''' as $$
  insert into public.audit_logs (actor_id, action, entity_id, details)
  values (auth.uid(), p_action, p_id, p_details);
$$","create function public.list_products(p_include_inactive boolean default false)
returns jsonb language sql stable security definer set search_path = '''' as $$
  with access as (select public.is_admin() as admin)
  select coalesce(jsonb_agg(
    (to_jsonb(p) - ''cost'') || jsonb_build_object(
      ''stock'', stock.quantity,
      ''expires_at'', stock.earliest_expiry,
      ''cost'', case when a.admin then p.cost else 0 end
    ) order by p.featured desc, p.name, p.id
  ), ''[]''::jsonb)
  from public.products p cross join access a
  cross join lateral (
    select
      coalesce(sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()), 0) as quantity,
      min(b.expires_at) filter (where a.admin or b.expires_at > now()) as earliest_expiry
    from public.inventory_batches b
    where b.product_id = p.id and b.quantity > 0
  ) stock
  where p.active or (p_include_inactive and a.admin);
$$","create function bakery_private.match_area(p_address text, p_areas text)
returns integer language sql immutable set search_path = '''' as $$
  with candidates as (
    select trim(regexp_replace(lower(trim(area)), ''[^[:alnum:]]+'', '' '', ''g'')) as area
    from regexp_split_to_table(p_areas, '','') as area
  )
  select coalesce(max(length(area)), 0)
  from candidates
  where length(area) >= 3
    and strpos(
      '' '' || trim(regexp_replace(lower(trim(p_address)), ''[^[:alnum:]]+'', '' '', ''g'')) || '' '',
      '' '' || area || '' ''
    ) > 0;
$$","create function bakery_private.order_data(p_order public.orders, p_show_cost boolean)
returns jsonb language sql stable set search_path = '''' as $$
  select jsonb_build_object(
    ''id'', p_order.id, ''created_at'', p_order.created_at, ''fulfillment'', p_order.fulfillment,
    ''status'', p_order.status, ''customer'', p_order.customer, ''address'', p_order.address,
    ''phone'', p_order.phone, ''instructions'', p_order.instructions, ''slot'', p_order.slot,
    ''rider'', p_order.rider, ''courier_reference'', p_order.courier_reference,
    ''payment'', p_order.payment, ''paid'', p_order.paid,
    ''quote'', jsonb_build_object(
      ''subtotal'', p_order.subtotal, ''delivery'', p_order.delivery, ''discount'', p_order.discount
    ),
    ''lines'', coalesce((
      select jsonb_agg(jsonb_build_object(
        ''product_id'', line.product_id, ''name'', line.name, ''quantity'', line.quantity,
        ''unit_price'', line.unit_price, ''unit_cost'', case when p_show_cost then line.unit_cost else 0 end
      ) order by line.name, line.product_id)
      from public.order_items line where line.order_id = p_order.id
    ), ''[]''::jsonb),
    ''history'', coalesce((
      select jsonb_agg(jsonb_build_object(''status'', h.status, ''at'', h.at) order by h.id)
      from public.order_status_history h where h.order_id = p_order.id
    ), ''[]''::jsonb)
  );
$$","create function public.list_orders(p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null then
    raise exception ''Sign in to view orders.'' using errcode = ''42501'';
  end if;
  if p_all then
    perform bakery_private.require_admin();
  end if;
  return coalesce((
    select jsonb_agg(bakery_private.order_data(o, p_all) order by o.created_at desc, o.id)
    from public.orders o where p_all or o.user_id = v_user
  ), ''[]''::jsonb);
end;
$$","create function bakery_private.validate_order(p_request jsonb, p_lock boolean)
returns jsonb language plpgsql set search_path = '''' as $$
declare
  v_fulfillment text := coalesce(p_request ->> ''fulfillment'', '''');
  v_payment text := coalesce(p_request ->> ''payment'', ''cash'');
  v_instructions text := trim(coalesce(p_request ->> ''instructions'', ''''));
  v_slot_label text := trim(coalesce(p_request ->> ''slot'', ''''));
  v_coupon_code text := upper(trim(coalesce(p_request ->> ''coupon'', '''')));
  v_address_id uuid;
  v_address text := '''';
  v_phone text := '''';
  v_zone_id uuid;
  v_zone public.delivery_zones;
  v_slot public.delivery_slots;
  v_match integer;
  v_item record;
  v_product public.products;
  v_lines jsonb := ''[]''::jsonb;
  v_quantity integer;
  v_subtotal bigint := 0;
  v_fee integer := 0;
  v_discount bigint := 0;
  v_coupon public.coupons;
  v_items_count integer;
begin
  if jsonb_typeof(p_request) is distinct from ''object''
    or octet_length(p_request::text) > 32000
    or jsonb_typeof(p_request -> ''items'') is distinct from ''object'' then
    raise exception ''Invalid basket.'' using errcode = ''22023'';
  end if;
  select count(*) into v_items_count from jsonb_object_keys(p_request -> ''items'');
  if v_items_count not between 1 and 50 then
    raise exception ''Add between 1 and 50 different items.'' using errcode = ''22023'';
  end if;
  if length(v_instructions) > 500 or length(v_slot_label) > 120 or length(v_coupon_code) > 32 then
    raise exception ''Checkout details are too long.'' using errcode = ''22023'';
  end if;
  if v_fulfillment not in (''pickup'', ''delivery'', ''society'', ''counter'') then
    raise exception ''Choose pickup or delivery.'' using errcode = ''22023'';
  end if;
  if v_fulfillment = ''counter'' then
    perform bakery_private.require_admin();
    if not bakery_private.flag(''offline_billing'') then
      raise exception ''Counter billing is currently unavailable.'' using errcode = ''22023'';
    end if;
    if v_payment not in (''cash'', ''upi'', ''card'') then
      raise exception ''Choose a valid counter payment method.'' using errcode = ''22023'';
    end if;
  elsif v_payment <> ''cash'' then
    raise exception ''Online payment is currently unavailable.'' using errcode = ''22023'';
  end if;
  if v_fulfillment = ''society'' and not bakery_private.flag(''society_delivery'') then
    raise exception ''Society delivery is currently unavailable.'' using errcode = ''22023'';
  end if;

  if v_fulfillment in (''delivery'', ''society'') then
    v_address_id := nullif(coalesce(nullif(p_request ->> ''address_id'', ''''), p_request #>> ''{address,id}''), '''')::uuid;
    if v_address_id is not null then
      if p_lock then
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = auth.uid()
        for share;
      else
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = auth.uid();
      end if;
      if not found then
        raise exception ''Saved address is unavailable.'' using errcode = ''22023'';
      end if;
    else
      v_address := trim(coalesce(p_request #>> ''{address,line}'', ''''));
      v_phone := trim(coalesce(p_request #>> ''{address,phone}'', ''''));
      v_zone_id := nullif(p_request #>> ''{address,zone_id}'', '''')::uuid;
    end if;
    if v_zone_id is null or length(v_address) not between 8 and 500
      or v_phone !~ ''^[0-9+() -]{10,20}$''
      or length(regexp_replace(v_phone, ''[^0-9]'', '''', ''g'')) not between 10 and 15 then
      raise exception ''Provide an address, delivery area and valid phone number.'' using errcode = ''22023'';
    end if;

    if p_lock then
      select * into v_zone from public.delivery_zones where id = v_zone_id for share;
    else
      select * into v_zone from public.delivery_zones where id = v_zone_id;
    end if;
    if v_zone.id is null or not v_zone.active
      or (v_zone.preorder_only and v_fulfillment <> ''society'') then
      raise exception ''Delivery is unavailable for this area.'' using errcode = ''22023'';
    end if;
    v_match := bakery_private.match_area(v_address, v_zone.areas);
    if v_match = 0 or exists (
      select 1 from public.delivery_zones other
      where other.active and other.id <> v_zone_id
        and bakery_private.match_area(v_address, other.areas) >= v_match
    ) then
      raise exception ''Include the correct listed locality in your delivery address.'' using errcode = ''22023'';
    end if;
    v_fee := v_zone.fee;

    if v_slot_label ~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'' or v_fulfillment = ''society'' then
      if v_slot_label !~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'' then
        raise exception ''Choose an available society delivery slot.'' using errcode = ''22023'';
      end if;
      if p_lock then
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid for update;
      else
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid;
      end if;
      if v_slot.id is null or not v_slot.active or v_slot.zone_id <> v_zone_id
        or v_slot.starts_at <= now()
        or (v_fulfillment = ''society'' and not exists (
          select 1 from public.societies s
          where s.id = v_slot.society_id and s.active and s.zone_id = v_zone_id
        ))
        or (v_fulfillment = ''delivery'' and v_slot.society_id is not null)
        or (
          select count(*) from public.orders
          where delivery_slot_id = v_slot.id and status not in (''cancelled'', ''refunded'')
        ) >= v_slot.capacity then
        raise exception ''This delivery slot is no longer available.'' using errcode = ''22023'';
      end if;
      v_slot_label := to_char(v_slot.starts_at at time zone ''Asia/Kolkata'', ''DD Mon, HH24:MI'')
        || ''–'' || to_char(v_slot.ends_at at time zone ''Asia/Kolkata'', ''HH24:MI'') || '' IST'';
    end if;
  else
    v_slot_label := '''';
  end if;

  -- Every stock-mutating path locks its product rows in UUID order before batch updates.
  for v_item in select key, value from jsonb_each(p_request -> ''items'') order by key loop
    if v_item.key !~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$''
      or jsonb_typeof(v_item.value) is distinct from ''number''
      or v_item.value::text !~ ''^[1-9][0-9]?$'' then
      raise exception ''Choose a quantity from 1 to 99 for each product.'' using errcode = ''22023'';
    end if;
    v_quantity := v_item.value::text::int;
    if p_lock then
      select * into v_product from public.products where id = v_item.key::uuid for update;
    else
      select * into v_product from public.products where id = v_item.key::uuid;
    end if;
    if v_product.id is null or not v_product.active then
      raise exception ''A product is no longer available.'' using errcode = ''22023'';
    end if;
    if bakery_private.available_quantity(v_product.id) < v_quantity then
      raise exception ''Insufficient stock for %.'', v_product.name using errcode = ''P0001'';
    end if;
    v_subtotal := v_subtotal + v_quantity::bigint * v_product.price;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      ''product_id'', v_product.id, ''name'', v_product.name, ''quantity'', v_quantity,
      ''unit_price'', v_product.price, ''unit_cost'', v_product.cost
    ));
  end loop;

  if v_zone_id is not null then
    if v_subtotal < v_zone.minimum then
      raise exception ''The basket is below the delivery minimum for this area.'' using errcode = ''22023'';
    end if;
    if v_zone.free_delivery_threshold is not null and v_subtotal >= v_zone.free_delivery_threshold then
      v_fee := 0;
    end if;
  end if;

  if v_coupon_code <> '''' then
    if not bakery_private.flag(''coupons'') or v_fulfillment = ''counter'' then
      raise exception ''Coupons are currently unavailable.'' using errcode = ''22023'';
    end if;
    if p_lock then
      select * into v_coupon from public.coupons where code = v_coupon_code for share;
    else
      select * into v_coupon from public.coupons where code = v_coupon_code;
    end if;
    if v_coupon.code is null or not v_coupon.active or now() < v_coupon.starts_at
      or (v_coupon.ends_at is not null and now() >= v_coupon.ends_at)
      or v_subtotal < v_coupon.minimum then
      raise exception ''This coupon is unavailable for the basket.'' using errcode = ''22023'';
    end if;
    v_discount := least(v_coupon.amount, v_subtotal);
  end if;

  return jsonb_build_object(
    ''quote'', jsonb_build_object(''subtotal'', v_subtotal, ''delivery'', v_fee, ''discount'', v_discount),
    ''lines'', v_lines, ''fulfillment'', v_fulfillment, ''payment'', v_payment, ''address'', v_address,
    ''phone'', v_phone, ''instructions'', v_instructions, ''slot'', v_slot_label,
    ''address_id'', v_address_id, ''zone_id'', v_zone_id, ''slot_id'', v_slot.id, ''coupon_code'', v_coupon.code
  );
exception
  when invalid_text_representation then
    raise exception ''An order detail is invalid.'' using errcode = ''22023'';
end;
$$","create function public.quote_order(p_request jsonb)
returns jsonb language sql security definer set search_path = '''' as $$
  select bakery_private.validate_order(p_request, false) -> ''quote'';
$$","create function bakery_private.consume_stock(
  p_product_id uuid, p_quantity integer, p_reason text, p_order uuid,
  p_expiry timestamptz default null
)
returns void language plpgsql set search_path = '''' as $$
declare
  v_batch public.inventory_batches;
  v_remaining integer := p_quantity;
  v_take integer;
begin
  for v_batch in
    select * from public.inventory_batches
    where product_id = p_product_id and quantity > 0 and (
      (p_expiry is not null and expires_at = p_expiry)
      or (p_expiry is null and (expires_at is null or expires_at > now()))
    ) order by expires_at asc nulls last, created_at, id
    for update
  loop
    v_take := least(v_remaining, v_batch.quantity);
    update public.inventory_batches set quantity = quantity - v_take where id = v_batch.id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (
      v_batch.id, p_product_id, p_order, auth.uid(), -v_take,
      case when p_order is null then ''adjustment'' else ''sale'' end, p_reason
    );
    v_remaining := v_remaining - v_take;
    exit when v_remaining = 0;
  end loop;
  if v_remaining <> 0 then
    raise exception ''Insufficient stock for %.'', (
      select name from public.products where id = p_product_id
    ) using errcode = ''P0001'';
  end if;
end;
$$","create function public.place_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := auth.uid();
  v_key text := trim(coalesce(p_request ->> ''request_id'', ''''));
  v_order public.orders;
  v_result jsonb;
  v_payload jsonb;
  v_line record;
  v_counter boolean;
begin
  if v_user is null then
    raise exception ''Sign in to place an order.'' using errcode = ''42501'';
  end if;
  if jsonb_typeof(p_request) is distinct from ''object'' or octet_length(p_request::text) > 32000
    or length(v_key) not between 1 and 120 then
    raise exception ''A valid request ID is required.'' using errcode = ''22023'';
  end if;
  v_payload := jsonb_strip_nulls(jsonb_build_object(
    ''items'', p_request -> ''items'', ''fulfillment'', p_request ->> ''fulfillment'',
    ''payment'', coalesce(p_request ->> ''payment'', ''cash''),
    ''instructions'', trim(coalesce(p_request ->> ''instructions'', '''')),
    ''slot'', trim(coalesce(p_request ->> ''slot'', '''')),
    ''coupon'', upper(trim(coalesce(p_request ->> ''coupon'', ''''))),
    ''address_id'', p_request ->> ''address_id'', ''address'', p_request -> ''address''
  ));
  -- Serialize retries without locking the rest of a customer''s purchases.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || '':'' || v_key, 0));
  select * into v_order from public.orders where created_by = v_user and request_id = v_key;
  if found then
    if v_order.request_payload <> v_payload then
      raise exception ''This request ID has already been used for a different basket.'' using errcode = ''22023'';
    end if;
    if v_order.fulfillment = ''counter'' then
      perform bakery_private.require_admin();
    end if;
    return bakery_private.order_data(v_order, v_order.fulfillment = ''counter'');
  end if;

  if (p_request ->> ''fulfillment'') in (''pickup'', ''delivery'', ''society'') then
    perform pg_advisory_xact_lock(hashtextextended(''customer-order:'' || v_user::text, 1));
    if (
      select count(*) from public.orders
      where user_id = v_user and created_at >= now() - interval ''10 minutes''
    ) >= 5 then
      raise exception ''Too many orders recently. Please wait before placing another order.''
        using errcode = ''P0001'';
    end if;
  end if;

  v_result := bakery_private.validate_order(p_request, true);
  v_counter := v_result ->> ''fulfillment'' = ''counter'';
  insert into public.orders (
    user_id, created_by, request_id, request_payload, fulfillment, status, payment, paid,
    subtotal, delivery, discount, customer, address, phone, instructions,
    slot, delivery_slot_id, zone_id, address_id, coupon_code
  ) values (
    case when v_counter then null else v_user end, v_user, v_key, v_payload, v_result ->> ''fulfillment'',
    case when v_counter then ''delivered'' else ''placed'' end, v_result ->> ''payment'', v_counter,
    (v_result #>> ''{quote,subtotal}'')::bigint, (v_result #>> ''{quote,delivery}'')::int,
    (v_result #>> ''{quote,discount}'')::bigint,
    case when v_counter then ''Counter sale'' else (
      select coalesce(nullif(p.name, ''''), u.email, '''')
      from auth.users u left join public.profiles p on p.id = u.id where u.id = v_user
    ) end,
    v_result ->> ''address'', v_result ->> ''phone'', v_result ->> ''instructions'', v_result ->> ''slot'',
    (v_result ->> ''slot_id'')::uuid, (v_result ->> ''zone_id'')::uuid, (v_result ->> ''address_id'')::uuid,
    v_result ->> ''coupon_code''
  ) returning * into v_order;

  for v_line in select * from jsonb_to_recordset(v_result -> ''lines'')
    as line(product_id uuid, name text, quantity int, unit_price int, unit_cost int)
  loop
    perform bakery_private.consume_stock(v_line.product_id, v_line.quantity, ''Order stock'', v_order.id);
    insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
    values (v_order.id, v_line.product_id, v_line.name, v_line.quantity, v_line.unit_price, v_line.unit_cost);
  end loop;
  insert into public.order_status_history (order_id, status, updated_by)
  values (v_order.id, v_order.status, v_user);
  insert into public.payments (order_id, provider, method, status, amount, paid_at)
  values (
    v_order.id, ''manual'', v_order.payment, case when v_counter then ''paid'' else ''pending'' end,
    v_order.total, case when v_counter then now() end
  );
  if v_order.fulfillment in (''delivery'', ''society'') then
    insert into public.deliveries (order_id, contact) values (v_order.id, v_order.phone);
  end if;
  if v_order.coupon_code is not null then
    insert into public.coupon_redemptions (order_id, coupon_code, user_id, discount)
    values (v_order.id, v_order.coupon_code, v_user, v_order.discount);
  end if;
  perform bakery_private.audit(''order.created'', v_order.id, jsonb_build_object(''fulfillment'', v_order.fulfillment));
  return bakery_private.order_data(v_order, v_counter);
end;
$$","revoke execute on function public.list_products(boolean), public.list_orders(boolean),
  public.quote_order(jsonb), public.place_order(jsonb) from public, anon, authenticated","grant execute on function public.list_products(boolean), public.quote_order(jsonb) to anon, authenticated","grant execute on function public.list_orders(boolean), public.place_order(jsonb) to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000300', 'bakery_operations', '{"create function public.save_category(p_category jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_category ->> ''id'', '''')::uuid, gen_random_uuid());
  insert into public.categories (id, name, image)
  values (v_id, trim(p_category ->> ''name''), coalesce(p_category ->> ''image'', ''''))
  on conflict (id) do update set name = excluded.name, image = excluded.image;
  perform bakery_private.audit(''category.saved'', v_id);
end;
$$","create function public.save_product(p_product jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_product ->> ''id'', '''')::uuid, gen_random_uuid());
  insert into public.products (
    id, category_id, name, price, mrp, cost, low_stock, description, brand, size,
    image, ingredients, allergens, barcode, vegetarian, active, featured
  ) values (
    v_id, (p_product ->> ''category_id'')::uuid, trim(p_product ->> ''name''),
    (p_product ->> ''price'')::integer, (p_product ->> ''mrp'')::integer,
    coalesce((p_product ->> ''cost'')::integer, 0),
    coalesce((p_product ->> ''low_stock'')::integer, 5),
    coalesce(p_product ->> ''description'', ''''), coalesce(p_product ->> ''brand'', ''''),
    coalesce(p_product ->> ''size'', ''''), coalesce(p_product ->> ''image'', ''''),
    coalesce(p_product ->> ''ingredients'', ''''), coalesce(p_product ->> ''allergens'', ''''),
    trim(coalesce(p_product ->> ''barcode'', '''')), coalesce((p_product ->> ''vegetarian'')::boolean, true),
    coalesce((p_product ->> ''active'')::boolean, true),
    coalesce((p_product ->> ''featured'')::boolean, false)
  )
  on conflict (id) do update set
    category_id = excluded.category_id, name = excluded.name, price = excluded.price,
    mrp = excluded.mrp, cost = excluded.cost, low_stock = excluded.low_stock,
    description = excluded.description, brand = excluded.brand, size = excluded.size,
    image = excluded.image, ingredients = excluded.ingredients, allergens = excluded.allergens,
    barcode = excluded.barcode, vegetarian = excluded.vegetarian, active = excluded.active,
    featured = excluded.featured;
  perform bakery_private.audit(''product.saved'', v_id);
end;
$$","create function public.adjust_stock(
  p_product_id uuid, p_delta integer, p_reason text, p_expires_at timestamptz default null
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_batch_id uuid;
begin
  if p_delta is null or p_delta = 0 or p_delta not between -1000000 and 1000000
    or length(trim(coalesce(p_reason, ''''))) not between 1 and 200 then
    raise exception ''Enter a non-zero stock adjustment and a reason.'' using errcode = ''22023'';
  end if;
  perform 1 from public.products where id = p_product_id for update;
  if not found then
    raise exception ''Product is unavailable.'' using errcode = ''22023'';
  end if;

  if p_delta > 0 then
    insert into public.inventory_batches (product_id, quantity, expires_at)
    values (p_product_id, p_delta, p_expires_at) returning id into v_batch_id;
    insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (v_batch_id, p_product_id, v_actor, p_delta, ''adjustment'', trim(p_reason));
  else
    perform bakery_private.consume_stock(p_product_id, -p_delta, trim(p_reason), null, p_expires_at);
  end if;
  perform bakery_private.audit(''inventory.adjusted'', p_product_id, jsonb_build_object(
    ''delta'', p_delta, ''reason'', trim(p_reason), ''expires_at'', p_expires_at
  ));
end;
$$","create function public.save_zone(p_zone jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid;
  v_areas text := trim(p_zone ->> ''areas'');
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_zone ->> ''id'', '''')::uuid, gen_random_uuid());
  if not exists (
    select 1 from regexp_split_to_table(v_areas, '','') area
    where bakery_private.match_area(area, area) >= 3
  ) then
    raise exception ''Enter comma-separated service localities.'' using errcode = ''22023'';
  end if;
  insert into public.delivery_zones (
    id, name, minimum, fee, areas, active, preorder_only, free_delivery_threshold
  ) values (
    v_id, trim(p_zone ->> ''name''), (p_zone ->> ''minimum'')::int, (p_zone ->> ''fee'')::int, v_areas,
    coalesce((p_zone ->> ''active'')::bool, true),
    coalesce((p_zone ->> ''preorder_only'')::bool, false),
    (p_zone ->> ''free_delivery_threshold'')::int
  )
  on conflict (id) do update set
    name = excluded.name, minimum = excluded.minimum, fee = excluded.fee,
    areas = excluded.areas, active = excluded.active, preorder_only = excluded.preorder_only,
    free_delivery_threshold = case when p_zone ? ''free_delivery_threshold''
      then excluded.free_delivery_threshold else delivery_zones.free_delivery_threshold end;

  perform bakery_private.audit(''zone.saved'', v_id);
end;
$$","create function bakery_private.restore_order_stock(p_order_id uuid)
returns void language plpgsql set search_path = '''' as $$
declare
  v_sale public.inventory_movements;
begin
  perform 1
  from public.products p join public.order_items line on line.product_id = p.id
  where line.order_id = p_order_id
  order by p.id for update of p;

  for v_sale in
    select * from public.inventory_movements
    where order_id = p_order_id and kind = ''sale''
    order by product_id, id
  loop
    update public.inventory_batches set quantity = quantity - v_sale.delta where id = v_sale.batch_id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (v_sale.batch_id, v_sale.product_id, p_order_id, auth.uid(), -v_sale.delta, ''restore'', ''Order cancelled'');
  end loop;
end;
$$","create function public.update_order(p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_order public.orders;
  v_payment public.payments;
  v_allowed text[];
begin
  select * into v_order from public.orders where id = p_id for update;
  if not found then
    raise exception ''Order is unavailable.'' using errcode = ''22023'';
  end if;
  if p_status = v_order.status then
    return;
  end if;
  v_allowed := case v_order.status
    when ''placed'' then array[''confirmed'', ''cancelled'']
    when ''awaiting_confirmation'' then array[''confirmed'', ''cancelled'']
    when ''confirmed'' then array[''preparing'', ''cancelled'']
    when ''preparing'' then array[''packed'', ''cancelled'']
    when ''packed'' then case when v_order.fulfillment = ''pickup''
      then array[''ready_for_pickup'', ''cancelled''] else array[''out_for_delivery'', ''cancelled''] end
    when ''ready_for_pickup'' then array[''delivered'', ''cancelled'']
    when ''out_for_delivery'' then array[''delivered'', ''cancelled'']
    when ''delivered'' then case when v_order.paid then array[''refunded''] else array[]::text[] end
    when ''cancelled'' then case when v_order.paid then array[''refunded''] else array[]::text[] end
    else array[]::text[]
  end;
  if p_status is null or not (p_status = any(v_allowed)) then
    raise exception ''This order status change is unavailable.'' using errcode = ''22023'';
  end if;
  if p_status = ''cancelled'' then
    perform bakery_private.restore_order_stock(p_id);
  end if;
  if p_status = ''refunded'' then
    select * into v_payment from public.payments where order_id = p_id for update;
    if v_payment.status <> ''paid'' or v_payment.provider <> ''manual'' then
      raise exception ''Only collected manual payments can be marked refunded here.'' using errcode = ''22023'';
    end if;
    insert into public.refunds (payment_id, recorded_by, amount)
    values (v_payment.id, v_actor, v_payment.amount);
    update public.payments set status = ''refunded'' where id = v_payment.id;
  end if;

  update public.orders set status = p_status, paid = paid and p_status <> ''refunded'' where id = p_id;
  insert into public.order_status_history (order_id, status, updated_by) values (p_id, p_status, v_actor);
  if p_status in (''out_for_delivery'', ''delivered'', ''cancelled'') then
    update public.deliveries set status = p_status, updated_at = now() where order_id = p_id;
  end if;
  perform bakery_private.audit(''order.status_changed'', p_id, jsonb_build_object(
    ''from'', v_order.status, ''to'', p_status
  ));
end;
$$","create function public.mark_paid(p_id uuid)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_order public.orders;
begin
  perform bakery_private.require_admin();
  select * into v_order from public.orders where id = p_id for update;
  if not found or v_order.status in (''cancelled'', ''refunded'') then
    raise exception ''Order cannot be marked paid.'' using errcode = ''22023'';
  end if;
  if v_order.paid then
    return;
  end if;
  update public.payments set status = ''paid'', paid_at = now()
    where order_id = p_id and provider = ''manual'' and status = ''pending'';
  if not found then
    raise exception ''Only manual payments can be marked paid here.'' using errcode = ''22023'';
  end if;
  update public.orders set paid = true where id = p_id;
  perform bakery_private.audit(''payment.collected'', p_id);
end;
$$","create function public.assign_delivery(p_id uuid, p_rider text, p_reference text)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_order public.orders;
  v_rider text := trim(coalesce(p_rider, ''''));
  v_reference text := trim(coalesce(p_reference, ''''));
begin
  perform bakery_private.require_admin();
  if length(v_rider) > 120 or length(v_reference) > 200 or (v_rider = '''' and v_reference = '''') then
    raise exception ''Enter a delivery rider or booking reference.'' using errcode = ''22023'';
  end if;
  select * into v_order from public.orders where id = p_id for update;
  if not found or v_order.fulfillment not in (''delivery'', ''society'')
    or v_order.status in (''cancelled'', ''delivered'', ''refunded'') then
    raise exception ''Order is unavailable for dispatch.'' using errcode = ''22023'';
  end if;
  update public.deliveries set rider = v_rider, courier_reference = v_reference,
    status = case when status = ''pending'' then ''assigned'' else status end, updated_at = now()
    where order_id = p_id;
  update public.orders set rider = v_rider, courier_reference = v_reference where id = p_id;
  perform bakery_private.audit(''delivery.assigned'', p_id);
end;
$$","revoke execute on function public.save_category(jsonb), public.save_product(jsonb),
  public.adjust_stock(uuid, integer, text, timestamptz), public.save_zone(jsonb),
  public.update_order(uuid, text), public.mark_paid(uuid), public.assign_delivery(uuid, text, text)
  from public, anon, authenticated","grant execute on function public.save_category(jsonb), public.save_product(jsonb),
  public.adjust_stock(uuid, integer, text, timestamptz), public.save_zone(jsonb),
  public.update_order(uuid, text), public.mark_paid(uuid), public.assign_delivery(uuid, text, text)
  to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000400', 'bakery_payment_capture', '{"-- Server-only capture receiver. The store flag stays disabled until a payment
-- order creator and checkout UI are configured.
create table public.payment_webhook_events (
  event_id text primary key,
  order_id uuid not null references public.orders,
  provider_order_id text not null,
  provider_payment_id text not null,
  amount bigint not null check (amount > 0),
  currency text not null check (currency = ''INR''),
  received_at timestamptz not null default now()
)","alter table public.payment_webhook_events enable row level security","revoke all on public.payment_webhook_events from public, anon, authenticated","create function public.confirm_razorpay_capture(
  p_event_id text, p_provider_order_id text, p_provider_payment_id text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_event public.payment_webhook_events;
  v_order public.orders;
  v_payment public.payments;
  v_order_id uuid;
begin
  if not bakery_private.flag(''razorpay'') then
    raise exception ''Online payments are not configured.'' using errcode = ''55000'';
  end if;
  if coalesce(p_event_id, '''') !~ ''^[A-Za-z0-9_-]{1,120}$''
    or coalesce(p_provider_order_id, '''') !~ ''^order_[A-Za-z0-9]{1,80}$''
    or coalesce(p_provider_payment_id, '''') !~ ''^pay_[A-Za-z0-9]{1,80}$''
    or coalesce(p_amount, 0) <= 0 or p_currency is distinct from ''INR'' then
    raise exception ''Invalid gateway capture details.'' using errcode = ''22023'';
  end if;

  -- Order before payment matches the lock order used by staff operations.
  select order_id into v_order_id from public.payments
    where provider = ''razorpay'' and provider_order_id = p_provider_order_id;
  if not found then
    raise exception ''Gateway order is not registered.'' using errcode = ''P0001'';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments
    where order_id = v_order_id and provider = ''razorpay'' and provider_order_id = p_provider_order_id
    for update;
  if not found or v_payment.amount <> p_amount or v_order.total <> p_amount
    or v_payment.currency <> p_currency then
    raise exception ''Gateway capture does not match the order total.'' using errcode = ''22023'';
  end if;

  insert into public.payment_webhook_events (
    event_id, order_id, provider_order_id, provider_payment_id, amount, currency
  ) values (p_event_id, v_order_id, p_provider_order_id, p_provider_payment_id, p_amount, p_currency)
  on conflict (event_id) do nothing;
  if not found then
    select * into v_event from public.payment_webhook_events where event_id = p_event_id;
    if v_event.provider_order_id is distinct from p_provider_order_id
      or v_event.provider_payment_id is distinct from p_provider_payment_id
      or v_event.amount is distinct from p_amount or v_event.currency is distinct from p_currency then
      raise exception ''Gateway event has already been used for a different capture.'' using errcode = ''22023'';
    end if;
    return;
  end if;

  if v_payment.status = ''paid'' and v_payment.provider_payment_id = p_provider_payment_id then
    return;
  end if;
  if v_payment.status <> ''pending'' or v_order.status in (''cancelled'', ''refunded'') then
    raise exception ''Order is unavailable for capture.'' using errcode = ''22023'';
  end if;

  update public.payments set status = ''paid'', paid_at = now(), provider_payment_id = p_provider_payment_id
    where id = v_payment.id;
  update public.orders set paid = true where id = v_order_id;
  perform bakery_private.audit(''payment.gateway_captured'', v_order_id);
end;
$$","revoke execute on function public.confirm_razorpay_capture(text, text, text, bigint, text)
  from public, anon, authenticated","grant execute on function public.confirm_razorpay_capture(text, text, text, bigint, text)
  to service_role"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000500', 'bakery_inventory_history', '{"create function public.list_inventory_movements(p_product_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      ''delta'', recent.delta,
      ''kind'', recent.kind,
      ''reason'', recent.reason,
      ''created_at'', recent.created_at,
      ''expires_at'', batch.expires_at,
      ''order_id'', recent.order_id
    ) order by recent.created_at desc, recent.id desc)
    from (
      select id, batch_id, delta, kind, reason, created_at, order_id
      from public.inventory_movements
      where product_id = p_product_id
      order by created_at desc, id desc
      limit 100
    ) recent
    left join public.inventory_batches batch on batch.id = recent.batch_id
  ), ''[]''::jsonb);
end;
$$","revoke execute on function public.list_inventory_movements(uuid) from public, anon, authenticated, service_role","grant execute on function public.list_inventory_movements(uuid) to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000600', 'growth_schema', '{"insert into public.store_settings (key, value) values
  (''combos'', ''false''), (''referrals'', ''false''), (''bulk_orders'', ''false''),
  (''loyalty_paise_per_point'', ''1000''), (''referral_bonus_points'', ''50'')
on conflict (key) do nothing","alter table public.coupons
  add column global_limit integer check (global_limit > 0),
  add column per_user_limit integer check (per_user_limit > 0)","alter table public.coupon_redemptions add column released_at timestamptz","update public.coupon_redemptions r set released_at = o.created_at
from public.orders o where o.id = r.order_id and o.status in (''cancelled'', ''refunded'')","create index coupon_active_redemptions_idx
  on public.coupon_redemptions (coupon_code, user_id) where released_at is null","create index orders_live_slot_idx
  on public.orders (delivery_slot_id)
  where delivery_slot_id is not null and status not in (''cancelled'', ''refunded'')","create index combo_items_component_idx on public.combo_items (product_id)","alter table public.loyalty_transactions add column kind text not null default ''manual''
  check (kind in (''manual'', ''order_earn'', ''order_reversal'', ''referral_earn'', ''referral_reversal''))","create unique index loyalty_order_event_idx
  on public.loyalty_transactions (user_id, order_id, kind) where kind <> ''manual''","create table public.referral_codes (
  user_id uuid primary key references auth.users on delete cascade,
  code text not null unique check (code ~ ''^[A-Z0-9]{12}$'')
)","create table public.referrals (
  referred_id uuid primary key references auth.users on delete cascade,
  referrer_id uuid not null references auth.users on delete cascade,
  awarded_order_id uuid unique references public.orders,
  created_at timestamptz not null default now(),
  check (referred_id <> referrer_id)
)","create index referrals_referrer_idx on public.referrals (referrer_id)","alter table public.referral_codes enable row level security","alter table public.referrals enable row level security","revoke all on public.referral_codes, public.referrals from public, anon, authenticated","alter table public.subscriptions
  add column next_on date,
  add column last_order_id uuid references public.orders,
  add column approved boolean not null default false,
  add column updated_at timestamptz not null default now()","create index subscriptions_due_idx on public.subscriptions (next_on) where active and approved","alter table public.bulk_order_requests
  add column kind text not null default ''bulk'' check (kind in (''bulk'', ''office'', ''celebration'')),
  add column contact text not null default '''' check (length(contact) <= 20),
  add column needed_on date,
  add column staff_note text not null default '''' check (length(staff_note) <= 1000),
  add column updated_at timestamptz not null default now()","create function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''referrals'', ''recurring_orders'', ''bulk_orders''
  ]) as flag(key);
$$","revoke execute on function public.growth_flags() from public, anon, authenticated","grant execute on function public.growth_flags() to anon, authenticated","-- Checkout takes the shared recipe lock before reading component IDs.
-- Recipe changes take the exclusive lock before changing products or components.
create function bakery_private.growth_stock(p_items jsonb, p_combos boolean)
returns table(product_id uuid, quantity integer)
language sql stable set search_path = '''' as $$
  with selling as (
    select key::uuid as id, value::text::integer as quantity from jsonb_each(p_items)
  )
  select coalesce(i.product_id, s.id), sum(s.quantity * coalesce(i.quantity, 1))::integer
  from selling s
  left join public.combos c on c.product_id = s.id and c.active and p_combos
  left join public.combo_items i on i.combo_id = c.id
  group by coalesce(i.product_id, s.id)
  order by coalesce(i.product_id, s.id);
$$","create function bakery_private.combo_stock(p_combo_id uuid)
returns bigint language sql stable set search_path = '''' as $$
  select coalesce(min(
    case when p.active then bakery_private.available_quantity(p.id) / item.quantity else 0 end
  ), 0)
  from public.combo_items item join public.products p on p.id = item.product_id
  where item.combo_id = p_combo_id;
$$","create function bakery_private.combo_cost(p_combo_id uuid)
returns integer language sql stable set search_path = '''' as $$
  select coalesce(sum(p.cost::bigint * item.quantity), 0)::integer
  from public.combo_items item join public.products p on p.id = item.product_id
  where item.combo_id = p_combo_id;
$$","create or replace function public.list_products(p_include_inactive boolean default false)
returns jsonb language sql stable security definer set search_path = '''' as $$
  with access as (
    select public.is_admin() as admin, bakery_private.flag(''combos'') as combos_on
  )
  select coalesce(jsonb_agg(
    (to_jsonb(p) - ''cost'') || jsonb_build_object(
      ''active'', p.active,
      ''stock'', case when c.id is null then stock.quantity
        when c.active and a.combos_on then bakery_private.combo_stock(c.id) else 0 end,
      ''expires_at'', case when c.id is null then stock.earliest_expiry end,
      ''cost'', case when not a.admin then 0 when c.id is null then p.cost
        else bakery_private.combo_cost(c.id) end
    ) order by p.featured desc, p.name, p.id
  ), ''[]''::jsonb)
  from public.products p cross join access a
  left join public.combos c on c.product_id = p.id
  cross join lateral (
    select
      coalesce(sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()), 0) as quantity,
      min(b.expires_at) filter (where a.admin or b.expires_at > now()) as earliest_expiry
    from public.inventory_batches b
    where b.product_id = p.id and b.quantity > 0
  ) stock
  where (p.active and (c.id is null or (c.active and a.combos_on))) or (p_include_inactive and a.admin);
$$"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000610', 'growth_checkout', '{"create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '''' as $$
declare
  v_fulfillment text := coalesce(p_request ->> ''fulfillment'', '''');
  v_payment text := coalesce(p_request ->> ''payment'', ''cash'');
  v_instructions text := trim(coalesce(p_request ->> ''instructions'', ''''));
  v_slot_label text := trim(coalesce(p_request ->> ''slot'', ''''));
  v_coupon_code text := upper(trim(coalesce(p_request ->> ''coupon'', '''')));
  v_address_id uuid;
  v_address text := '''';
  v_phone text := '''';
  v_zone_id uuid;
  v_zone public.delivery_zones;
  v_slot public.delivery_slots;
  v_match integer;
  v_item record;
  v_product public.products;
  v_combo public.combos;
  v_cost integer;
  v_combos boolean;
  v_allocation record;
  v_stock jsonb := ''[]''::jsonb;
  v_lines jsonb := ''[]''::jsonb;
  v_quantity integer;
  v_subtotal bigint := 0;
  v_fee integer := 0;
  v_discount bigint := 0;
  v_coupon public.coupons;
  v_items_count integer;
begin
  if jsonb_typeof(p_request) is distinct from ''object''
    or octet_length(p_request::text) > 32000
    or jsonb_typeof(p_request -> ''items'') is distinct from ''object'' then
    raise exception ''Invalid basket.'' using errcode = ''22023'';
  end if;
  select count(*) into v_items_count from jsonb_object_keys(p_request -> ''items'');
  if v_items_count not between 1 and 50 then
    raise exception ''Add between 1 and 50 different items.'' using errcode = ''22023'';
  end if;
  if length(v_instructions) > 500 or length(v_slot_label) > 120 or length(v_coupon_code) > 32 then
    raise exception ''Checkout details are too long.'' using errcode = ''22023'';
  end if;
  if v_fulfillment not in (''pickup'', ''delivery'', ''society'', ''counter'') then
    raise exception ''Choose pickup or delivery.'' using errcode = ''22023'';
  end if;
  if v_fulfillment <> ''counter'' and exists (
    select 1 from public.store_settings
    where key = ''storefront'' and value -> ''accepting_orders'' = ''false''::jsonb
  ) then
    raise exception ''The bakery is currently pausing orders.'' using errcode = ''22023'';
  end if;
  if v_fulfillment = ''counter'' then
    perform bakery_private.require_admin();
    if not bakery_private.flag(''offline_billing'') then
      raise exception ''Counter billing is currently unavailable.'' using errcode = ''22023'';
    end if;
    if v_payment not in (''cash'', ''upi'', ''card'') then
      raise exception ''Choose a valid counter payment method.'' using errcode = ''22023'';
    end if;
  elsif v_payment <> ''cash'' then
    raise exception ''Online payment is currently unavailable.'' using errcode = ''22023'';
  end if;
  if v_fulfillment = ''society'' and not bakery_private.flag(''society_delivery'') then
    raise exception ''Society delivery is currently unavailable.'' using errcode = ''22023'';
  end if;

  if v_fulfillment in (''delivery'', ''society'') then
    v_address_id := nullif(coalesce(nullif(p_request ->> ''address_id'', ''''), p_request #>> ''{address,id}''), '''')::uuid;
    if v_address_id is not null then
      if p_lock then
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = p_customer_id
        for share;
      else
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = p_customer_id;
      end if;
      if not found then
        raise exception ''Saved address is unavailable.'' using errcode = ''22023'';
      end if;
    else
      v_address := trim(coalesce(p_request #>> ''{address,line}'', ''''));
      v_phone := trim(coalesce(p_request #>> ''{address,phone}'', ''''));
      v_zone_id := nullif(p_request #>> ''{address,zone_id}'', '''')::uuid;
    end if;
    if v_zone_id is null or length(v_address) not between 8 and 500
      or v_phone !~ ''^[0-9+() -]{10,20}$''
      or length(regexp_replace(v_phone, ''[^0-9]'', '''', ''g'')) not between 10 and 15 then
      raise exception ''Provide an address, delivery area and valid phone number.'' using errcode = ''22023'';
    end if;

    if p_lock then
      select * into v_zone from public.delivery_zones where id = v_zone_id for share;
    else
      select * into v_zone from public.delivery_zones where id = v_zone_id;
    end if;
    if v_zone.id is null or not v_zone.active
      or (v_zone.preorder_only and v_fulfillment <> ''society'') then
      raise exception ''Delivery is unavailable for this area.'' using errcode = ''22023'';
    end if;
    v_match := bakery_private.match_area(v_address, v_zone.areas);
    if v_match = 0 or exists (
      select 1 from public.delivery_zones other
      where other.active and other.id <> v_zone_id
        and bakery_private.match_area(v_address, other.areas) >= v_match
    ) then
      raise exception ''Include the correct listed locality in your delivery address.'' using errcode = ''22023'';
    end if;
    v_fee := v_zone.fee;

    if v_slot_label ~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'' or v_fulfillment = ''society'' then
      if v_slot_label !~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'' then
        raise exception ''Choose an available society delivery slot.'' using errcode = ''22023'';
      end if;
      if p_lock then
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid for update;
      else
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid;
      end if;
      if v_slot.id is null or not v_slot.active or v_slot.zone_id <> v_zone_id
        or v_slot.starts_at <= now()
        or (v_fulfillment = ''society'' and not exists (
          select 1 from public.societies s
          where s.id = v_slot.society_id and s.active and s.zone_id = v_zone_id
            and bakery_private.match_area(v_address, s.name) > 0
        ))
        or (v_fulfillment = ''delivery'' and v_slot.society_id is not null)
        or (
          select count(*) from public.orders
          where delivery_slot_id = v_slot.id and status not in (''cancelled'', ''refunded'')
        ) >= v_slot.capacity then
        raise exception ''This delivery slot is no longer available.'' using errcode = ''22023'';
      end if;
      v_slot_label := to_char(v_slot.starts_at at time zone ''Asia/Kolkata'', ''DD Mon, HH24:MI'')
        || ''–'' || to_char(v_slot.ends_at at time zone ''Asia/Kolkata'', ''HH24:MI'') || '' IST'';
      if v_slot.society_id is not null then
        select left(v_slot_label || '' · '' || name, 120) into v_slot_label
        from public.societies where id = v_slot.society_id;
      end if;
    end if;
  else
    v_slot_label := '''';
  end if;

  for v_item in select key, value from jsonb_each(p_request -> ''items'') loop
    if v_item.key !~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$''
      or jsonb_typeof(v_item.value) is distinct from ''number''
      or v_item.value::text !~ ''^[1-9][0-9]?$'' then
      raise exception ''Choose a quantity from 1 to 99 for each product.'' using errcode = ''22023'';
    end if;
  end loop;

  if p_lock then
    perform pg_advisory_xact_lock_shared(hashtextextended(''bakery-combo-recipes'', 0));
  end if;
  v_combos := bakery_private.flag(''combos'');

  -- Direct goods and components share the same ascending product locks.
  if p_lock then
    perform 1 from public.products p
    where p.id in (
      select key::uuid from jsonb_object_keys(p_request -> ''items'') keys(key)
      union select product_id from bakery_private.growth_stock(p_request -> ''items'', v_combos)
    ) order by p.id for update of p;
  end if;
  for v_item in select key, value from jsonb_each(p_request -> ''items'') order by key loop
    select * into v_product from public.products where id = v_item.key::uuid;
    if v_product.id is null or not v_product.active then
      raise exception ''A product is no longer available.'' using errcode = ''22023'';
    end if;
    select * into v_combo from public.combos where product_id = v_product.id;
    v_cost := v_product.cost;
    if v_combo.id is not null then
      if not v_combos or not v_combo.active
        or not exists (select 1 from public.combo_items where combo_id = v_combo.id) then
        raise exception ''This combo is currently unavailable.'' using errcode = ''22023'';
      end if;
      v_cost := bakery_private.combo_cost(v_combo.id);
    end if;
    v_quantity := v_item.value::text::int;
    v_subtotal := v_subtotal + v_quantity::bigint * v_product.price;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      ''product_id'', v_product.id, ''name'', v_product.name, ''quantity'', v_quantity,
      ''unit_price'', v_product.price, ''unit_cost'', v_cost
    ));
  end loop;

  for v_allocation in select * from bakery_private.growth_stock(p_request -> ''items'', v_combos) loop
    select * into v_product from public.products where id = v_allocation.product_id;
    if not v_product.active or bakery_private.available_quantity(v_product.id) < v_allocation.quantity then
      raise exception ''Insufficient stock for %.'', v_product.name using errcode = ''P0001'';
    end if;
    v_stock := v_stock || jsonb_build_array(jsonb_build_object(
      ''product_id'', v_allocation.product_id, ''quantity'', v_allocation.quantity
    ));
  end loop;

  if v_zone_id is not null then
    if v_subtotal < v_zone.minimum then
      raise exception ''The basket is below the delivery minimum for this area.'' using errcode = ''22023'';
    end if;
    if v_zone.free_delivery_threshold is not null and v_subtotal >= v_zone.free_delivery_threshold then
      v_fee := 0;
    end if;
  end if;

  if v_coupon_code <> '''' then
    if not bakery_private.flag(''coupons'') or v_fulfillment = ''counter'' then
      raise exception ''Coupons are currently unavailable.'' using errcode = ''22023'';
    end if;
    if p_lock then
      select * into v_coupon from public.coupons where code = v_coupon_code for update;
    else
      select * into v_coupon from public.coupons where code = v_coupon_code;
    end if;
    if v_coupon.code is null or not v_coupon.active or now() < v_coupon.starts_at
      or (v_coupon.ends_at is not null and now() >= v_coupon.ends_at)
      or v_subtotal < v_coupon.minimum then
      raise exception ''This coupon is unavailable for the basket.'' using errcode = ''22023'';
    end if;
    if v_coupon.per_user_limit is not null and p_customer_id is null then
      raise exception ''Sign in to apply this coupon.'' using errcode = ''42501'';
    end if;
    if (
      v_coupon.global_limit is not null and (
        select count(*) from public.coupon_redemptions
        where coupon_code = v_coupon_code and released_at is null
      ) >= v_coupon.global_limit
    ) or (
      v_coupon.per_user_limit is not null and (
        select count(*) from public.coupon_redemptions
        where coupon_code = v_coupon_code and user_id = p_customer_id and released_at is null
      ) >= v_coupon.per_user_limit
    ) then
      raise exception ''This coupon has reached its redemption limit.'' using errcode = ''22023'';
    end if;
    v_discount := least(v_coupon.amount, v_subtotal);
  end if;

  return jsonb_build_object(
    ''quote'', jsonb_build_object(''subtotal'', v_subtotal, ''delivery'', v_fee, ''discount'', v_discount),
    ''lines'', v_lines, ''stock'', v_stock, ''fulfillment'', v_fulfillment, ''payment'', v_payment, ''address'', v_address,
    ''phone'', v_phone, ''instructions'', v_instructions, ''slot'', v_slot_label,
    ''address_id'', v_address_id, ''zone_id'', v_zone_id, ''slot_id'', v_slot.id, ''coupon_code'', v_coupon.code
  );
exception
  when invalid_text_representation then
    raise exception ''An order detail is invalid.'' using errcode = ''22023'';
end;
$$","create or replace function bakery_private.validate_order(p_request jsonb, p_lock boolean)
returns jsonb language sql set search_path = '''' as $$
  select bakery_private.validate_growth_order(p_request, p_lock, auth.uid());
$$","create function bakery_private.place_growth_order(p_request jsonb, v_user uuid, p_recurring boolean)
returns jsonb language plpgsql set search_path = '''' as $$
declare
  v_key text := trim(coalesce(p_request ->> ''request_id'', ''''));
  v_order public.orders;
  v_result jsonb;
  v_payload jsonb;
  v_line record;
  v_allocation record;
  v_counter boolean;
begin
  if v_user is null then
    raise exception ''Sign in to place an order.'' using errcode = ''42501'';
  end if;
  if jsonb_typeof(p_request) is distinct from ''object'' or octet_length(p_request::text) > 32000
    or length(v_key) not between 1 and 120 or (not p_recurring and v_key like ''recurring:%'') then
    raise exception ''A valid request ID is required.'' using errcode = ''22023'';
  end if;
  v_payload := jsonb_strip_nulls(jsonb_build_object(
    ''items'', p_request -> ''items'', ''fulfillment'', p_request ->> ''fulfillment'',
    ''payment'', coalesce(p_request ->> ''payment'', ''cash''),
    ''instructions'', trim(coalesce(p_request ->> ''instructions'', '''')),
    ''slot'', trim(coalesce(p_request ->> ''slot'', '''')),
    ''coupon'', upper(trim(coalesce(p_request ->> ''coupon'', ''''))),
    ''address_id'', p_request ->> ''address_id'', ''address'', p_request -> ''address''
  ));
  -- Serialize retries without locking the rest of a customer''s purchases.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || '':'' || v_key, 0));
  select * into v_order from public.orders where created_by = v_user and request_id = v_key;
  if found then
    if v_order.request_payload <> v_payload then
      raise exception ''This request ID has already been used for a different basket.'' using errcode = ''22023'';
    end if;
    if v_order.fulfillment = ''counter'' then
      perform bakery_private.require_admin();
    end if;
    return bakery_private.order_data(v_order, v_order.fulfillment = ''counter'');
  end if;

  if not p_recurring and (p_request ->> ''fulfillment'') in (''pickup'', ''delivery'', ''society'') then
    perform pg_advisory_xact_lock(hashtextextended(''customer-order:'' || v_user::text, 1));
    if (
      select count(*) from public.orders
      where user_id = v_user and created_at >= now() - interval ''10 minutes''
    ) >= 5 then
      raise exception ''Too many orders recently. Please wait before placing another order.''
        using errcode = ''P0001'';
    end if;
  end if;

  v_result := bakery_private.validate_growth_order(p_request, true, v_user);
  v_counter := v_result ->> ''fulfillment'' = ''counter'';
  insert into public.orders (
    user_id, created_by, request_id, request_payload, fulfillment, status, payment, paid,
    subtotal, delivery, discount, customer, address, phone, instructions,
    slot, delivery_slot_id, zone_id, address_id, coupon_code
  ) values (
    case when v_counter then null else v_user end, v_user, v_key, v_payload, v_result ->> ''fulfillment'',
    case when v_counter then ''delivered'' else ''placed'' end, v_result ->> ''payment'', v_counter,
    (v_result #>> ''{quote,subtotal}'')::bigint, (v_result #>> ''{quote,delivery}'')::int,
    (v_result #>> ''{quote,discount}'')::bigint,
    case when v_counter then ''Counter sale'' else (
      select coalesce(nullif(p.name, ''''), u.email, '''')
      from auth.users u left join public.profiles p on p.id = u.id where u.id = v_user
    ) end,
    v_result ->> ''address'', v_result ->> ''phone'', v_result ->> ''instructions'', v_result ->> ''slot'',
    (v_result ->> ''slot_id'')::uuid, (v_result ->> ''zone_id'')::uuid, (v_result ->> ''address_id'')::uuid,
    v_result ->> ''coupon_code''
  ) returning * into v_order;

  for v_allocation in select * from jsonb_to_recordset(v_result -> ''stock'')
    as item(product_id uuid, quantity int) order by product_id
  loop
    perform bakery_private.consume_stock(v_allocation.product_id, v_allocation.quantity, ''Order stock'', v_order.id);
  end loop;
  for v_line in select * from jsonb_to_recordset(v_result -> ''lines'')
    as line(product_id uuid, name text, quantity int, unit_price int, unit_cost int)
  loop
    insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
    values (v_order.id, v_line.product_id, v_line.name, v_line.quantity, v_line.unit_price, v_line.unit_cost);
  end loop;
  insert into public.order_status_history (order_id, status, updated_by)
  values (v_order.id, v_order.status, auth.uid());
  insert into public.payments (order_id, provider, method, status, amount, paid_at)
  values (
    v_order.id, ''manual'', v_order.payment, case when v_counter then ''paid'' else ''pending'' end,
    v_order.total, case when v_counter then now() end
  );
  if v_order.fulfillment in (''delivery'', ''society'') then
    insert into public.deliveries (order_id, contact) values (v_order.id, v_order.phone);
  end if;
  if v_order.coupon_code is not null then
    insert into public.coupon_redemptions (order_id, coupon_code, user_id, discount)
    values (v_order.id, v_order.coupon_code, v_user, v_order.discount);
  end if;
  perform bakery_private.audit(''order.created'', v_order.id, jsonb_build_object(''fulfillment'', v_order.fulfillment));
  return bakery_private.order_data(v_order, v_counter);
end;
$$","create or replace function public.place_order(p_request jsonb)
returns jsonb language sql security definer set search_path = '''' as $$
  select bakery_private.place_growth_order(p_request, auth.uid(), false);
$$","create or replace function bakery_private.restore_order_stock(p_order_id uuid)
returns void language plpgsql set search_path = '''' as $$
declare
  v_sale public.inventory_movements;
begin
  perform 1
  from public.products p
  where p.id in (
    select product_id from public.inventory_movements
    where order_id = p_order_id and kind = ''sale''
  ) order by p.id for update of p;

  for v_sale in
    select * from public.inventory_movements
    where order_id = p_order_id and kind = ''sale''
    order by product_id, id
  loop
    update public.inventory_batches set quantity = quantity - v_sale.delta where id = v_sale.batch_id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (v_sale.batch_id, v_sale.product_id, p_order_id, auth.uid(), -v_sale.delta, ''restore'', ''Order cancelled'');
  end loop;
end;
$$"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000620', 'growth_configuration', '{"create function public.save_growth_flags(p_flags jsonb)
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
      ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''referrals'', ''recurring_orders'', ''bulk_orders''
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
$$","create function public.save_growth_coupon(p_coupon jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_code text := upper(trim(coalesce(p_coupon ->> ''code'', '''')));
begin
  perform bakery_private.require_admin();
  if v_code !~ ''^[A-Z0-9_-]{2,32}$'' then
    raise exception ''Use a 2–32 character coupon code.'' using errcode = ''22023'';
  end if;
  insert into public.coupons (code, minimum, amount, active, starts_at, ends_at, global_limit, per_user_limit)
  values (
    v_code, coalesce((p_coupon ->> ''minimum'')::int, 0), (p_coupon ->> ''amount'')::int,
    coalesce((p_coupon ->> ''active'')::boolean, true),
    coalesce((p_coupon ->> ''starts_at'')::timestamptz, now()),
    (p_coupon ->> ''ends_at'')::timestamptz,
    (p_coupon ->> ''global_limit'')::int, (p_coupon ->> ''per_user_limit'')::int
  )
  on conflict (code) do update set minimum = excluded.minimum, amount = excluded.amount,
    active = excluded.active, starts_at = excluded.starts_at, ends_at = excluded.ends_at,
    global_limit = excluded.global_limit, per_user_limit = excluded.per_user_limit;
  perform bakery_private.audit(''growth.coupon_saved'', null, jsonb_build_object(''code'', v_code));
end;
$$","create function public.save_growth_combo(p_combo jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_combo_id uuid;
  v_product_id uuid;
  v_parts jsonb := p_combo -> ''components'';
  v_unit record;
  v_count integer := 0;
begin
  perform bakery_private.require_admin();
  v_product_id := (p_combo ->> ''product_id'')::uuid;
  if jsonb_typeof(v_parts) is distinct from ''object'' then
    raise exception ''Enter the products and quantities in this combo.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery-combo-recipes'', 0));
  if not exists (select 1 from public.products where id = v_product_id)
    or exists (select 1 from public.combo_items where product_id = v_product_id) then
    raise exception ''Choose a standalone product that is not part of another combo.'' using errcode = ''22023'';
  end if;
  for v_unit in select key, value from jsonb_each(v_parts) loop
    if v_unit.key !~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$''
      or jsonb_typeof(v_unit.value) <> ''number'' or v_unit.value::text !~ ''^([1-9]|1[0-9]|20)$'' then
      raise exception ''Each component must have 1 to 20 units.'' using errcode = ''22023'';
    end if;
    if v_unit.key::uuid = v_product_id or exists (
      select 1 from public.combos where product_id = v_unit.key::uuid
    ) or not exists (select 1 from public.products where id = v_unit.key::uuid) then
      raise exception ''Combo components must be individual catalogue products.'' using errcode = ''22023'';
    end if;
    v_count := v_count + v_unit.value::text::int;
  end loop;
  if v_count not between 2 and 20 then
    raise exception ''A combo must contain between 2 and 20 units in total.'' using errcode = ''22023'';
  end if;
  insert into public.combos (product_id, active)
  values (v_product_id, coalesce((p_combo ->> ''active'')::boolean, true))
  on conflict (product_id) do update set active = excluded.active
  returning id into v_combo_id;
  delete from public.combo_items where combo_id = v_combo_id;
  insert into public.combo_items (combo_id, product_id, quantity)
  select v_combo_id, key::uuid, value::text::int from jsonb_each(v_parts);
  perform bakery_private.audit(''growth.combo_saved'', v_product_id);
end;
$$","create function public.save_growth_society(p_society jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid;
  v_zone uuid;
  v_name text := trim(coalesce(p_society ->> ''name'', ''''));
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_society ->> ''id'', '''')::uuid, gen_random_uuid());
  v_zone := (p_society ->> ''zone_id'')::uuid;
  if length(v_name) not between 3 and 85 or v_name ~ '','' then
    raise exception ''Enter a society name between 3 and 85 characters.'' using errcode = ''22023'';
  end if;
  if exists (
    select 1 from public.delivery_slots where society_id = v_id and zone_id <> v_zone
  ) then
    raise exception ''Create a new society to move to another zone after scheduling slots.'' using errcode = ''22023'';
  end if;
  insert into public.societies (id, zone_id, name, active)
  values (v_id, v_zone, v_name, coalesce((p_society ->> ''active'')::boolean, true))
  on conflict (id) do update set zone_id = excluded.zone_id, name = excluded.name, active = excluded.active;
  perform bakery_private.audit(''growth.society_saved'', v_id);
end;
$$","create function public.save_growth_slot(p_slot jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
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
  v_id := coalesce(nullif(p_slot ->> ''id'', '''')::uuid, gen_random_uuid());
  v_zone := (p_slot ->> ''zone_id'')::uuid;
  v_society := nullif(p_slot ->> ''society_id'', '''')::uuid;
  v_starts := (p_slot ->> ''starts_at'')::timestamptz;
  v_ends := (p_slot ->> ''ends_at'')::timestamptz;
  v_capacity := (p_slot ->> ''capacity'')::int;
  if v_starts is null or v_ends is null or v_ends <= v_starts
    or v_ends - v_starts > interval ''24 hours''
    or v_capacity is null or v_capacity not between 1 and 1000 then
    raise exception ''Enter a valid delivery window and capacity.'' using errcode = ''22023'';
  end if;
  if v_society is not null and not exists (
    select 1 from public.societies where id = v_society and zone_id = v_zone
  ) then
    raise exception ''The society is outside the selected delivery zone.'' using errcode = ''22023'';
  end if;
  select * into v_existing from public.delivery_slots where id = v_id for update;
  if found then
    select count(*) into v_used from public.orders
    where delivery_slot_id = v_id and status not in (''cancelled'', ''refunded'');
    if v_used > v_capacity or (v_used > 0 and (
      v_existing.starts_at <> v_starts or v_existing.ends_at <> v_ends
      or v_existing.zone_id <> v_zone or v_existing.society_id is distinct from v_society
    )) then
      raise exception ''Booked slots keep their destination and times and need capacity for all orders.''
        using errcode = ''22023'';
    end if;
  elsif v_starts <= now() then
    raise exception ''Choose a delivery window in the future.'' using errcode = ''22023'';
  end if;
  insert into public.delivery_slots (id, zone_id, society_id, starts_at, ends_at, capacity, active)
  values (v_id, v_zone, v_society, v_starts, v_ends, v_capacity, coalesce((p_slot ->> ''active'')::boolean, true))
  on conflict (id) do update set zone_id = excluded.zone_id, society_id = excluded.society_id,
    starts_at = excluded.starts_at, ends_at = excluded.ends_at, capacity = excluded.capacity, active = excluded.active;
  perform bakery_private.audit(''growth.slot_saved'', v_id);
end;
$$","create function public.save_growth_free_delivery(p_zone_id uuid, p_threshold integer)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  update public.delivery_zones set free_delivery_threshold = p_threshold
  where id = p_zone_id and (p_threshold is null or p_threshold >= minimum);
  if not found then
    raise exception ''Threshold must meet the selected delivery zone minimum.'' using errcode = ''22023'';
  end if;
  perform bakery_private.audit(''growth.free_delivery_saved'', p_zone_id, jsonb_build_object(''threshold'', p_threshold));
end;
$$","create function bakery_private.slot_bookings(p_slot_id uuid)
returns bigint language sql stable set search_path = '''' as $$
  select count(*) from public.orders
  where delivery_slot_id = p_slot_id and status not in (''cancelled'', ''refunded'');
$$","create function public.list_growth_slots(p_zone_id uuid)
returns jsonb language sql stable security definer set search_path = '''' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    ''id'', slot.id, ''society'', coalesce(soc.name, ''''),
    ''starts_at'', slot.starts_at, ''ends_at'', slot.ends_at,
    ''remaining'', greatest(slot.capacity - bakery_private.slot_bookings(slot.id), 0),
    ''label'', to_char(slot.starts_at at time zone ''Asia/Kolkata'', ''DD Mon, HH24:MI'') || ''–'' ||
      to_char(slot.ends_at at time zone ''Asia/Kolkata'', ''HH24:MI'') || '' IST''
  ) order by slot.starts_at, slot.id), ''[]''::jsonb)
  from public.delivery_slots slot
  join public.delivery_zones zone on zone.id = slot.zone_id and zone.active
  left join public.societies soc on soc.id = slot.society_id
  where slot.zone_id = p_zone_id and slot.active and slot.starts_at > now()
    and slot.starts_at < now() + interval ''30 days''
    and ((slot.society_id is null and not zone.preorder_only)
      or (soc.active and soc.zone_id = zone.id and bakery_private.flag(''society_delivery'')));
$$","revoke execute on function public.save_growth_flags(jsonb), public.save_growth_coupon(jsonb),
  public.save_growth_combo(jsonb), public.save_growth_society(jsonb), public.save_growth_slot(jsonb),
  public.save_growth_free_delivery(uuid, integer), public.list_growth_slots(uuid)
  from public, anon, authenticated","grant execute on function public.save_growth_flags(jsonb), public.save_growth_coupon(jsonb),
  public.save_growth_combo(jsonb), public.save_growth_society(jsonb), public.save_growth_slot(jsonb),
  public.save_growth_free_delivery(uuid, integer) to authenticated","grant execute on function public.list_growth_slots(uuid) to anon, authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000630', 'growth_workflows', '{"create function bakery_private.growth_actor()
returns uuid language plpgsql stable set search_path = '''' as $$
begin
  if auth.uid() is null then
    raise exception ''Sign in to continue.'' using errcode = ''42501'';
  end if;
  return auth.uid();
end;
$$","create function bakery_private.growth_order_event()
returns trigger language plpgsql set search_path = '''' as $$
declare
  v_points int;
  v_referrer uuid;
begin
  if new.status in (''cancelled'', ''refunded'') then
    if new.coupon_code is not null then
      perform 1 from public.coupons where code = new.coupon_code for update;
      update public.coupon_redemptions set released_at = now()
      where order_id = new.id and released_at is null;
    end if;
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points,
      case when kind = ''order_earn'' then ''order_reversal'' else ''referral_reversal'' end
    from public.loyalty_transactions
    where order_id = new.id and kind in (''order_earn'', ''referral_earn'')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> ''delivered'' or not new.paid
    or (old.status = ''delivered'' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''loyalty:'' || new.user_id::text, 0));
  if bakery_private.flag(''loyalty'') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = ''loyalty_paise_per_point''
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind)
      values (new.user_id, new.id, v_points, ''order_earn'')
      on conflict do nothing;
    end if;
  end if;
  if bakery_private.flag(''referrals'') then
    if not exists (
      select 1 from public.orders
      where user_id = new.user_id and status = ''delivered'' and paid and id <> new.id
    ) then
      update public.referrals set awarded_order_id = new.id
      where referred_id = new.user_id and awarded_order_id is null
      returning referrer_id into v_referrer;
    end if;
    if v_referrer is not null then
      v_points := coalesce((
        select value::integer from public.store_settings where key = ''referral_bonus_points''
      ), 50);
      if v_points > 0 then
        insert into public.loyalty_transactions (user_id, order_id, points, kind)
        values (new.user_id, new.id, v_points, ''referral_earn''),
          (v_referrer, new.id, v_points, ''referral_earn'') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$","create trigger bakery_growth_order_event
after update of status, paid on public.orders
for each row when (old.status is distinct from new.status or old.paid is distinct from new.paid)
execute function bakery_private.growth_order_event()","create function public.claim_growth_referral(p_code text)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_other uuid;
begin
  if not bakery_private.flag(''referrals'') then
    raise exception ''Referrals are currently unavailable.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''loyalty:'' || v_user::text, 0));
  select user_id into v_other from public.referral_codes where code = upper(trim(p_code));
  if v_other is null or v_other = v_user then
    raise exception ''This referral code is unavailable for your account.'' using errcode = ''22023'';
  end if;
  if exists (select 1 from public.orders where user_id = v_user and status = ''delivered'' and paid)
    or exists (select 1 from public.order_status_history h join public.orders o on o.id = h.order_id
      where o.user_id = v_user and h.status = ''refunded'' and exists (
        select 1 from public.order_status_history delivered
        where delivered.order_id = o.id and delivered.status = ''delivered''
      )) then
    raise exception ''Apply a referral code before your first completed order.'' using errcode = ''22023'';
  end if;
  insert into public.referrals (referred_id, referrer_id) values (v_user, v_other)
  on conflict (referred_id) do nothing;
  if not found then
    raise exception ''Your account already has a referral.'' using errcode = ''22023'';
  end if;
end;
$$","create function public.submit_growth_bulk(p_kind text, p_message text, p_contact text, p_needed_on date)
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
  if p_kind is null or p_kind not in (''bulk'', ''office'', ''celebration'')
    or length(trim(coalesce(p_message, ''''))) not between 8 and 2000
    or v_contact !~ ''^[0-9+() -]{10,20}$''
    or length(regexp_replace(v_contact, ''[^0-9]'', '''', ''g'')) not between 10 and 15
    or (p_needed_on is not null and p_needed_on not between v_today and v_today + 365) then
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
$$","create function public.review_growth_bulk(p_id uuid, p_status text, p_staff_note text)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if p_status is null or p_status not in (''pending'', ''in_progress'', ''closed'')
    or length(coalesce(p_staff_note, '''')) > 1000 then
    raise exception ''Choose a valid enquiry status and note.'' using errcode = ''22023'';
  end if;
  update public.bulk_order_requests
  set status = p_status, staff_note = trim(coalesce(p_staff_note, '''')), updated_at = now()
  where id = p_id;
  if not found then
    raise exception ''Enquiry not found.'' using errcode = ''22023'';
  end if;
  perform bakery_private.audit(''growth.enquiry_updated'', p_id, jsonb_build_object(''status'', p_status));
end;
$$","create function public.submit_growth_recurring(p_plan jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
  v_address uuid;
  v_next date := (p_plan ->> ''next_on'')::date;
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
  v_fulfillment text := p_plan ->> ''fulfillment'';
  v_items jsonb := p_plan -> ''items'';
  v_recurrence record;
begin
  if not bakery_private.flag(''recurring_orders'') then
    raise exception ''Recurring orders are currently unavailable.'' using errcode = ''22023'';
  end if;
  if p_plan -> ''consent'' is distinct from ''true''::jsonb
    or v_next is null or v_next not between v_today and v_today + 90
    or v_fulfillment is null or v_fulfillment not in (''pickup'', ''delivery'')
    or jsonb_typeof(v_items) is distinct from ''object''
    or octet_length(v_items::text) > 2048 then
    raise exception ''Choose a valid first date and agree to weekly recurring orders.'' using errcode = ''22023'';
  end if;
  if (select count(*) from jsonb_object_keys(v_items)) not between 1 and 20 then
    raise exception ''Choose between 1 and 20 products for the plan.'' using errcode = ''22023'';
  end if;
  for v_recurrence in select key, value from jsonb_each(v_items) loop
    if v_recurrence.key !~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$''
      or jsonb_typeof(v_recurrence.value) <> ''number''
      or v_recurrence.value::text !~ ''^[1-9][0-9]?$'' then
      raise exception ''Choose a quantity from 1 to 99 for each product.'' using errcode = ''22023'';
    end if;
    if not exists (select 1 from public.products where id = v_recurrence.key::uuid and active) then
      raise exception ''A selected product is unavailable.'' using errcode = ''22023'';
    end if;
  end loop;
  if v_fulfillment = ''delivery'' then
    v_address := (p_plan ->> ''address_id'')::uuid;
    if not exists (
      select 1 from public.customer_addresses a
      join public.delivery_zones z on z.id = a.zone_id and z.active and not z.preorder_only
      where a.id = v_address and a.user_id = v_user
    ) then
      raise exception ''Choose one of your regular delivery addresses.'' using errcode = ''22023'';
    end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery-recurring:'' || v_user::text, 0));
  if (select count(*) from public.subscriptions where user_id = v_user and active) >= 5 then
    raise exception ''Your account can have up to five recurring plans.'' using errcode = ''22023'';
  end if;
  insert into public.subscriptions (user_id, address_id, schedule, items, active, next_on)
  values (v_user, v_address, jsonb_build_object(
    ''fulfillment'', v_fulfillment, ''weekday_iso'', extract(isodow from v_next)
  ), v_items, true, v_next) returning id into v_id;
  return v_id;
end;
$$","create function public.cancel_growth_recurring(p_id uuid)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  update public.subscriptions set active = false, approved = false, updated_at = now()
  where id = p_id and user_id = v_user;
  if not found then
    raise exception ''Recurring plan not found.'' using errcode = ''22023'';
  end if;
end;
$$","create function public.review_growth_recurring(p_id uuid, p_approved boolean)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if p_approved is null then
    raise exception ''Choose whether to approve the plan.'' using errcode = ''22023'';
  end if;
  update public.subscriptions set approved = p_approved, updated_at = now()
  where id = p_id and active;
  if not found then
    raise exception ''Recurring plan is unavailable.'' using errcode = ''22023'';
  end if;
  perform bakery_private.audit(''growth.recurring_reviewed'', p_id, jsonb_build_object(''approved'', p_approved));
end;
$$","create function public.generate_growth_recurring(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_plan public.subscriptions;
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
  v_order jsonb;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag(''recurring_orders'') then
    raise exception ''Recurring orders are currently unavailable.'' using errcode = ''22023'';
  end if;
  select * into v_plan from public.subscriptions where id = p_id and active and approved for update;
  if not found or v_plan.next_on is null or v_plan.next_on > v_today
    or coalesce(v_plan.schedule ->> ''fulfillment'', '''') not in (''pickup'', ''delivery'') then
    raise exception ''This recurring plan has no approved order due.'' using errcode = ''22023'';
  end if;
  v_order := bakery_private.place_growth_order(jsonb_build_object(
    ''request_id'', ''recurring:'' || p_id::text || '':'' || v_plan.next_on::text,
    ''items'', v_plan.items, ''fulfillment'', v_plan.schedule ->> ''fulfillment'',
    ''address_id'', v_plan.address_id, ''payment'', ''cash'', ''instructions'', ''Weekly recurring order''
  ), v_plan.user_id, true);
  update public.subscriptions
  set last_order_id = (v_order ->> ''id'')::uuid, next_on = v_today + (7 - ((v_today - v_plan.next_on) % 7)),
    updated_at = now()
  where id = p_id;
  perform bakery_private.audit(''growth.recurring_generated'', p_id, jsonb_build_object(''order_id'', v_order -> ''id''));
  return v_order;
end;
$$","create function public.growth_customer_data()
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_code text;
  v_attempt integer;
begin
  if bakery_private.flag(''referrals'') then
    select code into v_code from public.referral_codes where user_id = v_user;
    for v_attempt in 1..4 loop
      exit when v_code is not null;
      insert into public.referral_codes (user_id, code)
      values (v_user, upper(substr(replace(gen_random_uuid()::text, ''-'', ''''), 1, 12)))
      on conflict do nothing;
      select code into v_code from public.referral_codes where user_id = v_user;
    end loop;
  end if;
  return jsonb_build_object(
    ''loyalty_points'', coalesce((select sum(points) from public.loyalty_transactions where user_id = v_user), 0),
    ''referral_code'', v_code,
    ''referral_claimed'', exists(select 1 from public.referrals where referred_id = v_user),
    ''plans'', coalesce((
      select jsonb_agg(to_jsonb(sub) - ''user_id'' order by sub.next_on, sub.id)
      from (select * from public.subscriptions where user_id = v_user and active order by next_on limit 10) sub
    ), ''[]''::jsonb),
    ''enquiries'', coalesce((
      select jsonb_agg(to_jsonb(req) - ''user_id'' - ''staff_note'' order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests where user_id = v_user order by created_at desc limit 20) req
    ), ''[]''::jsonb)
  );
end;
$$","create function public.growth_admin_data()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    ''coupons'', coalesce((select jsonb_agg(to_jsonb(c) order by c.active desc, c.code)
      from public.coupons c), ''[]''::jsonb),
    ''combos'', coalesce((
      select jsonb_agg(to_jsonb(c) || jsonb_build_object(
        ''name'', p.name, ''components'', coalesce((
          select jsonb_object_agg(product_id, quantity) from public.combo_items where combo_id = c.id
        ), ''{}''::jsonb)) order by p.name, c.id)
      from public.combos c join public.products p on p.id = c.product_id
    ), ''[]''::jsonb),
    ''zones'', coalesce((select jsonb_agg(to_jsonb(z) order by z.name, z.id)
      from public.delivery_zones z), ''[]''::jsonb),
    ''societies'', coalesce((select jsonb_agg(to_jsonb(s) order by s.name, s.id)
      from public.societies s), ''[]''::jsonb),
    ''slots'', coalesce((
      select jsonb_agg(to_jsonb(s) || jsonb_build_object(
        ''booked'', bakery_private.slot_bookings(s.id), ''society'', coalesce(soc.name, '''')
      ) order by s.starts_at, s.id)
      from (select * from public.delivery_slots where ends_at >= now() - interval ''7 days''
        order by starts_at limit 200) s left join public.societies soc on soc.id = s.society_id
    ), ''[]''::jsonb),
    ''plans'', coalesce((
      select jsonb_agg(to_jsonb(sub) || jsonb_build_object(''customer'', coalesce(p.name, ''''))
        order by sub.next_on, sub.id)
      from (select * from public.subscriptions where active order by next_on nulls last limit 200) sub
      left join public.profiles p on p.id = sub.user_id
    ), ''[]''::jsonb),
    ''enquiries'', coalesce((
      select jsonb_agg(to_jsonb(req) || jsonb_build_object(''customer'', coalesce(p.name, ''''))
        order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests order by created_at desc limit 200) req
      left join public.profiles p on p.id = req.user_id
    ), ''[]''::jsonb)
  );
end;
$$","revoke execute on function public.claim_growth_referral(text),
  public.submit_growth_bulk(text, text, text, date), public.review_growth_bulk(uuid, text, text),
  public.submit_growth_recurring(jsonb), public.cancel_growth_recurring(uuid), public.review_growth_recurring(uuid, boolean),
  public.generate_growth_recurring(uuid), public.growth_customer_data(), public.growth_admin_data()
  from public, anon, authenticated","grant execute on function public.claim_growth_referral(text),
  public.submit_growth_bulk(text, text, text, date), public.review_growth_bulk(uuid, text, text),
  public.submit_growth_recurring(jsonb), public.cancel_growth_recurring(uuid), public.review_growth_recurring(uuid, boolean),
  public.generate_growth_recurring(uuid), public.growth_customer_data(), public.growth_admin_data()
  to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000640', 'growth_automation', '{"alter table public.subscriptions
  add column consented_at timestamptz,
  add column next_attempt_at timestamptz","-- Rows with this schedule shape were created by the consent-checked 00630 RPC.
update public.subscriptions set consented_at = updated_at
where next_on is not null and schedule ? ''weekday_iso''
  and schedule ->> ''fulfillment'' in (''pickup'', ''delivery'')","create or replace function public.submit_growth_recurring(p_plan jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
  v_address uuid;
  v_next date := (p_plan ->> ''next_on'')::date;
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
  v_fulfillment text := p_plan ->> ''fulfillment'';
  v_items jsonb := p_plan -> ''items'';
  v_recurrence record;
begin
  if not bakery_private.flag(''recurring_orders'') then
    raise exception ''Recurring orders are currently unavailable.'' using errcode = ''22023'';
  end if;
  if p_plan -> ''consent'' is distinct from ''true''::jsonb
    or v_next is null or v_next not between v_today and v_today + 90
    or v_fulfillment is null or v_fulfillment not in (''pickup'', ''delivery'')
    or jsonb_typeof(v_items) is distinct from ''object''
    or octet_length(v_items::text) > 2048 then
    raise exception ''Choose a valid first date and agree to weekly recurring orders.'' using errcode = ''22023'';
  end if;
  if (select count(*) from jsonb_object_keys(v_items)) not between 1 and 20 then
    raise exception ''Choose between 1 and 20 products for the plan.'' using errcode = ''22023'';
  end if;
  for v_recurrence in select key, value from jsonb_each(v_items) loop
    if v_recurrence.key !~ ''^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$''
      or jsonb_typeof(v_recurrence.value) <> ''number''
      or v_recurrence.value::text !~ ''^[1-9][0-9]?$'' then
      raise exception ''Choose a quantity from 1 to 99 for each product.'' using errcode = ''22023'';
    end if;
    if not exists (select 1 from public.products where id = v_recurrence.key::uuid and active) then
      raise exception ''A selected product is unavailable.'' using errcode = ''22023'';
    end if;
  end loop;
  if v_fulfillment = ''delivery'' then
    v_address := (p_plan ->> ''address_id'')::uuid;
    if not exists (
      select 1 from public.customer_addresses a
      join public.delivery_zones z on z.id = a.zone_id and z.active and not z.preorder_only
      where a.id = v_address and a.user_id = v_user
    ) then
      raise exception ''Choose one of your regular delivery addresses.'' using errcode = ''22023'';
    end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery-recurring:'' || v_user::text, 0));
  if (select count(*) from public.subscriptions where user_id = v_user and active) >= 5 then
    raise exception ''Your account can have up to five recurring plans.'' using errcode = ''22023'';
  end if;
  insert into public.subscriptions (user_id, address_id, schedule, items, active, next_on, consented_at)
  values (v_user, v_address, jsonb_build_object(
    ''fulfillment'', v_fulfillment, ''weekday_iso'', extract(isodow from v_next)
  ), v_items, true, v_next, now()) returning id into v_id;
  return v_id;
end;
$$","create function bakery_private.generate_growth_plan(p_id uuid)
returns jsonb language plpgsql set search_path = '''' as $$
declare
  v_plan public.subscriptions;
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
  v_order jsonb;
begin
  if not bakery_private.flag(''recurring_orders'') then
    raise exception ''Recurring orders are currently unavailable.'' using errcode = ''22023'';
  end if;
  select * into v_plan from public.subscriptions where id = p_id and active and approved and consented_at is not null for update;
  if not found or v_plan.next_on is null or v_plan.next_on > v_today
    or coalesce(v_plan.schedule ->> ''fulfillment'', '''') not in (''pickup'', ''delivery'') then
    raise exception ''This recurring plan has no approved order due.'' using errcode = ''22023'';
  end if;
  v_order := bakery_private.place_growth_order(jsonb_build_object(
    ''request_id'', ''recurring:'' || p_id::text || '':'' || v_plan.next_on::text,
    ''items'', v_plan.items, ''fulfillment'', v_plan.schedule ->> ''fulfillment'',
    ''address_id'', v_plan.address_id, ''payment'', ''cash'', ''instructions'', ''Weekly recurring order''
  ), v_plan.user_id, true);
  update public.subscriptions
  set last_order_id = (v_order ->> ''id'')::uuid, next_on = v_today + (7 - ((v_today - v_plan.next_on) % 7)),
    next_attempt_at = null, updated_at = now()
  where id = p_id;
  perform bakery_private.audit(''growth.recurring_generated'', p_id, jsonb_build_object(''order_id'', v_order -> ''id''));
  return v_order;
end;
$$","create or replace function public.generate_growth_recurring(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.generate_growth_plan(p_id);
end;
$$","create function public.generate_due_growth_recurring(p_limit integer default 20)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
  v_plan_id uuid;
  v_order jsonb;
  v_results jsonb := ''[]''::jsonb;
begin
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception ''Process between 1 and 50 plans per run.'' using errcode = ''22023'';
  end if;
  if not bakery_private.flag(''recurring_orders'') then
    return v_results;
  end if;

  -- A run holds locks for already-created orders until commit. Back off
  -- promptly for a contended product so other checkout sessions can proceed.
  perform set_config(''lock_timeout'', ''200ms'', true);

  for v_plan_id in
    select id from public.subscriptions
    where active and approved and consented_at is not null and next_on <= v_today
      and (next_attempt_at is null or next_attempt_at <= now())
    order by next_on, id
    limit p_limit
    for update skip locked
  loop
    begin
      v_order := bakery_private.generate_growth_plan(v_plan_id);
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        ''plan_id'', v_plan_id, ''order_id'', v_order -> ''id'', ''result'', ''created''
      ));
    exception when others then
      update public.subscriptions set next_attempt_at = now() + interval ''1 hour''
      where id = v_plan_id;
      perform bakery_private.audit(''growth.recurring_retry'', v_plan_id, jsonb_build_object(''sqlstate'', sqlstate));
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        ''plan_id'', v_plan_id, ''result'', ''retry'', ''sqlstate'', sqlstate
      ));
    end;
  end loop;
  return v_results;
end;
$$","revoke execute on function public.generate_due_growth_recurring(integer) from public, anon, authenticated, service_role","grant execute on function public.generate_due_growth_recurring(integer) to service_role"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000700', 'bakery_online_payments', '{"-- The original order transaction remains the only source of price and stock.
-- Online checkout changes its result into an unpaid reservation in the same transaction.
create table bakery_private.razorpay_reservations (
  order_id uuid primary key references public.orders,
  receipt text not null unique,
  expires_at timestamptz not null,
  creation_attempted_at timestamptz,
  last_checked_at timestamptz,
  checkout_token_hash bytea unique,
  checkout_token_expires_at timestamptz
)","create index razorpay_reservations_expiry_idx
  on bakery_private.razorpay_reservations (expires_at)","create table bakery_private.razorpay_refund_jobs (
  payment_id uuid primary key references public.payments,
  requested_by uuid references auth.users on delete set null,
  receipt text not null unique,
  provider_refund_id text unique,
  state text not null default ''queued'' check (state in (''queued'', ''submitted'', ''processed'', ''failed'')),
  creation_attempted_at timestamptz,
  last_checked_at timestamptz,
  created_at timestamptz not null default now()
)","alter table bakery_private.razorpay_reservations enable row level security","alter table bakery_private.razorpay_refund_jobs enable row level security","create function public.razorpay_enabled()
returns boolean language sql stable security definer set search_path = '''' as $$
  select bakery_private.flag(''razorpay'')
$$","create function public.reserve_razorpay_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := auth.uid();
  v_request_id text := p_request ->> ''request_id'';
  v_method text := p_request ->> ''payment'';
  v_cash jsonb;
  v_result jsonb;
  v_order public.orders;
begin
  if v_user is null then
    raise exception ''Sign in before starting online payment.'' using errcode = ''42501'';
  end if;
  if not bakery_private.flag(''razorpay'') then
    raise exception ''Online payments are not configured.'' using errcode = ''55000'';
  end if;
  if jsonb_typeof(p_request) is distinct from ''object''
    or octet_length(p_request::text) > 32000
    or coalesce(v_request_id, '''') !~ ''^[A-Za-z0-9_-]{1,90}$''
    or coalesce(v_method, '''') not in (''card'', ''upi'')
    or coalesce(p_request ->> ''fulfillment'', '''') not in (''pickup'', ''delivery'', ''society'') then
    raise exception ''Invalid online checkout request.'' using errcode = ''22023'';
  end if;

  v_request_id := ''rzp:'' || v_request_id;
  v_cash := p_request || jsonb_build_object(''payment'', ''cash'', ''request_id'', v_request_id);
  -- Match the existing checkout lock order. This also closes a race with a
  -- direct cash-order call using the reserved request ID prefix.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || '':'' || v_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended(''customer-order:'' || v_user::text, 1));
  select * into v_order from public.orders
    where created_by = v_user and request_id = v_request_id;
  if found then
    if v_order.payment <> v_method or not exists (
      select 1 from bakery_private.razorpay_reservations where order_id = v_order.id
    ) then
      raise exception ''This checkout reference has already been used.'' using errcode = ''22023'';
    end if;
    -- Reuse the existing canonical request comparison on retries.
    perform public.place_order(v_cash);
    return jsonb_build_object(''order_id'', v_order.id);
  end if;

  if exists (
    select 1 from bakery_private.razorpay_reservations r
    join public.orders o on o.id = r.order_id
    where o.user_id = v_user and o.status = ''awaiting_confirmation''
      and not o.paid
  ) then
    raise exception ''You already have a pending online payment. Open Orders to resume it.''
      using errcode = ''55000'';
  end if;

  v_result := public.place_order(v_cash);
  select * into strict v_order from public.orders where id = (v_result ->> ''id'')::uuid;
  if v_order.total <= 0 then
    raise exception ''Choose cash checkout for a zero-total order.'' using errcode = ''22023'';
  end if;

  insert into bakery_private.razorpay_reservations(order_id, receipt, expires_at)
    values (v_order.id, ''b'' || replace(v_order.id::text, ''-'', ''''), now() + interval ''15 minutes'');
  update public.payments set provider = ''razorpay'', method = v_method
    where order_id = v_order.id;
  update public.orders set payment = v_method, status = ''awaiting_confirmation''
    where id = v_order.id;
  update public.order_status_history set status = ''awaiting_confirmation''
    where order_id = v_order.id and status = ''placed'';
  perform bakery_private.audit(''payment.stock_reserved'', v_order.id);
  return jsonb_build_object(''order_id'', v_order.id);
end;
$$","create function bakery_private.guard_online_order_progress()
returns trigger language plpgsql set search_path = '''' as $$
begin
  if old.fulfillment <> ''counter'' and old.payment in (''upi'', ''card'')
    and not old.paid and not new.paid and new.status is distinct from old.status
    and new.status not in (''cancelled'', ''refunded'') then
    raise exception ''Wait for verified online payment before fulfilling this order.''
      using errcode = ''55000'';
  end if;
  return new;
end;
$$","create trigger guard_online_order_progress
  before update of status on public.orders
  for each row execute function bakery_private.guard_online_order_progress()","-- All mutating online-payment RPCs use order -> payment -> gateway job lock order.
create function public.claim_razorpay_order(p_order_id uuid, p_customer uuid)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_order public.orders;
  v_payment public.payments;
  v_res bakery_private.razorpay_reservations;
  v_create boolean;
begin
  if not bakery_private.flag(''razorpay'') then
    raise exception ''Online payments are not configured.'' using errcode = ''55000'';
  end if;
  select * into v_order from public.orders where id = p_order_id and user_id = p_customer for update;
  if not found then
    raise exception ''Online order is unavailable.'' using errcode = ''P0002'';
  end if;
  select * into v_payment from public.payments where order_id = p_order_id and provider = ''razorpay'' for update;
  if not found then
    raise exception ''Online order is unavailable.'' using errcode = ''P0002'';
  end if;
  select * into strict v_res from bakery_private.razorpay_reservations where order_id = p_order_id for update;
  if v_order.status <> ''awaiting_confirmation'' or v_order.paid or v_res.expires_at <= clock_timestamp() then
    return jsonb_build_object(''state'', case when v_order.paid then ''paid'' else ''closed'' end);
  end if;
  v_create := v_payment.provider_order_id is null and v_res.creation_attempted_at is null;
  if v_create then
    update bakery_private.razorpay_reservations set creation_attempted_at = clock_timestamp()
      where order_id = p_order_id;
  end if;
  return jsonb_build_object(
    ''state'', ''pending'', ''order_id'', p_order_id, ''receipt'', v_res.receipt,
    ''expires_at'', v_res.expires_at, ''amount'', v_payment.amount, ''method'', v_payment.method,
    ''provider_order_id'', v_payment.provider_order_id, ''create_allowed'', v_create
  );
end;
$$","create function public.bind_razorpay_order(
  p_order_id uuid, p_provider_order_id text, p_receipt text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_payment public.payments;
begin
  perform 1 from public.orders where id = p_order_id for update;
  select * into v_payment from public.payments where order_id = p_order_id and provider = ''razorpay'' for update;
  if not found or coalesce(p_provider_order_id, '''') !~ ''^order_[A-Za-z0-9]{1,80}$''
    or v_payment.amount is distinct from p_amount or p_currency is distinct from v_payment.currency
    or not exists (
      select 1 from bakery_private.razorpay_reservations
      where order_id = p_order_id and receipt = p_receipt and creation_attempted_at is not null
    )
    or (v_payment.provider_order_id is not null and v_payment.provider_order_id <> p_provider_order_id) then
    raise exception ''The gateway order does not match the reservation.'' using errcode = ''22023'';
  end if;
  update public.payments set provider_order_id = p_provider_order_id
    where id = v_payment.id and provider_order_id is null;
end;
$$","create function public.create_razorpay_checkout_ticket(p_order_id uuid)
returns text language plpgsql security definer set search_path = '''' as $$
declare
  v_token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, ''-'', '''');
begin
  perform 1 from public.orders
    where id = p_order_id and status = ''awaiting_confirmation'' and not paid for update;
  if not found or not bakery_private.flag(''razorpay'') then
    raise exception ''This payment reservation has closed.'' using errcode = ''55000'';
  end if;
  update bakery_private.razorpay_reservations r
    set checkout_token_hash = sha256(convert_to(v_token, ''UTF8'')),
        checkout_token_expires_at = least(r.expires_at, clock_timestamp() + interval ''5 minutes'')
    where r.order_id = p_order_id and r.expires_at > clock_timestamp()
      and exists (
        select 1 from public.payments p
        where p.order_id = p_order_id and p.provider = ''razorpay''
          and p.status = ''pending'' and p.provider_order_id is not null
      );
  if not found then
    raise exception ''This payment reservation has closed.'' using errcode = ''55000'';
  end if;
  return v_token;
end;
$$","create function public.resolve_razorpay_checkout_ticket(p_ticket text)
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_build_object(
    ''provider_order_id'', p.provider_order_id, ''amount'', p.amount, ''method'', p.method,
    ''expires_at'', r.expires_at
  )
  from bakery_private.razorpay_reservations r
  join public.orders o on o.id = r.order_id
  join public.payments p on p.order_id = r.order_id
  where p_ticket ~ ''^[a-f0-9]{64}$''
    and r.checkout_token_hash = sha256(convert_to(p_ticket, ''UTF8''))
    and r.checkout_token_expires_at > now() and r.expires_at > now()
    and o.status = ''awaiting_confirmation'' and not o.paid
    and p.status = ''pending'' and p.provider_order_id is not null
    and bakery_private.flag(''razorpay'')
$$","create function bakery_private.release_razorpay_order(p_order_id uuid)
returns boolean language plpgsql set search_path = '''' as $$
declare
  v_order public.orders;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found or v_order.paid or v_order.status <> ''awaiting_confirmation'' then
    return false;
  end if;
  if not exists (
    select 1 from bakery_private.razorpay_reservations
    where order_id = p_order_id and expires_at <= clock_timestamp()
  ) then
    return false;
  end if;
  perform bakery_private.restore_order_stock(p_order_id);
  update public.orders set status = ''cancelled'' where id = p_order_id;
  insert into public.order_status_history(order_id, status) values (p_order_id, ''cancelled'');
  update public.deliveries set status = ''cancelled'', updated_at = now() where order_id = p_order_id;
  perform bakery_private.audit(''payment.reservation_expired'', p_order_id);
  return true;
end;
$$","create function public.expire_razorpay_order(p_order_id uuid)
returns boolean language sql security definer set search_path = '''' as $$
  select bakery_private.release_razorpay_order(p_order_id)
$$","create or replace function public.confirm_razorpay_capture(
  p_event_id text, p_provider_order_id text, p_provider_payment_id text, p_amount bigint, p_currency text
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_event public.payment_webhook_events;
  v_order public.orders;
  v_payment public.payments;
  v_order_id uuid;
  v_reservation boolean;
begin
  if coalesce(p_event_id, '''') !~ ''^[A-Za-z0-9_-]{1,120}$''
    or coalesce(p_provider_order_id, '''') !~ ''^order_[A-Za-z0-9]{1,80}$''
    or coalesce(p_provider_payment_id, '''') !~ ''^pay_[A-Za-z0-9]{1,80}$''
    or coalesce(p_amount, 0) <= 0 or p_currency is distinct from ''INR'' then
    raise exception ''Invalid gateway capture details.'' using errcode = ''22023'';
  end if;

  select order_id into v_order_id from public.payments
    where provider = ''razorpay'' and provider_order_id = p_provider_order_id;
  if not found then
    raise exception ''Gateway order is not registered.'' using errcode = ''P0001'';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments
    where order_id = v_order_id and provider = ''razorpay'' and provider_order_id = p_provider_order_id for update;
  if not found or v_payment.amount <> p_amount or v_order.total <> p_amount
    or v_payment.currency <> p_currency then
    raise exception ''Gateway capture does not match the order total.'' using errcode = ''22023'';
  end if;
  v_reservation := exists (
    select 1 from bakery_private.razorpay_reservations where order_id = v_order_id
  );
  -- Existing held payments can be settled or refunded after intake is disabled.
  if not v_reservation and not bakery_private.flag(''razorpay'') then
    raise exception ''Online payments are not configured.'' using errcode = ''55000'';
  end if;

  insert into public.payment_webhook_events (
    event_id, order_id, provider_order_id, provider_payment_id, amount, currency
  ) values (p_event_id, v_order_id, p_provider_order_id, p_provider_payment_id, p_amount, p_currency)
  on conflict (event_id) do nothing;
  if not found then
    select * into v_event from public.payment_webhook_events where event_id = p_event_id;
    if v_event.provider_order_id is distinct from p_provider_order_id
      or v_event.provider_payment_id is distinct from p_provider_payment_id
      or v_event.amount is distinct from p_amount or v_event.currency is distinct from p_currency then
      raise exception ''Gateway event has already been used for a different capture.'' using errcode = ''22023'';
    end if;
    return;
  end if;

  if v_payment.status in (''paid'', ''refunded'') and v_payment.provider_payment_id = p_provider_payment_id then
    return;
  end if;
  if v_payment.status <> ''pending'' or v_order.status = ''refunded''
    or (not v_reservation and v_order.status = ''cancelled'') then
    raise exception ''Order is unavailable for capture.'' using errcode = ''22023'';
  end if;

  if v_reservation and bakery_private.release_razorpay_order(v_order_id) then
    v_order.status := ''cancelled'';
  end if;
  update public.payments set status = ''paid'', paid_at = now(), provider_payment_id = p_provider_payment_id
    where id = v_payment.id;
  if v_order.status = ''cancelled'' then
    insert into bakery_private.razorpay_refund_jobs(payment_id, receipt)
      values (v_payment.id, ''r'' || replace(v_payment.id::text, ''-'', ''''))
      on conflict (payment_id) do nothing;
    perform bakery_private.audit(''payment.late_capture_refund_queued'', v_order_id);
    return;
  end if;

  update public.orders set paid = true,
    status = case when v_reservation then ''placed'' else status end
    where id = v_order_id;
  if v_reservation then
    insert into public.order_status_history(order_id, status) values (v_order_id, ''placed'');
  end if;
  perform bakery_private.audit(''payment.gateway_captured'', v_order_id);
end;
$$","create function public.request_razorpay_refund(p_order_id uuid)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_admin uuid := bakery_private.require_admin();
  v_order public.orders;
  v_payment public.payments;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  select * into v_payment from public.payments where order_id = p_order_id and provider = ''razorpay'' for update;
  if not found or v_order.status not in (''cancelled'', ''delivered'', ''refunded'') or v_payment.status = ''pending'' then
    raise exception ''Close the order before requesting a refund for a captured payment.'' using errcode = ''22023'';
  end if;
  if v_payment.status = ''paid'' then
    insert into bakery_private.razorpay_refund_jobs(payment_id, requested_by, receipt)
      values (v_payment.id, v_admin, ''r'' || replace(v_payment.id::text, ''-'', ''''))
      on conflict (payment_id) do nothing;
    if found then
      perform bakery_private.audit(''payment.gateway_refund_requested'', p_order_id);
    end if;
  end if;
  return v_payment.id;
end;
$$","create function public.claim_razorpay_refund(p_payment_id uuid)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_order_id uuid;
  v_payment public.payments;
  v_job bakery_private.razorpay_refund_jobs;
  v_create boolean;
begin
  select order_id into v_order_id from public.payments where id = p_payment_id;
  perform 1 from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments where id = p_payment_id and provider = ''razorpay'' for update;
  select * into v_job from bakery_private.razorpay_refund_jobs where payment_id = p_payment_id for update;
  if not found or v_payment.id is null or v_payment.provider_payment_id is null then
    raise exception ''Gateway refund is unavailable.'' using errcode = ''P0002'';
  end if;
  v_create := v_job.state = ''queued'' and v_job.creation_attempted_at is null;
  if v_create then
    update bakery_private.razorpay_refund_jobs set creation_attempted_at = clock_timestamp()
      where payment_id = p_payment_id;
  end if;
  return jsonb_build_object(
    ''payment_id'', p_payment_id, ''provider_payment_id'', v_payment.provider_payment_id,
    ''provider_refund_id'', v_job.provider_refund_id, ''receipt'', v_job.receipt,
    ''amount'', v_payment.amount, ''state'', v_job.state, ''create_allowed'', v_create
  );
end;
$$","create function public.record_razorpay_refund(
  p_provider_payment_id text, p_provider_refund_id text, p_receipt text, p_amount bigint, p_status text
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_order_id uuid;
  v_order public.orders;
  v_payment public.payments;
  v_job bakery_private.razorpay_refund_jobs;
begin
  select order_id into v_order_id from public.payments
    where provider = ''razorpay'' and provider_payment_id = p_provider_payment_id;
  if not found then
    raise exception ''Gateway refund is not registered.'' using errcode = ''P0002'';
  end if;
  select * into v_order from public.orders where id = v_order_id for update;
  select * into v_payment from public.payments where order_id = v_order_id for update;
  select * into v_job from bakery_private.razorpay_refund_jobs where payment_id = v_payment.id for update;
  if not found or (v_job.receipt is distinct from p_receipt
    and v_job.provider_refund_id is distinct from p_provider_refund_id)
    or (v_job.provider_refund_id is not null and v_job.provider_refund_id <> p_provider_refund_id)
    or coalesce(p_provider_refund_id, '''') !~ ''^rfnd_[A-Za-z0-9]{1,80}$''
    or p_amount is distinct from v_payment.amount
    or coalesce(p_status, '''') not in (''pending'', ''processed'', ''failed'')
    or v_payment.status not in (''paid'', ''refunded'')
    or v_order.status not in (''cancelled'', ''delivered'', ''refunded'') then
    raise exception ''Gateway refund does not match this order.'' using errcode = ''22023'';
  end if;
  if v_job.state = ''processed'' then return; end if;

  update bakery_private.razorpay_refund_jobs
    set provider_refund_id = p_provider_refund_id,
        state = case when p_status = ''pending'' then ''submitted'' else p_status end
    where payment_id = v_payment.id;
  if p_status = ''processed'' then
    insert into public.refunds(payment_id, recorded_by, amount, provider_reference)
      values (v_payment.id, v_job.requested_by, p_amount, p_provider_refund_id);
    update public.payments set status = ''refunded'' where id = v_payment.id;
    update public.orders set status = ''refunded'', paid = false where id = v_order_id;
    insert into public.order_status_history(order_id, status, updated_by)
      values (v_order_id, ''refunded'', v_job.requested_by);
    perform bakery_private.audit(''payment.gateway_refunded'', v_order_id);
  end if;
end;
$$","-- A bad or inconclusive provider response must not leave expired stock held.
-- Check bounded batches in oldest-check-first order to prevent backlog starvation.
create function public.list_razorpay_reconciliation()
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare v_orders jsonb; v_refunds jsonb;
begin
  with due as (
    select r.order_id, r.receipt, r.expires_at, p.provider_order_id,
      p.amount, o.status, r.creation_attempted_at
    from bakery_private.razorpay_reservations r
    join public.payments p using (order_id)
    join public.orders o on o.id = r.order_id
    where p.status = ''pending''
      and (o.status = ''awaiting_confirmation''
        or (o.status = ''cancelled'' and r.creation_attempted_at is not null
          and r.expires_at > now() - interval ''24 hours''))
      and (r.last_checked_at is null or r.last_checked_at < now() - interval ''45 seconds'')
    order by r.expires_at <= now() and o.status = ''awaiting_confirmation'' desc,
      r.last_checked_at asc nulls first, r.expires_at
    limit 30 for update of r skip locked
  ), checked as (
    update bakery_private.razorpay_reservations r set last_checked_at = clock_timestamp()
      from due where r.order_id = due.order_id returning due.*
  )
  select coalesce(jsonb_agg(to_jsonb(checked)), ''[]''::jsonb) into v_orders from checked;

  with due as (
    select payment_id
    from bakery_private.razorpay_refund_jobs
    where state in (''queued'', ''submitted'')
      and (last_checked_at is null or last_checked_at < now() - interval ''45 seconds'')
    order by last_checked_at asc nulls first, created_at
    limit 30 for update skip locked
  ), checked as (
    update bakery_private.razorpay_refund_jobs j set last_checked_at = clock_timestamp()
      from due where j.payment_id = due.payment_id returning j.payment_id
  )
  select coalesce(jsonb_agg(checked.payment_id), ''[]''::jsonb) into v_refunds from checked;
  return jsonb_build_object(''orders'', v_orders, ''refunds'', v_refunds);
end;
$$","revoke execute on function public.razorpay_enabled(), public.reserve_razorpay_order(jsonb),
  public.request_razorpay_refund(uuid), public.claim_razorpay_order(uuid,uuid),
  public.bind_razorpay_order(uuid,text,text,bigint,text), public.expire_razorpay_order(uuid),
  public.claim_razorpay_refund(uuid), public.record_razorpay_refund(text,text,text,bigint,text),
  public.list_razorpay_reconciliation(), public.create_razorpay_checkout_ticket(uuid),
  public.resolve_razorpay_checkout_ticket(text) from public, anon, authenticated, service_role","grant execute on function public.razorpay_enabled(), public.reserve_razorpay_order(jsonb),
  public.request_razorpay_refund(uuid) to authenticated","grant execute on function public.claim_razorpay_order(uuid,uuid),
  public.bind_razorpay_order(uuid,text,text,bigint,text), public.expire_razorpay_order(uuid),
  public.claim_razorpay_refund(uuid), public.record_razorpay_refund(text,text,text,bigint,text),
  public.list_razorpay_reconciliation(), public.create_razorpay_checkout_ticket(uuid),
  public.resolve_razorpay_checkout_ticket(text) to service_role"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000800', 'bakery_shop_operations', '{"create table public.suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  phone text not null default '''' check (length(phone) <= 40),
  note text not null default '''' check (length(note) <= 400),
  active boolean not null default true
)","create unique index suppliers_name_idx on public.suppliers (lower(name))","create table public.inventory_purchases (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  request_payload jsonb not null,
  supplier_id uuid not null references public.suppliers,
  invoice_number text not null check (length(invoice_number) between 1 and 120),
  purchased_on date not null,
  total bigint not null check (total >= 0),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
)","create unique index purchases_supplier_invoice_idx
  on public.inventory_purchases (supplier_id, lower(invoice_number))","create index purchases_date_idx on public.inventory_purchases (purchased_on desc, created_at desc)","create table public.inventory_purchase_items (
  purchase_id uuid not null references public.inventory_purchases,
  line_number integer not null check (line_number between 1 and 100),
  product_id uuid not null references public.products,
  batch_id uuid not null unique references public.inventory_batches,
  quantity integer not null check (quantity between 1 and 100000),
  unit_cost integer not null check (unit_cost between 0 and 100000000),
  primary key (purchase_id, line_number)
)","alter table public.suppliers enable row level security","alter table public.inventory_purchases enable row level security","alter table public.inventory_purchase_items enable row level security","revoke all on public.suppliers, public.inventory_purchases,
  public.inventory_purchase_items from public, anon, authenticated, service_role","create function public.list_shop_suppliers()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return coalesce(
    (select jsonb_agg(to_jsonb(s) order by not s.active, lower(s.name), s.id) from public.suppliers s),
    ''[]''::jsonb
  );
end;
$$","create function public.save_shop_supplier(p_supplier jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid := coalesce(nullif(p_supplier ->> ''id'', '''')::uuid, gen_random_uuid());
begin
  perform bakery_private.require_admin();
  insert into public.suppliers (id, name, phone, note, active)
    values (v_id, trim(p_supplier ->> ''name''), trim(coalesce(p_supplier ->> ''phone'', '''')),
      trim(coalesce(p_supplier ->> ''note'', '''')), coalesce((p_supplier ->> ''active'')::boolean, true))
    on conflict (id) do update set name = excluded.name, phone = excluded.phone,
      note = excluded.note, active = excluded.active;
  perform bakery_private.audit(''supplier.saved'', v_id);
  return v_id;
end;
$$","create function public.receive_shop_purchase(p_request jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_request_id uuid;
  v_supplier_id uuid;
  v_date date;
  v_invoice text;
  v_rows jsonb;
  v_total bigint := 0;
  v_existing public.inventory_purchases;
  v_id uuid := gen_random_uuid();
  v_line record;
  v_batch_id uuid;
  v_locked integer;
begin
  if jsonb_typeof(p_request) is distinct from ''object'' or octet_length(p_request::text) > 100000 then
    raise exception ''Enter a valid purchase.'' using errcode = ''22023'';
  end if;
  v_request_id := (p_request ->> ''request_id'')::uuid;
  v_supplier_id := (p_request ->> ''supplier_id'')::uuid;
  v_date := (p_request ->> ''purchased_on'')::date;
  v_invoice := trim(coalesce(p_request ->> ''invoice_number'', ''''));
  v_rows := p_request -> ''lines'';
  if v_request_id is null then
    raise exception ''Purchase request ID is required.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery:receipt:'' || v_request_id, 0));
  select * into v_existing from public.inventory_purchases where request_id = v_request_id;
  if found then
    if v_existing.request_payload is distinct from p_request then
      raise exception ''Purchase retry does not match the saved request.'' using errcode = ''22023'';
    end if;
    return v_existing.id;
  end if;
  if v_date is null or not isfinite(v_date) or v_date > (now() at time zone ''Asia/Kolkata'')::date
      or length(v_invoice) not between 1 and 120
      or jsonb_typeof(v_rows) is distinct from ''array'' then
    raise exception ''Enter a supplier, invoice, purchase date and stock lines.'' using errcode = ''22023'';
  end if;
  if jsonb_array_length(v_rows) not between 1 and 100 then
    raise exception ''Enter 1 to 100 purchase lines.'' using errcode = ''22023'';
  end if;
  perform 1 from public.suppliers where id = v_supplier_id and active for share;
  if not found then
    raise exception ''Choose an active supplier.'' using errcode = ''22023'';
  end if;
  for v_line in select * from jsonb_to_recordset(v_rows)
      as x(product_id uuid, quantity integer, unit_cost integer, expires_on date)
  loop
    if v_line.product_id is null or v_line.quantity is null or v_line.unit_cost is null
        or v_line.quantity not between 1 and 100000
        or v_line.unit_cost not between 0 and 100000000
        or (v_line.expires_on is not null and (not isfinite(v_line.expires_on)
          or v_line.expires_on < v_date or v_line.expires_on > v_date + 36525)) then
      raise exception ''Check the product, quantity, cost and expiry on each purchase line.'' using errcode = ''22023'';
    end if;
    v_total := v_total + v_line.unit_cost::bigint * v_line.quantity;
  end loop;

  -- Checkout and stock adjustments lock these product rows before touching batches.
  perform p.id from public.products p
  where p.id in (select (value ->> ''product_id'')::uuid from jsonb_array_elements(v_rows))
  order by p.id for update;
  get diagnostics v_locked = row_count;
  if v_locked <> (
    select count(distinct (value ->> ''product_id'')::uuid) from jsonb_array_elements(v_rows)
  ) then
    raise exception ''One of the purchased products is unavailable.'' using errcode = ''22023'';
  end if;

  insert into public.inventory_purchases
    (id, request_id, request_payload, supplier_id, invoice_number, purchased_on, total, created_by)
  values (v_id, v_request_id, p_request, v_supplier_id, v_invoice, v_date, v_total, v_actor);
  for v_line in
    select ordinality as line_number, (value ->> ''product_id'')::uuid as product_id,
      (value ->> ''quantity'')::integer as quantity, (value ->> ''unit_cost'')::integer as unit_cost,
      (value ->> ''expires_on'')::date::timestamp at time zone ''UTC'' as expires_at
    from jsonb_array_elements(v_rows) with ordinality
  loop
    insert into public.inventory_batches (product_id, quantity, expires_at)
    values (v_line.product_id, v_line.quantity, v_line.expires_at)
    returning id into v_batch_id;
    insert into public.inventory_purchase_items
      (purchase_id, line_number, product_id, batch_id, quantity, unit_cost)
    values (v_id, v_line.line_number, v_line.product_id, v_batch_id, v_line.quantity, v_line.unit_cost);
    insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (v_batch_id, v_line.product_id, v_actor, v_line.quantity, ''adjustment'', ''Purchase '' || v_invoice);
  end loop;
  perform bakery_private.audit(''purchase.received'', v_id, jsonb_build_object(''total'', v_total, ''supplier_id'', v_supplier_id));
  return v_id;
end;
$$","create function public.list_shop_purchases()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return coalesce(
    (select jsonb_agg(to_jsonb(x) order by x.purchased_on desc, x.created_at desc, x.id)
    from (
      select p.id, p.invoice_number, p.purchased_on, p.total, p.created_at, s.name as supplier,
        (select jsonb_agg(jsonb_build_object(''product'', pr.name, ''quantity'', i.quantity,
          ''unit_cost'', i.unit_cost, ''expires_on'', ((b.expires_at at time zone ''UTC'')::date))
          order by i.line_number)
          from public.inventory_purchase_items i
          join public.products pr on pr.id = i.product_id
          join public.inventory_batches b on b.id = i.batch_id
          where i.purchase_id = p.id) as lines
      from public.inventory_purchases p join public.suppliers s on s.id = p.supplier_id
      order by p.purchased_on desc, p.created_at desc, p.id limit 100
    ) x), ''[]''::jsonb
  );
end;
$$","create function public.import_shop_products(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '''' as $$
declare
  v_row record;
  v_category uuid;
  v_count integer := 0;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_rows) is distinct from ''array'' or octet_length(p_rows::text) > 250000 then
    raise exception ''Invalid product import.'' using errcode = ''22023'';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 200 then
    raise exception ''Import 1 to 200 products per file.'' using errcode = ''22023'';
  end if;
  for v_row in select * from jsonb_to_recordset(p_rows)
      as x(name text, category text, barcode text, price integer, mrp integer, cost integer)
  loop
    v_count := v_count + 1;
    select id into v_category from public.categories where lower(trim(name)) = lower(trim(v_row.category));
    if v_category is null or trim(coalesce(v_row.name, '''')) = ''''
      or trim(coalesce(v_row.barcode, '''')) !~ ''^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$''
      or v_row.price is null or v_row.mrp is null or v_row.cost is null
      or v_row.price not between 1 and 100000000 or v_row.mrp not between v_row.price and 100000000
      or v_row.cost not between 0 and 100000000 then
      raise exception ''Product row % has an invalid category, product name, barcode or price.'', v_count using errcode = ''22023'';
    end if;
    -- Create-only: CSV data never overwrites existing catalogue or stock.
    insert into public.products (name, category_id, barcode, price, mrp, cost, active)
    values (trim(v_row.name), v_category, trim(v_row.barcode), v_row.price, v_row.mrp, v_row.cost, false);
  end loop;
  perform bakery_private.audit(''products.imported'', null, jsonb_build_object(''count'', v_count));
  return v_count;
exception when unique_violation then
  raise exception ''Product row % repeats an existing or imported barcode.'', v_count using errcode = ''23505'';
end;
$$","create function public.get_storefront_settings()
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_build_object(
    ''name'', coalesce(value ->> ''name'', ''''), ''whatsapp'', coalesce(value ->> ''whatsapp'', ''''),
    ''address'', coalesce(value ->> ''address'', ''''), ''hours'', coalesce(value ->> ''hours'', ''''),
    ''accepting_orders'', coalesce((value ->> ''accepting_orders'')::boolean, true),
    ''expiry_alert_days'', coalesce((value ->> ''expiry_alert_days'')::integer, 7)
  )
  from (select (select value from public.store_settings where key = ''storefront'') as value) config;
$$","create function public.save_storefront_settings(p_settings jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_name text := trim(coalesce(p_settings ->> ''name'', ''''));
  v_phone text := trim(coalesce(p_settings ->> ''whatsapp'', ''''));
  v_address text := trim(coalesce(p_settings ->> ''address'', ''''));
  v_hours text := trim(coalesce(p_settings ->> ''hours'', ''''));
  v_expiry_days integer;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_settings) is distinct from ''object'' or length(v_name) > 120
      or (v_phone <> '''' and v_phone !~ ''^[1-9][0-9]{6,14}$'')
      or length(v_address) > 400 or length(v_hours) > 300
      or jsonb_typeof(p_settings -> ''accepting_orders'') is distinct from ''boolean'' then
    raise exception ''Check the storefront settings and enter an international WhatsApp number using digits.'' using errcode = ''22023'';
  end if;
  if p_settings ? ''expiry_alert_days'' then
    if jsonb_typeof(p_settings -> ''expiry_alert_days'') <> ''number''
        or (p_settings ->> ''expiry_alert_days'') !~ ''^([1-9]|[1-8][0-9]|90)$'' then
      raise exception ''Choose an expiry alert window from 1 to 90 days.'' using errcode = ''22023'';
    end if;
    v_expiry_days := (p_settings ->> ''expiry_alert_days'')::integer;
  else
    v_expiry_days := (public.get_storefront_settings() ->> ''expiry_alert_days'')::integer;
  end if;
  insert into public.store_settings (key, value)
  values (''storefront'', jsonb_build_object(''name'', v_name, ''whatsapp'', v_phone,
    ''address'', v_address, ''hours'', v_hours, ''accepting_orders'', p_settings -> ''accepting_orders'',
    ''expiry_alert_days'', v_expiry_days))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit(''storefront.settings_saved'', null);
end;
$$","create function bakery_private.require_storefront_open()
returns trigger language plpgsql security definer set search_path = '''' as $$
begin
  if new.fulfillment <> ''counter''
      and public.get_storefront_settings() -> ''accepting_orders'' = ''false''::jsonb then
    raise exception ''The bakery is temporarily closed for online orders.'' using errcode = ''22023'';
  end if;
  return new;
end;
$$","create trigger require_storefront_open before insert on public.orders
  for each row execute function bakery_private.require_storefront_open()","revoke execute on function public.list_shop_suppliers(), public.save_shop_supplier(jsonb),
  public.receive_shop_purchase(jsonb), public.list_shop_purchases(), public.import_shop_products(jsonb),
  public.get_storefront_settings(), public.save_storefront_settings(jsonb),
  bakery_private.require_storefront_open()
from public, anon, authenticated, service_role","grant execute on function public.get_storefront_settings() to anon, authenticated","grant execute on function public.list_shop_suppliers(), public.save_shop_supplier(jsonb),
  public.receive_shop_purchase(jsonb), public.list_shop_purchases(), public.import_shop_products(jsonb),
  public.save_storefront_settings(jsonb) to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000810', 'bakery_reconciliation', '{"create table public.cash_movements (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  business_date date not null,
  direction text not null check (direction in (''in'', ''out'')),
  amount bigint not null check (amount between 1 and 10000000000),
  reason text not null check (length(reason) between 1 and 240),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
)","create index cash_movements_day_idx on public.cash_movements (business_date, created_at desc)","create table public.cash_closings (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  business_date date not null,
  version integer not null check (version > 0),
  opening_cash bigint not null check (opening_cash between 0 and 10000000000),
  counted_cash bigint not null check (counted_cash between 0 and 10000000000),
  expected_cash bigint not null,
  variance bigint generated always as (counted_cash - expected_cash) stored,
  figures jsonb not null check (jsonb_typeof(figures) = ''object''),
  note text not null check (length(note) <= 400),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  unique (business_date, version)
)","alter table public.cash_movements enable row level security","alter table public.cash_closings enable row level security","revoke all on public.cash_movements, public.cash_closings from public, anon, authenticated, service_role","create index payments_collection_date_idx on public.payments (paid_at) where paid_at is not null","create index refunds_recorded_date_idx on public.refunds (recorded_at)","create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '''' as $$
  with bounds as (
    select p_day::timestamp at time zone ''Asia/Kolkata'' as starts_at,
      (p_day + 1)::timestamp at time zone ''Asia/Kolkata'' as ends_at
  ), collected as (
    select coalesce(sum(p.amount) filter (where p.method = ''cash'' and o.fulfillment = ''counter''), 0) as counter_cash,
      coalesce(sum(p.amount) filter (where p.method = ''cash'' and o.fulfillment <> ''counter''), 0) as order_cash,
      coalesce(sum(p.amount) filter (where p.method = ''upi''), 0) as upi,
      coalesce(sum(p.amount) filter (where p.method = ''card''), 0) as card
    from public.payments p join public.orders o on o.id = p.order_id cross join bounds b
    where p.paid_at >= b.starts_at and p.paid_at < b.ends_at
  ), refunded as (
    select coalesce(sum(r.amount) filter (where p.method = ''cash''), 0) as cash_refunds
    from public.refunds r join public.payments p on p.id = r.payment_id cross join bounds b
    where r.recorded_at >= b.starts_at and r.recorded_at < b.ends_at
  ), moved as (
    select coalesce(sum(amount) filter (where direction = ''in''), 0) as cash_in,
      coalesce(sum(amount) filter (where direction = ''out''), 0) as cash_out
    from public.cash_movements where business_date = p_day
  )
  select to_jsonb(collected) || to_jsonb(refunded) || to_jsonb(moved)
  from collected cross join refunded cross join moved;
$$","create function public.get_shop_cash_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if p_day is null or not isfinite(p_day) or p_day > (now() at time zone ''Asia/Kolkata'')::date then
    raise exception ''Choose today or an earlier business date.'' using errcode = ''22023'';
  end if;
  return jsonb_build_object(
    ''day'', p_day, ''figures'', bakery_private.cash_figures(p_day),
    ''closings'', coalesce((select jsonb_agg(to_jsonb(c) - ''request_id'' - ''created_by'' order by c.version desc)
      from (select * from public.cash_closings where business_date = p_day order by version desc limit 30) c), ''[]''::jsonb),
    ''movements'', coalesce((select jsonb_agg(to_jsonb(m) - ''request_id'' - ''created_by'' order by m.created_at desc, m.id)
      from (select * from public.cash_movements where business_date = p_day order by created_at desc, id limit 100) m), ''[]''::jsonb)
  );
end;
$$","create function public.record_shop_cash_movement(
  p_request_id uuid, p_day date, p_direction text, p_amount bigint, p_reason text
)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reason text := trim(coalesce(p_reason, ''''));
  v_previous public.cash_movements;
  v_id uuid;
begin
  if p_request_id is null then
    raise exception ''Cash movement request ID is required.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery:cash-movement:'' || p_request_id, 0));
  select * into v_previous from public.cash_movements where request_id = p_request_id;
  if found then
    if (v_previous.business_date, v_previous.direction, v_previous.amount, v_previous.reason)
        is distinct from (p_day, p_direction, p_amount, v_reason) then
      raise exception ''Cash movement retry does not match the saved request.'' using errcode = ''22023'';
    end if;
    return v_previous.id;
  end if;
  if p_day is null or not isfinite(p_day) or p_day > (now() at time zone ''Asia/Kolkata'')::date
    or p_direction is null or p_direction not in (''in'', ''out'') or p_amount is null or p_amount <= 0
    or length(v_reason) not between 1 and 240 then
    raise exception ''Enter a direction, cash amount and reason.'' using errcode = ''22023'';
  end if;
  insert into public.cash_movements (request_id, business_date, direction, amount, reason, created_by)
    values (p_request_id, p_day, p_direction, p_amount, v_reason, v_actor) returning id into v_id;
  perform bakery_private.audit(''cash.movement'', v_id, jsonb_build_object(''day'', p_day, ''direction'', p_direction, ''amount'', p_amount));
  return v_id;
end;
$$","create function public.close_shop_cash_day(
  p_request_id uuid, p_day date, p_opening bigint, p_counted bigint, p_note text,
  p_previous uuid default null, p_expected bigint default null
)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_latest public.cash_closings;
  v_existing public.cash_closings;
  v_figures jsonb;
  v_expected bigint;
  v_note text := trim(coalesce(p_note, ''''));
  v_id uuid;
begin
  if p_request_id is null or p_day is null or not isfinite(p_day)
      or p_day > (now() at time zone ''Asia/Kolkata'')::date
      or p_opening is null or p_opening not between 0 and 10000000000
      or p_counted is null or p_counted not between 0 and 10000000000 or length(v_note) > 400 then
    raise exception ''Enter the opening float and counted cash.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery:cash-closing-request:'' || p_request_id, 0));
  select * into v_existing from public.cash_closings where request_id = p_request_id;
  if found then
    if (v_existing.business_date, v_existing.opening_cash, v_existing.counted_cash, v_existing.note)
        is distinct from (p_day, p_opening, p_counted, v_note)
      or (p_expected is not null and p_expected is distinct from v_existing.expected_cash) then
      raise exception ''Cash close retry does not match the saved request.'' using errcode = ''22023'';
    end if;
    return v_existing.id;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery:cash-day:'' || p_day, 0));
  select * into v_latest from public.cash_closings where business_date = p_day order by version desc limit 1;
  if p_previous is distinct from v_latest.id then
    raise exception ''The closing changed. Reload the cash day before saving.'' using errcode = ''40001'';
  end if;
  v_figures := bakery_private.cash_figures(p_day);
  v_expected := p_opening + (v_figures ->> ''counter_cash'')::bigint + (v_figures ->> ''order_cash'')::bigint
    - (v_figures ->> ''cash_refunds'')::bigint + (v_figures ->> ''cash_in'')::bigint - (v_figures ->> ''cash_out'')::bigint;
  if p_expected is not null and p_expected is distinct from v_expected then
    raise exception ''Cash activity changed. Reload the cash day before saving.'' using errcode = ''40001'';
  end if;
  if v_note = '''' and (v_expected <> p_counted or v_latest.id is not null) then
    raise exception ''Add a reason for a variance or correction.'' using errcode = ''22023'';
  end if;
  insert into public.cash_closings
    (request_id, business_date, version, opening_cash, counted_cash, expected_cash, figures, note, created_by)
  values (p_request_id, p_day, coalesce(v_latest.version, 0) + 1, p_opening, p_counted,
    v_expected, v_figures, v_note, v_actor) returning id into v_id;
  perform bakery_private.audit(''cash.closed'', v_id,
    jsonb_build_object(''day'', p_day, ''expected'', v_expected, ''counted'', p_counted));
  return v_id;
end;
$$","alter table public.deliveries add column actual_cost integer check (actual_cost between 0 and 100000000)","create function public.record_delivery_cost(p_order_id uuid, p_cost integer)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if p_cost is null or p_cost not between 0 and 100000000 then
    raise exception ''Enter a delivery cost in paise.'' using errcode = ''22023'';
  end if;
  update public.deliveries set actual_cost = p_cost, updated_at = now() where order_id = p_order_id;
  if not found then
    raise exception ''No delivery is linked to this order.'' using errcode = ''22023'';
  end if;
  perform bakery_private.audit(''delivery.cost_recorded'', p_order_id, jsonb_build_object(''cost'', p_cost));
end;
$$","create function public.get_delivery_cost(p_order_id uuid)
returns integer language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return (select actual_cost from public.deliveries where order_id = p_order_id);
end;
$$","create function public.get_shop_delivery_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to - p_from > 90 then
    raise exception ''Select a reporting range of up to 91 days.'' using errcode = ''22023'';
  end if;
  return (
    with delivered as (
      select o.id, case when o.status = ''refunded'' then 0 else o.delivery end as fee,
        s.at as completed_at, d.actual_cost
      from public.order_status_history s join public.orders o on o.id = s.order_id
      join public.deliveries d on d.order_id = o.id
      where s.status = ''delivered'' and o.status in (''delivered'', ''refunded'')
        and s.at >= p_from::timestamp at time zone ''Asia/Kolkata''
        and s.at < (p_to + 1)::timestamp at time zone ''Asia/Kolkata''
    )
    select jsonb_build_object(
      ''count'', count(*), ''priced_count'', count(actual_cost),
      ''fees'', coalesce(sum(fee), 0), ''actual_costs'', coalesce(sum(actual_cost), 0),
      ''contribution'', coalesce(sum(fee - actual_cost), 0),
      ''rows'', coalesce(jsonb_agg(jsonb_build_object(
        ''order_id'', id, ''completed_at'', completed_at, ''fee'', fee, ''actual_cost'', actual_cost)
        order by completed_at desc, id), ''[]''::jsonb))
    from delivered
  );
end;
$$","create index order_history_delivered_time_idx on public.order_status_history (at, order_id)
  where status = ''delivered''","revoke execute on function bakery_private.cash_figures(date), public.get_shop_cash_day(date),
  public.record_shop_cash_movement(uuid, date, text, bigint, text),
  public.close_shop_cash_day(uuid, date, bigint, bigint, text, uuid, bigint),
  public.record_delivery_cost(uuid, integer), public.get_delivery_cost(uuid),
  public.get_shop_delivery_report(date, date)
from public, anon, authenticated, service_role","grant execute on function public.get_shop_cash_day(date),
  public.record_shop_cash_movement(uuid, date, text, bigint, text),
  public.close_shop_cash_day(uuid, date, bigint, bigint, text, uuid, bigint),
  public.record_delivery_cost(uuid, integer), public.get_delivery_cost(uuid),
  public.get_shop_delivery_report(date, date)
to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201000900', 'bakery_notifications', '{"alter table public.notifications
  add column order_id uuid references public.orders on delete cascade,
  add column order_event_id bigint unique references public.order_status_history on delete cascade,
  add column order_status text,
  add constraint notification_has_order_event check (
    (order_id is null and order_event_id is null and order_status is null)
    or (order_id is not null and order_event_id is not null and order_status is not null)
  )","grant select on public.notifications to authenticated","create policy notification_owner_read on public.notifications
  for select to authenticated using (user_id = (select auth.uid()))","create table bakery_private.notification_devices (
  installation_id uuid primary key,
  user_id uuid not null references auth.users on delete cascade,
  token text not null unique check (length(token) between 24 and 4096),
  platform text not null check (platform in (''android'', ''ios'', ''web'')),
  language text not null check (language in (''en'', ''gu'', ''hi'')),
  consented_at timestamptz not null default now(),
  refreshed_at timestamptz not null default now()
)","create index notification_devices_user_idx on bakery_private.notification_devices (user_id)","create table bakery_private.notification_outbox (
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
)","create index notification_outbox_ready_idx
  on bakery_private.notification_outbox (available_at, id)
  where sent_at is null and discarded_at is null","alter table bakery_private.notification_devices enable row level security","alter table bakery_private.notification_outbox enable row level security","revoke all on bakery_private.notification_devices, bakery_private.notification_outbox
  from public, anon, authenticated, service_role","create function public.bakery_push_preferences(p_installation uuid)
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_build_object(
    ''available'', bakery_private.flag(''notifications''),
    ''registered'', exists (
      select 1 from bakery_private.notification_devices
      where installation_id = p_installation and user_id = auth.uid()
    )
  );
$$","create function public.enable_bakery_push(
  p_installation uuid, p_user uuid, p_token text, p_platform text, p_language text
)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or v_user is distinct from p_user or not bakery_private.flag(''notifications'') then
    raise exception ''Order push notifications are unavailable.'' using errcode = ''42501'';
  end if;
  if p_installation is null or p_token is null or p_token <> trim(p_token)
    or length(p_token) not between 24 and 4096
    or p_platform is null or p_platform not in (''android'', ''ios'', ''web'')
    or p_language is null or p_language not in (''en'', ''gu'', ''hi'') then
    raise exception ''Notification registration is invalid.'' using errcode = ''22023'';
  end if;

  -- A token belongs to one physical app/browser registration. Taking it over
  -- on sign-in removes every event queued for the previous account.
  perform pg_catalog.pg_advisory_xact_lock(20261201, 900);
  if exists (
    select 1 from bakery_private.notification_devices
    where installation_id = p_installation and user_id <> v_user and token <> p_token
  ) then
    raise exception ''Sign out of the previous device session first.'' using errcode = ''42501'';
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
$$","create function public.refresh_bakery_push(
  p_installation uuid, p_user uuid, p_token text, p_language text
)
returns boolean language plpgsql security definer set search_path = '''' as $$
begin
  if auth.uid() is null or auth.uid() is distinct from p_user
    or not bakery_private.flag(''notifications'') then
    return false;
  end if;
  if p_token is null or p_token <> trim(p_token) or length(p_token) not between 24 and 4096
    or p_language is null or p_language not in (''en'', ''gu'', ''hi'') then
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
$$","create function public.disable_bakery_push(p_installation uuid)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(20261201, 900);
  delete from bakery_private.notification_devices
  where installation_id = p_installation and user_id = auth.uid();
end;
$$","create function public.mark_bakery_notification_read(p_id uuid)
returns void language sql security definer set search_path = '''' as $$
  update public.notifications
  set read_at = coalesce(read_at, now())
  where id = p_id and user_id = auth.uid();
$$","revoke all on function public.bakery_push_preferences(uuid),
  public.enable_bakery_push(uuid, uuid, text, text, text),
  public.refresh_bakery_push(uuid, uuid, text, text), public.disable_bakery_push(uuid),
  public.mark_bakery_notification_read(uuid) from public, anon, authenticated, service_role","grant execute on function public.bakery_push_preferences(uuid),
  public.enable_bakery_push(uuid, uuid, text, text, text),
  public.refresh_bakery_push(uuid, uuid, text, text), public.disable_bakery_push(uuid),
  public.mark_bakery_notification_read(uuid) to authenticated","create function bakery_private.queue_notification_for_order()
returns trigger language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid;
  v_notification uuid;
begin
  if not bakery_private.flag(''notifications'')
    or new.status = ''awaiting_confirmation''
    or not exists (select 1 from public.order_status_history where id = new.id) then
    return new;
  end if;
  select user_id into v_user from public.orders where id = new.order_id;
  if v_user is null then
    return new;
  end if;

  insert into public.notifications (user_id, title, body, order_id, order_event_id, order_status)
  values (v_user, ''Bakery order update'', ''Open the bakery app to see your order.'',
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
$$","revoke all on function bakery_private.queue_notification_for_order() from public, anon, authenticated","-- Online checkout may replace its provisional history inside the order transaction.
create constraint trigger bakery_order_notification
  after insert on public.order_status_history
  deferrable initially deferred for each row
  execute function bakery_private.queue_notification_for_order()","create function public.claim_bakery_notification_deliveries(p_limit integer default 20)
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
        leased_until = now() + interval ''3 minutes''
      from ready where x.id = ready.id
      returning x.id, x.lease_id, x.notification_id, x.installation_id
    )
    select c.id, c.lease_id, d.token, d.language, d.user_id, n.order_id, n.id, n.order_status
    from claimed c
    join bakery_private.notification_devices d on d.installation_id = c.installation_id
    join public.notifications n on n.id = c.notification_id and n.user_id = d.user_id;
end;
$$","create function public.bakery_notification_delivery_active(
  p_delivery bigint, p_lease uuid, p_token text
)
returns boolean language sql stable security definer set search_path = '''' as $$
  select bakery_private.flag(''notifications'') and exists (
    select 1 from bakery_private.notification_outbox x
    join bakery_private.notification_devices d on d.installation_id = x.installation_id
    join public.notifications n on n.id = x.notification_id and n.user_id = d.user_id
    where x.id = p_delivery and x.lease_id = p_lease and x.leased_until > now()
      and x.sent_at is null and x.discarded_at is null and d.token = p_token
  );
$$","create function public.finish_bakery_notification_delivery(
  p_delivery bigint, p_lease uuid, p_result text,
  p_detail text default null, p_token text default null
)
returns boolean language plpgsql security definer set search_path = '''' as $$
declare
  v_device uuid;
begin
  if p_result is null or p_result not in (''sent'', ''retry'', ''discard'', ''invalid_token'') then
    raise exception ''Invalid notification result.'' using errcode = ''22023'';
  end if;

  if p_result = ''invalid_token'' then
    perform pg_catalog.pg_advisory_xact_lock(20261201, 900);
  end if;

  update bakery_private.notification_outbox x set
    sent_at = case when p_result = ''sent'' then now() else null end,
    discarded_at = case
      when p_result in (''discard'', ''invalid_token'') or (p_result = ''retry'' and x.attempts >= 8)
        then now() else null end,
    provider_id = case when p_result = ''sent'' then left(p_detail, 500) else null end,
    last_error = case when p_result <> ''sent'' then left(p_detail, 100) else null end,
    available_at = case when p_result = ''retry''
      then now() + interval ''1 minute'' * power(2, least(x.attempts, 6))
      else x.available_at end,
    lease_id = null,
    leased_until = null
  where x.id = p_delivery and x.lease_id = p_lease
    and x.sent_at is null and x.discarded_at is null
  returning x.installation_id into v_device;
  if not found then
    return false;
  end if;
  if p_result = ''invalid_token'' then
    delete from bakery_private.notification_devices d
      where d.installation_id = v_device and d.token = p_token;
  end if;
  return true;
end;
$$","revoke all on function public.claim_bakery_notification_deliveries(integer),
  public.bakery_notification_delivery_active(bigint, uuid, text),
  public.finish_bakery_notification_delivery(bigint, uuid, text, text, text)
  from public, anon, authenticated, service_role","grant execute on function public.claim_bakery_notification_deliveries(integer),
  public.bakery_notification_delivery_active(bigint, uuid, text),
  public.finish_bakery_notification_delivery(bigint, uuid, text, text, text) to service_role"}');

notify pgrst, 'reload schema';
commit;

select 'Bakery staging setup complete' as result,
       (select count(*) from public.products) as sample_products,
       (select count(*) from supabase_migrations.schema_migrations) as migrations_applied;
