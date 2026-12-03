create function bakery_private.checked_shop_products(p_rows jsonb)
returns table(product_name text, category_id uuid, barcode text, price integer, mrp integer, unit_cost integer)
language plpgsql stable set search_path = '' as $$
declare
  v_row record;
  v_category uuid;
  v_count integer := 0;
  v_codes text[] := '{}';
  v_code text;
  v_name text;
  v_category_name text;
begin
  if jsonb_typeof(p_rows) is distinct from 'array' or octet_length(p_rows::text) > 250000 then
    raise exception 'Invalid product import.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 200 then
    raise exception 'Import 1 to 200 products per file.' using errcode = '22023';
  end if;
  for v_row in
    select * from jsonb_to_recordset(p_rows)
      as item(name text, category text, barcode text, price integer, mrp integer, cost integer)
  loop
    v_count := v_count + 1;
    v_code := trim(coalesce(v_row.barcode, ''));
    v_name := trim(coalesce(v_row.name, ''));
    v_category_name := trim(coalesce(v_row.category, ''));
    select c.id into v_category from public.categories c
    where lower(trim(c.name)) = lower(v_category_name);
    if v_category is null or length(v_name) not between 1 and 140 or v_name ~ '[[:cntrl:]]'
      or length(v_category_name) not between 1 and 120 or v_category_name ~ '[[:cntrl:]]'
      or v_code !~ '^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$'
      or v_row.price is null or v_row.mrp is null or v_row.cost is null
      or v_row.price not between 1 and 100000000 or v_row.mrp not between v_row.price and 100000000
      or v_row.cost not between 0 and 100000000 then
      raise exception 'Product row % has an invalid category, product name, barcode or price.', v_count
        using errcode = '22023';
    end if;
    if v_code = any(v_codes) or exists (select 1 from public.products p where p.barcode = v_code) then
      raise exception 'Product row % repeats an existing or imported barcode.', v_count using errcode = '23505';
    end if;
    v_codes := array_append(v_codes, v_code);
    return query select v_name, v_category, v_code, v_row.price, v_row.mrp, v_row.cost;
  end loop;
end;
$$;

create function public.preview_shop_products(p_rows jsonb)
returns integer language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (select count(*)::integer from bakery_private.checked_shop_products(p_rows));
end;
$$;

create or replace function public.import_shop_products(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
begin
  perform bakery_private.require_admin();
  insert into public.products (name, category_id, barcode, price, mrp, cost, active)
  select x.product_name, x.category_id, x.barcode, x.price, x.mrp, x.unit_cost, false
  from bakery_private.checked_shop_products(p_rows) x;
  get diagnostics v_count = row_count;
  perform bakery_private.audit('products.imported', null, jsonb_build_object('count', v_count));
  return v_count;
end;
$$;

revoke execute on function bakery_private.checked_shop_products(jsonb), public.preview_shop_products(jsonb)
from public, anon, authenticated, service_role;
grant execute on function public.preview_shop_products(jsonb) to authenticated;
