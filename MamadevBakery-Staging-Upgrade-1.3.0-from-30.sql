-- Mamadev Bakery 1.3.0 upgrade from 30 migrations.
-- Source revision 558659a28f4b00e3fc2a69a9fe78d7a17fd4231f. Baseline revision 802e3fdbafca4ab12d006fbf716336ef5b548e9a.
-- Review the target and verify a restorable backup before applying.
-- The upgrade preserves existing data and skips sample seed.

begin;
lock table supabase_migrations.schema_migrations in share row exclusive mode;

do $bakery_upgrade$
begin
  if (select array_agg(version order by version) from supabase_migrations.schema_migrations)
     is distinct from array['20261201000100', '20261201000200', '20261201000300', '20261201000400', '20261201000500', '20261201000600', '20261201000610', '20261201000620', '20261201000630', '20261201000640', '20261201000700', '20261201000800', '20261201000810', '20261201000900', '20261201001000', '20261201001100', '20261201001110', '20261201001200', '20261201001210', '20261201001300', '20261201001400', '20261201001600', '20261201001610', '20261201001700', '20261201001710', '20261201001720', '20261201001730', '20261201001800', '20261201001810', '20261201001900']::text[] then
    raise exception 'Unexpected migration history. This upgrade requires the exact 30-version baseline and applies once.';
  end if;
end
$bakery_upgrade$;

-- 20261201002000_counter_item_returns.sql
-- Custom returns are append-only. The original payment and sold quantities remain auditable.
-- Returned bakery goods do not re-enter sellable stock.
create table bakery_private.counter_retail_tenders (
  order_id uuid primary key references public.orders,
  account_id uuid not null references bakery_private.shop_credit_accounts,
  method text not null check (method in ('udhar', 'store_credit')),
  paid_without_cash bigint not null check (paid_without_cash > 0)
);

create table bakery_private.counter_item_returns (
  id uuid primary key,
  order_id uuid not null references public.orders,
  staff_id uuid references auth.users on delete set null,
  exchange_order_id uuid unique references public.orders,
  amount bigint not null check (amount >= 0),
  settlement text not null check (settlement in ('manual', 'store_credit', 'udhar')),
  reason text not null check (length(reason) between 1 and 200),
  request jsonb not null,
  created_at timestamptz not null default now()
);
create index counter_item_returns_order_idx on bakery_private.counter_item_returns(order_id);
create index counter_item_returns_created_idx on bakery_private.counter_item_returns(created_at);

create table bakery_private.counter_item_return_lines (
  return_id uuid not null references bakery_private.counter_item_returns,
  product_id uuid not null references public.products,
  quantity integer not null check (quantity between 1 and 99),
  amount bigint not null check (amount >= 0),
  primary key (return_id, product_id)
);

alter table bakery_private.counter_retail_tenders enable row level security;
alter table bakery_private.counter_item_returns enable row level security;
alter table bakery_private.counter_item_return_lines enable row level security;
revoke all on bakery_private.counter_retail_tenders, bakery_private.counter_item_returns,
  bakery_private.counter_item_return_lines from public, anon, authenticated, service_role;

create function bakery_private.guard_legacy_counter_refund()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale_id uuid;
begin
  select order_id into sale_id from public.payments where id = new.payment_id;
  if exists (select 1 from bakery_private.counter_item_returns where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_retail_tenders where order_id = sale_id) then
    raise exception 'Use item returns for this counter receipt.' using errcode = 'PT409';
  end if;
  return new;
end;
$$;
create trigger preserve_counter_return_ledger before insert on public.refunds
for each row execute function bakery_private.guard_legacy_counter_refund();

create function bakery_private.counter_item_return_data(p_return uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', r.id, 'order_id', r.order_id,
    'exchange_order_id', r.exchange_order_id, 'amount', r.amount,
    'exchange_total', o.total, 'cash_difference',
    case when o.id is not null then o.total - r.amount end,
    'created_at', r.created_at, 'reason', r.reason, 'settlement', r.settlement,
    'lines', (
      select jsonb_agg(jsonb_build_object('product_id', l.product_id, 'name', i.name,
        'quantity', l.quantity, 'amount', l.amount) order by l.product_id)
      from bakery_private.counter_item_return_lines l
      join public.order_items i on i.order_id = r.order_id and i.product_id = l.product_id
      where l.return_id = r.id
    ))
  from bakery_private.counter_item_returns r left join public.orders o on o.id = r.exchange_order_id
  where r.id = p_return;
$$;

create function public.get_counter_item_returns(p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(bakery_private.counter_item_return_data(r.id) order by r.created_at, r.id)
    from bakery_private.counter_item_returns r where r.order_id = p_order_id
  ), '[]'::jsonb);
end;
$$;

-- Checkout totals and discount rounding are fixed when the order is placed.
-- Calculate cumulative sale value at the beginning and end of the returned range.
create function bakery_private.counter_return_lines(p_order_id uuid, p_quantities jsonb)
returns table (product_id uuid, quantity integer, returned integer, sold integer, amount bigint)
language sql stable set search_path = '' as $$
  with sale_lines as (
    select i.product_id, i.quantity, i.unit_price, o.subtotal, o.total,
      coalesce(sum(i.quantity::bigint * i.unit_price) over (
        order by i.product_id rows between unbounded preceding and 1 preceding), 0) as prefix,
      coalesce((select sum(l.quantity)::integer from bakery_private.counter_item_return_lines l
        join bakery_private.counter_item_returns r on r.id = l.return_id
        where r.order_id = p_order_id and l.product_id = i.product_id), 0) as prior
    from public.order_items i join public.orders o on o.id = i.order_id
    where i.order_id = p_order_id
  )
  select line.product_id, asked.value::integer, line.prior, line.quantity,
    (floor(line.total::numeric * (line.prefix + line.unit_price::bigint *
      (line.prior + asked.value::integer)) / line.subtotal) -
     floor(line.total::numeric * (line.prefix + line.unit_price::bigint *
      line.prior) / line.subtotal))::bigint
  from jsonb_each_text(p_quantities) asked
  left join sale_lines line on line.product_id = asked.key::uuid;
$$;

create function bakery_private.counter_return_settlement(
  p_return uuid, p_order uuid, p_credit_account uuid, p_amount bigint
)
returns text language plpgsql set search_path = '' as $$
begin
  if p_credit_account is not null
    or exists (select 1 from bakery_private.counter_retail_tenders where order_id = p_order) then
    raise exception 'This sale requires an account settlement.' using errcode = '22023';
  end if;
  return 'manual';
end;
$$;

create function public.record_counter_item_return(
  p_order_id uuid, p_request_id uuid, p_quantities jsonb, p_reason text,
  p_exchange_items jsonb default null, p_store_credit_account uuid default null,
  p_expected_exchange bigint default null, p_expected_return bigint default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  staff uuid := bakery_private.require_admin();
  sale public.orders;
  payment public.payments;
  prior bakery_private.counter_item_returns;
  reason text := trim(coalesce(p_reason, ''));
  request jsonb;
  credit bigint;
  invalid boolean;
  exchange_result jsonb;
  replacement uuid;
  settlement text;
begin
  if p_order_id is null or p_request_id is null or length(reason) not between 1 and 200
    or jsonb_typeof(p_quantities) is distinct from 'object'
    or octet_length(p_quantities::text) > 5000 then
    raise exception 'Enter return items, quantities and a reason.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_each(p_quantities)) not between 1 and 50 or exists (
    select 1 from jsonb_each(p_quantities) q
    where q.key !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or jsonb_typeof(q.value) <> 'number' or q.value::text !~ '^[1-9][0-9]?$'
  ) then
    raise exception 'Enter quantities between 1 and 99 for the original items.' using errcode = '22023';
  end if;
  request := jsonb_build_object('quantities', p_quantities, 'reason', reason,
    'exchange', p_exchange_items, 'store_credit_account', p_store_credit_account,
    'expected_exchange', p_expected_exchange, 'expected_return', p_expected_return);
  perform pg_advisory_xact_lock(hashtextextended('bakery:counter-item-return:' || p_request_id, 0));
  select * into prior from bakery_private.counter_item_returns where id = p_request_id;
  if found then
    if (prior.order_id, prior.staff_id, prior.request) is distinct from (p_order_id, staff, request) then
      raise exception 'This return reference is already in use.' using errcode = 'PT409';
    end if;
    return bakery_private.counter_item_return_data(prior.id);
  end if;
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  select * into sale from public.orders where id = p_order_id for update;
  if not found or sale.fulfillment <> 'counter' or sale.status <> 'delivered' or not sale.paid then
    raise exception 'Choose a completed, paid counter sale.' using errcode = '22023';
  end if;
  select * into payment from public.payments where order_id = p_order_id for update;
  if not found or payment.provider <> 'manual' or payment.status <> 'paid' then
    raise exception 'Choose a settled manual counter sale.' using errcode = '22023';
  end if;

  select coalesce(sum(l.amount), 0),
    coalesce(bool_or(l.product_id is null or l.returned + l.quantity > l.sold), true)
  into credit, invalid
  from bakery_private.counter_return_lines(p_order_id, p_quantities) l;
  if invalid then
    raise exception 'Return quantity exceeds the remaining sale quantity.' using errcode = 'PT409';
  end if;

  if p_expected_return is not null and p_expected_return <> credit then
    raise exception 'The refund amount changed. Review the return again.' using errcode = 'PT409';
  end if;

  if p_exchange_items is not null then
    if payment.method <> 'cash' or p_store_credit_account is not null
      or exists (select 1 from bakery_private.counter_retail_tenders where order_id = p_order_id) then
      raise exception 'Use a cash counter receipt to settle an exchange.' using errcode = '22023';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(staff::text || ':retail-exchange:' || p_request_id, 0));
    if exists (select 1 from public.orders where created_by = staff and
      request_id = 'retail-exchange:' || p_request_id) then
      raise exception 'This exchange reference is already in use.' using errcode = 'PT409';
    end if;
    exchange_result := bakery_private.place_growth_order(
      jsonb_build_object('request_id', 'retail-exchange:' || p_request_id,
        'fulfillment', 'counter', 'items', p_exchange_items, 'payment', 'cash'),
      staff, false);
    if p_expected_exchange is distinct from ((exchange_result #>> '{quote,subtotal}')::bigint
      + (exchange_result #>> '{quote,delivery}')::bigint - (exchange_result #>> '{quote,discount}')::bigint) then
      raise exception 'Replacement prices changed. Review the exchange again.' using errcode = 'PT409';
    end if;
    replacement := (exchange_result ->> 'id')::uuid;
  end if;

  -- The account-settlement helper posts to immutable ledgers in the same transaction.
  settlement := bakery_private.counter_return_settlement(
    p_request_id, p_order_id, p_store_credit_account, credit);
  insert into bakery_private.counter_item_returns
    (id, order_id, staff_id, exchange_order_id, amount, settlement, reason, request)
  values (p_request_id, p_order_id, staff, replacement, credit, settlement, reason, request);
  insert into bakery_private.counter_item_return_lines (return_id, product_id, quantity, amount)
  select p_request_id, l.product_id, l.quantity, l.amount
  from bakery_private.counter_return_lines(p_order_id, p_quantities) l;

  if not exists (
    select 1 from public.order_items i where i.order_id = p_order_id and i.quantity > (
      select coalesce(sum(l.quantity), 0) from bakery_private.counter_item_return_lines l
      join bakery_private.counter_item_returns r on r.id = l.return_id
      where r.order_id = i.order_id and l.product_id = i.product_id
    )
  ) then
    update public.orders set status = 'refunded', paid = false where id = p_order_id;
    update public.payments set status = 'refunded' where id = payment.id;
    insert into public.order_status_history (order_id, status, updated_by)
    values (p_order_id, 'refunded', staff);
  end if;
  perform bakery_private.audit('counter.item_return', p_request_id,
    jsonb_build_object('order_id', p_order_id, 'amount', credit, 'exchange_order_id', replacement));
  return bakery_private.counter_item_return_data(p_request_id);
end;
$$;

create function public.preview_counter_item_return(p_order_id uuid, p_quantities jsonb)
returns bigint language plpgsql stable security definer set search_path = '' as $$
declare
  credit bigint;
  invalid boolean;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_quantities) is distinct from 'object' or octet_length(p_quantities::text) > 5000
    or not exists (select 1 from public.orders where id = p_order_id
      and fulfillment = 'counter' and status = 'delivered' and paid) then
    raise exception 'Choose return items from a paid counter sale.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_each(p_quantities)) not between 1 and 50 or exists (
    select 1 from jsonb_each(p_quantities) q
    where q.key !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or jsonb_typeof(q.value) <> 'number' or q.value::text !~ '^[1-9][0-9]?$'
  ) then
    raise exception 'Enter quantities between 1 and 99 for the original items.' using errcode = '22023';
  end if;
  select coalesce(sum(l.amount), 0),
    coalesce(bool_or(l.product_id is null or l.returned + l.quantity > l.sold), true)
  into credit, invalid
  from bakery_private.counter_return_lines(p_order_id, p_quantities) l;
  if invalid then
    raise exception 'Return quantity exceeds the remaining sale quantity.' using errcode = 'PT409';
  end if;
  return credit;
end;
$$;

create function public.retail_counter_features()
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.flag('retail_counter');
end;
$$;

-- Legacy cash closes already deduct legacy refunds. Add only the manual portion of custom refunds.
alter function bakery_private.cash_figures(date) rename to cash_figures_legacy_retail;
create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '' as $$
  with base as (select bakery_private.cash_figures_legacy_retail(p_day) as figures),
  returned as (
    select coalesce(sum(r.amount) filter (where p.method = 'cash'), 0) as cash,
      coalesce(sum(r.amount) filter (where p.method = 'upi'), 0) as upi,
      coalesce(sum(r.amount) filter (where p.method = 'card'), 0) as card
    from bakery_private.counter_item_returns r join public.payments p on p.order_id = r.order_id
    where r.settlement = 'manual' and r.created_at >= p_day::timestamp at time zone 'Asia/Kolkata'
      and r.created_at < (p_day + 1)::timestamp at time zone 'Asia/Kolkata'
  )
  select figures || to_jsonb(account_sales) || jsonb_build_object(
    'cash_refunds', (figures ->> 'cash_refunds')::bigint + returned.cash,
    'upi_item_refunds', returned.upi, 'card_item_refunds', returned.card)
  from base cross join returned cross join lateral (
    select coalesce(sum(t.paid_without_cash) filter (where t.method = 'udhar'),0) as counter_udhar,
      coalesce(sum(t.paid_without_cash) filter (where t.method = 'store_credit'),0) as counter_store_credit
    from bakery_private.counter_retail_tenders t join public.payments p on p.order_id = t.order_id
    where p.paid_at >= p_day::timestamp at time zone 'Asia/Kolkata'
      and p.paid_at < (p_day + 1)::timestamp at time zone 'Asia/Kolkata'
  ) account_sales;
$$;

revoke all on function bakery_private.guard_legacy_counter_refund(),
  bakery_private.counter_item_return_data(uuid), bakery_private.counter_return_lines(uuid,jsonb),
  bakery_private.counter_return_settlement(uuid,uuid,uuid,bigint), bakery_private.cash_figures(date),
  public.get_counter_item_returns(uuid), public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint),
  public.preview_counter_item_return(uuid,jsonb), public.retail_counter_features() from public, anon, authenticated, service_role;
grant execute on function public.get_counter_item_returns(uuid),
  public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint),
  public.preview_counter_item_return(uuid,jsonb), public.retail_counter_features() to authenticated;

insert into public.store_settings (key,value) values ('retail_counter','false'::jsonb) on conflict do nothing;

create function public.save_retail_counter_enabled(p_enabled boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_enabled is null then
    raise exception 'Choose whether retail counter operations are enabled.' using errcode = '22023';
  end if;
  insert into public.store_settings(key,value) values ('retail_counter', to_jsonb(p_enabled))
    on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('counter.retail_setting_saved', null, jsonb_build_object('enabled', p_enabled));
  return p_enabled;
end;
$$;
revoke all on function public.save_retail_counter_enabled(boolean) from public, anon, authenticated, service_role;
grant execute on function public.save_retail_counter_enabled(boolean) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002000', 'counter_item_returns', array[$bakery_migration_20261201002000$
-- Custom returns are append-only. The original payment and sold quantities remain auditable.
-- Returned bakery goods do not re-enter sellable stock.
create table bakery_private.counter_retail_tenders (
  order_id uuid primary key references public.orders,
  account_id uuid not null references bakery_private.shop_credit_accounts,
  method text not null check (method in ('udhar', 'store_credit')),
  paid_without_cash bigint not null check (paid_without_cash > 0)
);

create table bakery_private.counter_item_returns (
  id uuid primary key,
  order_id uuid not null references public.orders,
  staff_id uuid references auth.users on delete set null,
  exchange_order_id uuid unique references public.orders,
  amount bigint not null check (amount >= 0),
  settlement text not null check (settlement in ('manual', 'store_credit', 'udhar')),
  reason text not null check (length(reason) between 1 and 200),
  request jsonb not null,
  created_at timestamptz not null default now()
);
create index counter_item_returns_order_idx on bakery_private.counter_item_returns(order_id);
create index counter_item_returns_created_idx on bakery_private.counter_item_returns(created_at);

create table bakery_private.counter_item_return_lines (
  return_id uuid not null references bakery_private.counter_item_returns,
  product_id uuid not null references public.products,
  quantity integer not null check (quantity between 1 and 99),
  amount bigint not null check (amount >= 0),
  primary key (return_id, product_id)
);

alter table bakery_private.counter_retail_tenders enable row level security;
alter table bakery_private.counter_item_returns enable row level security;
alter table bakery_private.counter_item_return_lines enable row level security;
revoke all on bakery_private.counter_retail_tenders, bakery_private.counter_item_returns,
  bakery_private.counter_item_return_lines from public, anon, authenticated, service_role;

create function bakery_private.guard_legacy_counter_refund()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale_id uuid;
begin
  select order_id into sale_id from public.payments where id = new.payment_id;
  if exists (select 1 from bakery_private.counter_item_returns where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_retail_tenders where order_id = sale_id) then
    raise exception 'Use item returns for this counter receipt.' using errcode = 'PT409';
  end if;
  return new;
end;
$$;
create trigger preserve_counter_return_ledger before insert on public.refunds
for each row execute function bakery_private.guard_legacy_counter_refund();

create function bakery_private.counter_item_return_data(p_return uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', r.id, 'order_id', r.order_id,
    'exchange_order_id', r.exchange_order_id, 'amount', r.amount,
    'exchange_total', o.total, 'cash_difference',
    case when o.id is not null then o.total - r.amount end,
    'created_at', r.created_at, 'reason', r.reason, 'settlement', r.settlement,
    'lines', (
      select jsonb_agg(jsonb_build_object('product_id', l.product_id, 'name', i.name,
        'quantity', l.quantity, 'amount', l.amount) order by l.product_id)
      from bakery_private.counter_item_return_lines l
      join public.order_items i on i.order_id = r.order_id and i.product_id = l.product_id
      where l.return_id = r.id
    ))
  from bakery_private.counter_item_returns r left join public.orders o on o.id = r.exchange_order_id
  where r.id = p_return;
$$;

create function public.get_counter_item_returns(p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(bakery_private.counter_item_return_data(r.id) order by r.created_at, r.id)
    from bakery_private.counter_item_returns r where r.order_id = p_order_id
  ), '[]'::jsonb);
end;
$$;

-- Checkout totals and discount rounding are fixed when the order is placed.
-- Calculate cumulative sale value at the beginning and end of the returned range.
create function bakery_private.counter_return_lines(p_order_id uuid, p_quantities jsonb)
returns table (product_id uuid, quantity integer, returned integer, sold integer, amount bigint)
language sql stable set search_path = '' as $$
  with sale_lines as (
    select i.product_id, i.quantity, i.unit_price, o.subtotal, o.total,
      coalesce(sum(i.quantity::bigint * i.unit_price) over (
        order by i.product_id rows between unbounded preceding and 1 preceding), 0) as prefix,
      coalesce((select sum(l.quantity)::integer from bakery_private.counter_item_return_lines l
        join bakery_private.counter_item_returns r on r.id = l.return_id
        where r.order_id = p_order_id and l.product_id = i.product_id), 0) as prior
    from public.order_items i join public.orders o on o.id = i.order_id
    where i.order_id = p_order_id
  )
  select line.product_id, asked.value::integer, line.prior, line.quantity,
    (floor(line.total::numeric * (line.prefix + line.unit_price::bigint *
      (line.prior + asked.value::integer)) / line.subtotal) -
     floor(line.total::numeric * (line.prefix + line.unit_price::bigint *
      line.prior) / line.subtotal))::bigint
  from jsonb_each_text(p_quantities) asked
  left join sale_lines line on line.product_id = asked.key::uuid;
$$;

create function bakery_private.counter_return_settlement(
  p_return uuid, p_order uuid, p_credit_account uuid, p_amount bigint
)
returns text language plpgsql set search_path = '' as $$
begin
  if p_credit_account is not null
    or exists (select 1 from bakery_private.counter_retail_tenders where order_id = p_order) then
    raise exception 'This sale requires an account settlement.' using errcode = '22023';
  end if;
  return 'manual';
end;
$$;

create function public.record_counter_item_return(
  p_order_id uuid, p_request_id uuid, p_quantities jsonb, p_reason text,
  p_exchange_items jsonb default null, p_store_credit_account uuid default null,
  p_expected_exchange bigint default null, p_expected_return bigint default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  staff uuid := bakery_private.require_admin();
  sale public.orders;
  payment public.payments;
  prior bakery_private.counter_item_returns;
  reason text := trim(coalesce(p_reason, ''));
  request jsonb;
  credit bigint;
  invalid boolean;
  exchange_result jsonb;
  replacement uuid;
  settlement text;
begin
  if p_order_id is null or p_request_id is null or length(reason) not between 1 and 200
    or jsonb_typeof(p_quantities) is distinct from 'object'
    or octet_length(p_quantities::text) > 5000 then
    raise exception 'Enter return items, quantities and a reason.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_each(p_quantities)) not between 1 and 50 or exists (
    select 1 from jsonb_each(p_quantities) q
    where q.key !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or jsonb_typeof(q.value) <> 'number' or q.value::text !~ '^[1-9][0-9]?$'
  ) then
    raise exception 'Enter quantities between 1 and 99 for the original items.' using errcode = '22023';
  end if;
  request := jsonb_build_object('quantities', p_quantities, 'reason', reason,
    'exchange', p_exchange_items, 'store_credit_account', p_store_credit_account,
    'expected_exchange', p_expected_exchange, 'expected_return', p_expected_return);
  perform pg_advisory_xact_lock(hashtextextended('bakery:counter-item-return:' || p_request_id, 0));
  select * into prior from bakery_private.counter_item_returns where id = p_request_id;
  if found then
    if (prior.order_id, prior.staff_id, prior.request) is distinct from (p_order_id, staff, request) then
      raise exception 'This return reference is already in use.' using errcode = 'PT409';
    end if;
    return bakery_private.counter_item_return_data(prior.id);
  end if;
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  select * into sale from public.orders where id = p_order_id for update;
  if not found or sale.fulfillment <> 'counter' or sale.status <> 'delivered' or not sale.paid then
    raise exception 'Choose a completed, paid counter sale.' using errcode = '22023';
  end if;
  select * into payment from public.payments where order_id = p_order_id for update;
  if not found or payment.provider <> 'manual' or payment.status <> 'paid' then
    raise exception 'Choose a settled manual counter sale.' using errcode = '22023';
  end if;

  select coalesce(sum(l.amount), 0),
    coalesce(bool_or(l.product_id is null or l.returned + l.quantity > l.sold), true)
  into credit, invalid
  from bakery_private.counter_return_lines(p_order_id, p_quantities) l;
  if invalid then
    raise exception 'Return quantity exceeds the remaining sale quantity.' using errcode = 'PT409';
  end if;

  if p_expected_return is not null and p_expected_return <> credit then
    raise exception 'The refund amount changed. Review the return again.' using errcode = 'PT409';
  end if;

  if p_exchange_items is not null then
    if payment.method <> 'cash' or p_store_credit_account is not null
      or exists (select 1 from bakery_private.counter_retail_tenders where order_id = p_order_id) then
      raise exception 'Use a cash counter receipt to settle an exchange.' using errcode = '22023';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(staff::text || ':retail-exchange:' || p_request_id, 0));
    if exists (select 1 from public.orders where created_by = staff and
      request_id = 'retail-exchange:' || p_request_id) then
      raise exception 'This exchange reference is already in use.' using errcode = 'PT409';
    end if;
    exchange_result := bakery_private.place_growth_order(
      jsonb_build_object('request_id', 'retail-exchange:' || p_request_id,
        'fulfillment', 'counter', 'items', p_exchange_items, 'payment', 'cash'),
      staff, false);
    if p_expected_exchange is distinct from ((exchange_result #>> '{quote,subtotal}')::bigint
      + (exchange_result #>> '{quote,delivery}')::bigint - (exchange_result #>> '{quote,discount}')::bigint) then
      raise exception 'Replacement prices changed. Review the exchange again.' using errcode = 'PT409';
    end if;
    replacement := (exchange_result ->> 'id')::uuid;
  end if;

  -- The account-settlement helper posts to immutable ledgers in the same transaction.
  settlement := bakery_private.counter_return_settlement(
    p_request_id, p_order_id, p_store_credit_account, credit);
  insert into bakery_private.counter_item_returns
    (id, order_id, staff_id, exchange_order_id, amount, settlement, reason, request)
  values (p_request_id, p_order_id, staff, replacement, credit, settlement, reason, request);
  insert into bakery_private.counter_item_return_lines (return_id, product_id, quantity, amount)
  select p_request_id, l.product_id, l.quantity, l.amount
  from bakery_private.counter_return_lines(p_order_id, p_quantities) l;

  if not exists (
    select 1 from public.order_items i where i.order_id = p_order_id and i.quantity > (
      select coalesce(sum(l.quantity), 0) from bakery_private.counter_item_return_lines l
      join bakery_private.counter_item_returns r on r.id = l.return_id
      where r.order_id = i.order_id and l.product_id = i.product_id
    )
  ) then
    update public.orders set status = 'refunded', paid = false where id = p_order_id;
    update public.payments set status = 'refunded' where id = payment.id;
    insert into public.order_status_history (order_id, status, updated_by)
    values (p_order_id, 'refunded', staff);
  end if;
  perform bakery_private.audit('counter.item_return', p_request_id,
    jsonb_build_object('order_id', p_order_id, 'amount', credit, 'exchange_order_id', replacement));
  return bakery_private.counter_item_return_data(p_request_id);
end;
$$;

create function public.preview_counter_item_return(p_order_id uuid, p_quantities jsonb)
returns bigint language plpgsql stable security definer set search_path = '' as $$
declare
  credit bigint;
  invalid boolean;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_quantities) is distinct from 'object' or octet_length(p_quantities::text) > 5000
    or not exists (select 1 from public.orders where id = p_order_id
      and fulfillment = 'counter' and status = 'delivered' and paid) then
    raise exception 'Choose return items from a paid counter sale.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_each(p_quantities)) not between 1 and 50 or exists (
    select 1 from jsonb_each(p_quantities) q
    where q.key !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or jsonb_typeof(q.value) <> 'number' or q.value::text !~ '^[1-9][0-9]?$'
  ) then
    raise exception 'Enter quantities between 1 and 99 for the original items.' using errcode = '22023';
  end if;
  select coalesce(sum(l.amount), 0),
    coalesce(bool_or(l.product_id is null or l.returned + l.quantity > l.sold), true)
  into credit, invalid
  from bakery_private.counter_return_lines(p_order_id, p_quantities) l;
  if invalid then
    raise exception 'Return quantity exceeds the remaining sale quantity.' using errcode = 'PT409';
  end if;
  return credit;
end;
$$;

create function public.retail_counter_features()
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.flag('retail_counter');
end;
$$;

-- Legacy cash closes already deduct legacy refunds. Add only the manual portion of custom refunds.
alter function bakery_private.cash_figures(date) rename to cash_figures_legacy_retail;
create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '' as $$
  with base as (select bakery_private.cash_figures_legacy_retail(p_day) as figures),
  returned as (
    select coalesce(sum(r.amount) filter (where p.method = 'cash'), 0) as cash,
      coalesce(sum(r.amount) filter (where p.method = 'upi'), 0) as upi,
      coalesce(sum(r.amount) filter (where p.method = 'card'), 0) as card
    from bakery_private.counter_item_returns r join public.payments p on p.order_id = r.order_id
    where r.settlement = 'manual' and r.created_at >= p_day::timestamp at time zone 'Asia/Kolkata'
      and r.created_at < (p_day + 1)::timestamp at time zone 'Asia/Kolkata'
  )
  select figures || to_jsonb(account_sales) || jsonb_build_object(
    'cash_refunds', (figures ->> 'cash_refunds')::bigint + returned.cash,
    'upi_item_refunds', returned.upi, 'card_item_refunds', returned.card)
  from base cross join returned cross join lateral (
    select coalesce(sum(t.paid_without_cash) filter (where t.method = 'udhar'),0) as counter_udhar,
      coalesce(sum(t.paid_without_cash) filter (where t.method = 'store_credit'),0) as counter_store_credit
    from bakery_private.counter_retail_tenders t join public.payments p on p.order_id = t.order_id
    where p.paid_at >= p_day::timestamp at time zone 'Asia/Kolkata'
      and p.paid_at < (p_day + 1)::timestamp at time zone 'Asia/Kolkata'
  ) account_sales;
$$;

revoke all on function bakery_private.guard_legacy_counter_refund(),
  bakery_private.counter_item_return_data(uuid), bakery_private.counter_return_lines(uuid,jsonb),
  bakery_private.counter_return_settlement(uuid,uuid,uuid,bigint), bakery_private.cash_figures(date),
  public.get_counter_item_returns(uuid), public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint),
  public.preview_counter_item_return(uuid,jsonb), public.retail_counter_features() from public, anon, authenticated, service_role;
grant execute on function public.get_counter_item_returns(uuid),
  public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint),
  public.preview_counter_item_return(uuid,jsonb), public.retail_counter_features() to authenticated;

insert into public.store_settings (key,value) values ('retail_counter','false'::jsonb) on conflict do nothing;

create function public.save_retail_counter_enabled(p_enabled boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_enabled is null then
    raise exception 'Choose whether retail counter operations are enabled.' using errcode = '22023';
  end if;
  insert into public.store_settings(key,value) values ('retail_counter', to_jsonb(p_enabled))
    on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('counter.retail_setting_saved', null, jsonb_build_object('enabled', p_enabled));
  return p_enabled;
end;
$$;
revoke all on function public.save_retail_counter_enabled(boolean) from public, anon, authenticated, service_role;
grant execute on function public.save_retail_counter_enabled(boolean) to authenticated;
$bakery_migration_20261201002000$]::text[]);

-- 20261201002010_counter_units_and_credit.sql
create table bakery_private.counter_units (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products,
  label text not null check (length(label) between 1 and 36),
  base_quantity integer not null check (base_quantity between 1 and 99),
  active boolean not null default true
);
create unique index counter_unit_label_idx on bakery_private.counter_units(product_id, lower(label));

create table bakery_private.counter_retail_orders (
  request_id uuid primary key,
  staff_id uuid references auth.users on delete set null,
  order_id uuid not null unique references public.orders,
  request jsonb not null,
  units jsonb not null
);

create table bakery_private.store_credit_entries (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references bakery_private.shop_credit_accounts,
  order_id uuid not null references public.orders,
  return_id uuid unique references bakery_private.counter_item_returns deferrable initially deferred,
  amount bigint not null check (amount <> 0),
  staff_id uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((return_id is not null and amount > 0) or (return_id is null and amount < 0))
);
create unique index store_credit_order_debit_idx on bakery_private.store_credit_entries(order_id)
  where return_id is null;
create index store_credit_account_idx on bakery_private.store_credit_entries(account_id, created_at desc);

alter table bakery_private.counter_units enable row level security;
alter table bakery_private.counter_retail_orders enable row level security;
alter table bakery_private.store_credit_entries enable row level security;
revoke all on bakery_private.counter_units, bakery_private.counter_retail_orders,
  bakery_private.store_credit_entries from public, anon, authenticated, service_role;

create function bakery_private.retail_account_balance(p_account uuid, p_credit boolean)
returns bigint language sql stable set search_path = '' as $$
  select case when p_credit then
    (select coalesce(sum(amount), 0) from bakery_private.store_credit_entries where account_id = p_account)
    else (select coalesce(sum(amount), 0) from bakery_private.shop_credit_entries where account_id = p_account)
  end;
$$;

create function public.get_my_store_credit()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  customer uuid := auth.uid();
  account uuid;
begin
  if customer is null then raise exception 'Sign in to view store credit.' using errcode = '42501'; end if;
  select id into account from bakery_private.shop_credit_accounts where user_id = customer;
  return jsonb_build_object('balance', bakery_private.retail_account_balance(account, true), 'entries', coalesce((
    select jsonb_agg(to_jsonb(e) order by e.created_at desc, e.id)
    from (select id, order_id, amount, created_at from bakery_private.store_credit_entries
      where account_id = account order by created_at desc, id limit 50) e
  ), '[]'::jsonb));
end;
$$;

create function public.counter_retail_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  return jsonb_build_object('units', coalesce((
    select jsonb_agg(to_jsonb(u) order by u.product_id, u.label, u.id)
    from bakery_private.counter_units u
  ), '[]'::jsonb), 'accounts', coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
      'email', u.email, 'limit', a.credit_limit,
      'udhar_balance', bakery_private.retail_account_balance(a.id, false),
      'store_credit', bakery_private.retail_account_balance(a.id, true))
      order by lower(coalesce(nullif(p.name, ''), u.email)), a.id)
    from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
    left join public.profiles p on p.id = a.user_id
  ), '[]'::jsonb));
end;
$$;

create function public.save_counter_unit(p_id uuid, p_product_id uuid, p_label text, p_base_quantity int, p_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  unit_id uuid := coalesce(p_id, gen_random_uuid());
  v_label text := trim(coalesce(p_label, ''));
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if p_product_id is null or length(v_label) not between 1 and 36 or p_base_quantity is null
    or p_base_quantity not between 1 and 99 or p_active is null then
    raise exception 'Enter a unit name and an integer conversion between 1 and 99.' using errcode = '22023';
  end if;
  if p_id is null then
    insert into bakery_private.counter_units(id, product_id, label, base_quantity, active)
    values (unit_id, p_product_id, v_label, p_base_quantity, p_active);
  else
    update bakery_private.counter_units u set label = v_label,
      base_quantity = p_base_quantity, active = p_active where id = p_id and product_id = p_product_id;
    if not found then raise exception 'Choose a unit for this product.' using errcode = '22023'; end if;
  end if;
  perform bakery_private.audit('counter.unit_saved', unit_id, jsonb_build_object('product_id', p_product_id));
  return unit_id;
end;
$$;

create function bakery_private.counter_convert_units(p_lines jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare
  line jsonb;
  unit bakery_private.counter_units;
  product uuid;
  pieces integer;
  multiple integer;
  items jsonb := '{}'::jsonb;
  units jsonb := '[]'::jsonb;
  packed integer;
  label text;
begin
  if jsonb_typeof(p_lines) is distinct from 'array' or octet_length(p_lines::text) > 12000 then
    raise exception 'Enter a valid retail basket.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_lines) not between 1 and 50 then
    raise exception 'Add between 1 and 50 retail lines.' using errcode = '22023';
  end if;
  for line in select value from jsonb_array_elements(p_lines) order by value ->> 'unit_id'
  loop
    if jsonb_typeof(line) <> 'object'
      or coalesce(line ->> 'product_id', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or coalesce(jsonb_typeof(line -> 'quantity'), '') <> 'number'
      or coalesce(line ->> 'quantity', '') !~ '^[1-9][0-9]?$'
      or coalesce(jsonb_typeof(line -> 'base_quantity'), '') <> 'number'
      or coalesce(line ->> 'base_quantity', '') !~ '^[1-9][0-9]?$' then
      raise exception 'Enter whole retail quantities and a valid product.' using errcode = '22023';
    end if;
    product := (line ->> 'product_id')::uuid;
    pieces := (line ->> 'quantity')::int;
    multiple := 1;
    label := '';
    if line ->> 'unit_id' is not null then
      if (line ->> 'unit_id') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'Choose a valid retail unit.' using errcode = '22023';
      end if;
      select * into unit from bakery_private.counter_units
      where id = (line ->> 'unit_id')::uuid and product_id = product and active for share;
      if not found then raise exception 'The selected unit is no longer available.' using errcode = 'PT409'; end if;
      multiple := unit.base_quantity;
      label := unit.label;
    end if;
    if multiple <> (line ->> 'base_quantity')::int then
      raise exception 'The unit conversion changed. Review the bill before recording the sale.' using errcode = 'PT409';
    end if;
    packed := coalesce((items ->> product::text)::int, 0) + pieces * multiple;
    if packed > 99 then
      raise exception 'Use at most 99 base stock units per product.' using errcode = '22023';
    end if;
    items := jsonb_set(items, array[product::text], to_jsonb(packed));
    units := units || jsonb_build_array(jsonb_build_object('product_id', product,
      'unit_id', line ->> 'unit_id', 'quantity', pieces, 'base_quantity', multiple, 'label', label));
  end loop;
  return jsonb_build_object('items', items, 'units', units);
end;
$$;

create function bakery_private.counter_retail_sale_data(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.order_data(o, true) || jsonb_build_object('units',
    coalesce(ro.units, '[]'::jsonb), 'tender', coalesce(t.method, p.method),
    'paid_without_cash', coalesce(t.paid_without_cash, 0), 'payment_due', p.amount)
  from public.orders o join public.payments p on p.order_id = o.id
  left join bakery_private.counter_retail_orders ro on ro.order_id = o.id
  left join bakery_private.counter_retail_tenders t on t.order_id = o.id
  where o.id = p_order and o.fulfillment = 'counter';
$$;

create function public.get_counter_retail_sale(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.counter_retail_sale_data(p_order);
end;
$$;

create function public.place_retail_counter_order(
  p_request_id uuid, p_lines jsonb, p_tender text, p_account_id uuid, p_expected_total bigint
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_admin();
  key text := 'retail-sale:' || p_request_id;
  original bakery_private.counter_retail_orders;
  details jsonb;
  request jsonb;
  order_request jsonb;
  quote jsonb;
  account bakery_private.shop_credit_accounts;
  sale_id uuid;
  covered bigint := 0;
  expected_balance bigint;
  day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_request_id is null or jsonb_typeof(p_lines) is distinct from 'array' or octet_length(p_lines::text) > 12000
    or p_tender is null or p_tender not in ('cash', 'upi', 'card', 'udhar', 'store_credit')
    or (p_account_id is not null) <> (p_tender in ('udhar','store_credit'))
    or p_expected_total is null or p_expected_total < 1 then
    raise exception 'Enter a valid retail basket and settlement method.' using errcode = '22023';
  end if;
  request := jsonb_build_object('lines', p_lines, 'tender', p_tender,
    'account_id', p_account_id, 'expected_total', p_expected_total);
  perform pg_advisory_xact_lock(hashtextextended('bakery:retail-order:' || p_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended(clerk::text || ':' || key, 0));
  select * into original from bakery_private.counter_retail_orders where request_id = p_request_id;
  if found then
    if (original.staff_id, original.request) is distinct from (clerk, request) then
      raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
    end if;
    return bakery_private.counter_retail_sale_data(original.order_id);
  end if;
  if exists (select 1 from public.orders where created_by = clerk and request_id = key) then
    raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
  end if;
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if p_account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = p_account_id for update;
    if not found or account.user_id is null then
      raise exception 'Choose an active approved customer account.' using errcode = '22023';
    end if;
  end if;

  details := bakery_private.counter_convert_units(p_lines);
  order_request := jsonb_build_object('items', details -> 'items', 'fulfillment', 'counter',
    'request_id', key, 'payment', case when p_account_id is null then p_tender else 'cash' end);
  quote := bakery_private.validate_growth_order(order_request, true, clerk) -> 'quote';
  if (quote ->> 'subtotal')::bigint is distinct from p_expected_total then
    raise exception 'Retail prices changed. Review the bill before accepting payment.' using errcode = 'PT409';
  end if;
  if p_tender = 'udhar' then
    expected_balance := bakery_private.retail_account_balance(p_account_id, false);
    if account.credit_limit < expected_balance + p_expected_total then
      raise exception 'The sale exceeds the approved Udhar limit.' using errcode = 'PT409';
    end if;
    covered := p_expected_total;
  elsif p_tender = 'store_credit' then
    expected_balance := bakery_private.retail_account_balance(p_account_id, true);
    -- Redeem one complete balance-covered bill. A staff member can make a separate cash sale.
    if expected_balance < p_expected_total then
      raise exception 'The sale exceeds the available store credit.' using errcode = 'PT409';
    end if;
    covered := p_expected_total;
  end if;

  sale_id := (bakery_private.place_growth_order(order_request, clerk, false) ->> 'id')::uuid;
  insert into bakery_private.counter_retail_orders(request_id, staff_id, order_id, request, units)
  values (p_request_id, clerk, sale_id, request, details -> 'units');
  if covered > 0 then
    insert into bakery_private.counter_retail_tenders(order_id, account_id, method, paid_without_cash)
    values (sale_id, p_account_id, p_tender, covered);
    update public.payments p set amount = p.amount - covered where p.order_id = sale_id;
    if p_tender = 'udhar' then
      insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
      values (gen_random_uuid(), p_account_id, day, covered, 'Counter sale ' || sale_id, clerk);
    else
      insert into bakery_private.store_credit_entries(account_id, order_id, amount, staff_id)
      values (p_account_id, sale_id, -covered, clerk);
    end if;
  end if;
  return bakery_private.counter_retail_sale_data(sale_id);
end;
$$;

create or replace function bakery_private.counter_return_settlement(
  p_return uuid, p_order uuid, p_credit_account uuid, p_amount bigint
)
returns text language plpgsql set search_path = '' as $$
declare
  staff uuid := auth.uid();
  tender bakery_private.counter_retail_tenders;
  account bakery_private.shop_credit_accounts;
  credit_account uuid;
  debt bigint;
begin
  select * into tender from bakery_private.counter_retail_tenders where order_id = p_order;
  if tender.account_id is null and p_credit_account is null then
    return 'manual';
  end if;
  if tender.account_id is not null and p_credit_account is not null and tender.account_id <> p_credit_account then
    raise exception 'Account sales must be returned to the original customer.' using errcode = '22023';
  end if;
  credit_account := coalesce(tender.account_id, p_credit_account);
  select * into account from bakery_private.shop_credit_accounts where id = credit_account for update;
  if not found or account.user_id is null then
    raise exception 'Choose an active approved customer account.' using errcode = '22023';
  end if;
  if tender.method = 'udhar' then
    debt := least(p_amount, bakery_private.retail_account_balance(credit_account, false));
    if debt > 0 then
      insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
      values (gen_random_uuid(), credit_account, (now() at time zone 'Asia/Kolkata')::date, -debt,
        'Counter return ' || p_return, staff);
    end if;
    if p_amount > debt then
      insert into bakery_private.store_credit_entries(account_id, order_id, return_id, amount, staff_id)
      values (credit_account, p_order, p_return, p_amount - debt, staff);
    end if;
    return 'udhar';
  end if;
  if p_amount > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, return_id, amount, staff_id)
    values (credit_account, p_order, p_return, p_amount, staff);
  end if;
  return 'store_credit';
end;
$$;

revoke all on function bakery_private.retail_account_balance(uuid,boolean),
  bakery_private.counter_convert_units(jsonb), bakery_private.counter_retail_sale_data(uuid),
  public.get_my_store_credit(), public.counter_retail_options(),
  public.save_counter_unit(uuid,uuid,text,int,boolean), public.get_counter_retail_sale(uuid),
  public.place_retail_counter_order(uuid,jsonb,text,uuid,bigint)
from public, anon, authenticated, service_role;
grant execute on function public.get_my_store_credit(), public.counter_retail_options(),
  public.save_counter_unit(uuid,uuid,text,int,boolean), public.get_counter_retail_sale(uuid),
  public.place_retail_counter_order(uuid,jsonb,text,uuid,bigint) to authenticated;

create function bakery_private.guard_retail_account_deletion()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  account uuid;
begin
  select id into account from bakery_private.shop_credit_accounts where user_id = old.id for update;
  if account is not null and (bakery_private.retail_account_balance(account, false) <> 0 or
      bakery_private.retail_account_balance(account, true) <> 0) then
    raise exception 'Settle the Udhar and store credit balances before deleting this account.' using errcode = 'PT409';
  end if;
  return old;
end;
$$;
create trigger preserve_retail_account_balance before delete on auth.users
for each row execute function bakery_private.guard_retail_account_deletion();
revoke all on function bakery_private.guard_retail_account_deletion() from public, anon, authenticated, service_role;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002010', 'counter_units_and_credit', array[$bakery_migration_20261201002010$
create table bakery_private.counter_units (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products,
  label text not null check (length(label) between 1 and 36),
  base_quantity integer not null check (base_quantity between 1 and 99),
  active boolean not null default true
);
create unique index counter_unit_label_idx on bakery_private.counter_units(product_id, lower(label));

create table bakery_private.counter_retail_orders (
  request_id uuid primary key,
  staff_id uuid references auth.users on delete set null,
  order_id uuid not null unique references public.orders,
  request jsonb not null,
  units jsonb not null
);

create table bakery_private.store_credit_entries (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references bakery_private.shop_credit_accounts,
  order_id uuid not null references public.orders,
  return_id uuid unique references bakery_private.counter_item_returns deferrable initially deferred,
  amount bigint not null check (amount <> 0),
  staff_id uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((return_id is not null and amount > 0) or (return_id is null and amount < 0))
);
create unique index store_credit_order_debit_idx on bakery_private.store_credit_entries(order_id)
  where return_id is null;
create index store_credit_account_idx on bakery_private.store_credit_entries(account_id, created_at desc);

alter table bakery_private.counter_units enable row level security;
alter table bakery_private.counter_retail_orders enable row level security;
alter table bakery_private.store_credit_entries enable row level security;
revoke all on bakery_private.counter_units, bakery_private.counter_retail_orders,
  bakery_private.store_credit_entries from public, anon, authenticated, service_role;

create function bakery_private.retail_account_balance(p_account uuid, p_credit boolean)
returns bigint language sql stable set search_path = '' as $$
  select case when p_credit then
    (select coalesce(sum(amount), 0) from bakery_private.store_credit_entries where account_id = p_account)
    else (select coalesce(sum(amount), 0) from bakery_private.shop_credit_entries where account_id = p_account)
  end;
$$;

create function public.get_my_store_credit()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  customer uuid := auth.uid();
  account uuid;
begin
  if customer is null then raise exception 'Sign in to view store credit.' using errcode = '42501'; end if;
  select id into account from bakery_private.shop_credit_accounts where user_id = customer;
  return jsonb_build_object('balance', bakery_private.retail_account_balance(account, true), 'entries', coalesce((
    select jsonb_agg(to_jsonb(e) order by e.created_at desc, e.id)
    from (select id, order_id, amount, created_at from bakery_private.store_credit_entries
      where account_id = account order by created_at desc, id limit 50) e
  ), '[]'::jsonb));
end;
$$;

create function public.counter_retail_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  return jsonb_build_object('units', coalesce((
    select jsonb_agg(to_jsonb(u) order by u.product_id, u.label, u.id)
    from bakery_private.counter_units u
  ), '[]'::jsonb), 'accounts', coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
      'email', u.email, 'limit', a.credit_limit,
      'udhar_balance', bakery_private.retail_account_balance(a.id, false),
      'store_credit', bakery_private.retail_account_balance(a.id, true))
      order by lower(coalesce(nullif(p.name, ''), u.email)), a.id)
    from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
    left join public.profiles p on p.id = a.user_id
  ), '[]'::jsonb));
end;
$$;

create function public.save_counter_unit(p_id uuid, p_product_id uuid, p_label text, p_base_quantity int, p_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  unit_id uuid := coalesce(p_id, gen_random_uuid());
  v_label text := trim(coalesce(p_label, ''));
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if p_product_id is null or length(v_label) not between 1 and 36 or p_base_quantity is null
    or p_base_quantity not between 1 and 99 or p_active is null then
    raise exception 'Enter a unit name and an integer conversion between 1 and 99.' using errcode = '22023';
  end if;
  if p_id is null then
    insert into bakery_private.counter_units(id, product_id, label, base_quantity, active)
    values (unit_id, p_product_id, v_label, p_base_quantity, p_active);
  else
    update bakery_private.counter_units u set label = v_label,
      base_quantity = p_base_quantity, active = p_active where id = p_id and product_id = p_product_id;
    if not found then raise exception 'Choose a unit for this product.' using errcode = '22023'; end if;
  end if;
  perform bakery_private.audit('counter.unit_saved', unit_id, jsonb_build_object('product_id', p_product_id));
  return unit_id;
end;
$$;

create function bakery_private.counter_convert_units(p_lines jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare
  line jsonb;
  unit bakery_private.counter_units;
  product uuid;
  pieces integer;
  multiple integer;
  items jsonb := '{}'::jsonb;
  units jsonb := '[]'::jsonb;
  packed integer;
  label text;
begin
  if jsonb_typeof(p_lines) is distinct from 'array' or octet_length(p_lines::text) > 12000 then
    raise exception 'Enter a valid retail basket.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_lines) not between 1 and 50 then
    raise exception 'Add between 1 and 50 retail lines.' using errcode = '22023';
  end if;
  for line in select value from jsonb_array_elements(p_lines) order by value ->> 'unit_id'
  loop
    if jsonb_typeof(line) <> 'object'
      or coalesce(line ->> 'product_id', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or coalesce(jsonb_typeof(line -> 'quantity'), '') <> 'number'
      or coalesce(line ->> 'quantity', '') !~ '^[1-9][0-9]?$'
      or coalesce(jsonb_typeof(line -> 'base_quantity'), '') <> 'number'
      or coalesce(line ->> 'base_quantity', '') !~ '^[1-9][0-9]?$' then
      raise exception 'Enter whole retail quantities and a valid product.' using errcode = '22023';
    end if;
    product := (line ->> 'product_id')::uuid;
    pieces := (line ->> 'quantity')::int;
    multiple := 1;
    label := '';
    if line ->> 'unit_id' is not null then
      if (line ->> 'unit_id') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'Choose a valid retail unit.' using errcode = '22023';
      end if;
      select * into unit from bakery_private.counter_units
      where id = (line ->> 'unit_id')::uuid and product_id = product and active for share;
      if not found then raise exception 'The selected unit is no longer available.' using errcode = 'PT409'; end if;
      multiple := unit.base_quantity;
      label := unit.label;
    end if;
    if multiple <> (line ->> 'base_quantity')::int then
      raise exception 'The unit conversion changed. Review the bill before recording the sale.' using errcode = 'PT409';
    end if;
    packed := coalesce((items ->> product::text)::int, 0) + pieces * multiple;
    if packed > 99 then
      raise exception 'Use at most 99 base stock units per product.' using errcode = '22023';
    end if;
    items := jsonb_set(items, array[product::text], to_jsonb(packed));
    units := units || jsonb_build_array(jsonb_build_object('product_id', product,
      'unit_id', line ->> 'unit_id', 'quantity', pieces, 'base_quantity', multiple, 'label', label));
  end loop;
  return jsonb_build_object('items', items, 'units', units);
end;
$$;

create function bakery_private.counter_retail_sale_data(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.order_data(o, true) || jsonb_build_object('units',
    coalesce(ro.units, '[]'::jsonb), 'tender', coalesce(t.method, p.method),
    'paid_without_cash', coalesce(t.paid_without_cash, 0), 'payment_due', p.amount)
  from public.orders o join public.payments p on p.order_id = o.id
  left join bakery_private.counter_retail_orders ro on ro.order_id = o.id
  left join bakery_private.counter_retail_tenders t on t.order_id = o.id
  where o.id = p_order and o.fulfillment = 'counter';
$$;

create function public.get_counter_retail_sale(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.counter_retail_sale_data(p_order);
end;
$$;

create function public.place_retail_counter_order(
  p_request_id uuid, p_lines jsonb, p_tender text, p_account_id uuid, p_expected_total bigint
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_admin();
  key text := 'retail-sale:' || p_request_id;
  original bakery_private.counter_retail_orders;
  details jsonb;
  request jsonb;
  order_request jsonb;
  quote jsonb;
  account bakery_private.shop_credit_accounts;
  sale_id uuid;
  covered bigint := 0;
  expected_balance bigint;
  day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_request_id is null or jsonb_typeof(p_lines) is distinct from 'array' or octet_length(p_lines::text) > 12000
    or p_tender is null or p_tender not in ('cash', 'upi', 'card', 'udhar', 'store_credit')
    or (p_account_id is not null) <> (p_tender in ('udhar','store_credit'))
    or p_expected_total is null or p_expected_total < 1 then
    raise exception 'Enter a valid retail basket and settlement method.' using errcode = '22023';
  end if;
  request := jsonb_build_object('lines', p_lines, 'tender', p_tender,
    'account_id', p_account_id, 'expected_total', p_expected_total);
  perform pg_advisory_xact_lock(hashtextextended('bakery:retail-order:' || p_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended(clerk::text || ':' || key, 0));
  select * into original from bakery_private.counter_retail_orders where request_id = p_request_id;
  if found then
    if (original.staff_id, original.request) is distinct from (clerk, request) then
      raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
    end if;
    return bakery_private.counter_retail_sale_data(original.order_id);
  end if;
  if exists (select 1 from public.orders where created_by = clerk and request_id = key) then
    raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
  end if;
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if p_account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = p_account_id for update;
    if not found or account.user_id is null then
      raise exception 'Choose an active approved customer account.' using errcode = '22023';
    end if;
  end if;

  details := bakery_private.counter_convert_units(p_lines);
  order_request := jsonb_build_object('items', details -> 'items', 'fulfillment', 'counter',
    'request_id', key, 'payment', case when p_account_id is null then p_tender else 'cash' end);
  quote := bakery_private.validate_growth_order(order_request, true, clerk) -> 'quote';
  if (quote ->> 'subtotal')::bigint is distinct from p_expected_total then
    raise exception 'Retail prices changed. Review the bill before accepting payment.' using errcode = 'PT409';
  end if;
  if p_tender = 'udhar' then
    expected_balance := bakery_private.retail_account_balance(p_account_id, false);
    if account.credit_limit < expected_balance + p_expected_total then
      raise exception 'The sale exceeds the approved Udhar limit.' using errcode = 'PT409';
    end if;
    covered := p_expected_total;
  elsif p_tender = 'store_credit' then
    expected_balance := bakery_private.retail_account_balance(p_account_id, true);
    -- Redeem one complete balance-covered bill. A staff member can make a separate cash sale.
    if expected_balance < p_expected_total then
      raise exception 'The sale exceeds the available store credit.' using errcode = 'PT409';
    end if;
    covered := p_expected_total;
  end if;

  sale_id := (bakery_private.place_growth_order(order_request, clerk, false) ->> 'id')::uuid;
  insert into bakery_private.counter_retail_orders(request_id, staff_id, order_id, request, units)
  values (p_request_id, clerk, sale_id, request, details -> 'units');
  if covered > 0 then
    insert into bakery_private.counter_retail_tenders(order_id, account_id, method, paid_without_cash)
    values (sale_id, p_account_id, p_tender, covered);
    update public.payments p set amount = p.amount - covered where p.order_id = sale_id;
    if p_tender = 'udhar' then
      insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
      values (gen_random_uuid(), p_account_id, day, covered, 'Counter sale ' || sale_id, clerk);
    else
      insert into bakery_private.store_credit_entries(account_id, order_id, amount, staff_id)
      values (p_account_id, sale_id, -covered, clerk);
    end if;
  end if;
  return bakery_private.counter_retail_sale_data(sale_id);
end;
$$;

create or replace function bakery_private.counter_return_settlement(
  p_return uuid, p_order uuid, p_credit_account uuid, p_amount bigint
)
returns text language plpgsql set search_path = '' as $$
declare
  staff uuid := auth.uid();
  tender bakery_private.counter_retail_tenders;
  account bakery_private.shop_credit_accounts;
  credit_account uuid;
  debt bigint;
begin
  select * into tender from bakery_private.counter_retail_tenders where order_id = p_order;
  if tender.account_id is null and p_credit_account is null then
    return 'manual';
  end if;
  if tender.account_id is not null and p_credit_account is not null and tender.account_id <> p_credit_account then
    raise exception 'Account sales must be returned to the original customer.' using errcode = '22023';
  end if;
  credit_account := coalesce(tender.account_id, p_credit_account);
  select * into account from bakery_private.shop_credit_accounts where id = credit_account for update;
  if not found or account.user_id is null then
    raise exception 'Choose an active approved customer account.' using errcode = '22023';
  end if;
  if tender.method = 'udhar' then
    debt := least(p_amount, bakery_private.retail_account_balance(credit_account, false));
    if debt > 0 then
      insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
      values (gen_random_uuid(), credit_account, (now() at time zone 'Asia/Kolkata')::date, -debt,
        'Counter return ' || p_return, staff);
    end if;
    if p_amount > debt then
      insert into bakery_private.store_credit_entries(account_id, order_id, return_id, amount, staff_id)
      values (credit_account, p_order, p_return, p_amount - debt, staff);
    end if;
    return 'udhar';
  end if;
  if p_amount > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, return_id, amount, staff_id)
    values (credit_account, p_order, p_return, p_amount, staff);
  end if;
  return 'store_credit';
end;
$$;

revoke all on function bakery_private.retail_account_balance(uuid,boolean),
  bakery_private.counter_convert_units(jsonb), bakery_private.counter_retail_sale_data(uuid),
  public.get_my_store_credit(), public.counter_retail_options(),
  public.save_counter_unit(uuid,uuid,text,int,boolean), public.get_counter_retail_sale(uuid),
  public.place_retail_counter_order(uuid,jsonb,text,uuid,bigint)
from public, anon, authenticated, service_role;
grant execute on function public.get_my_store_credit(), public.counter_retail_options(),
  public.save_counter_unit(uuid,uuid,text,int,boolean), public.get_counter_retail_sale(uuid),
  public.place_retail_counter_order(uuid,jsonb,text,uuid,bigint) to authenticated;

create function bakery_private.guard_retail_account_deletion()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  account uuid;
begin
  select id into account from bakery_private.shop_credit_accounts where user_id = old.id for update;
  if account is not null and (bakery_private.retail_account_balance(account, false) <> 0 or
      bakery_private.retail_account_balance(account, true) <> 0) then
    raise exception 'Settle the Udhar and store credit balances before deleting this account.' using errcode = 'PT409';
  end if;
  return old;
end;
$$;
create trigger preserve_retail_account_balance before delete on auth.users
for each row execute function bakery_private.guard_retail_account_deletion();
revoke all on function bakery_private.guard_retail_account_deletion() from public, anon, authenticated, service_role;
$bakery_migration_20261201002010$]::text[]);

-- 20261201002020_retail_invoice_templates.sql
create table bakery_private.counter_invoice_template (
  singleton boolean primary key default true check (singleton),
  layout text not null check (layout in ('simple', 'itemized')),
  seller text not null check (length(seller) between 1 and 120),
  address text not null check (length(address) <= 400),
  gstin text not null check (gstin = '' or gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][A-Z0-9]Z[A-Z0-9]$'),
  footer text not null check (length(footer) <= 300)
);
create table bakery_private.retail_product_tax (
  product_id uuid primary key references public.products,
  hsn text not null check (hsn ~ '^([0-9]{4}|[0-9]{6}|[0-9]{8})$'),
  rate_bps int not null check (rate_bps between 0 and 4000)
);
create table bakery_private.counter_invoices (
  order_id uuid primary key references public.orders,
  details jsonb not null check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now()
);
alter table bakery_private.counter_invoice_template enable row level security;
alter table bakery_private.retail_product_tax enable row level security;
alter table bakery_private.counter_invoices enable row level security;
revoke all on bakery_private.counter_invoice_template, bakery_private.retail_product_tax,
  bakery_private.counter_invoices from public, anon, authenticated, service_role;

create function public.counter_invoice_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'template', (select to_jsonb(t) - 'singleton' from bakery_private.counter_invoice_template t),
    'products', coalesce((select jsonb_agg(to_jsonb(t) order by product_id)
      from bakery_private.retail_product_tax t), '[]'::jsonb)
  );
end;
$$;

create function public.save_counter_invoice_template(
  p_layout text, p_seller text, p_address text, p_gstin text, p_footer text
)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  insert into bakery_private.counter_invoice_template(singleton, layout, seller, address, gstin, footer)
  values (true, p_layout, trim(p_seller), trim(coalesce(p_address, '')),
    upper(trim(coalesce(p_gstin, ''))), trim(coalesce(p_footer, '')))
  on conflict (singleton) do update set layout = excluded.layout, seller = excluded.seller,
    address = excluded.address, gstin = excluded.gstin, footer = excluded.footer;
  perform bakery_private.audit('counter.invoice_template_saved', null);
end;
$$;

create function public.save_retail_product_tax(p_product_id uuid, p_hsn text, p_rate_bps int)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if coalesce(trim(p_hsn), '') = '' and p_rate_bps is null then
    delete from bakery_private.retail_product_tax where product_id = p_product_id;
  else
    insert into bakery_private.retail_product_tax(product_id, hsn, rate_bps)
    values (p_product_id, trim(p_hsn), p_rate_bps)
    on conflict (product_id) do update set hsn = excluded.hsn, rate_bps = excluded.rate_bps;
  end if;
  perform bakery_private.audit('counter.product_tax_saved', p_product_id);
end;
$$;

create function bakery_private.snapshot_counter_invoice()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale public.orders;
  template bakery_private.counter_invoice_template;
  lines jsonb;
begin
  if not bakery_private.flag('retail_counter') then return new; end if;
  select * into sale from public.orders where id = new.order_id and fulfillment = 'counter';
  if not found then return new; end if;
  select * into template from bakery_private.counter_invoice_template where singleton;
  if not found then return new; end if;
  select jsonb_agg(jsonb_build_object('product_id', i.product_id, 'name', i.name,
    'quantity', i.quantity, 'unit_price', i.unit_price, 'amount', i.quantity::bigint * i.unit_price,
    'hsn', taxes.hsn, 'rate_bps', taxes.rate_bps,
    'estimated_gst', case when taxes.rate_bps is not null then
      round(i.quantity::numeric * i.unit_price * taxes.rate_bps / (10000 + taxes.rate_bps))::bigint end
  ) order by i.product_id) into lines
  from public.order_items i left join bakery_private.retail_product_tax taxes on taxes.product_id = i.product_id
  where i.order_id = sale.id;
  insert into bakery_private.counter_invoices(order_id, details)
  values (sale.id, jsonb_build_object('order_id', sale.id, 'created_at', sale.created_at,
    'total', sale.total, 'template', to_jsonb(template) - 'singleton', 'lines', lines,
    'gst_estimate_applied_to_total', false));
  return new;
end;
$$;
create trigger record_counter_invoice after insert on public.payments
for each row when (new.provider = 'manual') execute function bakery_private.snapshot_counter_invoice();

create function public.get_counter_invoice(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (select details || jsonb_build_object('tender',
    coalesce(t.method, s.payment), 'paid_without_cash', coalesce(t.paid_without_cash, 0))
    from bakery_private.counter_invoices i join public.orders s on s.id = i.order_id
    left join bakery_private.counter_retail_tenders t on t.order_id = i.order_id
    where i.order_id = p_order);
end;
$$;
revoke all on function public.counter_invoice_options(), public.save_counter_invoice_template(text,text,text,text,text),
  public.save_retail_product_tax(uuid,text,int), bakery_private.snapshot_counter_invoice(),
  public.get_counter_invoice(uuid) from public, anon, authenticated, service_role;
grant execute on function public.counter_invoice_options(), public.save_counter_invoice_template(text,text,text,text,text),
  public.save_retail_product_tax(uuid,text,int), public.get_counter_invoice(uuid) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002020', 'retail_invoice_templates', array[$bakery_migration_20261201002020$
create table bakery_private.counter_invoice_template (
  singleton boolean primary key default true check (singleton),
  layout text not null check (layout in ('simple', 'itemized')),
  seller text not null check (length(seller) between 1 and 120),
  address text not null check (length(address) <= 400),
  gstin text not null check (gstin = '' or gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][A-Z0-9]Z[A-Z0-9]$'),
  footer text not null check (length(footer) <= 300)
);
create table bakery_private.retail_product_tax (
  product_id uuid primary key references public.products,
  hsn text not null check (hsn ~ '^([0-9]{4}|[0-9]{6}|[0-9]{8})$'),
  rate_bps int not null check (rate_bps between 0 and 4000)
);
create table bakery_private.counter_invoices (
  order_id uuid primary key references public.orders,
  details jsonb not null check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now()
);
alter table bakery_private.counter_invoice_template enable row level security;
alter table bakery_private.retail_product_tax enable row level security;
alter table bakery_private.counter_invoices enable row level security;
revoke all on bakery_private.counter_invoice_template, bakery_private.retail_product_tax,
  bakery_private.counter_invoices from public, anon, authenticated, service_role;

create function public.counter_invoice_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'template', (select to_jsonb(t) - 'singleton' from bakery_private.counter_invoice_template t),
    'products', coalesce((select jsonb_agg(to_jsonb(t) order by product_id)
      from bakery_private.retail_product_tax t), '[]'::jsonb)
  );
end;
$$;

create function public.save_counter_invoice_template(
  p_layout text, p_seller text, p_address text, p_gstin text, p_footer text
)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  insert into bakery_private.counter_invoice_template(singleton, layout, seller, address, gstin, footer)
  values (true, p_layout, trim(p_seller), trim(coalesce(p_address, '')),
    upper(trim(coalesce(p_gstin, ''))), trim(coalesce(p_footer, '')))
  on conflict (singleton) do update set layout = excluded.layout, seller = excluded.seller,
    address = excluded.address, gstin = excluded.gstin, footer = excluded.footer;
  perform bakery_private.audit('counter.invoice_template_saved', null);
end;
$$;

create function public.save_retail_product_tax(p_product_id uuid, p_hsn text, p_rate_bps int)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if coalesce(trim(p_hsn), '') = '' and p_rate_bps is null then
    delete from bakery_private.retail_product_tax where product_id = p_product_id;
  else
    insert into bakery_private.retail_product_tax(product_id, hsn, rate_bps)
    values (p_product_id, trim(p_hsn), p_rate_bps)
    on conflict (product_id) do update set hsn = excluded.hsn, rate_bps = excluded.rate_bps;
  end if;
  perform bakery_private.audit('counter.product_tax_saved', p_product_id);
end;
$$;

create function bakery_private.snapshot_counter_invoice()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale public.orders;
  template bakery_private.counter_invoice_template;
  lines jsonb;
begin
  if not bakery_private.flag('retail_counter') then return new; end if;
  select * into sale from public.orders where id = new.order_id and fulfillment = 'counter';
  if not found then return new; end if;
  select * into template from bakery_private.counter_invoice_template where singleton;
  if not found then return new; end if;
  select jsonb_agg(jsonb_build_object('product_id', i.product_id, 'name', i.name,
    'quantity', i.quantity, 'unit_price', i.unit_price, 'amount', i.quantity::bigint * i.unit_price,
    'hsn', taxes.hsn, 'rate_bps', taxes.rate_bps,
    'estimated_gst', case when taxes.rate_bps is not null then
      round(i.quantity::numeric * i.unit_price * taxes.rate_bps / (10000 + taxes.rate_bps))::bigint end
  ) order by i.product_id) into lines
  from public.order_items i left join bakery_private.retail_product_tax taxes on taxes.product_id = i.product_id
  where i.order_id = sale.id;
  insert into bakery_private.counter_invoices(order_id, details)
  values (sale.id, jsonb_build_object('order_id', sale.id, 'created_at', sale.created_at,
    'total', sale.total, 'template', to_jsonb(template) - 'singleton', 'lines', lines,
    'gst_estimate_applied_to_total', false));
  return new;
end;
$$;
create trigger record_counter_invoice after insert on public.payments
for each row when (new.provider = 'manual') execute function bakery_private.snapshot_counter_invoice();

create function public.get_counter_invoice(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (select details || jsonb_build_object('tender',
    coalesce(t.method, s.payment), 'paid_without_cash', coalesce(t.paid_without_cash, 0))
    from bakery_private.counter_invoices i join public.orders s on s.id = i.order_id
    left join bakery_private.counter_retail_tenders t on t.order_id = i.order_id
    where i.order_id = p_order);
end;
$$;
revoke all on function public.counter_invoice_options(), public.save_counter_invoice_template(text,text,text,text,text),
  public.save_retail_product_tax(uuid,text,int), bakery_private.snapshot_counter_invoice(),
  public.get_counter_invoice(uuid) from public, anon, authenticated, service_role;
grant execute on function public.counter_invoice_options(), public.save_counter_invoice_template(text,text,text,text,text),
  public.save_retail_product_tax(uuid,text,int), public.get_counter_invoice(uuid) to authenticated;
$bakery_migration_20261201002020$]::text[]);

-- 20261201002200_growth_online_loyalty.sql
-- The normal checkout transaction locks and allocates the points when it
-- reserves stock. Existing cancellation and refund events reverse them.
insert into public.store_settings (key, value)
values ('loyalty_online_redemption', 'false') on conflict (key) do nothing;

create or replace function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_result jsonb := bakery_private.validate_growth_order_promotions(p_request, p_lock, p_customer_id);
  v_value bigint;
  v_subtotal bigint;
  v_cost bigint;
begin
  if v_points = 0 then
    return v_result;
  end if;

  if p_customer_id is null then
    raise exception 'Sign in to redeem bakery points.' using errcode = '42501';
  end if;
  if not bakery_private.flag('loyalty_redemption') or not bakery_private.flag('loyalty')
    or v_result ->> 'fulfillment' = 'counter'
    or (trim(coalesce(p_request ->> 'request_id', '')) like 'rzp:%'
      and not bakery_private.flag('loyalty_online_redemption'))
    or coalesce(p_request ->> 'request_id', '') like 'recurring:%' then
    raise exception 'Bakery points are unavailable for this order or payment method.' using errcode = '22023';
  end if;
  if v_result ->> 'coupon_code' is not null then
    raise exception 'Choose a coupon or bakery points for this order.' using errcode = '22023';
  end if;
  if p_lock then
    -- A single short write lock also covers referral events that can affect
    -- two wallets. Acquire it after slot, product and coupon locks.
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  end if;
  if v_points > bakery_private.loyalty_balance(p_customer_id) then
    raise exception 'There are not enough bakery points available.' using errcode = '22023';
  end if;
  v_value := v_points::bigint * 100;
  v_subtotal := (v_result #>> '{quote,subtotal}')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> 'lines') as line(quantity bigint, unit_cost bigint);
  if v_value > v_subtotal / 5 or v_value > v_subtotal - v_cost then
    raise exception 'Fewer bakery points can be used for this basket.' using errcode = '22023';
  end if;
  return jsonb_set(v_result, '{quote,discount}', to_jsonb(v_value));
end;
$$;

-- Internal request IDs are available only through their dedicated RPCs.
create or replace function public.place_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
begin
  if v_key like 'rzp:%' or v_key like 'group:%' or v_key like 'retail-exchange:%'
    or v_key like 'retail-sale:%' then
    raise exception 'This checkout reference is reserved.' using errcode = '22023';
  end if;
  return bakery_private.place_growth_order(p_request, auth.uid(), false);
end;
$$;

create or replace function public.reserve_razorpay_order(p_request jsonb)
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
    perform bakery_private.place_growth_order(v_cash, v_user, false);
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

  v_result := bakery_private.place_growth_order(v_cash, v_user, false);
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
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002200', 'growth_online_loyalty', array[$bakery_migration_20261201002200$
-- The normal checkout transaction locks and allocates the points when it
-- reserves stock. Existing cancellation and refund events reverse them.
insert into public.store_settings (key, value)
values ('loyalty_online_redemption', 'false') on conflict (key) do nothing;

create or replace function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_result jsonb := bakery_private.validate_growth_order_promotions(p_request, p_lock, p_customer_id);
  v_value bigint;
  v_subtotal bigint;
  v_cost bigint;
begin
  if v_points = 0 then
    return v_result;
  end if;

  if p_customer_id is null then
    raise exception 'Sign in to redeem bakery points.' using errcode = '42501';
  end if;
  if not bakery_private.flag('loyalty_redemption') or not bakery_private.flag('loyalty')
    or v_result ->> 'fulfillment' = 'counter'
    or (trim(coalesce(p_request ->> 'request_id', '')) like 'rzp:%'
      and not bakery_private.flag('loyalty_online_redemption'))
    or coalesce(p_request ->> 'request_id', '') like 'recurring:%' then
    raise exception 'Bakery points are unavailable for this order or payment method.' using errcode = '22023';
  end if;
  if v_result ->> 'coupon_code' is not null then
    raise exception 'Choose a coupon or bakery points for this order.' using errcode = '22023';
  end if;
  if p_lock then
    -- A single short write lock also covers referral events that can affect
    -- two wallets. Acquire it after slot, product and coupon locks.
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  end if;
  if v_points > bakery_private.loyalty_balance(p_customer_id) then
    raise exception 'There are not enough bakery points available.' using errcode = '22023';
  end if;
  v_value := v_points::bigint * 100;
  v_subtotal := (v_result #>> '{quote,subtotal}')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> 'lines') as line(quantity bigint, unit_cost bigint);
  if v_value > v_subtotal / 5 or v_value > v_subtotal - v_cost then
    raise exception 'Fewer bakery points can be used for this basket.' using errcode = '22023';
  end if;
  return jsonb_set(v_result, '{quote,discount}', to_jsonb(v_value));
end;
$$;

-- Internal request IDs are available only through their dedicated RPCs.
create or replace function public.place_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
begin
  if v_key like 'rzp:%' or v_key like 'group:%' or v_key like 'retail-exchange:%'
    or v_key like 'retail-sale:%' then
    raise exception 'This checkout reference is reserved.' using errcode = '22023';
  end if;
  return bakery_private.place_growth_order(p_request, auth.uid(), false);
end;
$$;

create or replace function public.reserve_razorpay_order(p_request jsonb)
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
    perform bakery_private.place_growth_order(v_cash, v_user, false);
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

  v_result := bakery_private.place_growth_order(v_cash, v_user, false);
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
$bakery_migration_20261201002200$]::text[]);

-- 20261201002210_growth_group_baskets.sql
insert into public.store_settings (key, value)
values ('growth_group_baskets', 'false') on conflict (key) do nothing;

create table bakery_private.growth_groups (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users on delete cascade,
  slot_id uuid not null references public.delivery_slots on delete cascade,
  invite_code uuid not null unique default gen_random_uuid(),
  closed_at timestamptz,
  created_at timestamptz not null default now()
);
create index growth_groups_owner_idx on bakery_private.growth_groups (owner_id, created_at desc);

create table bakery_private.growth_group_members (
  group_id uuid not null references bakery_private.growth_groups on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  address_id uuid references public.customer_addresses on delete set null,
  items jsonb not null default '{}',
  order_id uuid unique references public.orders on delete set null,
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
create index growth_group_members_user_idx on bakery_private.growth_group_members (user_id);
alter table bakery_private.growth_groups enable row level security;
alter table bakery_private.growth_group_members enable row level security;
revoke all on bakery_private.growth_groups, bakery_private.growth_group_members
  from public, anon, authenticated, service_role;

create function public.list_my_growth_groups()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(result.group_data order by result.starts_at desc), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'id', g.id, 'starts_at', s.starts_at, 'society', coalesce(a.name, ''),
      'slot_id', g.slot_id, 'zone_id', s.zone_id, 'owner', g.owner_id = m.user_id,
      'invite_code', case when g.owner_id = m.user_id and g.closed_at is null
        and s.starts_at > now() and s.active and a.active then g.invite_code end,
      'accepting_members', g.closed_at is null and s.starts_at > now() and s.active and a.active,
      'open_for_orders', s.starts_at > now() and s.active and a.active,
      'member_count', (
        select count(*) from bakery_private.growth_group_members other where other.group_id = g.id
      ),
      'my_items', m.items, 'my_address_id', m.address_id, 'my_order_id', m.order_id,
      'my_order_status', o.status, 'my_order_paid', coalesce(o.paid, false),
      'my_total', o.total
    ) as group_data, s.starts_at
    from bakery_private.growth_group_members m
    join bakery_private.growth_groups g on g.id = m.group_id
    join public.delivery_slots s on s.id = g.slot_id
    join public.societies a on a.id = s.society_id
    left join public.orders o on o.id = m.order_id and o.user_id = m.user_id
    where m.user_id = auth.uid()
    order by s.starts_at desc
    limit 20
  ) result;
$$;

create function public.create_growth_group(p_slot_id uuid, p_address_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
begin
  if not bakery_private.flag('growth_group_baskets') or not bakery_private.flag('society_delivery') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('growth-group-owner:' || v_user::text, 0));
  if (
    select count(*) from bakery_private.growth_groups g
    join public.delivery_slots s on s.id = g.slot_id
    where g.owner_id = v_user and g.closed_at is null and s.starts_at > now()
  ) >= 5 then
    raise exception 'Close an existing group before creating another.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.delivery_slots s
    join public.societies a on a.id = s.society_id and a.active and a.zone_id = s.zone_id
    join public.delivery_zones z on z.id = s.zone_id and z.active
    join public.customer_addresses address on address.zone_id = s.zone_id and address.user_id = v_user
    where s.id = p_slot_id and s.active and s.starts_at > now() and address.id = p_address_id
      and bakery_private.match_area(address.line, a.name) > 0
  ) then
    raise exception 'Choose a society slot for your saved address.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_groups (owner_id, slot_id) values (v_user, p_slot_id)
  returning id into v_id;
  insert into bakery_private.growth_group_members (group_id, user_id, address_id)
  values (v_id, v_user, p_address_id);
  return v_id;
end;
$$;

create function public.join_growth_group(p_invite_code uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group uuid;
begin
  if not bakery_private.flag('growth_group_baskets') or not bakery_private.flag('society_delivery') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  select g.id into v_group
  from bakery_private.growth_groups g
  join public.delivery_slots s on s.id = g.slot_id
  join public.societies a on a.id = s.society_id and a.active
  where g.invite_code = p_invite_code and g.closed_at is null and s.active and s.starts_at > now()
  for update of g;
  if not found then raise exception 'This invitation is unavailable.' using errcode = '22023'; end if;
  if exists (select 1 from bakery_private.growth_group_members where group_id = v_group and user_id = v_user) then
    return v_group;
  end if;
  if (select count(*) from bakery_private.growth_group_members where group_id = v_group) >= 32 then
    raise exception 'This group is full.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_group_members (group_id, user_id) values (v_group, v_user);
  return v_group;
end;
$$;

create function public.close_growth_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update bakery_private.growth_groups set closed_at = coalesce(closed_at, now())
  where id = p_group_id and owner_id = bakery_private.growth_actor();
  if not found then raise exception 'This group is unavailable.' using errcode = '22023'; end if;
end;
$$;

create function bakery_private.growth_group_request(p_group uuid, p_slot uuid, p_address uuid, p_items jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('request_id', 'group:' || p_group::text, 'fulfillment', 'society',
    'slot', p_slot, 'address_id', p_address, 'items', p_items);
$$;

create function public.save_growth_group_basket(p_group_id uuid, p_address_id uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group bakery_private.growth_groups;
  v_quote jsonb;
begin
  if not bakery_private.flag('growth_group_baskets') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  select g.* into v_group from bakery_private.growth_groups g
  join bakery_private.growth_group_members m on m.group_id = g.id
  where g.id = p_group_id and m.user_id = v_user and m.order_id is null for update of g;
  if not found or p_address_id is null then
    raise exception 'This basket or saved address is unavailable.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_items) is distinct from 'object' or octet_length(p_items::text) > 10000 then
    raise exception 'Choose a valid basket.' using errcode = '22023';
  end if;
  v_quote := bakery_private.validate_growth_order(
    bakery_private.growth_group_request(v_group.id, v_group.slot_id, p_address_id, p_items), false, v_user
  ) -> 'quote';
  update bakery_private.growth_group_members set items = p_items, address_id = p_address_id
  where group_id = p_group_id and user_id = v_user;
  return v_quote;
end;
$$;

create function public.place_growth_group_basket(p_group_id uuid, p_expected_total bigint)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group bakery_private.growth_groups;
  v_member bakery_private.growth_group_members;
  v_order uuid;
  v_request jsonb;
  v_quote jsonb;
begin
  select g.* into v_group from bakery_private.growth_groups g
    join bakery_private.growth_group_members m on m.group_id = g.id
    where g.id = p_group_id and m.user_id = v_user for update of g;
  if not found then raise exception 'This basket is unavailable.' using errcode = '22023'; end if;
  select * into strict v_member from bakery_private.growth_group_members
    where group_id = p_group_id and user_id = v_user;
  if v_member.order_id is not null then return v_member.order_id; end if;
  if not bakery_private.flag('growth_group_baskets') or v_member.address_id is null or v_member.items = '{}' then
    raise exception 'Save your basket before placing the order.' using errcode = '22023';
  end if;
  v_request := bakery_private.growth_group_request(
    v_group.id, v_group.slot_id, v_member.address_id, v_member.items
  );
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || (v_request ->> 'request_id'), 0));
  perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
  v_quote := bakery_private.validate_growth_order(v_request, true, v_user) -> 'quote';
  if p_expected_total is distinct from (
    (v_quote ->> 'subtotal')::bigint + (v_quote ->> 'delivery')::bigint - (v_quote ->> 'discount')::bigint
  ) then
    raise exception 'The basket price changed. Review your basket again.' using errcode = '22023';
  end if;
  v_order := (bakery_private.place_growth_order(v_request, v_user, false) ->> 'id')::uuid;
  update bakery_private.growth_group_members set order_id = v_order where group_id = p_group_id and user_id = v_user;
  return v_order;
end;
$$;

revoke all on function bakery_private.growth_group_request(uuid, uuid, uuid, jsonb),
  public.list_my_growth_groups(), public.create_growth_group(uuid, uuid), public.join_growth_group(uuid),
  public.close_growth_group(uuid), public.save_growth_group_basket(uuid, uuid, jsonb),
  public.place_growth_group_basket(uuid, bigint) from public, anon, authenticated, service_role;
grant execute on function public.list_my_growth_groups(), public.create_growth_group(uuid, uuid),
  public.join_growth_group(uuid), public.close_growth_group(uuid), public.save_growth_group_basket(uuid, uuid, jsonb),
  public.place_growth_group_basket(uuid, bigint) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002210', 'growth_group_baskets', array[$bakery_migration_20261201002210$
insert into public.store_settings (key, value)
values ('growth_group_baskets', 'false') on conflict (key) do nothing;

create table bakery_private.growth_groups (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users on delete cascade,
  slot_id uuid not null references public.delivery_slots on delete cascade,
  invite_code uuid not null unique default gen_random_uuid(),
  closed_at timestamptz,
  created_at timestamptz not null default now()
);
create index growth_groups_owner_idx on bakery_private.growth_groups (owner_id, created_at desc);

create table bakery_private.growth_group_members (
  group_id uuid not null references bakery_private.growth_groups on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  address_id uuid references public.customer_addresses on delete set null,
  items jsonb not null default '{}',
  order_id uuid unique references public.orders on delete set null,
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
create index growth_group_members_user_idx on bakery_private.growth_group_members (user_id);
alter table bakery_private.growth_groups enable row level security;
alter table bakery_private.growth_group_members enable row level security;
revoke all on bakery_private.growth_groups, bakery_private.growth_group_members
  from public, anon, authenticated, service_role;

create function public.list_my_growth_groups()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(result.group_data order by result.starts_at desc), '[]'::jsonb)
  from (
    select jsonb_build_object(
      'id', g.id, 'starts_at', s.starts_at, 'society', coalesce(a.name, ''),
      'slot_id', g.slot_id, 'zone_id', s.zone_id, 'owner', g.owner_id = m.user_id,
      'invite_code', case when g.owner_id = m.user_id and g.closed_at is null
        and s.starts_at > now() and s.active and a.active then g.invite_code end,
      'accepting_members', g.closed_at is null and s.starts_at > now() and s.active and a.active,
      'open_for_orders', s.starts_at > now() and s.active and a.active,
      'member_count', (
        select count(*) from bakery_private.growth_group_members other where other.group_id = g.id
      ),
      'my_items', m.items, 'my_address_id', m.address_id, 'my_order_id', m.order_id,
      'my_order_status', o.status, 'my_order_paid', coalesce(o.paid, false),
      'my_total', o.total
    ) as group_data, s.starts_at
    from bakery_private.growth_group_members m
    join bakery_private.growth_groups g on g.id = m.group_id
    join public.delivery_slots s on s.id = g.slot_id
    join public.societies a on a.id = s.society_id
    left join public.orders o on o.id = m.order_id and o.user_id = m.user_id
    where m.user_id = auth.uid()
    order by s.starts_at desc
    limit 20
  ) result;
$$;

create function public.create_growth_group(p_slot_id uuid, p_address_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
begin
  if not bakery_private.flag('growth_group_baskets') or not bakery_private.flag('society_delivery') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('growth-group-owner:' || v_user::text, 0));
  if (
    select count(*) from bakery_private.growth_groups g
    join public.delivery_slots s on s.id = g.slot_id
    where g.owner_id = v_user and g.closed_at is null and s.starts_at > now()
  ) >= 5 then
    raise exception 'Close an existing group before creating another.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.delivery_slots s
    join public.societies a on a.id = s.society_id and a.active and a.zone_id = s.zone_id
    join public.delivery_zones z on z.id = s.zone_id and z.active
    join public.customer_addresses address on address.zone_id = s.zone_id and address.user_id = v_user
    where s.id = p_slot_id and s.active and s.starts_at > now() and address.id = p_address_id
      and bakery_private.match_area(address.line, a.name) > 0
  ) then
    raise exception 'Choose a society slot for your saved address.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_groups (owner_id, slot_id) values (v_user, p_slot_id)
  returning id into v_id;
  insert into bakery_private.growth_group_members (group_id, user_id, address_id)
  values (v_id, v_user, p_address_id);
  return v_id;
end;
$$;

create function public.join_growth_group(p_invite_code uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group uuid;
begin
  if not bakery_private.flag('growth_group_baskets') or not bakery_private.flag('society_delivery') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  select g.id into v_group
  from bakery_private.growth_groups g
  join public.delivery_slots s on s.id = g.slot_id
  join public.societies a on a.id = s.society_id and a.active
  where g.invite_code = p_invite_code and g.closed_at is null and s.active and s.starts_at > now()
  for update of g;
  if not found then raise exception 'This invitation is unavailable.' using errcode = '22023'; end if;
  if exists (select 1 from bakery_private.growth_group_members where group_id = v_group and user_id = v_user) then
    return v_group;
  end if;
  if (select count(*) from bakery_private.growth_group_members where group_id = v_group) >= 32 then
    raise exception 'This group is full.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_group_members (group_id, user_id) values (v_group, v_user);
  return v_group;
end;
$$;

create function public.close_growth_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update bakery_private.growth_groups set closed_at = coalesce(closed_at, now())
  where id = p_group_id and owner_id = bakery_private.growth_actor();
  if not found then raise exception 'This group is unavailable.' using errcode = '22023'; end if;
end;
$$;

create function bakery_private.growth_group_request(p_group uuid, p_slot uuid, p_address uuid, p_items jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('request_id', 'group:' || p_group::text, 'fulfillment', 'society',
    'slot', p_slot, 'address_id', p_address, 'items', p_items);
$$;

create function public.save_growth_group_basket(p_group_id uuid, p_address_id uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group bakery_private.growth_groups;
  v_quote jsonb;
begin
  if not bakery_private.flag('growth_group_baskets') then
    raise exception 'Society group baskets are unavailable.' using errcode = '22023';
  end if;
  select g.* into v_group from bakery_private.growth_groups g
  join bakery_private.growth_group_members m on m.group_id = g.id
  where g.id = p_group_id and m.user_id = v_user and m.order_id is null for update of g;
  if not found or p_address_id is null then
    raise exception 'This basket or saved address is unavailable.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_items) is distinct from 'object' or octet_length(p_items::text) > 10000 then
    raise exception 'Choose a valid basket.' using errcode = '22023';
  end if;
  v_quote := bakery_private.validate_growth_order(
    bakery_private.growth_group_request(v_group.id, v_group.slot_id, p_address_id, p_items), false, v_user
  ) -> 'quote';
  update bakery_private.growth_group_members set items = p_items, address_id = p_address_id
  where group_id = p_group_id and user_id = v_user;
  return v_quote;
end;
$$;

create function public.place_growth_group_basket(p_group_id uuid, p_expected_total bigint)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_group bakery_private.growth_groups;
  v_member bakery_private.growth_group_members;
  v_order uuid;
  v_request jsonb;
  v_quote jsonb;
begin
  select g.* into v_group from bakery_private.growth_groups g
    join bakery_private.growth_group_members m on m.group_id = g.id
    where g.id = p_group_id and m.user_id = v_user for update of g;
  if not found then raise exception 'This basket is unavailable.' using errcode = '22023'; end if;
  select * into strict v_member from bakery_private.growth_group_members
    where group_id = p_group_id and user_id = v_user;
  if v_member.order_id is not null then return v_member.order_id; end if;
  if not bakery_private.flag('growth_group_baskets') or v_member.address_id is null or v_member.items = '{}' then
    raise exception 'Save your basket before placing the order.' using errcode = '22023';
  end if;
  v_request := bakery_private.growth_group_request(
    v_group.id, v_group.slot_id, v_member.address_id, v_member.items
  );
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || (v_request ->> 'request_id'), 0));
  perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
  v_quote := bakery_private.validate_growth_order(v_request, true, v_user) -> 'quote';
  if p_expected_total is distinct from (
    (v_quote ->> 'subtotal')::bigint + (v_quote ->> 'delivery')::bigint - (v_quote ->> 'discount')::bigint
  ) then
    raise exception 'The basket price changed. Review your basket again.' using errcode = '22023';
  end if;
  v_order := (bakery_private.place_growth_order(v_request, v_user, false) ->> 'id')::uuid;
  update bakery_private.growth_group_members set order_id = v_order where group_id = p_group_id and user_id = v_user;
  return v_order;
end;
$$;

revoke all on function bakery_private.growth_group_request(uuid, uuid, uuid, jsonb),
  public.list_my_growth_groups(), public.create_growth_group(uuid, uuid), public.join_growth_group(uuid),
  public.close_growth_group(uuid), public.save_growth_group_basket(uuid, uuid, jsonb),
  public.place_growth_group_basket(uuid, bigint) from public, anon, authenticated, service_role;
grant execute on function public.list_my_growth_groups(), public.create_growth_group(uuid, uuid),
  public.join_growth_group(uuid), public.close_growth_group(uuid), public.save_growth_group_basket(uuid, uuid, jsonb),
  public.place_growth_group_basket(uuid, bigint) to authenticated;
$bakery_migration_20261201002210$]::text[]);

-- 20261201002220_growth_cart_reminders.sql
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
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002220', 'growth_cart_reminders', array[$bakery_migration_20261201002220$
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
$bakery_migration_20261201002220$]::text[]);

-- 20261201002230_growth_membership_and_referrals.sql
insert into public.store_settings (key, value) values
  ('growth_referral_checks', 'false'), ('growth_membership_discounts', 'false')
on conflict (key) do nothing;

alter table bakery_private.growth_membership_programs add column discount_percent integer not null default 0
  check (discount_percent between 0 and 10);

create function public.save_growth_membership_benefits(
  p_id uuid, p_title text, p_details text, p_active boolean, p_discount_percent integer
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if p_discount_percent is null or p_discount_percent not between 0 and 10 then
    raise exception 'Choose a membership discount from 0 to 10 percent.' using errcode = '22023';
  end if;
  v_id := public.save_growth_membership(p_id, p_title, p_details, p_active);
  update bakery_private.growth_membership_programs set discount_percent = p_discount_percent where id = v_id;
  return v_id;
end;
$$;

alter function bakery_private.validate_growth_order(jsonb, boolean, uuid) rename to validate_growth_order_loyalty;

create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_result jsonb := bakery_private.validate_growth_order_loyalty(p_request, p_lock, p_customer_id);
  v_percent integer;
  v_subtotal bigint;
  v_cost bigint;
  v_discount bigint;
begin
  if p_customer_id is null or not bakery_private.flag('growth_memberships')
      or not bakery_private.flag('growth_membership_discounts')
      or v_result ->> 'fulfillment' = 'counter'
      or v_result ->> 'coupon_code' is not null
      or bakery_private.checkout_loyalty_points(p_request) > 0 then
    return v_result;
  end if;
  if p_lock then
    select p.discount_percent into v_percent
    from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
    where m.user_id = p_customer_id and p.active for share of m, p;
  else
    select p.discount_percent into v_percent
    from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
    where m.user_id = p_customer_id and p.active;
  end if;
  if coalesce(v_percent, 0) = 0 then return v_result; end if;
  v_subtotal := (v_result #>> '{quote,subtotal}')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> 'lines') as line(quantity bigint, unit_cost bigint);
  v_discount := greatest(0, least(v_subtotal * v_percent / 100, v_subtotal - v_cost));
  return jsonb_set(v_result, '{quote,discount}', to_jsonb(v_discount));
end;
$$;

revoke all on function bakery_private.validate_growth_order(jsonb, boolean, uuid),
  bakery_private.validate_growth_order_loyalty(jsonb, boolean, uuid),
  public.save_growth_membership_benefits(uuid,text,text,boolean,integer)
from public, anon, authenticated, service_role;
grant execute on function public.save_growth_membership_benefits(uuid,text,text,boolean,integer) to authenticated;

create or replace function public.get_growth_retention()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  return jsonb_build_object(
    'programs', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.title, p.id) from (
        select id, title, details, discount_percent from bakery_private.growth_membership_programs
        where active and bakery_private.flag('growth_memberships')
        order by title, id limit 30
      ) p
    ), '[]'::jsonb),
    'membership', (select jsonb_build_object('id', p.id, 'title', p.title, 'details', p.details, 'discount_percent', p.discount_percent, 'active', p.active)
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


create or replace function bakery_private.growth_order_event()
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
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points, case kind
      when 'order_earn' then 'order_reversal'
      when 'referral_earn' then 'referral_reversal'
      else 'redemption_reversal' end
    from public.loyalty_transactions
    where order_id = new.id and kind in ('order_earn', 'referral_earn', 'redeem')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> 'delivered' or not new.paid
    or (old.status = 'delivered' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || new.user_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  if bakery_private.flag('loyalty') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = 'loyalty_paise_per_point'
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
      values (new.user_id, new.id, v_points, 'order_earn', now() + interval '365 days')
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
        and (not bakery_private.flag('growth_referral_checks') or (
          new.subtotal - new.discount >= 10000 and not exists (
            select 1 from public.orders own
            where own.user_id = referrals.referrer_id and own.paid
              and length(regexp_replace(new.phone, '[^0-9]', '', 'g')) >= 10
              and right(regexp_replace(own.phone, '[^0-9]', '', 'g'), 10)
                = right(regexp_replace(new.phone, '[^0-9]', '', 'g'), 10)
          ) and (
            select count(*) from public.loyalty_transactions prior
            where prior.user_id = referrals.referrer_id and prior.kind = 'referral_earn'
              and prior.created_at >= now() - interval '30 days'
          ) < 5
        ))
      returning referrer_id into v_referrer;
    end if;
    if v_referrer is not null then
      v_points := coalesce((
        select value::integer from public.store_settings where key = 'referral_bonus_points'
      ), 50);
      if v_points > 0 then
        insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
        values (new.user_id, new.id, v_points, 'referral_earn', now() + interval '365 days'),
          (v_referrer, new.id, v_points, 'referral_earn', now() + interval '365 days') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$;


create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns',
    'loyalty_online_redemption', 'growth_group_baskets', 'growth_cart_reminders', 'growth_referral_checks',
    'growth_membership_discounts'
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
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns',
    'loyalty_online_redemption', 'growth_group_baskets', 'growth_cart_reminders', 'growth_referral_checks',
    'growth_membership_discounts'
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
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002230', 'growth_membership_and_referrals', array[$bakery_migration_20261201002230$
insert into public.store_settings (key, value) values
  ('growth_referral_checks', 'false'), ('growth_membership_discounts', 'false')
on conflict (key) do nothing;

alter table bakery_private.growth_membership_programs add column discount_percent integer not null default 0
  check (discount_percent between 0 and 10);

create function public.save_growth_membership_benefits(
  p_id uuid, p_title text, p_details text, p_active boolean, p_discount_percent integer
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if p_discount_percent is null or p_discount_percent not between 0 and 10 then
    raise exception 'Choose a membership discount from 0 to 10 percent.' using errcode = '22023';
  end if;
  v_id := public.save_growth_membership(p_id, p_title, p_details, p_active);
  update bakery_private.growth_membership_programs set discount_percent = p_discount_percent where id = v_id;
  return v_id;
end;
$$;

alter function bakery_private.validate_growth_order(jsonb, boolean, uuid) rename to validate_growth_order_loyalty;

create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_result jsonb := bakery_private.validate_growth_order_loyalty(p_request, p_lock, p_customer_id);
  v_percent integer;
  v_subtotal bigint;
  v_cost bigint;
  v_discount bigint;
begin
  if p_customer_id is null or not bakery_private.flag('growth_memberships')
      or not bakery_private.flag('growth_membership_discounts')
      or v_result ->> 'fulfillment' = 'counter'
      or v_result ->> 'coupon_code' is not null
      or bakery_private.checkout_loyalty_points(p_request) > 0 then
    return v_result;
  end if;
  if p_lock then
    select p.discount_percent into v_percent
    from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
    where m.user_id = p_customer_id and p.active for share of m, p;
  else
    select p.discount_percent into v_percent
    from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
    where m.user_id = p_customer_id and p.active;
  end if;
  if coalesce(v_percent, 0) = 0 then return v_result; end if;
  v_subtotal := (v_result #>> '{quote,subtotal}')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> 'lines') as line(quantity bigint, unit_cost bigint);
  v_discount := greatest(0, least(v_subtotal * v_percent / 100, v_subtotal - v_cost));
  return jsonb_set(v_result, '{quote,discount}', to_jsonb(v_discount));
end;
$$;

revoke all on function bakery_private.validate_growth_order(jsonb, boolean, uuid),
  bakery_private.validate_growth_order_loyalty(jsonb, boolean, uuid),
  public.save_growth_membership_benefits(uuid,text,text,boolean,integer)
from public, anon, authenticated, service_role;
grant execute on function public.save_growth_membership_benefits(uuid,text,text,boolean,integer) to authenticated;

create or replace function public.get_growth_retention()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  return jsonb_build_object(
    'programs', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.title, p.id) from (
        select id, title, details, discount_percent from bakery_private.growth_membership_programs
        where active and bakery_private.flag('growth_memberships')
        order by title, id limit 30
      ) p
    ), '[]'::jsonb),
    'membership', (select jsonb_build_object('id', p.id, 'title', p.title, 'details', p.details, 'discount_percent', p.discount_percent, 'active', p.active)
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


create or replace function bakery_private.growth_order_event()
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
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points, case kind
      when 'order_earn' then 'order_reversal'
      when 'referral_earn' then 'referral_reversal'
      else 'redemption_reversal' end
    from public.loyalty_transactions
    where order_id = new.id and kind in ('order_earn', 'referral_earn', 'redeem')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> 'delivered' or not new.paid
    or (old.status = 'delivered' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || new.user_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  if bakery_private.flag('loyalty') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = 'loyalty_paise_per_point'
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
      values (new.user_id, new.id, v_points, 'order_earn', now() + interval '365 days')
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
        and (not bakery_private.flag('growth_referral_checks') or (
          new.subtotal - new.discount >= 10000 and not exists (
            select 1 from public.orders own
            where own.user_id = referrals.referrer_id and own.paid
              and length(regexp_replace(new.phone, '[^0-9]', '', 'g')) >= 10
              and right(regexp_replace(own.phone, '[^0-9]', '', 'g'), 10)
                = right(regexp_replace(new.phone, '[^0-9]', '', 'g'), 10)
          ) and (
            select count(*) from public.loyalty_transactions prior
            where prior.user_id = referrals.referrer_id and prior.kind = 'referral_earn'
              and prior.created_at >= now() - interval '30 days'
          ) < 5
        ))
      returning referrer_id into v_referrer;
    end if;
    if v_referrer is not null then
      v_points := coalesce((
        select value::integer from public.store_settings where key = 'referral_bonus_points'
      ), 50);
      if v_points > 0 then
        insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
        values (new.user_id, new.id, v_points, 'referral_earn', now() + interval '365 days'),
          (v_referrer, new.id, v_points, 'referral_earn', now() + interval '365 days') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$;


create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns',
    'loyalty_online_redemption', 'growth_group_baskets', 'growth_cart_reminders', 'growth_referral_checks',
    'growth_membership_discounts'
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
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns',
    'loyalty_online_redemption', 'growth_group_baskets', 'growth_cart_reminders', 'growth_referral_checks',
    'growth_membership_discounts'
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
$bakery_migration_20261201002230$]::text[]);

-- 20261201002400_shop_opening_stock.sql
create table bakery_private.opening_stock_imports (
  request_id uuid primary key,
  actor_id uuid references auth.users on delete set null,
  rows jsonb not null,
  created_at timestamptz not null default now()
);
alter table bakery_private.opening_stock_imports enable row level security;
revoke all on bakery_private.opening_stock_imports from public, anon, authenticated, service_role;

create function public.import_shop_opening_stock(
  p_request_id uuid, p_rows jsonb, p_preview boolean
)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_previous bakery_private.opening_stock_imports;
  v_product_ids uuid[] := '{}';
  v_product_id uuid;
  v_item record;
  v_count integer;
begin
  if p_request_id is null or p_preview is null
    or jsonb_typeof(p_rows) is distinct from 'array'
    or octet_length(p_rows::text) > 25000 then
    raise exception 'Invalid opening stock file.' using errcode = '22023';
  end if;
  v_count := jsonb_array_length(p_rows);
  if v_count not between 1 and 200 then
    raise exception 'Import 1 to 200 stock rows per file.' using errcode = '22023';
  end if;

  if not p_preview then
    perform pg_advisory_xact_lock(hashtextextended('shop-opening-stock:' || p_request_id::text, 0));
    select * into v_previous from bakery_private.opening_stock_imports where request_id = p_request_id;
    if found then
      if v_previous.actor_id is distinct from v_actor or v_previous.rows is distinct from p_rows then
        raise exception 'This opening stock import ID is already in use.' using errcode = 'PT409';
      end if;
      return v_count;
    end if;
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    where jsonb_typeof(row) is distinct from 'object'
      or jsonb_typeof(row -> 'barcode') is distinct from 'string'
      or row ->> 'barcode' !~ '^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$'
      or jsonb_typeof(row -> 'quantity') is distinct from 'number'
      or row ->> 'quantity' !~ '^[1-9][0-9]{0,5}$'
      or (row ->> 'expiry_date' is not null and (
        jsonb_typeof(row -> 'expiry_date') is distinct from 'string'
        or row ->> 'expiry_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      ))
  ) then
    raise exception 'Opening stock requires a barcode, a positive whole quantity and an optional expiry date.'
      using errcode = '22023';
  end if;

  if (select count(distinct row ->> 'barcode') from jsonb_array_elements(p_rows) row) <> v_count then
    raise exception 'An opening stock barcode is repeated.' using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    where (row ->> 'expiry_date')::date < (now() at time zone 'Asia/Kolkata')::date
  ) then
    raise exception 'Opening stock expiry dates must be today or later.' using errcode = '22023';
  end if;

  -- Use the same product locks as checkout, purchasing and stock adjustment.
  -- Collect all product IDs before checking any batches or writing stock.
  if p_preview then
    select coalesce(array_agg(p.id), '{}') into v_product_ids
    from public.products p
    join jsonb_array_elements(p_rows) row on p.barcode = row ->> 'barcode';
  else
    for v_product_id in
      select p.id from public.products p
      join jsonb_array_elements(p_rows) row on p.barcode = row ->> 'barcode'
      order by p.id
      for update of p
    loop
      v_product_ids := array_append(v_product_ids, v_product_id);
    end loop;
  end if;

  if cardinality(v_product_ids) <> v_count then
    raise exception 'An opening stock barcode is missing from the catalogue.' using errcode = '22023';
  end if;
  if exists (select 1 from public.inventory_batches where product_id = any(v_product_ids)) then
    raise exception 'Opening stock is only available before a product has any stock history.' using errcode = 'PT409';
  end if;
  if p_preview then
    return v_count;
  end if;

  for v_item in
    select p.id, (row ->> 'quantity')::integer as quantity,
      (((row ->> 'expiry_date')::date + 1)::timestamp at time zone 'Asia/Kolkata') as expires_at
    from public.products p
    join jsonb_array_elements(p_rows) row on p.barcode = row ->> 'barcode'
    where p.id = any(v_product_ids)
    order by p.id
  loop
    perform public.adjust_stock(v_item.id, v_item.quantity, 'Opening stock', v_item.expires_at);
  end loop;
  insert into bakery_private.opening_stock_imports (request_id, actor_id, rows)
  values (p_request_id, v_actor, p_rows);
  perform bakery_private.audit('inventory.opening_stock_imported', null, jsonb_build_object(
    'request_id', p_request_id, 'count', v_count
  ));
  return v_count;
end;
$$;

revoke execute on function public.import_shop_opening_stock(uuid, jsonb, boolean)
from public, anon, authenticated, service_role;
grant execute on function public.import_shop_opening_stock(uuid, jsonb, boolean) to authenticated;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002400', 'shop_opening_stock', array[$bakery_migration_20261201002400$
create table bakery_private.opening_stock_imports (
  request_id uuid primary key,
  actor_id uuid references auth.users on delete set null,
  rows jsonb not null,
  created_at timestamptz not null default now()
);
alter table bakery_private.opening_stock_imports enable row level security;
revoke all on bakery_private.opening_stock_imports from public, anon, authenticated, service_role;

create function public.import_shop_opening_stock(
  p_request_id uuid, p_rows jsonb, p_preview boolean
)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_previous bakery_private.opening_stock_imports;
  v_product_ids uuid[] := '{}';
  v_product_id uuid;
  v_item record;
  v_count integer;
begin
  if p_request_id is null or p_preview is null
    or jsonb_typeof(p_rows) is distinct from 'array'
    or octet_length(p_rows::text) > 25000 then
    raise exception 'Invalid opening stock file.' using errcode = '22023';
  end if;
  v_count := jsonb_array_length(p_rows);
  if v_count not between 1 and 200 then
    raise exception 'Import 1 to 200 stock rows per file.' using errcode = '22023';
  end if;

  if not p_preview then
    perform pg_advisory_xact_lock(hashtextextended('shop-opening-stock:' || p_request_id::text, 0));
    select * into v_previous from bakery_private.opening_stock_imports where request_id = p_request_id;
    if found then
      if v_previous.actor_id is distinct from v_actor or v_previous.rows is distinct from p_rows then
        raise exception 'This opening stock import ID is already in use.' using errcode = 'PT409';
      end if;
      return v_count;
    end if;
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    where jsonb_typeof(row) is distinct from 'object'
      or jsonb_typeof(row -> 'barcode') is distinct from 'string'
      or row ->> 'barcode' !~ '^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$'
      or jsonb_typeof(row -> 'quantity') is distinct from 'number'
      or row ->> 'quantity' !~ '^[1-9][0-9]{0,5}$'
      or (row ->> 'expiry_date' is not null and (
        jsonb_typeof(row -> 'expiry_date') is distinct from 'string'
        or row ->> 'expiry_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      ))
  ) then
    raise exception 'Opening stock requires a barcode, a positive whole quantity and an optional expiry date.'
      using errcode = '22023';
  end if;

  if (select count(distinct row ->> 'barcode') from jsonb_array_elements(p_rows) row) <> v_count then
    raise exception 'An opening stock barcode is repeated.' using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    where (row ->> 'expiry_date')::date < (now() at time zone 'Asia/Kolkata')::date
  ) then
    raise exception 'Opening stock expiry dates must be today or later.' using errcode = '22023';
  end if;

  -- Use the same product locks as checkout, purchasing and stock adjustment.
  -- Collect all product IDs before checking any batches or writing stock.
  if p_preview then
    select coalesce(array_agg(p.id), '{}') into v_product_ids
    from public.products p
    join jsonb_array_elements(p_rows) row on p.barcode = row ->> 'barcode';
  else
    for v_product_id in
      select p.id from public.products p
      join jsonb_array_elements(p_rows) row on p.barcode = row ->> 'barcode'
      order by p.id
      for update of p
    loop
      v_product_ids := array_append(v_product_ids, v_product_id);
    end loop;
  end if;

  if cardinality(v_product_ids) <> v_count then
    raise exception 'An opening stock barcode is missing from the catalogue.' using errcode = '22023';
  end if;
  if exists (select 1 from public.inventory_batches where product_id = any(v_product_ids)) then
    raise exception 'Opening stock is only available before a product has any stock history.' using errcode = 'PT409';
  end if;
  if p_preview then
    return v_count;
  end if;

  for v_item in
    select p.id, (row ->> 'quantity')::integer as quantity,
      (((row ->> 'expiry_date')::date + 1)::timestamp at time zone 'Asia/Kolkata') as expires_at
    from public.products p
    join jsonb_array_elements(p_rows) row on p.barcode = row ->> 'barcode'
    where p.id = any(v_product_ids)
    order by p.id
  loop
    perform public.adjust_stock(v_item.id, v_item.quantity, 'Opening stock', v_item.expires_at);
  end loop;
  insert into bakery_private.opening_stock_imports (request_id, actor_id, rows)
  values (p_request_id, v_actor, p_rows);
  perform bakery_private.audit('inventory.opening_stock_imported', null, jsonb_build_object(
    'request_id', p_request_id, 'count', v_count
  ));
  return v_count;
end;
$$;

revoke execute on function public.import_shop_opening_stock(uuid, jsonb, boolean)
from public, anon, authenticated, service_role;
grant execute on function public.import_shop_opening_stock(uuid, jsonb, boolean) to authenticated;
$bakery_migration_20261201002400$]::text[]);

-- 20261201002500_bakery_owner_analytics.sql
create table bakery_private.analytics_daily_goals (
  day date primary key check (isfinite(day)),
  revenue_goal_paise bigint check (revenue_goal_paise between 1 and 100000000000),
  margin_goal_bps integer check (margin_goal_bps between 0 and 10000),
  check (revenue_goal_paise is not null or margin_goal_bps is not null)
);

alter table bakery_private.analytics_daily_goals enable row level security;
revoke all on bakery_private.analytics_daily_goals from public, anon, authenticated, service_role;

create function public.set_bakery_owner_day_goals(p_day date, p_revenue_goal_paise bigint, p_margin_goal_bps integer)
returns void language plpgsql security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    raise exception 'Business analytics is disabled.' using errcode = '55000';
  end if;
  if p_day is null or not isfinite(p_day) or p_day not between today - 90 and today + 90
      or p_revenue_goal_paise is not null and p_revenue_goal_paise not between 1 and 100000000000
      or p_margin_goal_bps is not null and p_margin_goal_bps not between 0 and 10000 then
    raise exception 'Choose a reporting day, a positive revenue goal, or a margin goal from 0 to 100 percent.'
      using errcode = '22023';
  end if;

  if p_revenue_goal_paise is null and p_margin_goal_bps is null then
    delete from bakery_private.analytics_daily_goals where day = p_day;
  else
    insert into bakery_private.analytics_daily_goals (day, revenue_goal_paise, margin_goal_bps)
    values (p_day, p_revenue_goal_paise, p_margin_goal_bps)
    on conflict (day) do update set revenue_goal_paise = excluded.revenue_goal_paise,
      margin_goal_bps = excluded.margin_goal_bps;
  end if;

  perform bakery_private.audit('analytics.daily_goals_changed', null, jsonb_build_object(
    'day', p_day, 'revenue_goal_paise', p_revenue_goal_paise, 'margin_goal_bps', p_margin_goal_bps
  ));
end;
$$;

-- A settled sale is recognized once both payment and fulfilment are recorded.
-- Counter orders using an approved credit balance may have zero cash paid.
create function bakery_private.analytics_completed_orders(p_since timestamptz, p_until timestamptz)
returns table (
  id uuid, user_id uuid, created_at timestamptz, subtotal bigint, discount bigint, delivery integer,
  total bigint, fulfillment text, day date, actual_cost integer
)
language sql stable set search_path = '' as $$
  with candidates as (
    select p.order_id from public.payments p
      where p.paid_at between p_since and p_until
    union
    select h.order_id from public.order_status_history h
      where h.status = 'delivered' and h.at between p_since and p_until
  )
  select o.id, o.user_id, o.created_at, o.subtotal, o.discount, o.delivery, o.total, o.fulfillment,
    (greatest(p.paid_at, completed.at) at time zone 'Asia/Kolkata')::date, d.actual_cost
  from candidates q
  join public.orders o on o.id = q.order_id
  join public.payments p on p.order_id = o.id and p.paid_at <= p_until
  cross join lateral (
    select min(h.at) as at from public.order_status_history h
    where h.order_id = o.id and h.status = 'delivered'
  ) completed
  left join public.deliveries d on d.order_id = o.id
  where completed.at <= p_until and greatest(p.paid_at, completed.at) >= p_since;
$$;

-- Legacy whole-order refunds and the new counter return ledger are mutually
-- exclusive for a counter sale. Each event is counted on its recorded date.
create function bakery_private.analytics_refund_events(p_since timestamptz, p_until timestamptz)
returns table (order_id uuid, day date, amount bigint, delivery_refund numeric)
language plpgsql stable set search_path = '' as $$
begin
  return query
    select o.id, (r.recorded_at at time zone 'Asia/Kolkata')::date, r.amount,
      case when o.total = 0 then 0 else floor(r.amount::numeric * o.delivery / o.total) end
    from public.refunds r join public.payments p on p.id = r.payment_id
    join public.orders o on o.id = p.order_id
    where r.recorded_at between p_since and p_until and p.paid_at <= r.recorded_at
      and exists (
        select 1 from public.order_status_history h
        where h.order_id = o.id and h.status = 'delivered' and h.at <= r.recorded_at
      );

  if to_regclass('bakery_private.counter_item_returns') is not null then
    return query execute $returns$
      select r.order_id, (r.created_at at time zone 'Asia/Kolkata')::date, r.amount, 0::numeric
      from bakery_private.counter_item_returns r
      where r.created_at between $1 and $2
    $returns$ using p_since, p_until;
  end if;
end;
$$;

create function public.get_bakery_owner_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  day_start timestamptz;
  day_stop timestamptz;
  recent_start timestamptz := (today - 30)::timestamp at time zone 'Asia/Kolkata';
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    return jsonb_build_object('enabled', false);
  end if;
  if p_day is null or not isfinite(p_day) or p_day not between today - 90 and today then
    raise exception 'Choose a reporting day within the past 90 days.' using errcode = '22023';
  end if;
  day_start := p_day::timestamp at time zone 'Asia/Kolkata';
  day_stop := least(now(), (p_day + 1)::timestamp at time zone 'Asia/Kolkata');

  return (
    with sales as materialized (
      select * from bakery_private.analytics_completed_orders(day_start, day_stop) where day = p_day
    ), sales_totals as (
      select count(*) as orders, coalesce(sum(total), 0) as revenue,
        coalesce(sum(subtotal - discount), 0) as merchandise,
        count(*) filter (where fulfillment in ('delivery', 'society') and actual_cost is null) as unpriced
      from sales
    ), costs as (
      select coalesce(sum(i.quantity::bigint * i.unit_cost), 0) as amount from sales s
      join public.order_items i on i.order_id = s.id
    ), refunds as (
      select coalesce(sum(amount), 0) as amount, coalesce(sum(delivery_refund), 0) as delivery
      from bakery_private.analytics_refund_events(day_start, day_stop) where day = p_day
    ), daily_margin as (
      select sales_totals.merchandise - refunds.amount + refunds.delivery as net_merchandise
      from sales_totals cross join refunds
    ), stock as (
      select b.product_id,
        sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()) as sellable,
        bool_or(b.expires_at > now() and b.expires_at <= now() + interval '7 days') as expiring,
        bool_or(b.created_at < recent_start and (b.expires_at is null or b.expires_at > now())) as older_stock
      from public.inventory_batches b where b.quantity > 0 group by b.product_id
    ), recently_consumed as (
      select distinct m.product_id
      from bakery_private.analytics_completed_orders(recent_start, now()) r
      join public.inventory_movements m on m.order_id = r.id and m.kind = 'sale' and m.delta < 0
    ), alerts as (
      select count(*) filter (where coalesce(s.sellable, 0) <= p.low_stock) as low,
        count(*) filter (where s.expiring) as expiring,
        count(*) filter (where s.older_stock and r.product_id is null) as dead
      from public.products p
      left join stock s on s.product_id = p.id
      left join recently_consumed r on r.product_id = p.id
      where p.active and not exists (
        select 1 from public.combos c where c.active and c.product_id = p.id
      )
    )
    select jsonb_build_object(
      'enabled', true, 'day', p_day, 'partial_day', p_day = today,
      'net_revenue_paise', sales_totals.revenue - refunds.amount,
      'refunds_paise', refunds.amount,
      'completed_orders', sales_totals.orders,
      'gross_margin_bps', case when daily_margin.net_merchandise > 0 then trunc(
        10000 * (daily_margin.net_merchandise - costs.amount) / daily_margin.net_merchandise
      ) end,
      'revenue_goal_paise', g.revenue_goal_paise, 'margin_goal_bps', g.margin_goal_bps,
      'low_stock_products', alerts.low, 'expiring_products', alerts.expiring, 'dead_stock_products', alerts.dead,
      'open_orders', (
        select count(*) from public.orders where status in (
          'placed', 'confirmed', 'preparing', 'packed', 'ready_for_pickup', 'out_for_delivery'
        ) and fulfillment <> 'counter'
      ),
      'unpriced_deliveries', sales_totals.unpriced
    )
    from sales_totals cross join costs cross join refunds cross join daily_margin cross join alerts
    left join bakery_private.analytics_daily_goals g on g.day = p_day
  );
end;
$$;

revoke execute on function bakery_private.analytics_completed_orders(timestamptz, timestamptz),
  bakery_private.analytics_refund_events(timestamptz, timestamptz),
  public.get_bakery_owner_day(date), public.set_bakery_owner_day_goals(date, bigint, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.get_bakery_owner_day(date), public.set_bakery_owner_day_goals(date, bigint, integer)
  to authenticated;

create or replace function public.get_bakery_analytics(p_from date, p_to date, p_period text default 'day')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_previous date;
  v_scan_day date;
  v_scan_start timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_target_month date;
  v_expense_ledger boolean := to_regclass('bakery_private.shop_expense_entries') is not null;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    return jsonb_build_object('enabled', false);
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to > v_today or p_from < v_today - 1095 or p_to - p_from > 365
      or p_period is null or p_period not in ('day', 'week', 'month', 'year') then
    raise exception 'Select a reporting range of up to 366 days within the past three years.' using errcode = '22023';
  end if;
  v_previous := p_from - (p_to - p_from + 1);
  v_target_month := date_trunc('month', p_to::timestamp)::date;
  v_scan_day := least(v_previous, v_today - 90, v_target_month);
  v_scan_start := v_scan_day::timestamp at time zone 'Asia/Kolkata';
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := least(now(), (p_to + 1)::timestamp at time zone 'Asia/Kolkata');

  return (
    with recognized as materialized (
      select * from bakery_private.analytics_completed_orders(v_scan_start, now())
    ), selected_sales as materialized (
      select * from recognized where day between p_from and p_to
    ), fulfilled_refunds as materialized (
      select * from bakery_private.analytics_refund_events(v_scan_start, now())
    ), lines as materialized (
      select s.id as order_id, s.day, i.product_id, i.name, i.quantity,
        i.quantity::bigint * i.unit_price as merchandise,
        i.quantity::bigint * i.unit_cost as line_cost,
        floor(running.gross * s.discount / s.subtotal)
          - floor((running.gross - i.quantity::bigint * i.unit_price) * s.discount / s.subtotal) as discount
      from selected_sales s
      join (
        select i.*, sum(i.quantity::bigint * i.unit_price) over (
          partition by i.order_id order by i.product_id rows unbounded preceding
        ) as gross
        from public.order_items i join selected_sales incl on incl.id = i.order_id
      ) running on running.order_id = s.id
      cross join lateral (select running.product_id, running.name, running.quantity,
        running.unit_price, running.unit_cost) i
    ), sales_by_day as (
      select day, count(*) as orders, sum(subtotal - discount) as merchandise, sum(delivery) as delivery,
        sum(total) filter (where fulfillment = 'counter') as counter,
        sum(total) filter (where fulfillment <> 'counter') as online
      from recognized where day between v_previous and p_to or day between v_target_month and p_to
      group by day
    ), refunds_by_day as (
      select day, sum(amount) as amount, sum(delivery_refund) as delivery_refund
      from fulfilled_refunds group by day
    ), picked_days as (
      select (p_from + d) as day from generate_series(0, p_to - p_from) days(d)
    ), trends as (
      select date_trunc(p_period, calendar.day::timestamp)::date as period,
        coalesce(sum(s.orders), 0) as orders, coalesce(sum(s.merchandise), 0) as merchandise,
        coalesce(sum(s.delivery), 0) as delivery, coalesce(sum(r.amount), 0) as refunds,
        coalesce(sum(s.merchandise + s.delivery), 0) - coalesce(sum(r.amount), 0) as net_sales
      from picked_days calendar left join sales_by_day s using (day) left join refunds_by_day r using (day)
      group by 1
    ), product_summary as (
      select l.product_id, p.category_id, p.name, sum(l.quantity) as units,
        sum(l.merchandise - l.discount) as merchandise, sum(l.line_cost) as cost
      from lines l join public.products p on p.id = l.product_id
      group by l.product_id, p.category_id, p.name
    ), category_summary as (
      select c.name, sum(s.units) as units, sum(s.merchandise) as merchandise, sum(s.cost) as cost
      from product_summary s join public.categories c on c.id = s.category_id group by c.id, c.name
    ), scope as (
      select coalesce(sum(merchandise), 0) as merchandise, coalesce(sum(delivery), 0) as delivery,
        coalesce(sum(orders), 0) as orders, coalesce(sum(counter), 0) as counter_sales,
        coalesce(sum(online), 0) as online_sales
      from sales_by_day where day between p_from and p_to
    ), scope_refunds as (
      select coalesce(sum(amount), 0) as refunds from refunds_by_day where day between p_from and p_to
    ), selected_costs as (
      select coalesce(sum(line_cost), 0) as cost from lines
    ), expenses as (
      select coalesce(sum(amount), 0) as expense from bakery_private.analytics_expenses(p_from, p_to)
    ), delivery_details as (
      select count(*) as delivered, count(actual_cost) as priced,
        coalesce(sum(delivery) filter (where actual_cost is not null), 0) as priced_fees,
        coalesce(sum(actual_cost), 0) as recorded_costs
      from selected_sales where fulfillment in ('delivery', 'society')
    ), priced_delivery_refunds as (
      select coalesce(sum(r.delivery_refund), 0) as amount
      from fulfilled_refunds r join public.deliveries d on d.order_id = r.order_id and d.actual_cost is not null
      where r.day between p_from and p_to
    ), prior_period as (
      select coalesce((select sum(merchandise + delivery) from sales_by_day where day >= v_previous and day < p_from), 0)
        - coalesce((select sum(amount) from refunds_by_day where day >= v_previous and day < p_from), 0) as net_sales
    ), target as (
      select (select target_paise from bakery_private.analytics_sales_targets where month = v_target_month) as goal,
        coalesce((select sum(merchandise + delivery) from sales_by_day where day between v_target_month and p_to), 0)
        - coalesce((select sum(amount) from refunds_by_day where day between v_target_month and p_to), 0) as achieved
    ), recent_consumption as materialized (
      select m.product_id, r.day, sum(-m.delta) as units
      from recognized r join public.inventory_movements m on m.order_id = r.id
      where r.day >= v_today - 30 and m.kind = 'sale' and m.delta < 0
      group by m.product_id, r.day
    ), demand as (
      select product_id, count(*) filter (where day >= v_today - 28 and day < v_today) as days_with_sales,
        coalesce(sum(units) filter (where day >= v_today - 28 and day < v_today), 0) as units_28
      from recent_consumption group by product_id
    ), shop_demand as (
      select count(distinct day) as days_with_sales from recognized where day >= v_today - 28 and day < v_today
    ), stock as (
      select product_id,
        coalesce(sum(quantity) filter (where expires_at is null or expires_at > now()), 0) as sellable,
        coalesce(sum(quantity) filter (where expires_at <= now()), 0) as expired,
        coalesce(sum(quantity) filter (where expires_at > now() and expires_at <= now() + interval '7 days'), 0) as at_risk_units,
        coalesce(sum(quantity) filter (where expires_at is null or expires_at > now() + interval '7 days'), 0) as planning_stock,
        coalesce(sum(quantity) filter (where (expires_at is null or expires_at > now())
          and created_at < ((v_today - 30)::timestamp at time zone 'Asia/Kolkata')), 0) as older_sellable
      from public.inventory_batches where quantity > 0 group by product_id
    ), inventory_disposals as (
      select b.product_id, sum(d.quantity) as expiry_loss
      from bakery_private.stock_disposals d join public.inventory_batches b on b.id = d.batch_id
      where d.reason = 'expired' and d.created_at >= v_start and d.created_at < v_end group by b.product_id
    ), inventory_period_movements as (
      select m.batch_id,
        sum(m.delta::bigint) as after_open,
        coalesce(sum(m.delta::bigint) filter (where m.created_at >= v_end), 0) as after_close
      from public.inventory_movements m where m.created_at >= v_start group by m.batch_id
    ), inventory_boundaries as (
      select b.product_id,
        sum(case when b.created_at < v_start then b.quantity - coalesce(m.after_open, 0) else 0 end) as opening,
        sum(case when b.created_at < v_end then b.quantity - coalesce(m.after_close, 0) else 0 end) as closing
      from public.inventory_batches b left join inventory_period_movements m on m.batch_id = b.id
      where b.created_at < v_end group by b.product_id
    ), inventory_sales as (
      select m.product_id, sum(-m.delta::bigint) as units
      from selected_sales r join public.inventory_movements m on m.order_id = r.id
      where m.kind = 'sale' and m.delta < 0 group by m.product_id
    ), inventory as (
      select p.id, p.name, p.low_stock, coalesce(s.sellable, 0) as available,
        coalesce(s.expired, 0) as expired, coalesce(s.at_risk_units, 0) as at_risk_units,
        coalesce(s.older_sellable, 0) as older_sellable, coalesce(d.expiry_loss, 0) as expiry_loss,
        coalesce(d.expiry_loss, 0) * p.cost::bigint as estimated_expiry_loss_paise,
        p.active and coalesce(s.older_sellable, 0) > 0 and recent.product_id is null as dead_stock,
        coalesce(s.sellable, 0) <= p.low_stock as low,
        case when boundaries.opening + boundaries.closing > 0
          then round(2 * coalesce(sales.units, 0)::numeric / (boundaries.opening + boundaries.closing), 2) end as turnover
      from public.products p left join stock s on s.product_id = p.id
      left join inventory_disposals d on d.product_id = p.id
      left join inventory_boundaries boundaries on boundaries.product_id = p.id
      left join inventory_sales sales on sales.product_id = p.id
      left join (select distinct product_id from recent_consumption) recent on recent.product_id = p.id
      where p.active or d.product_id is not null
    ), estimates as (
      select p.id, p.name, coalesce(d.days_with_sales, 0) as selling_days, coalesce(s.sellable, 0) as available,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14 then ceil(d.units_28 / 4.0) end as expected_week,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14
          then greatest(ceil(d.units_28 / 4.0) + p.low_stock - coalesce(s.planning_stock, 0), 0) end as suggested_purchase
      from public.products p cross join shop_demand shop left join demand d on d.product_id = p.id
      left join stock s on s.product_id = p.id
      where p.active and (coalesce(s.sellable, 0) > 0 or d.product_id is not null)
        and not exists (select 1 from public.combos c where c.active and c.product_id = p.id)
    ), customer_signals as (
      select user_id, max(day) as latest, count(*) as frequency, sum(total) as paid_value
      from recognized where user_id is not null and day >= v_today - 89 group by user_id
    ), segments as (
      select case when latest < v_today - 30 then 'at_risk' when paid_value >= 500000 then 'high_spend'
        when frequency >= 3 then 'repeat' else 'recent' end as segment, count(*) as customers
      from customer_signals group by 1
    ), pairs as (
      select a.product_id as a_id, b.product_id as b_id, count(*) as together
      from selected_sales s join public.order_items a on a.order_id = s.id
      join public.order_items b on b.order_id = s.id and a.product_id < b.product_id
      group by a.product_id, b.product_id having count(*) >= 3
      order by together desc, a_id, b_id limit 15
    ), hours as (
      select extract(hour from created_at at time zone 'Asia/Kolkata')::integer as hour, count(*) as orders
      from selected_sales group by 1
    ), weekdays as (
      select extract(isodow from created_at at time zone 'Asia/Kolkata')::integer as weekday, count(*) as orders
      from selected_sales group by 1
    )
    select jsonb_build_object(
      'enabled', true, 'forecast_method', 'expiry_aware_28d', 'from', p_from, 'to', p_to, 'previous_from', v_previous, 'previous_to', p_from - 1,
      'summary', to_jsonb(scope) || to_jsonb(scope_refunds) || to_jsonb(selected_costs) || jsonb_build_object(
        'gross_margin', scope.merchandise - selected_costs.cost,
        'net_sales', scope.merchandise + scope.delivery - scope_refunds.refunds,
        'previous_net_sales', prior_period.net_sales,
        'operating_expenses', case when v_expense_ledger then expenses.expense end,
        'operating_result', case when v_expense_ledger and delivery_details.delivered = delivery_details.priced then
          scope.merchandise + scope.delivery - scope_refunds.refunds - selected_costs.cost
            - delivery_details.recorded_costs - expenses.expense end
      ),
      'target', to_jsonb(target) || jsonb_build_object('month', v_target_month),
      'delivery', to_jsonb(delivery_details) || jsonb_build_object('priced_refunds', priced_delivery_refunds.amount,
        'contribution', delivery_details.priced_fees - priced_delivery_refunds.amount - delivery_details.recorded_costs),
      'trend', coalesce((select jsonb_agg(to_jsonb(t) order by t.period) from trends t), '[]'::jsonb),
      'products', coalesce((select jsonb_agg(to_jsonb(p) order by p.merchandise desc, p.product_id) from (
        select s.*, merchandise - cost as margin from product_summary s order by merchandise desc, product_id limit 100
      ) p), '[]'::jsonb),
      'categories', coalesce((select jsonb_agg(to_jsonb(c) order by c.merchandise desc, c.name) from (
        select s.*, merchandise - cost as margin from category_summary s order by merchandise desc, name limit 100
      ) c), '[]'::jsonb),
      'peak_hours', coalesce((select jsonb_agg(to_jsonb(h) order by h.hour) from hours h), '[]'::jsonb),
      'weekdays', coalesce((select jsonb_agg(to_jsonb(w) order by w.weekday) from weekdays w), '[]'::jsonb),
      'inventory', coalesce((select jsonb_agg(to_jsonb(i) order by i.dead_stock desc, i.low desc, i.expired desc, i.name, i.id) from (
        select * from inventory s order by dead_stock desc, low desc, expired desc, name, id limit 100
      ) i), '[]'::jsonb),
      'forecasts', coalesce((select jsonb_agg(to_jsonb(f) order by f.suggested_purchase desc nulls last, f.name, f.id) from (
        select * from estimates s order by suggested_purchase desc nulls last, name, id limit 100
      ) f), '[]'::jsonb),
      'segments', coalesce((select jsonb_agg(to_jsonb(s) order by s.segment) from segments s), '[]'::jsonb),
      'pairs', coalesce((select jsonb_agg(jsonb_build_object('first', a.name, 'second', b.name, 'together', pair.together)
        order by pair.together desc, pair.a_id, pair.b_id)
        from pairs pair join public.products a on a.id = pair.a_id join public.products b on b.id = pair.b_id), '[]'::jsonb)
    ) from scope cross join scope_refunds cross join selected_costs cross join expenses
      cross join prior_period cross join target cross join delivery_details cross join priced_delivery_refunds
  );
end;
$$;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261201002500', 'bakery_owner_analytics', array[$bakery_migration_20261201002500$
create table bakery_private.analytics_daily_goals (
  day date primary key check (isfinite(day)),
  revenue_goal_paise bigint check (revenue_goal_paise between 1 and 100000000000),
  margin_goal_bps integer check (margin_goal_bps between 0 and 10000),
  check (revenue_goal_paise is not null or margin_goal_bps is not null)
);

alter table bakery_private.analytics_daily_goals enable row level security;
revoke all on bakery_private.analytics_daily_goals from public, anon, authenticated, service_role;

create function public.set_bakery_owner_day_goals(p_day date, p_revenue_goal_paise bigint, p_margin_goal_bps integer)
returns void language plpgsql security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    raise exception 'Business analytics is disabled.' using errcode = '55000';
  end if;
  if p_day is null or not isfinite(p_day) or p_day not between today - 90 and today + 90
      or p_revenue_goal_paise is not null and p_revenue_goal_paise not between 1 and 100000000000
      or p_margin_goal_bps is not null and p_margin_goal_bps not between 0 and 10000 then
    raise exception 'Choose a reporting day, a positive revenue goal, or a margin goal from 0 to 100 percent.'
      using errcode = '22023';
  end if;

  if p_revenue_goal_paise is null and p_margin_goal_bps is null then
    delete from bakery_private.analytics_daily_goals where day = p_day;
  else
    insert into bakery_private.analytics_daily_goals (day, revenue_goal_paise, margin_goal_bps)
    values (p_day, p_revenue_goal_paise, p_margin_goal_bps)
    on conflict (day) do update set revenue_goal_paise = excluded.revenue_goal_paise,
      margin_goal_bps = excluded.margin_goal_bps;
  end if;

  perform bakery_private.audit('analytics.daily_goals_changed', null, jsonb_build_object(
    'day', p_day, 'revenue_goal_paise', p_revenue_goal_paise, 'margin_goal_bps', p_margin_goal_bps
  ));
end;
$$;

-- A settled sale is recognized once both payment and fulfilment are recorded.
-- Counter orders using an approved credit balance may have zero cash paid.
create function bakery_private.analytics_completed_orders(p_since timestamptz, p_until timestamptz)
returns table (
  id uuid, user_id uuid, created_at timestamptz, subtotal bigint, discount bigint, delivery integer,
  total bigint, fulfillment text, day date, actual_cost integer
)
language sql stable set search_path = '' as $$
  with candidates as (
    select p.order_id from public.payments p
      where p.paid_at between p_since and p_until
    union
    select h.order_id from public.order_status_history h
      where h.status = 'delivered' and h.at between p_since and p_until
  )
  select o.id, o.user_id, o.created_at, o.subtotal, o.discount, o.delivery, o.total, o.fulfillment,
    (greatest(p.paid_at, completed.at) at time zone 'Asia/Kolkata')::date, d.actual_cost
  from candidates q
  join public.orders o on o.id = q.order_id
  join public.payments p on p.order_id = o.id and p.paid_at <= p_until
  cross join lateral (
    select min(h.at) as at from public.order_status_history h
    where h.order_id = o.id and h.status = 'delivered'
  ) completed
  left join public.deliveries d on d.order_id = o.id
  where completed.at <= p_until and greatest(p.paid_at, completed.at) >= p_since;
$$;

-- Legacy whole-order refunds and the new counter return ledger are mutually
-- exclusive for a counter sale. Each event is counted on its recorded date.
create function bakery_private.analytics_refund_events(p_since timestamptz, p_until timestamptz)
returns table (order_id uuid, day date, amount bigint, delivery_refund numeric)
language plpgsql stable set search_path = '' as $$
begin
  return query
    select o.id, (r.recorded_at at time zone 'Asia/Kolkata')::date, r.amount,
      case when o.total = 0 then 0 else floor(r.amount::numeric * o.delivery / o.total) end
    from public.refunds r join public.payments p on p.id = r.payment_id
    join public.orders o on o.id = p.order_id
    where r.recorded_at between p_since and p_until and p.paid_at <= r.recorded_at
      and exists (
        select 1 from public.order_status_history h
        where h.order_id = o.id and h.status = 'delivered' and h.at <= r.recorded_at
      );

  if to_regclass('bakery_private.counter_item_returns') is not null then
    return query execute $returns$
      select r.order_id, (r.created_at at time zone 'Asia/Kolkata')::date, r.amount, 0::numeric
      from bakery_private.counter_item_returns r
      where r.created_at between $1 and $2
    $returns$ using p_since, p_until;
  end if;
end;
$$;

create function public.get_bakery_owner_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  day_start timestamptz;
  day_stop timestamptz;
  recent_start timestamptz := (today - 30)::timestamp at time zone 'Asia/Kolkata';
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    return jsonb_build_object('enabled', false);
  end if;
  if p_day is null or not isfinite(p_day) or p_day not between today - 90 and today then
    raise exception 'Choose a reporting day within the past 90 days.' using errcode = '22023';
  end if;
  day_start := p_day::timestamp at time zone 'Asia/Kolkata';
  day_stop := least(now(), (p_day + 1)::timestamp at time zone 'Asia/Kolkata');

  return (
    with sales as materialized (
      select * from bakery_private.analytics_completed_orders(day_start, day_stop) where day = p_day
    ), sales_totals as (
      select count(*) as orders, coalesce(sum(total), 0) as revenue,
        coalesce(sum(subtotal - discount), 0) as merchandise,
        count(*) filter (where fulfillment in ('delivery', 'society') and actual_cost is null) as unpriced
      from sales
    ), costs as (
      select coalesce(sum(i.quantity::bigint * i.unit_cost), 0) as amount from sales s
      join public.order_items i on i.order_id = s.id
    ), refunds as (
      select coalesce(sum(amount), 0) as amount, coalesce(sum(delivery_refund), 0) as delivery
      from bakery_private.analytics_refund_events(day_start, day_stop) where day = p_day
    ), daily_margin as (
      select sales_totals.merchandise - refunds.amount + refunds.delivery as net_merchandise
      from sales_totals cross join refunds
    ), stock as (
      select b.product_id,
        sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()) as sellable,
        bool_or(b.expires_at > now() and b.expires_at <= now() + interval '7 days') as expiring,
        bool_or(b.created_at < recent_start and (b.expires_at is null or b.expires_at > now())) as older_stock
      from public.inventory_batches b where b.quantity > 0 group by b.product_id
    ), recently_consumed as (
      select distinct m.product_id
      from bakery_private.analytics_completed_orders(recent_start, now()) r
      join public.inventory_movements m on m.order_id = r.id and m.kind = 'sale' and m.delta < 0
    ), alerts as (
      select count(*) filter (where coalesce(s.sellable, 0) <= p.low_stock) as low,
        count(*) filter (where s.expiring) as expiring,
        count(*) filter (where s.older_stock and r.product_id is null) as dead
      from public.products p
      left join stock s on s.product_id = p.id
      left join recently_consumed r on r.product_id = p.id
      where p.active and not exists (
        select 1 from public.combos c where c.active and c.product_id = p.id
      )
    )
    select jsonb_build_object(
      'enabled', true, 'day', p_day, 'partial_day', p_day = today,
      'net_revenue_paise', sales_totals.revenue - refunds.amount,
      'refunds_paise', refunds.amount,
      'completed_orders', sales_totals.orders,
      'gross_margin_bps', case when daily_margin.net_merchandise > 0 then trunc(
        10000 * (daily_margin.net_merchandise - costs.amount) / daily_margin.net_merchandise
      ) end,
      'revenue_goal_paise', g.revenue_goal_paise, 'margin_goal_bps', g.margin_goal_bps,
      'low_stock_products', alerts.low, 'expiring_products', alerts.expiring, 'dead_stock_products', alerts.dead,
      'open_orders', (
        select count(*) from public.orders where status in (
          'placed', 'confirmed', 'preparing', 'packed', 'ready_for_pickup', 'out_for_delivery'
        ) and fulfillment <> 'counter'
      ),
      'unpriced_deliveries', sales_totals.unpriced
    )
    from sales_totals cross join costs cross join refunds cross join daily_margin cross join alerts
    left join bakery_private.analytics_daily_goals g on g.day = p_day
  );
end;
$$;

revoke execute on function bakery_private.analytics_completed_orders(timestamptz, timestamptz),
  bakery_private.analytics_refund_events(timestamptz, timestamptz),
  public.get_bakery_owner_day(date), public.set_bakery_owner_day_goals(date, bigint, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.get_bakery_owner_day(date), public.set_bakery_owner_day_goals(date, bigint, integer)
  to authenticated;

create or replace function public.get_bakery_analytics(p_from date, p_to date, p_period text default 'day')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_previous date;
  v_scan_day date;
  v_scan_start timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_target_month date;
  v_expense_ledger boolean := to_regclass('bakery_private.shop_expense_entries') is not null;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    return jsonb_build_object('enabled', false);
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to > v_today or p_from < v_today - 1095 or p_to - p_from > 365
      or p_period is null or p_period not in ('day', 'week', 'month', 'year') then
    raise exception 'Select a reporting range of up to 366 days within the past three years.' using errcode = '22023';
  end if;
  v_previous := p_from - (p_to - p_from + 1);
  v_target_month := date_trunc('month', p_to::timestamp)::date;
  v_scan_day := least(v_previous, v_today - 90, v_target_month);
  v_scan_start := v_scan_day::timestamp at time zone 'Asia/Kolkata';
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := least(now(), (p_to + 1)::timestamp at time zone 'Asia/Kolkata');

  return (
    with recognized as materialized (
      select * from bakery_private.analytics_completed_orders(v_scan_start, now())
    ), selected_sales as materialized (
      select * from recognized where day between p_from and p_to
    ), fulfilled_refunds as materialized (
      select * from bakery_private.analytics_refund_events(v_scan_start, now())
    ), lines as materialized (
      select s.id as order_id, s.day, i.product_id, i.name, i.quantity,
        i.quantity::bigint * i.unit_price as merchandise,
        i.quantity::bigint * i.unit_cost as line_cost,
        floor(running.gross * s.discount / s.subtotal)
          - floor((running.gross - i.quantity::bigint * i.unit_price) * s.discount / s.subtotal) as discount
      from selected_sales s
      join (
        select i.*, sum(i.quantity::bigint * i.unit_price) over (
          partition by i.order_id order by i.product_id rows unbounded preceding
        ) as gross
        from public.order_items i join selected_sales incl on incl.id = i.order_id
      ) running on running.order_id = s.id
      cross join lateral (select running.product_id, running.name, running.quantity,
        running.unit_price, running.unit_cost) i
    ), sales_by_day as (
      select day, count(*) as orders, sum(subtotal - discount) as merchandise, sum(delivery) as delivery,
        sum(total) filter (where fulfillment = 'counter') as counter,
        sum(total) filter (where fulfillment <> 'counter') as online
      from recognized where day between v_previous and p_to or day between v_target_month and p_to
      group by day
    ), refunds_by_day as (
      select day, sum(amount) as amount, sum(delivery_refund) as delivery_refund
      from fulfilled_refunds group by day
    ), picked_days as (
      select (p_from + d) as day from generate_series(0, p_to - p_from) days(d)
    ), trends as (
      select date_trunc(p_period, calendar.day::timestamp)::date as period,
        coalesce(sum(s.orders), 0) as orders, coalesce(sum(s.merchandise), 0) as merchandise,
        coalesce(sum(s.delivery), 0) as delivery, coalesce(sum(r.amount), 0) as refunds,
        coalesce(sum(s.merchandise + s.delivery), 0) - coalesce(sum(r.amount), 0) as net_sales
      from picked_days calendar left join sales_by_day s using (day) left join refunds_by_day r using (day)
      group by 1
    ), product_summary as (
      select l.product_id, p.category_id, p.name, sum(l.quantity) as units,
        sum(l.merchandise - l.discount) as merchandise, sum(l.line_cost) as cost
      from lines l join public.products p on p.id = l.product_id
      group by l.product_id, p.category_id, p.name
    ), category_summary as (
      select c.name, sum(s.units) as units, sum(s.merchandise) as merchandise, sum(s.cost) as cost
      from product_summary s join public.categories c on c.id = s.category_id group by c.id, c.name
    ), scope as (
      select coalesce(sum(merchandise), 0) as merchandise, coalesce(sum(delivery), 0) as delivery,
        coalesce(sum(orders), 0) as orders, coalesce(sum(counter), 0) as counter_sales,
        coalesce(sum(online), 0) as online_sales
      from sales_by_day where day between p_from and p_to
    ), scope_refunds as (
      select coalesce(sum(amount), 0) as refunds from refunds_by_day where day between p_from and p_to
    ), selected_costs as (
      select coalesce(sum(line_cost), 0) as cost from lines
    ), expenses as (
      select coalesce(sum(amount), 0) as expense from bakery_private.analytics_expenses(p_from, p_to)
    ), delivery_details as (
      select count(*) as delivered, count(actual_cost) as priced,
        coalesce(sum(delivery) filter (where actual_cost is not null), 0) as priced_fees,
        coalesce(sum(actual_cost), 0) as recorded_costs
      from selected_sales where fulfillment in ('delivery', 'society')
    ), priced_delivery_refunds as (
      select coalesce(sum(r.delivery_refund), 0) as amount
      from fulfilled_refunds r join public.deliveries d on d.order_id = r.order_id and d.actual_cost is not null
      where r.day between p_from and p_to
    ), prior_period as (
      select coalesce((select sum(merchandise + delivery) from sales_by_day where day >= v_previous and day < p_from), 0)
        - coalesce((select sum(amount) from refunds_by_day where day >= v_previous and day < p_from), 0) as net_sales
    ), target as (
      select (select target_paise from bakery_private.analytics_sales_targets where month = v_target_month) as goal,
        coalesce((select sum(merchandise + delivery) from sales_by_day where day between v_target_month and p_to), 0)
        - coalesce((select sum(amount) from refunds_by_day where day between v_target_month and p_to), 0) as achieved
    ), recent_consumption as materialized (
      select m.product_id, r.day, sum(-m.delta) as units
      from recognized r join public.inventory_movements m on m.order_id = r.id
      where r.day >= v_today - 30 and m.kind = 'sale' and m.delta < 0
      group by m.product_id, r.day
    ), demand as (
      select product_id, count(*) filter (where day >= v_today - 28 and day < v_today) as days_with_sales,
        coalesce(sum(units) filter (where day >= v_today - 28 and day < v_today), 0) as units_28
      from recent_consumption group by product_id
    ), shop_demand as (
      select count(distinct day) as days_with_sales from recognized where day >= v_today - 28 and day < v_today
    ), stock as (
      select product_id,
        coalesce(sum(quantity) filter (where expires_at is null or expires_at > now()), 0) as sellable,
        coalesce(sum(quantity) filter (where expires_at <= now()), 0) as expired,
        coalesce(sum(quantity) filter (where expires_at > now() and expires_at <= now() + interval '7 days'), 0) as at_risk_units,
        coalesce(sum(quantity) filter (where expires_at is null or expires_at > now() + interval '7 days'), 0) as planning_stock,
        coalesce(sum(quantity) filter (where (expires_at is null or expires_at > now())
          and created_at < ((v_today - 30)::timestamp at time zone 'Asia/Kolkata')), 0) as older_sellable
      from public.inventory_batches where quantity > 0 group by product_id
    ), inventory_disposals as (
      select b.product_id, sum(d.quantity) as expiry_loss
      from bakery_private.stock_disposals d join public.inventory_batches b on b.id = d.batch_id
      where d.reason = 'expired' and d.created_at >= v_start and d.created_at < v_end group by b.product_id
    ), inventory_period_movements as (
      select m.batch_id,
        sum(m.delta::bigint) as after_open,
        coalesce(sum(m.delta::bigint) filter (where m.created_at >= v_end), 0) as after_close
      from public.inventory_movements m where m.created_at >= v_start group by m.batch_id
    ), inventory_boundaries as (
      select b.product_id,
        sum(case when b.created_at < v_start then b.quantity - coalesce(m.after_open, 0) else 0 end) as opening,
        sum(case when b.created_at < v_end then b.quantity - coalesce(m.after_close, 0) else 0 end) as closing
      from public.inventory_batches b left join inventory_period_movements m on m.batch_id = b.id
      where b.created_at < v_end group by b.product_id
    ), inventory_sales as (
      select m.product_id, sum(-m.delta::bigint) as units
      from selected_sales r join public.inventory_movements m on m.order_id = r.id
      where m.kind = 'sale' and m.delta < 0 group by m.product_id
    ), inventory as (
      select p.id, p.name, p.low_stock, coalesce(s.sellable, 0) as available,
        coalesce(s.expired, 0) as expired, coalesce(s.at_risk_units, 0) as at_risk_units,
        coalesce(s.older_sellable, 0) as older_sellable, coalesce(d.expiry_loss, 0) as expiry_loss,
        coalesce(d.expiry_loss, 0) * p.cost::bigint as estimated_expiry_loss_paise,
        p.active and coalesce(s.older_sellable, 0) > 0 and recent.product_id is null as dead_stock,
        coalesce(s.sellable, 0) <= p.low_stock as low,
        case when boundaries.opening + boundaries.closing > 0
          then round(2 * coalesce(sales.units, 0)::numeric / (boundaries.opening + boundaries.closing), 2) end as turnover
      from public.products p left join stock s on s.product_id = p.id
      left join inventory_disposals d on d.product_id = p.id
      left join inventory_boundaries boundaries on boundaries.product_id = p.id
      left join inventory_sales sales on sales.product_id = p.id
      left join (select distinct product_id from recent_consumption) recent on recent.product_id = p.id
      where p.active or d.product_id is not null
    ), estimates as (
      select p.id, p.name, coalesce(d.days_with_sales, 0) as selling_days, coalesce(s.sellable, 0) as available,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14 then ceil(d.units_28 / 4.0) end as expected_week,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14
          then greatest(ceil(d.units_28 / 4.0) + p.low_stock - coalesce(s.planning_stock, 0), 0) end as suggested_purchase
      from public.products p cross join shop_demand shop left join demand d on d.product_id = p.id
      left join stock s on s.product_id = p.id
      where p.active and (coalesce(s.sellable, 0) > 0 or d.product_id is not null)
        and not exists (select 1 from public.combos c where c.active and c.product_id = p.id)
    ), customer_signals as (
      select user_id, max(day) as latest, count(*) as frequency, sum(total) as paid_value
      from recognized where user_id is not null and day >= v_today - 89 group by user_id
    ), segments as (
      select case when latest < v_today - 30 then 'at_risk' when paid_value >= 500000 then 'high_spend'
        when frequency >= 3 then 'repeat' else 'recent' end as segment, count(*) as customers
      from customer_signals group by 1
    ), pairs as (
      select a.product_id as a_id, b.product_id as b_id, count(*) as together
      from selected_sales s join public.order_items a on a.order_id = s.id
      join public.order_items b on b.order_id = s.id and a.product_id < b.product_id
      group by a.product_id, b.product_id having count(*) >= 3
      order by together desc, a_id, b_id limit 15
    ), hours as (
      select extract(hour from created_at at time zone 'Asia/Kolkata')::integer as hour, count(*) as orders
      from selected_sales group by 1
    ), weekdays as (
      select extract(isodow from created_at at time zone 'Asia/Kolkata')::integer as weekday, count(*) as orders
      from selected_sales group by 1
    )
    select jsonb_build_object(
      'enabled', true, 'forecast_method', 'expiry_aware_28d', 'from', p_from, 'to', p_to, 'previous_from', v_previous, 'previous_to', p_from - 1,
      'summary', to_jsonb(scope) || to_jsonb(scope_refunds) || to_jsonb(selected_costs) || jsonb_build_object(
        'gross_margin', scope.merchandise - selected_costs.cost,
        'net_sales', scope.merchandise + scope.delivery - scope_refunds.refunds,
        'previous_net_sales', prior_period.net_sales,
        'operating_expenses', case when v_expense_ledger then expenses.expense end,
        'operating_result', case when v_expense_ledger and delivery_details.delivered = delivery_details.priced then
          scope.merchandise + scope.delivery - scope_refunds.refunds - selected_costs.cost
            - delivery_details.recorded_costs - expenses.expense end
      ),
      'target', to_jsonb(target) || jsonb_build_object('month', v_target_month),
      'delivery', to_jsonb(delivery_details) || jsonb_build_object('priced_refunds', priced_delivery_refunds.amount,
        'contribution', delivery_details.priced_fees - priced_delivery_refunds.amount - delivery_details.recorded_costs),
      'trend', coalesce((select jsonb_agg(to_jsonb(t) order by t.period) from trends t), '[]'::jsonb),
      'products', coalesce((select jsonb_agg(to_jsonb(p) order by p.merchandise desc, p.product_id) from (
        select s.*, merchandise - cost as margin from product_summary s order by merchandise desc, product_id limit 100
      ) p), '[]'::jsonb),
      'categories', coalesce((select jsonb_agg(to_jsonb(c) order by c.merchandise desc, c.name) from (
        select s.*, merchandise - cost as margin from category_summary s order by merchandise desc, name limit 100
      ) c), '[]'::jsonb),
      'peak_hours', coalesce((select jsonb_agg(to_jsonb(h) order by h.hour) from hours h), '[]'::jsonb),
      'weekdays', coalesce((select jsonb_agg(to_jsonb(w) order by w.weekday) from weekdays w), '[]'::jsonb),
      'inventory', coalesce((select jsonb_agg(to_jsonb(i) order by i.dead_stock desc, i.low desc, i.expired desc, i.name, i.id) from (
        select * from inventory s order by dead_stock desc, low desc, expired desc, name, id limit 100
      ) i), '[]'::jsonb),
      'forecasts', coalesce((select jsonb_agg(to_jsonb(f) order by f.suggested_purchase desc nulls last, f.name, f.id) from (
        select * from estimates s order by suggested_purchase desc nulls last, name, id limit 100
      ) f), '[]'::jsonb),
      'segments', coalesce((select jsonb_agg(to_jsonb(s) order by s.segment) from segments s), '[]'::jsonb),
      'pairs', coalesce((select jsonb_agg(jsonb_build_object('first', a.name, 'second', b.name, 'together', pair.together)
        order by pair.together desc, pair.a_id, pair.b_id)
        from pairs pair join public.products a on a.id = pair.a_id join public.products b on b.id = pair.b_id), '[]'::jsonb)
    ) from scope cross join scope_refunds cross join selected_costs cross join expenses
      cross join prior_period cross join target cross join delivery_details cross join priced_delivery_refunds
  );
end;
$$;
$bakery_migration_20261201002500$]::text[]);

notify pgrst, 'reload schema';
commit;

select 'Mamadev Bakery staging upgraded' as result,
       (select count(*) from supabase_migrations.schema_migrations) as migrations_applied;
