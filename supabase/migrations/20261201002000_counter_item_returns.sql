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
