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
