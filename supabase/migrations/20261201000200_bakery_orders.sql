create function bakery_private.available_quantity(p_product_id uuid)
returns bigint language sql stable set search_path = '' as $$
  select coalesce(sum(quantity), 0)
  from public.inventory_batches
  where product_id = p_product_id and quantity > 0
    and (expires_at is null or expires_at > now());
$$;

create function bakery_private.audit(p_action text, p_id uuid, p_details jsonb default '{}')
returns void language sql set search_path = '' as $$
  insert into public.audit_logs (actor_id, action, entity_id, details)
  values (auth.uid(), p_action, p_id, p_details);
$$;

create function public.list_products(p_include_inactive boolean default false)
returns jsonb language sql stable security definer set search_path = '' as $$
  with access as (select public.is_admin() as admin)
  select coalesce(jsonb_agg(
    (to_jsonb(p) - 'cost') || jsonb_build_object(
      'stock', stock.quantity,
      'expires_at', stock.earliest_expiry,
      'cost', case when a.admin then p.cost else 0 end
    ) order by p.featured desc, p.name, p.id
  ), '[]'::jsonb)
  from public.products p cross join access a
  cross join lateral (
    select
      coalesce(sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()), 0) as quantity,
      min(b.expires_at) filter (where a.admin or b.expires_at > now()) as earliest_expiry
    from public.inventory_batches b
    where b.product_id = p.id and b.quantity > 0
  ) stock
  where p.active or (p_include_inactive and a.admin);
$$;

create function bakery_private.match_area(p_address text, p_areas text)
returns integer language sql immutable set search_path = '' as $$
  with candidates as (
    select trim(regexp_replace(lower(trim(area)), '[^[:alnum:]]+', ' ', 'g')) as area
    from regexp_split_to_table(p_areas, ',') as area
  )
  select coalesce(max(length(area)), 0)
  from candidates
  where length(area) >= 3
    and strpos(
      ' ' || trim(regexp_replace(lower(trim(p_address)), '[^[:alnum:]]+', ' ', 'g')) || ' ',
      ' ' || area || ' '
    ) > 0;
$$;

create function bakery_private.order_data(p_order public.orders, p_show_cost boolean)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'id', p_order.id, 'created_at', p_order.created_at, 'fulfillment', p_order.fulfillment,
    'status', p_order.status, 'customer', p_order.customer, 'address', p_order.address,
    'phone', p_order.phone, 'instructions', p_order.instructions, 'slot', p_order.slot,
    'rider', p_order.rider, 'courier_reference', p_order.courier_reference,
    'payment', p_order.payment, 'paid', p_order.paid,
    'quote', jsonb_build_object(
      'subtotal', p_order.subtotal, 'delivery', p_order.delivery, 'discount', p_order.discount
    ),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'product_id', line.product_id, 'name', line.name, 'quantity', line.quantity,
        'unit_price', line.unit_price, 'unit_cost', case when p_show_cost then line.unit_cost else 0 end
      ) order by line.name, line.product_id)
      from public.order_items line where line.order_id = p_order.id
    ), '[]'::jsonb),
    'history', coalesce((
      select jsonb_agg(jsonb_build_object('status', h.status, 'at', h.at) order by h.id)
      from public.order_status_history h where h.order_id = p_order.id
    ), '[]'::jsonb)
  );
$$;

create function public.list_orders(p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null then
    raise exception 'Sign in to view orders.' using errcode = '42501';
  end if;
  if p_all then
    perform bakery_private.require_admin();
  end if;
  return coalesce((
    select jsonb_agg(bakery_private.order_data(o, p_all) order by o.created_at desc, o.id)
    from public.orders o where p_all or o.user_id = v_user
  ), '[]'::jsonb);
end;
$$;

create function bakery_private.validate_order(p_request jsonb, p_lock boolean)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_fulfillment text := coalesce(p_request ->> 'fulfillment', '');
  v_payment text := coalesce(p_request ->> 'payment', 'cash');
  v_instructions text := trim(coalesce(p_request ->> 'instructions', ''));
  v_slot_label text := trim(coalesce(p_request ->> 'slot', ''));
  v_coupon_code text := upper(trim(coalesce(p_request ->> 'coupon', '')));
  v_address_id uuid;
  v_address text := '';
  v_phone text := '';
  v_zone_id uuid;
  v_zone public.delivery_zones;
  v_slot public.delivery_slots;
  v_match integer;
  v_item record;
  v_product public.products;
  v_lines jsonb := '[]'::jsonb;
  v_quantity integer;
  v_subtotal bigint := 0;
  v_fee integer := 0;
  v_discount bigint := 0;
  v_coupon public.coupons;
  v_items_count integer;
begin
  if jsonb_typeof(p_request) is distinct from 'object'
    or octet_length(p_request::text) > 32000
    or jsonb_typeof(p_request -> 'items') is distinct from 'object' then
    raise exception 'Invalid basket.' using errcode = '22023';
  end if;
  select count(*) into v_items_count from jsonb_object_keys(p_request -> 'items');
  if v_items_count not between 1 and 50 then
    raise exception 'Add between 1 and 50 different items.' using errcode = '22023';
  end if;
  if length(v_instructions) > 500 or length(v_slot_label) > 120 or length(v_coupon_code) > 32 then
    raise exception 'Checkout details are too long.' using errcode = '22023';
  end if;
  if v_fulfillment not in ('pickup', 'delivery', 'society', 'counter') then
    raise exception 'Choose pickup or delivery.' using errcode = '22023';
  end if;
  if v_fulfillment = 'counter' then
    perform bakery_private.require_admin();
    if not bakery_private.flag('offline_billing') then
      raise exception 'Counter billing is currently unavailable.' using errcode = '22023';
    end if;
    if v_payment not in ('cash', 'upi', 'card') then
      raise exception 'Choose a valid counter payment method.' using errcode = '22023';
    end if;
  elsif v_payment <> 'cash' then
    raise exception 'Online payment is currently unavailable.' using errcode = '22023';
  end if;
  if v_fulfillment = 'society' and not bakery_private.flag('society_delivery') then
    raise exception 'Society delivery is currently unavailable.' using errcode = '22023';
  end if;

  if v_fulfillment in ('delivery', 'society') then
    v_address_id := nullif(coalesce(nullif(p_request ->> 'address_id', ''), p_request #>> '{address,id}'), '')::uuid;
    if v_address_id is not null then
      if p_lock then
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = auth.uid()
        for share;
      else
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = auth.uid();
      end if;
      if not found then
        raise exception 'Saved address is unavailable.' using errcode = '22023';
      end if;
    else
      v_address := trim(coalesce(p_request #>> '{address,line}', ''));
      v_phone := trim(coalesce(p_request #>> '{address,phone}', ''));
      v_zone_id := nullif(p_request #>> '{address,zone_id}', '')::uuid;
    end if;
    if v_zone_id is null or length(v_address) not between 8 and 500
      or v_phone !~ '^[0-9+() -]{10,20}$'
      or length(regexp_replace(v_phone, '[^0-9]', '', 'g')) not between 10 and 15 then
      raise exception 'Provide an address, delivery area and valid phone number.' using errcode = '22023';
    end if;

    if p_lock then
      select * into v_zone from public.delivery_zones where id = v_zone_id for share;
    else
      select * into v_zone from public.delivery_zones where id = v_zone_id;
    end if;
    if v_zone.id is null or not v_zone.active
      or (v_zone.preorder_only and v_fulfillment <> 'society') then
      raise exception 'Delivery is unavailable for this area.' using errcode = '22023';
    end if;
    v_match := bakery_private.match_area(v_address, v_zone.areas);
    if v_match = 0 or exists (
      select 1 from public.delivery_zones other
      where other.active and other.id <> v_zone_id
        and bakery_private.match_area(v_address, other.areas) >= v_match
    ) then
      raise exception 'Include the correct listed locality in your delivery address.' using errcode = '22023';
    end if;
    v_fee := v_zone.fee;

    if v_slot_label ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' or v_fulfillment = 'society' then
      if v_slot_label !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
        raise exception 'Choose an available society delivery slot.' using errcode = '22023';
      end if;
      if p_lock then
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid for update;
      else
        select * into v_slot from public.delivery_slots where id = v_slot_label::uuid;
      end if;
      if v_slot.id is null or not v_slot.active or v_slot.zone_id <> v_zone_id
        or v_slot.starts_at <= now()
        or (v_fulfillment = 'society' and not exists (
          select 1 from public.societies s
          where s.id = v_slot.society_id and s.active and s.zone_id = v_zone_id
        ))
        or (v_fulfillment = 'delivery' and v_slot.society_id is not null)
        or (
          select count(*) from public.orders
          where delivery_slot_id = v_slot.id and status not in ('cancelled', 'refunded')
        ) >= v_slot.capacity then
        raise exception 'This delivery slot is no longer available.' using errcode = '22023';
      end if;
      v_slot_label := to_char(v_slot.starts_at at time zone 'Asia/Kolkata', 'DD Mon, HH24:MI')
        || '–' || to_char(v_slot.ends_at at time zone 'Asia/Kolkata', 'HH24:MI') || ' IST';
    end if;
  else
    v_slot_label := '';
  end if;

  -- Every stock-mutating path locks its product rows in UUID order before batch updates.
  for v_item in select key, value from jsonb_each(p_request -> 'items') order by key loop
    if v_item.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_item.value) is distinct from 'number'
      or v_item.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
    v_quantity := v_item.value::text::int;
    if p_lock then
      select * into v_product from public.products where id = v_item.key::uuid for update;
    else
      select * into v_product from public.products where id = v_item.key::uuid;
    end if;
    if v_product.id is null or not v_product.active then
      raise exception 'A product is no longer available.' using errcode = '22023';
    end if;
    if bakery_private.available_quantity(v_product.id) < v_quantity then
      raise exception 'Insufficient stock for %.', v_product.name using errcode = 'P0001';
    end if;
    v_subtotal := v_subtotal + v_quantity::bigint * v_product.price;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_product.id, 'name', v_product.name, 'quantity', v_quantity,
      'unit_price', v_product.price, 'unit_cost', v_product.cost
    ));
  end loop;

  if v_zone_id is not null then
    if v_subtotal < v_zone.minimum then
      raise exception 'The basket is below the delivery minimum for this area.' using errcode = '22023';
    end if;
    if v_zone.free_delivery_threshold is not null and v_subtotal >= v_zone.free_delivery_threshold then
      v_fee := 0;
    end if;
  end if;

  if v_coupon_code <> '' then
    if not bakery_private.flag('coupons') or v_fulfillment = 'counter' then
      raise exception 'Coupons are currently unavailable.' using errcode = '22023';
    end if;
    if p_lock then
      select * into v_coupon from public.coupons where code = v_coupon_code for share;
    else
      select * into v_coupon from public.coupons where code = v_coupon_code;
    end if;
    if v_coupon.code is null or not v_coupon.active or now() < v_coupon.starts_at
      or (v_coupon.ends_at is not null and now() >= v_coupon.ends_at)
      or v_subtotal < v_coupon.minimum then
      raise exception 'This coupon is unavailable for the basket.' using errcode = '22023';
    end if;
    v_discount := least(v_coupon.amount, v_subtotal);
  end if;

  return jsonb_build_object(
    'quote', jsonb_build_object('subtotal', v_subtotal, 'delivery', v_fee, 'discount', v_discount),
    'lines', v_lines, 'fulfillment', v_fulfillment, 'payment', v_payment, 'address', v_address,
    'phone', v_phone, 'instructions', v_instructions, 'slot', v_slot_label,
    'address_id', v_address_id, 'zone_id', v_zone_id, 'slot_id', v_slot.id, 'coupon_code', v_coupon.code
  );
exception
  when invalid_text_representation then
    raise exception 'An order detail is invalid.' using errcode = '22023';
end;
$$;

create function public.quote_order(p_request jsonb)
returns jsonb language sql security definer set search_path = '' as $$
  select bakery_private.validate_order(p_request, false) -> 'quote';
$$;

create function bakery_private.consume_stock(
  p_product_id uuid, p_quantity integer, p_reason text, p_order uuid,
  p_expiry timestamptz default null
)
returns void language plpgsql set search_path = '' as $$
declare
  v_batch public.inventory_batches;
  v_remaining integer := p_quantity;
  v_take integer;
begin
  for v_batch in
    select * from public.inventory_batches
    where product_id = p_product_id and quantity > 0 and (
      (p_expiry is not null and expires_at = p_expiry)
      or (p_expiry is null and (expires_at is null or expires_at > now()))
    ) order by expires_at asc nulls last, created_at, id
    for update
  loop
    v_take := least(v_remaining, v_batch.quantity);
    update public.inventory_batches set quantity = quantity - v_take where id = v_batch.id;
    insert into public.inventory_movements (batch_id, product_id, order_id, actor_id, delta, kind, reason)
    values (
      v_batch.id, p_product_id, p_order, auth.uid(), -v_take,
      case when p_order is null then 'adjustment' else 'sale' end, p_reason
    );
    v_remaining := v_remaining - v_take;
    exit when v_remaining = 0;
  end loop;
  if v_remaining <> 0 then
    raise exception 'Insufficient stock for %.', (
      select name from public.products where id = p_product_id
    ) using errcode = 'P0001';
  end if;
end;
$$;

create function public.place_order(p_request jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
  v_order public.orders;
  v_result jsonb;
  v_payload jsonb;
  v_line record;
  v_counter boolean;
begin
  if v_user is null then
    raise exception 'Sign in to place an order.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_request) is distinct from 'object' or octet_length(p_request::text) > 32000
    or length(v_key) not between 1 and 120 then
    raise exception 'A valid request ID is required.' using errcode = '22023';
  end if;
  v_payload := jsonb_strip_nulls(jsonb_build_object(
    'items', p_request -> 'items', 'fulfillment', p_request ->> 'fulfillment',
    'payment', coalesce(p_request ->> 'payment', 'cash'),
    'instructions', trim(coalesce(p_request ->> 'instructions', '')),
    'slot', trim(coalesce(p_request ->> 'slot', '')),
    'coupon', upper(trim(coalesce(p_request ->> 'coupon', ''))),
    'address_id', p_request ->> 'address_id', 'address', p_request -> 'address'
  ));
  -- Serialize retries without locking the rest of a customer's purchases.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || v_key, 0));
  select * into v_order from public.orders where created_by = v_user and request_id = v_key;
  if found then
    if v_order.request_payload <> v_payload then
      raise exception 'This request ID has already been used for a different basket.' using errcode = '22023';
    end if;
    if v_order.fulfillment = 'counter' then
      perform bakery_private.require_admin();
    end if;
    return bakery_private.order_data(v_order, v_order.fulfillment = 'counter');
  end if;

  if (p_request ->> 'fulfillment') in ('pickup', 'delivery', 'society') then
    perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
    if (
      select count(*) from public.orders
      where user_id = v_user and created_at >= now() - interval '10 minutes'
    ) >= 5 then
      raise exception 'Too many orders recently. Please wait before placing another order.'
        using errcode = 'P0001';
    end if;
  end if;

  v_result := bakery_private.validate_order(p_request, true);
  v_counter := v_result ->> 'fulfillment' = 'counter';
  insert into public.orders (
    user_id, created_by, request_id, request_payload, fulfillment, status, payment, paid,
    subtotal, delivery, discount, customer, address, phone, instructions,
    slot, delivery_slot_id, zone_id, address_id, coupon_code
  ) values (
    case when v_counter then null else v_user end, v_user, v_key, v_payload, v_result ->> 'fulfillment',
    case when v_counter then 'delivered' else 'placed' end, v_result ->> 'payment', v_counter,
    (v_result #>> '{quote,subtotal}')::bigint, (v_result #>> '{quote,delivery}')::int,
    (v_result #>> '{quote,discount}')::bigint,
    case when v_counter then 'Counter sale' else (
      select coalesce(nullif(p.name, ''), u.email, '')
      from auth.users u left join public.profiles p on p.id = u.id where u.id = v_user
    ) end,
    v_result ->> 'address', v_result ->> 'phone', v_result ->> 'instructions', v_result ->> 'slot',
    (v_result ->> 'slot_id')::uuid, (v_result ->> 'zone_id')::uuid, (v_result ->> 'address_id')::uuid,
    v_result ->> 'coupon_code'
  ) returning * into v_order;

  for v_line in select * from jsonb_to_recordset(v_result -> 'lines')
    as line(product_id uuid, name text, quantity int, unit_price int, unit_cost int)
  loop
    perform bakery_private.consume_stock(v_line.product_id, v_line.quantity, 'Order stock', v_order.id);
    insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
    values (v_order.id, v_line.product_id, v_line.name, v_line.quantity, v_line.unit_price, v_line.unit_cost);
  end loop;
  insert into public.order_status_history (order_id, status, updated_by)
  values (v_order.id, v_order.status, v_user);
  insert into public.payments (order_id, provider, method, status, amount, paid_at)
  values (
    v_order.id, 'manual', v_order.payment, case when v_counter then 'paid' else 'pending' end,
    v_order.total, case when v_counter then now() end
  );
  if v_order.fulfillment in ('delivery', 'society') then
    insert into public.deliveries (order_id, contact) values (v_order.id, v_order.phone);
  end if;
  if v_order.coupon_code is not null then
    insert into public.coupon_redemptions (order_id, coupon_code, user_id, discount)
    values (v_order.id, v_order.coupon_code, v_user, v_order.discount);
  end if;
  perform bakery_private.audit('order.created', v_order.id, jsonb_build_object('fulfillment', v_order.fulfillment));
  return bakery_private.order_data(v_order, v_counter);
end;
$$;

revoke execute on function public.list_products(boolean), public.list_orders(boolean),
  public.quote_order(jsonb), public.place_order(jsonb) from public, anon, authenticated;
grant execute on function public.list_products(boolean), public.quote_order(jsonb) to anon, authenticated;
grant execute on function public.list_orders(boolean), public.place_order(jsonb) to authenticated;
