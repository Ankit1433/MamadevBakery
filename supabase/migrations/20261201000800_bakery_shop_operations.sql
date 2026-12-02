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
