alter function bakery_private.checked_shop_products(jsonb)
  rename to checked_shop_products_legacy;

create function bakery_private.checked_shop_products(p_rows jsonb)
returns table(product_name text, category_id uuid, barcode text, price integer, mrp integer, unit_cost integer)
language plpgsql stable set search_path = '' as $$
declare
  v_name_keys text[] := '{}';
  v_key text;
  v_row record;
  v_line integer := 1;
begin
  for v_row in select * from bakery_private.checked_shop_products_legacy(p_rows) loop
    v_line := v_line + 1;
    v_key := v_row.category_id::text || ':' || bakery_private.catalogue_match_text(v_row.product_name);
    if v_key = any(v_name_keys) or exists (
      select 1 from public.products p where p.category_id = v_row.category_id and p.brand = '' and p.size = ''
        and bakery_private.catalogue_match_text(p.name) = bakery_private.catalogue_match_text(v_row.product_name)
    ) then
      raise exception 'Product row % repeats a catalogue name in this category.', v_line using errcode = '23505';
    end if;
    if exists (
      select 1 from bakery_private.product_barcode_registry b where b.barcode = v_row.barcode
    ) then
      raise exception 'Product row % repeats an assigned barcode.', v_line using errcode = '23505';
    end if;
    v_name_keys := array_append(v_name_keys, v_key);
    return query select v_row.product_name, v_row.category_id, v_row.barcode, v_row.price, v_row.mrp, v_row.unit_cost;
  end loop;
end;
$$;

create or replace function public.preview_shop_products(p_rows jsonb)
returns integer language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('inventory');
  return (select count(*)::integer from bakery_private.checked_shop_products(p_rows));
end;
$$;

create or replace function public.import_shop_products(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
begin
  perform bakery_private.require_staff('inventory');
  perform pg_advisory_xact_lock(hashtextextended('bakery-product-catalogue-identity',0));
  insert into public.products (name, category_id, barcode, price, mrp, cost, active)
  select x.product_name, x.category_id, x.barcode, x.price, x.mrp, x.unit_cost, false
    from bakery_private.checked_shop_products(p_rows) x;
  get diagnostics v_count = row_count;
  perform bakery_private.audit('products.imported', null, jsonb_build_object('count', v_count));
  return v_count;
end;
$$;

revoke execute on function bakery_private.checked_shop_products(jsonb),
  bakery_private.checked_shop_products_legacy(jsonb), public.preview_shop_products(jsonb),
  public.import_shop_products(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.preview_shop_products(jsonb), public.import_shop_products(jsonb) to authenticated;
