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
