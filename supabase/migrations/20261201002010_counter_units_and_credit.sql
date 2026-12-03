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
