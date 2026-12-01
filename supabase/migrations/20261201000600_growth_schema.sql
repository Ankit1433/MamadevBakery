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
