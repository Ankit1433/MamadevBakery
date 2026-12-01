create function public.save_category(p_category jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_category ->> 'id', '')::uuid, gen_random_uuid());
  insert into public.categories (id, name, image)
  values (v_id, trim(p_category ->> 'name'), coalesce(p_category ->> 'image', ''))
  on conflict (id) do update set name = excluded.name, image = excluded.image;
  perform bakery_private.audit('category.saved', v_id);
end;
$$;

create function public.save_product(p_product jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_product ->> 'id', '')::uuid, gen_random_uuid());
  insert into public.products (
    id, category_id, name, price, mrp, cost, low_stock, description, brand, size,
    image, ingredients, allergens, barcode, vegetarian, active, featured
  ) values (
    v_id, (p_product ->> 'category_id')::uuid, trim(p_product ->> 'name'),
    (p_product ->> 'price')::integer, (p_product ->> 'mrp')::integer,
    coalesce((p_product ->> 'cost')::integer, 0),
    coalesce((p_product ->> 'low_stock')::integer, 5),
    coalesce(p_product ->> 'description', ''), coalesce(p_product ->> 'brand', ''),
    coalesce(p_product ->> 'size', ''), coalesce(p_product ->> 'image', ''),
    coalesce(p_product ->> 'ingredients', ''), coalesce(p_product ->> 'allergens', ''),
    trim(coalesce(p_product ->> 'barcode', '')), coalesce((p_product ->> 'vegetarian')::boolean, true),
    coalesce((p_product ->> 'active')::boolean, true),
    coalesce((p_product ->> 'featured')::boolean, false)
  )
  on conflict (id) do update set
    category_id = excluded.category_id, name = excluded.name, price = excluded.price,
    mrp = excluded.mrp, cost = excluded.cost, low_stock = excluded.low_stock,
    description = excluded.description, brand = excluded.brand, size = excluded.size,
    image = excluded.image, ingredients = excluded.ingredients, allergens = excluded.allergens,
    barcode = excluded.barcode, vegetarian = excluded.vegetarian, active = excluded.active,
    featured = excluded.featured;
  perform bakery_private.audit('product.saved', v_id);
end;
$$;

create function public.adjust_stock(
  p_product_id uuid, p_delta integer, p_reason text, p_expires_at timestamptz default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_batch_id uuid;
begin
  if p_delta is null or p_delta = 0 or p_delta not between -1000000 and 1000000
    or length(trim(coalesce(p_reason, ''))) not between 1 and 200 then
    raise exception 'Enter a non-zero stock adjustment and a reason.' using errcode = '22023';
  end if;
  perform 1 from public.products where id = p_product_id for update;
  if not found then
    raise exception 'Product is unavailable.' using errcode = '22023';
  end if;

  if p_delta > 0 then
    insert into public.inventory_batches (product_id, quantity, expires_at)
    values (p_product_id, p_delta, p_expires_at) returning id into v_batch_id;
    insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (v_batch_id, p_product_id, v_actor, p_delta, 'adjustment', trim(p_reason));
  else
    perform bakery_private.consume_stock(p_product_id, -p_delta, trim(p_reason), null, p_expires_at);
  end if;
  perform bakery_private.audit('inventory.adjusted', p_product_id, jsonb_build_object(
    'delta', p_delta, 'reason', trim(p_reason), 'expires_at', p_expires_at
  ));
end;
$$;

create function public.save_zone(p_zone jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_areas text := trim(p_zone ->> 'areas');
begin
  perform bakery_private.require_admin();
  v_id := coalesce(nullif(p_zone ->> 'id', '')::uuid, gen_random_uuid());
  if not exists (
    select 1 from regexp_split_to_table(v_areas, ',') area
    where bakery_private.match_area(area, area) >= 3
  ) then
    raise exception 'Enter comma-separated service localities.' using errcode = '22023';
  end if;
  insert into public.delivery_zones (
    id, name, minimum, fee, areas, active, preorder_only, free_delivery_threshold
  ) values (
    v_id, trim(p_zone ->> 'name'), (p_zone ->> 'minimum')::int, (p_zone ->> 'fee')::int, v_areas,
    coalesce((p_zone ->> 'active')::bool, true),
    coalesce((p_zone ->> 'preorder_only')::bool, false),
    (p_zone ->> 'free_delivery_threshold')::int
  )
  on conflict (id) do update set
    name = excluded.name, minimum = excluded.minimum, fee = excluded.fee,
    areas = excluded.areas, active = excluded.active, preorder_only = excluded.preorder_only,
    free_delivery_threshold = case when p_zone ? 'free_delivery_threshold'
      then excluded.free_delivery_threshold else delivery_zones.free_delivery_threshold end;

  perform bakery_private.audit('zone.saved', v_id);
end;
$$;

create function bakery_private.restore_order_stock(p_order_id uuid)
returns void language plpgsql set search_path = '' as $$
declare
  v_sale public.inventory_movements;
begin
  perform 1
  from public.products p join public.order_items line on line.product_id = p.id
  where line.order_id = p_order_id
  order by p.id for update of p;

  for v_sale in
    select * from public.inventory_movements
    where order_id = p_order_id and kind = 'sale'
    order by product_id, id
  loop
    update public.inventory_batches set quantity = quantity - v_sale.delta where id = v_sale.batch_id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (v_sale.batch_id, v_sale.product_id, p_order_id, auth.uid(), -v_sale.delta, 'restore', 'Order cancelled');
  end loop;
end;
$$;

create function public.update_order(p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_order public.orders;
  v_payment public.payments;
  v_allowed text[];
begin
  select * into v_order from public.orders where id = p_id for update;
  if not found then
    raise exception 'Order is unavailable.' using errcode = '22023';
  end if;
  if p_status = v_order.status then
    return;
  end if;
  v_allowed := case v_order.status
    when 'placed' then array['confirmed', 'cancelled']
    when 'awaiting_confirmation' then array['confirmed', 'cancelled']
    when 'confirmed' then array['preparing', 'cancelled']
    when 'preparing' then array['packed', 'cancelled']
    when 'packed' then case when v_order.fulfillment = 'pickup'
      then array['ready_for_pickup', 'cancelled'] else array['out_for_delivery', 'cancelled'] end
    when 'ready_for_pickup' then array['delivered', 'cancelled']
    when 'out_for_delivery' then array['delivered', 'cancelled']
    when 'delivered' then case when v_order.paid then array['refunded'] else array[]::text[] end
    when 'cancelled' then case when v_order.paid then array['refunded'] else array[]::text[] end
    else array[]::text[]
  end;
  if p_status is null or not (p_status = any(v_allowed)) then
    raise exception 'This order status change is unavailable.' using errcode = '22023';
  end if;
  if p_status = 'cancelled' then
    perform bakery_private.restore_order_stock(p_id);
  end if;
  if p_status = 'refunded' then
    select * into v_payment from public.payments where order_id = p_id for update;
    if v_payment.status <> 'paid' or v_payment.provider <> 'manual' then
      raise exception 'Only collected manual payments can be marked refunded here.' using errcode = '22023';
    end if;
    insert into public.refunds (payment_id, recorded_by, amount)
    values (v_payment.id, v_actor, v_payment.amount);
    update public.payments set status = 'refunded' where id = v_payment.id;
  end if;

  update public.orders set status = p_status, paid = paid and p_status <> 'refunded' where id = p_id;
  insert into public.order_status_history (order_id, status, updated_by) values (p_id, p_status, v_actor);
  if p_status in ('out_for_delivery', 'delivered', 'cancelled') then
    update public.deliveries set status = p_status, updated_at = now() where order_id = p_id;
  end if;
  perform bakery_private.audit('order.status_changed', p_id, jsonb_build_object(
    'from', v_order.status, 'to', p_status
  ));
end;
$$;

create function public.mark_paid(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
begin
  perform bakery_private.require_admin();
  select * into v_order from public.orders where id = p_id for update;
  if not found or v_order.status in ('cancelled', 'refunded') then
    raise exception 'Order cannot be marked paid.' using errcode = '22023';
  end if;
  if v_order.paid then
    return;
  end if;
  update public.payments set status = 'paid', paid_at = now()
    where order_id = p_id and provider = 'manual' and status = 'pending';
  if not found then
    raise exception 'Only manual payments can be marked paid here.' using errcode = '22023';
  end if;
  update public.orders set paid = true where id = p_id;
  perform bakery_private.audit('payment.collected', p_id);
end;
$$;

create function public.assign_delivery(p_id uuid, p_rider text, p_reference text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_rider text := trim(coalesce(p_rider, ''));
  v_reference text := trim(coalesce(p_reference, ''));
begin
  perform bakery_private.require_admin();
  if length(v_rider) > 120 or length(v_reference) > 200 or (v_rider = '' and v_reference = '') then
    raise exception 'Enter a delivery rider or booking reference.' using errcode = '22023';
  end if;
  select * into v_order from public.orders where id = p_id for update;
  if not found or v_order.fulfillment not in ('delivery', 'society')
    or v_order.status in ('cancelled', 'delivered', 'refunded') then
    raise exception 'Order is unavailable for dispatch.' using errcode = '22023';
  end if;
  update public.deliveries set rider = v_rider, courier_reference = v_reference,
    status = case when status = 'pending' then 'assigned' else status end, updated_at = now()
    where order_id = p_id;
  update public.orders set rider = v_rider, courier_reference = v_reference where id = p_id;
  perform bakery_private.audit('delivery.assigned', p_id);
end;
$$;

revoke execute on function public.save_category(jsonb), public.save_product(jsonb),
  public.adjust_stock(uuid, integer, text, timestamptz), public.save_zone(jsonb),
  public.update_order(uuid, text), public.mark_paid(uuid), public.assign_delivery(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.save_category(jsonb), public.save_product(jsonb),
  public.adjust_stock(uuid, integer, text, timestamptz), public.save_zone(jsonb),
  public.update_order(uuid, text), public.mark_paid(uuid), public.assign_delivery(uuid, text, text)
  to authenticated;
