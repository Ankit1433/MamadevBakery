create sequence bakery_private.product_sku_sequence;

create table bakery_private.product_inventory_details (
  product_id uuid primary key references public.products on delete cascade,
  sku text not null unique default (
    'MB-' || nextval('bakery_private.product_sku_sequence')::text
  ),
  shelf text not null default '' check (length(shelf) <= 80),
  rack text not null default '' check (length(rack) <= 80),
  storage_location text not null default '' check (length(storage_location) <= 120),
  margin_threshold_bps integer not null default 0 check (margin_threshold_bps between 0 and 10000),
  revision uuid not null default gen_random_uuid()
);

-- A single registry enforces uniqueness across primary and alternate codes.
create table bakery_private.product_barcode_registry (
  barcode text primary key check (length(barcode) between 1 and 80),
  product_id uuid not null references public.products on delete cascade,
  is_primary boolean not null default false
);
create index product_barcode_registry_product_idx on bakery_private.product_barcode_registry (product_id);
create unique index product_barcode_registry_primary_idx
  on bakery_private.product_barcode_registry (product_id) where is_primary;

create table bakery_private.product_price_history (
  id bigint generated always as identity primary key,
  product_id uuid not null,
  price integer not null,
  mrp integer not null,
  unit_cost integer not null,
  actor_id uuid,
  actor_name text,
  effective_at timestamptz not null default clock_timestamp(),
  origin text not null check (origin in ('baseline','created','changed'))
);
create index product_price_history_product_idx
  on bakery_private.product_price_history (product_id, id desc);
create index inventory_purchase_items_product_idx
  on public.inventory_purchase_items (product_id, purchase_id);

alter table bakery_private.product_inventory_details enable row level security;
alter table bakery_private.product_barcode_registry enable row level security;
alter table bakery_private.product_price_history enable row level security;
revoke all on bakery_private.product_inventory_details, bakery_private.product_barcode_registry,
  bakery_private.product_price_history from public, anon, authenticated, service_role;
revoke all on sequence bakery_private.product_sku_sequence from public, anon, authenticated, service_role;

-- Existing catalogue amounts are recorded as a starting point. They have no known historical actor.
insert into bakery_private.product_inventory_details (product_id)
select id from public.products order by id;
insert into bakery_private.product_barcode_registry (barcode, product_id, is_primary)
select barcode, id, true from public.products where barcode <> '';
insert into bakery_private.product_price_history (product_id, price, mrp, unit_cost, origin)
select id, price, mrp, cost, 'baseline' from public.products;

create function bakery_private.capture_product_inventory_details()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    insert into bakery_private.product_inventory_details (product_id)
    values (new.id);
  elsif new is distinct from old then
    update bakery_private.product_inventory_details set revision = gen_random_uuid()
    where product_id = new.id;
  end if;

  if tg_op = 'INSERT' or new.barcode is distinct from old.barcode then
    delete from bakery_private.product_barcode_registry
    where product_id = new.id and is_primary;
    if new.barcode <> '' then
      insert into bakery_private.product_barcode_registry (barcode, product_id, is_primary)
      values (new.barcode, new.id, true)
      on conflict (barcode) do update set is_primary = true
        where bakery_private.product_barcode_registry.product_id = excluded.product_id;
      if not found then
        raise exception 'This barcode already belongs to another product.' using errcode = '23505';
      end if;
    end if;
  end if;

  if tg_op = 'INSERT' or (new.price,new.mrp,new.cost) is distinct from (old.price,old.mrp,old.cost) then
    insert into bakery_private.product_price_history
      (product_id, price, mrp, unit_cost, actor_id, actor_name, origin)
    values (new.id, new.price, new.mrp, new.cost, v_actor,
      (select nullif(trim(name),'') from public.profiles where id = v_actor),
      case when tg_op = 'INSERT' then 'created' else 'changed' end);
  end if;
  return new;
end;
$$;

create trigger product_inventory_details_captured
after insert or update on public.products
for each row execute function bakery_private.capture_product_inventory_details();

create function bakery_private.catalogue_match_text(p_text text)
returns text immutable language sql set search_path = '' as $$
  select lower(trim(regexp_replace(coalesce(p_text, ''), '[[:space:]]+', ' ', 'g')));
$$;

create function public.list_counter_catalogue_codes()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_inventory boolean := public.staff_can('inventory');
begin
  if not v_inventory and not public.staff_can('counter') then
    raise exception 'Staff access required.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('product_id', p.id, 'sku', d.sku,
      'barcodes', coalesce((
        select jsonb_agg(b.barcode order by b.is_primary desc,b.barcode)
        from bakery_private.product_barcode_registry b where b.product_id = p.id
      ), '[]'::jsonb)) || case when v_inventory then jsonb_build_object(
        'shelf',d.shelf,'rack',d.rack,'storage_location',d.storage_location)
        else '{}'::jsonb end order by p.id)
    from public.products p join bakery_private.product_inventory_details d on d.product_id = p.id
    where p.active or v_inventory
  ), '[]'::jsonb);
end;
$$;

create function public.get_product_inventory_details(p_product_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('inventory');
  if p_product_id is null then return '{}'::jsonb; end if;

  return (
    select to_jsonb(d) || jsonb_build_object('product', to_jsonb(p),
      'additional_barcodes', coalesce((
        select jsonb_agg(b.barcode order by b.barcode)
        from bakery_private.product_barcode_registry b
        where b.product_id = d.product_id and not b.is_primary
      ), '[]'::jsonb),
      'price_history', coalesce((
        select jsonb_agg(to_jsonb(h) || jsonb_build_object('margin_bps',
          case when h.unit_cost > 0 then (h.price - h.unit_cost)::bigint * 10000 / h.price end)
          order by h.id desc)
        from (
          select id, price, mrp, unit_cost, actor_id, actor_name, effective_at, origin
          from bakery_private.product_price_history
          where product_id = d.product_id order by id desc limit 30
        ) h
      ), '[]'::jsonb),
      'purchase_costs', coalesce((
        select jsonb_agg(to_jsonb(c) order by c.purchased_on desc, c.recorded_at desc, c.line_number)
        from (
          select r.purchased_on, r.created_at as recorded_at, r.created_by as actor_id,
            nullif(trim(staff.name),'') as actor_name, i.line_number, i.quantity, i.unit_cost
          from public.inventory_purchase_items i
          join public.inventory_purchases r on r.id = i.purchase_id
          left join public.profiles staff on staff.id = r.created_by
          where i.product_id = d.product_id
          order by r.purchased_on desc, r.created_at desc, i.line_number limit 30
        ) c
      ), '[]'::jsonb)
    )
    from bakery_private.product_inventory_details d join public.products p on p.id = d.product_id
    where d.product_id = p_product_id
  );
end;
$$;

create function public.save_inventory_product(
  p_product jsonb, p_details jsonb, p_accept_margin_warning boolean default false
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(nullif(p_product ->> 'id', '')::uuid, gen_random_uuid());
  v_existing public.products;
  v_previous bakery_private.product_inventory_details;
  v_primary text := trim(coalesce(p_product ->> 'barcode', ''));
  v_shelf text := trim(coalesce(p_details ->> 'shelf', ''));
  v_rack text := trim(coalesce(p_details ->> 'rack', ''));
  v_location text := trim(coalesce(p_details ->> 'storage_location', ''));
  v_threshold integer := coalesce((p_details ->> 'margin_threshold_bps')::integer, 0);
  v_price integer := (p_product ->> 'price')::integer;
  v_cost integer := coalesce((p_product ->> 'cost')::integer, 0);
  v_codes text[];
begin
  perform bakery_private.require_staff('inventory');
  if jsonb_typeof(p_product) is distinct from 'object' or octet_length(p_product::text) > 25000
      or jsonb_typeof(p_details) is distinct from 'object' or octet_length(p_details::text) > 5000
      or jsonb_typeof(p_details -> 'additional_barcodes') is distinct from 'array'
      or jsonb_array_length(p_details -> 'additional_barcodes') > 12
      or v_threshold not between 0 and 10000 or length(v_shelf) > 80 or length(v_rack) > 80
      or length(v_location) > 120 or (v_shelf || v_rack || v_location) ~ '[[:cntrl:]]' then
    raise exception 'Check product storage details, margin target and barcodes.' using errcode = '22023';
  end if;

  select coalesce(array_agg(trim(value)), '{}') into v_codes
  from jsonb_array_elements_text(p_details -> 'additional_barcodes') b(value);
  if exists (
    select 1 from unnest(v_codes) barcode
    where barcode is null or barcode !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' or barcode = v_primary
  ) or (select count(distinct barcode) from unnest(v_codes) barcode) <> cardinality(v_codes) then
    raise exception 'Enter each valid barcode once.' using errcode = '22023';
  end if;

  -- Catalogue editor and bulk create share this lock for duplicate detection.
  perform pg_advisory_xact_lock(hashtextextended('bakery-product-catalogue-identity',0));
  select * into v_existing from public.products where id = v_id for update;
  if v_existing.id is not null then
    select * into strict v_previous from bakery_private.product_inventory_details where product_id = v_id;
    if (p_details ->> 'revision')::uuid is distinct from v_previous.revision then
      raise exception 'Product details changed. Reopen the product and try again.' using errcode = 'PT409';
    end if;
  end if;

  if v_primary is distinct from coalesce(v_existing.barcode,'') and v_primary <> ''
      and v_primary !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$' then
    raise exception 'Enter a valid primary barcode.' using errcode = '22023';
  end if;
  if (v_existing.category_id, bakery_private.catalogue_match_text(v_existing.name),
      bakery_private.catalogue_match_text(v_existing.brand), bakery_private.catalogue_match_text(v_existing.size))
      is distinct from ((p_product ->> 'category_id')::uuid,
      bakery_private.catalogue_match_text(p_product ->> 'name'),
      bakery_private.catalogue_match_text(p_product ->> 'brand'),
      bakery_private.catalogue_match_text(p_product ->> 'size'))
      and exists (
        select 1 from public.products p
        where p.id <> v_id and p.category_id = (p_product ->> 'category_id')::uuid
          and bakery_private.catalogue_match_text(p.name) = bakery_private.catalogue_match_text(p_product ->> 'name')
          and bakery_private.catalogue_match_text(p.brand) = bakery_private.catalogue_match_text(p_product ->> 'brand')
          and bakery_private.catalogue_match_text(p.size) = bakery_private.catalogue_match_text(p_product ->> 'size')
      ) then
    raise exception 'A product with this name, brand, pack size and category already exists.'
      using errcode = '23505';
  end if;

  if ((v_existing.price,v_existing.cost,v_previous.margin_threshold_bps)
      is distinct from (v_price,v_cost,v_threshold)
      or (not v_existing.active and coalesce((p_product ->> 'active')::boolean,true)))
      and v_cost > 0 and (v_price - v_cost)::bigint * 10000 < v_price::bigint * v_threshold
      and p_accept_margin_warning is distinct from true then
    raise exception 'Confirm the below-cost or low-margin product price.' using errcode = 'PT409';
  end if;

  perform public.save_product(p_product || jsonb_build_object('id',v_id));
  delete from bakery_private.product_barcode_registry
    where product_id = v_id and not is_primary and barcode <> all(v_codes);
  insert into bakery_private.product_barcode_registry (barcode, product_id)
    select code,v_id from unnest(v_codes) code
    where not exists (
      select 1 from bakery_private.product_barcode_registry
      where barcode = code and product_id = v_id and not is_primary
    ) order by code;
  update bakery_private.product_inventory_details set shelf = v_shelf, rack = v_rack,
    storage_location = v_location, margin_threshold_bps = v_threshold, revision = gen_random_uuid()
    where product_id = v_id;
  if p_accept_margin_warning is true and v_cost > 0
      and (v_price - v_cost)::bigint * 10000 < v_price::bigint * v_threshold then
    perform bakery_private.audit('product.margin_warning_accepted', v_id,
      jsonb_build_object('price',v_price,'cost',v_cost,'margin_threshold_bps',v_threshold));
  end if;
  return v_id;
end;
$$;

create function public.get_inventory_reorder_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_expiry_days integer;
begin
  perform bakery_private.require_staff('inventory');
  v_expiry_days := coalesce((public.get_storefront_settings() ->> 'expiry_alert_days')::integer,7);
  return coalesce((select jsonb_agg(to_jsonb(items) order by items.suggested_units desc, items.product) from (
    select p.id as product_id, p.name as product, d.sku,
      totals.available, totals.expiring,
      greatest(p.low_stock - (totals.available - totals.expiring),0) as suggested_units
    from public.products p join bakery_private.product_inventory_details d on d.product_id = p.id
    cross join lateral (
      select coalesce(sum(b.quantity),0) as available,
        coalesce(sum(b.quantity) filter (where b.expires_at <= now() + make_interval(days => v_expiry_days)),0) as expiring
      from public.inventory_batches b where b.product_id = p.id and b.quantity > 0
        and (b.expires_at is null or b.expires_at > now())
    ) totals
    where p.active and (totals.available <= p.low_stock or totals.expiring > 0)
    order by suggested_units desc, p.name, p.id limit 100
  ) items), '[]'::jsonb);
end;
$$;

create function public.bulk_assign_product_barcodes(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
  v_inserted integer;
begin
  perform bakery_private.require_staff('inventory');
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 200
      or octet_length(p_rows::text) > 25000 then
    raise exception 'Enter 1 to 200 SKU and barcode pairs.' using errcode = '22023';
  end if;
  v_count := jsonb_array_length(p_rows);
  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    where jsonb_typeof(row) is distinct from 'object'
      or jsonb_typeof(row -> 'sku') is distinct from 'string'
      or jsonb_typeof(row -> 'barcode') is distinct from 'string'
      or row ->> 'barcode' !~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$'
      or not exists (
        select 1 from bakery_private.product_inventory_details d where d.sku = row ->> 'sku'
      )
  ) or (select count(distinct row ->> 'barcode') from jsonb_array_elements(p_rows) row) <> v_count then
    raise exception 'Use a valid SKU and one unique barcode per row.' using errcode = '22023';
  end if;

  perform p.id from public.products p
    join bakery_private.product_inventory_details d on d.product_id = p.id
    where d.sku in (select row ->> 'sku' from jsonb_array_elements(p_rows) row)
    order by p.id for update of p;
  with added as (
    insert into bakery_private.product_barcode_registry (barcode, product_id)
    select row ->> 'barcode', d.product_id
    from jsonb_array_elements(p_rows) row
    join bakery_private.product_inventory_details d on d.sku = row ->> 'sku'
    order by row ->> 'barcode'
    on conflict (barcode) do nothing
    returning product_id
  ), refreshed as (
    update bakery_private.product_inventory_details
    set revision = gen_random_uuid()
    where product_id in (select product_id from added)
  )
  select count(*)::integer into v_inserted from added;

  if exists (
    select 1 from jsonb_array_elements(p_rows) row
    join bakery_private.product_inventory_details d on d.sku = row ->> 'sku'
    join bakery_private.product_barcode_registry b on b.barcode = row ->> 'barcode'
    where b.product_id <> d.product_id
  ) then
    raise exception 'A barcode already belongs to another product.' using errcode = '23505';
  end if;
  if exists (
    select 1 from bakery_private.product_barcode_registry b
    join bakery_private.product_inventory_details d on d.product_id = b.product_id
    where not b.is_primary and d.sku in (select row ->> 'sku' from jsonb_array_elements(p_rows) row)
    group by b.product_id having count(*) > 12
  ) then
    raise exception 'Use at most 12 additional barcodes per product.' using errcode = '22023';
  end if;
  if v_inserted > 0 then
    perform bakery_private.audit('products.barcodes_assigned',null,jsonb_build_object('count',v_inserted));
  end if;
  return v_count;
end;
$$;

revoke execute on function bakery_private.capture_product_inventory_details(),
  bakery_private.catalogue_match_text(text), public.list_counter_catalogue_codes(),
  public.get_product_inventory_details(uuid), public.save_inventory_product(jsonb,jsonb,boolean),
  public.bulk_assign_product_barcodes(jsonb), public.get_inventory_reorder_list()
  from public, anon, authenticated, service_role;
grant execute on function public.list_counter_catalogue_codes(),
  public.get_product_inventory_details(uuid), public.save_inventory_product(jsonb,jsonb,boolean),
  public.bulk_assign_product_barcodes(jsonb), public.get_inventory_reorder_list() to authenticated;
