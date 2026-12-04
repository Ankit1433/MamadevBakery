-- A mixed sale uses the existing order, stock and item-return transaction.
-- The manual payment row remains the order status carrier. Monetary effects are
-- exclusively recorded as immutable tender legs and their return allocations.
create table bakery_private.counter_mixed_sales (
  order_id uuid primary key references public.orders,
  account_id uuid references bakery_private.shop_credit_accounts,
  cash_received bigint not null check (cash_received >= 0),
  change_due bigint not null check (change_due between 0 and cash_received),
  upi_verified boolean not null
);
create table bakery_private.counter_mixed_tenders (
  order_id uuid not null references bakery_private.counter_mixed_sales,
  method text not null check (method in ('cash', 'upi', 'card', 'udhar', 'store_credit')),
  amount bigint not null check (amount > 0),
  primary key (order_id, method)
);
create table bakery_private.counter_mixed_returns (
  return_id uuid not null references bakery_private.counter_item_returns deferrable initially deferred,
  order_id uuid not null,
  method text not null,
  amount bigint not null check (amount > 0),
  udhar_credit bigint not null default 0
    check (udhar_credit between 0 and amount and (method = 'udhar' or udhar_credit = 0)),
  primary key (return_id, method),
  foreign key (order_id, method) references bakery_private.counter_mixed_tenders
);
create index counter_mixed_returns_order_idx on bakery_private.counter_mixed_returns (order_id, method);
alter table bakery_private.counter_mixed_sales enable row level security;
alter table bakery_private.counter_mixed_tenders enable row level security;
alter table bakery_private.counter_mixed_returns enable row level security;
revoke all on bakery_private.counter_mixed_sales, bakery_private.counter_mixed_tenders,
  bakery_private.counter_mixed_returns from public, anon, authenticated, service_role;

insert into public.store_settings (key, value) values ('mixed_counter', 'false'::jsonb)
on conflict (key) do nothing;

create function public.mixed_counter_enabled()
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  return bakery_private.flag('retail_counter') and bakery_private.flag('mixed_counter');
end;
$$;

create function public.save_mixed_counter_enabled(p_enabled boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('settings');
  if p_enabled is null then
    raise exception 'Choose whether split payments are enabled.' using errcode = '22023';
  end if;
  insert into public.store_settings(key, value) values ('mixed_counter', to_jsonb(p_enabled))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('counter.mixed_setting_saved', null, jsonb_build_object('enabled', p_enabled));
  return p_enabled;
end;
$$;

create function bakery_private.counter_mixed_sale_details(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('tender', 'mixed', 'cash_received', s.cash_received,
    'change_due', s.change_due, 'upi_verified', s.upi_verified,
    'paid_without_cash', coalesce(sum(t.amount) filter (where method in ('udhar', 'store_credit')), 0),
    'payment_due', coalesce(sum(t.amount) filter (where method in ('cash', 'upi', 'card')), 0),
    'tenders', jsonb_agg(jsonb_build_object('method', t.method, 'amount', t.amount) order by t.method))
  from bakery_private.counter_mixed_sales s
  join bakery_private.counter_mixed_tenders t on t.order_id = s.order_id
  where s.order_id = p_order group by s.order_id;
$$;

alter function bakery_private.counter_retail_sale_data(uuid) rename to counter_retail_sale_data_before_mixed;
create function bakery_private.counter_retail_sale_data(p_order uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.counter_retail_sale_data_before_mixed(p_order) ||
    coalesce(bakery_private.counter_mixed_sale_details(p_order), '{}'::jsonb);
$$;

create function public.place_mixed_counter_order(
  p_request_id uuid, p_lines jsonb, p_tenders jsonb, p_account_id uuid,
  p_expected_total bigint, p_cash_received bigint, p_upi_verified boolean
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_staff('counter');
  receipt_key text := 'retail-sale:' || p_request_id;
  original bakery_private.counter_retail_orders;
  request jsonb;
  details jsonb;
  order_request jsonb;
  quote jsonb;
  account bakery_private.shop_credit_accounts;
  sale_id uuid;
  cash bigint;
  upi bigint;
  udhar bigint;
  store_credit bigint;
  day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_request_id is null or p_expected_total is null or p_expected_total not between 1 and 10000000000
    or p_cash_received is null or p_cash_received not between 0 and 10000000000
    or p_upi_verified is null or jsonb_typeof(p_tenders) is distinct from 'object'
    or octet_length(p_tenders::text) > 256 or jsonb_typeof(p_lines) is distinct from 'array'
    or octet_length(p_lines::text) > 12000 then
    raise exception 'Enter a valid retail basket and split payment.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_each(p_tenders)) not between 2 and 5
    or exists (
      select 1 from jsonb_each(p_tenders) tender
      where tender.key not in ('cash', 'upi', 'card', 'udhar', 'store_credit')
        or jsonb_typeof(tender.value) <> 'number'
        or tender.value::text !~ '^[1-9][0-9]{0,10}$'
    ) then
    raise exception 'Enter at least two payment amounts in whole paise.' using errcode = '22023';
  end if;
  if (select sum(value::bigint) from jsonb_each_text(p_tenders)) <> p_expected_total then
    raise exception 'Payment amounts must equal the bill total.' using errcode = '22023';
  end if;
  cash := coalesce((p_tenders ->> 'cash')::bigint, 0);
  upi := coalesce((p_tenders ->> 'upi')::bigint, 0);
  udhar := coalesce((p_tenders ->> 'udhar')::bigint, 0);
  store_credit := coalesce((p_tenders ->> 'store_credit')::bigint, 0);
  if p_cash_received < cash or (cash = 0 and p_cash_received <> 0) then
    raise exception 'Cash received must cover the cash portion of the bill.' using errcode = '22023';
  end if;
  if (upi > 0) <> p_upi_verified then
    raise exception 'Verify UPI in the shop bank or merchant app before recording payment.' using errcode = '22023';
  end if;
  if (p_account_id is not null) <> (udhar + store_credit > 0) then
    raise exception 'Choose an active approved customer account.' using errcode = '22023';
  end if;

  request := jsonb_build_object('lines', p_lines, 'tenders', p_tenders,
    'account_id', p_account_id, 'expected_total', p_expected_total,
    'cash_received', p_cash_received, 'upi_verified', p_upi_verified);
  perform pg_advisory_xact_lock(hashtextextended('bakery:retail-order:' || p_request_id, 0));
  perform pg_advisory_xact_lock(hashtextextended(clerk::text || ':' || receipt_key, 0));
  select * into original from bakery_private.counter_retail_orders where request_id = p_request_id;
  if found then
    if (original.staff_id, original.request) is distinct from (clerk, request) then
      raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
    end if;
    return bakery_private.counter_retail_sale_data(original.order_id);
  end if;
  if exists (select 1 from public.orders where created_by = clerk and request_id = receipt_key) then
    raise exception 'This retail receipt reference is already in use.' using errcode = 'PT409';
  end if;
  if not bakery_private.flag('retail_counter') or not bakery_private.flag('mixed_counter') then
    raise exception 'Split payments are disabled.' using errcode = '42501';
  end if;

  if p_account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = p_account_id for update;
    if not found or account.user_id is null then
      raise exception 'Choose an active approved customer account.' using errcode = '22023';
    end if;
    if udhar > 0 and bakery_private.retail_account_balance(p_account_id, false) + udhar > account.credit_limit then
      raise exception 'The sale exceeds the approved Udhar limit.' using errcode = 'PT409';
    end if;
    if store_credit > 0 and bakery_private.retail_account_balance(p_account_id, true) < store_credit then
      raise exception 'The sale exceeds the available store credit.' using errcode = 'PT409';
    end if;
  end if;

  details := bakery_private.counter_convert_units(p_lines);
  -- Use a non-cash legacy marker so the cash-only exchange cannot settle a
  -- split return against a new cash receipt. Split refunds still use item returns.
  order_request := jsonb_build_object('items', details -> 'items', 'fulfillment', 'counter',
    'request_id', receipt_key, 'payment', 'card');
  quote := bakery_private.validate_growth_order(order_request, true, clerk) -> 'quote';
  if ((quote ->> 'subtotal')::bigint + (quote ->> 'delivery')::bigint
      - (quote ->> 'discount')::bigint) is distinct from p_expected_total then
    raise exception 'Retail prices changed. Review the bill before accepting payment.' using errcode = 'PT409';
  end if;

  sale_id := (bakery_private.place_growth_order(order_request, clerk, false) ->> 'id')::uuid;
  insert into bakery_private.counter_retail_orders(request_id, staff_id, order_id, request, units)
  values (p_request_id, clerk, sale_id, request, details -> 'units');
  insert into bakery_private.counter_mixed_sales values (
    sale_id, p_account_id, p_cash_received, p_cash_received - cash, p_upi_verified);
  insert into bakery_private.counter_mixed_tenders (order_id, method, amount)
  select sale_id, key, value::bigint from jsonb_each_text(p_tenders);
  update public.payments set amount = 0 where order_id = sale_id;
  if udhar > 0 then
    insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
    values (gen_random_uuid(), p_account_id, day, udhar, 'Counter sale ' || sale_id, clerk);
  end if;
  if store_credit > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, amount, staff_id)
    values (p_account_id, sale_id, -store_credit, clerk);
  end if;
  perform bakery_private.audit('counter.mixed_sale', sale_id, jsonb_build_object('tenders', p_tenders));
  return bakery_private.counter_retail_sale_data(sale_id);
end;
$$;

alter table bakery_private.counter_item_returns drop constraint counter_item_returns_settlement_check;
alter table bakery_private.counter_item_returns add constraint counter_item_returns_settlement_check
  check (settlement in ('manual', 'store_credit', 'udhar', 'mixed'));

create or replace function bakery_private.guard_legacy_counter_refund()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale_id uuid;
begin
  select order_id into sale_id from public.payments where id = new.payment_id;
  if exists (select 1 from bakery_private.counter_item_returns where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_retail_tenders where order_id = sale_id)
    or exists (select 1 from bakery_private.counter_mixed_sales where order_id = sale_id) then
    raise exception 'Use item returns for this counter receipt.' using errcode = 'PT409';
  end if;
  return new;
end;
$$;

alter function bakery_private.counter_return_settlement(uuid, uuid, uuid, bigint)
  rename to counter_return_settlement_before_mixed;
create function bakery_private.counter_return_settlement(
  p_return uuid, p_order uuid, p_credit_account uuid, p_amount bigint
)
returns text language plpgsql set search_path = '' as $$
declare
  mixed bakery_private.counter_mixed_sales;
  account bakery_private.shop_credit_accounts;
  tender record;
  remaining bigint := p_amount;
  share bigint;
  debt bigint;
  credit bigint := 0;
  credit_from_udhar bigint;
begin
  select * into mixed from bakery_private.counter_mixed_sales where order_id = p_order;
  if not found then
    return bakery_private.counter_return_settlement_before_mixed(p_return, p_order, p_credit_account, p_amount);
  end if;
  if p_credit_account is not null then
    raise exception 'Return split payments to their original methods.' using errcode = '22023';
  end if;
  if mixed.account_id is not null then
    select * into account from bakery_private.shop_credit_accounts where id = mixed.account_id for update;
    if not found or account.user_id is null then
      raise exception 'The original customer account needs review before returning this payment.' using errcode = 'PT409';
    end if;
  end if;

  -- record_counter_item_return has locked the order. Prior requests leave each
  -- method's unused share available, with a consistent debt-first priority.
  for tender in
    select t.method, t.amount - coalesce((
      select sum(r.amount) from bakery_private.counter_mixed_returns r
      where r.order_id = p_order and r.method = t.method), 0) as available
    from bakery_private.counter_mixed_tenders t where t.order_id = p_order
    order by array_position(array['udhar', 'store_credit', 'card', 'upi', 'cash']::text[], t.method)
  loop
    exit when remaining = 0;
    share := least(remaining, tender.available);
    continue when share <= 0;
    credit_from_udhar := 0;
    if tender.method = 'udhar' then
      debt := least(share, bakery_private.retail_account_balance(mixed.account_id, false));
      if debt > 0 then
        insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
        values (gen_random_uuid(), mixed.account_id, (now() at time zone 'Asia/Kolkata')::date,
          -debt, 'Counter return ' || p_return, auth.uid());
      end if;
      credit_from_udhar := share - debt;
      credit := credit + credit_from_udhar;
    elsif tender.method = 'store_credit' then
      credit := credit + share;
    end if;
    insert into bakery_private.counter_mixed_returns (return_id, order_id, method, amount, udhar_credit)
    values (p_return, p_order, tender.method, share, credit_from_udhar);
    remaining := remaining - share;
  end loop;
  if remaining <> 0 then
    raise exception 'The refund exceeds the remaining payment amounts.' using errcode = 'PT409';
  end if;
  if credit > 0 then
    insert into bakery_private.store_credit_entries(account_id, order_id, return_id, amount, staff_id)
    values (mixed.account_id, p_order, p_return, credit, auth.uid());
  end if;
  return 'mixed';
end;
$$;

alter function bakery_private.counter_item_return_data(uuid) rename to counter_item_return_data_before_mixed;
create function bakery_private.counter_item_return_data(p_return uuid)
returns jsonb language sql stable set search_path = '' as $$
  select bakery_private.counter_item_return_data_before_mixed(p_return) ||
    coalesce((select jsonb_build_object('refund_tenders',
      jsonb_agg(jsonb_build_object('method', method, 'amount', total) order by method))
      from (
        select method, sum(amount) as total
        from (
          select method, amount - udhar_credit as amount
          from bakery_private.counter_mixed_returns where return_id = p_return
          union all
          select 'store_credit', udhar_credit
          from bakery_private.counter_mixed_returns where return_id = p_return and udhar_credit > 0
        ) allocations
        where amount > 0 group by method
      ) amounts having count(*) > 0), '{}'::jsonb);
$$;

alter function bakery_private.cash_figures(date) rename to cash_figures_before_mixed;
create function bakery_private.cash_figures(p_day date)
returns jsonb language sql stable set search_path = '' as $$
  with bounds as (
    select p_day::timestamp at time zone 'Asia/Kolkata' as start_at,
      (p_day + 1)::timestamp at time zone 'Asia/Kolkata' as end_at
  ), base as (select bakery_private.cash_figures_before_mixed(p_day) as figures),
  paid as (
    select coalesce(sum(t.amount) filter (where t.method = 'cash'), 0) as cash,
      coalesce(sum(t.amount) filter (where t.method = 'upi'), 0) as upi,
      coalesce(sum(t.amount) filter (where t.method = 'card'), 0) as card,
      coalesce(sum(t.amount) filter (where t.method = 'udhar'), 0) as udhar,
      coalesce(sum(t.amount) filter (where t.method = 'store_credit'), 0) as store_credit
    from bakery_private.counter_mixed_tenders t join public.payments p on p.order_id = t.order_id
    cross join bounds b where p.paid_at >= b.start_at and p.paid_at < b.end_at
  ), returned as (
    select coalesce(sum(t.amount) filter (where t.method = 'cash'), 0) as cash,
      coalesce(sum(t.amount) filter (where t.method = 'upi'), 0) as upi,
      coalesce(sum(t.amount) filter (where t.method = 'card'), 0) as card
    from bakery_private.counter_mixed_returns t join bakery_private.counter_item_returns r on r.id = t.return_id
    cross join bounds b where r.created_at >= b.start_at and r.created_at < b.end_at
  )
  select figures || jsonb_build_object(
    'counter_cash', (figures ->> 'counter_cash')::bigint + paid.cash,
    'upi', (figures ->> 'upi')::bigint + paid.upi,
    'card', (figures ->> 'card')::bigint + paid.card,
    'counter_udhar', (figures ->> 'counter_udhar')::bigint + paid.udhar,
    'counter_store_credit', (figures ->> 'counter_store_credit')::bigint + paid.store_credit,
    'cash_refunds', (figures ->> 'cash_refunds')::bigint + returned.cash,
    'upi_item_refunds', (figures ->> 'upi_item_refunds')::bigint + returned.upi,
    'card_item_refunds', (figures ->> 'card_item_refunds')::bigint + returned.card
  ) from base cross join paid cross join returned;
$$;

create or replace function public.get_counter_invoice(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  perform bakery_private.require_cashier_order_scope(p_order);
  return (select details || jsonb_build_object('tender',
    coalesce(t.method, s.payment), 'paid_without_cash', coalesce(t.paid_without_cash, 0))
    || coalesce(bakery_private.counter_mixed_sale_details(p_order), '{}'::jsonb)
    from bakery_private.counter_invoices i join public.orders s on s.id = i.order_id
    left join bakery_private.counter_retail_tenders t on t.order_id = i.order_id
    where i.order_id = p_order);
end;
$$;

revoke all on function public.mixed_counter_enabled(), public.save_mixed_counter_enabled(boolean),
  public.place_mixed_counter_order(uuid,jsonb,jsonb,uuid,bigint,bigint,boolean),
  bakery_private.counter_mixed_sale_details(uuid), bakery_private.counter_item_return_data(uuid),
  bakery_private.counter_return_settlement(uuid,uuid,uuid,bigint),
  bakery_private.counter_retail_sale_data(uuid), bakery_private.cash_figures(date)
from public, anon, authenticated, service_role;
grant execute on function public.mixed_counter_enabled(), public.save_mixed_counter_enabled(boolean),
  public.place_mixed_counter_order(uuid,jsonb,jsonb,uuid,bigint,bigint,boolean) to authenticated;
