create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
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
  v_combo public.combos;
  v_cost integer;
  v_combos boolean;
  v_allocation record;
  v_stock jsonb := '[]'::jsonb;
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
  if v_fulfillment <> 'counter' and exists (
    select 1 from public.store_settings
    where key = 'storefront' and value -> 'accepting_orders' = 'false'::jsonb
  ) then
    raise exception 'The bakery is currently pausing orders.' using errcode = '22023';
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
        from public.customer_addresses a where a.id = v_address_id and a.user_id = p_customer_id
        for share;
      else
        select a.line, a.phone, a.zone_id into v_address, v_phone, v_zone_id
        from public.customer_addresses a where a.id = v_address_id and a.user_id = p_customer_id;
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
            and bakery_private.match_area(v_address, s.name) > 0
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
      if v_slot.society_id is not null then
        select left(v_slot_label || ' · ' || name, 120) into v_slot_label
        from public.societies where id = v_slot.society_id;
      end if;
    end if;
  else
    v_slot_label := '';
  end if;

  for v_item in select key, value from jsonb_each(p_request -> 'items') loop
    if v_item.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_item.value) is distinct from 'number'
      or v_item.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
  end loop;

  if p_lock then
    perform pg_advisory_xact_lock_shared(hashtextextended('bakery-combo-recipes', 0));
  end if;
  v_combos := bakery_private.flag('combos');

  -- Direct goods and components share the same ascending product locks.
  if p_lock then
    perform 1 from public.products p
    where p.id in (
      select key::uuid from jsonb_object_keys(p_request -> 'items') keys(key)
      union select product_id from bakery_private.growth_stock(p_request -> 'items', v_combos)
    ) order by p.id for update of p;
  end if;
  for v_item in select key, value from jsonb_each(p_request -> 'items') order by key loop
    select * into v_product from public.products where id = v_item.key::uuid;
    if v_product.id is null or not v_product.active then
      raise exception 'A product is no longer available.' using errcode = '22023';
    end if;
    select * into v_combo from public.combos where product_id = v_product.id;
    v_cost := v_product.cost;
    if v_combo.id is not null then
      if not v_combos or not v_combo.active
        or not exists (select 1 from public.combo_items where combo_id = v_combo.id) then
        raise exception 'This combo is currently unavailable.' using errcode = '22023';
      end if;
      v_cost := bakery_private.combo_cost(v_combo.id);
    end if;
    v_quantity := v_item.value::text::int;
    v_subtotal := v_subtotal + v_quantity::bigint * v_product.price;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_product.id, 'name', v_product.name, 'quantity', v_quantity,
      'unit_price', v_product.price, 'unit_cost', v_cost
    ));
  end loop;

  for v_allocation in select * from bakery_private.growth_stock(p_request -> 'items', v_combos) loop
    select * into v_product from public.products where id = v_allocation.product_id;
    if not v_product.active or bakery_private.available_quantity(v_product.id) < v_allocation.quantity then
      raise exception 'Insufficient stock for %.', v_product.name using errcode = 'P0001';
    end if;
    v_stock := v_stock || jsonb_build_array(jsonb_build_object(
      'product_id', v_allocation.product_id, 'quantity', v_allocation.quantity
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
      select * into v_coupon from public.coupons where code = v_coupon_code for update;
    else
      select * into v_coupon from public.coupons where code = v_coupon_code;
    end if;
    if v_coupon.code is null or not v_coupon.active or now() < v_coupon.starts_at
      or (v_coupon.ends_at is not null and now() >= v_coupon.ends_at)
      or v_subtotal < v_coupon.minimum then
      raise exception 'This coupon is unavailable for the basket.' using errcode = '22023';
    end if;
    if v_coupon.per_user_limit is not null and p_customer_id is null then
      raise exception 'Sign in to apply this coupon.' using errcode = '42501';
    end if;
    if (
      v_coupon.global_limit is not null and (
        select count(*) from public.coupon_redemptions
        where coupon_code = v_coupon_code and released_at is null
      ) >= v_coupon.global_limit
    ) or (
      v_coupon.per_user_limit is not null and (
        select count(*) from public.coupon_redemptions
        where coupon_code = v_coupon_code and user_id = p_customer_id and released_at is null
      ) >= v_coupon.per_user_limit
    ) then
      raise exception 'This coupon has reached its redemption limit.' using errcode = '22023';
    end if;
    v_discount := least(v_coupon.amount, v_subtotal);
  end if;

  return jsonb_build_object(
    'quote', jsonb_build_object('subtotal', v_subtotal, 'delivery', v_fee, 'discount', v_discount),
    'lines', v_lines, 'stock', v_stock, 'fulfillment', v_fulfillment, 'payment', v_payment, 'address', v_address,
    'phone', v_phone, 'instructions', v_instructions, 'slot', v_slot_label,
    'address_id', v_address_id, 'zone_id', v_zone_id, 'slot_id', v_slot.id, 'coupon_code', v_coupon.code
  );
exception
  when invalid_text_representation then
    raise exception 'An order detail is invalid.' using errcode = '22023';
end;
$$;

create or replace function bakery_private.validate_order(p_request jsonb, p_lock boolean)
returns jsonb language sql set search_path = '' as $$
  select bakery_private.validate_growth_order(p_request, p_lock, auth.uid());
$$;

create function bakery_private.place_growth_order(p_request jsonb, v_user uuid, p_recurring boolean)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
  v_order public.orders;
  v_result jsonb;
  v_payload jsonb;
  v_line record;
  v_allocation record;
  v_counter boolean;
begin
  if v_user is null then
    raise exception 'Sign in to place an order.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_request) is distinct from 'object' or octet_length(p_request::text) > 32000
    or length(v_key) not between 1 and 120 or (not p_recurring and v_key like 'recurring:%') then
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

  if not p_recurring and (p_request ->> 'fulfillment') in ('pickup', 'delivery', 'society') then
    perform pg_advisory_xact_lock(hashtextextended('customer-order:' || v_user::text, 1));
    if (
      select count(*) from public.orders
      where user_id = v_user and created_at >= now() - interval '10 minutes'
    ) >= 5 then
      raise exception 'Too many orders recently. Please wait before placing another order.'
        using errcode = 'P0001';
    end if;
  end if;

  v_result := bakery_private.validate_growth_order(p_request, true, v_user);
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

  for v_allocation in select * from jsonb_to_recordset(v_result -> 'stock')
    as item(product_id uuid, quantity int) order by product_id
  loop
    perform bakery_private.consume_stock(v_allocation.product_id, v_allocation.quantity, 'Order stock', v_order.id);
  end loop;
  for v_line in select * from jsonb_to_recordset(v_result -> 'lines')
    as line(product_id uuid, name text, quantity int, unit_price int, unit_cost int)
  loop
    insert into public.order_items (order_id, product_id, name, quantity, unit_price, unit_cost)
    values (v_order.id, v_line.product_id, v_line.name, v_line.quantity, v_line.unit_price, v_line.unit_cost);
  end loop;
  insert into public.order_status_history (order_id, status, updated_by)
  values (v_order.id, v_order.status, auth.uid());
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

create or replace function public.place_order(p_request jsonb)
returns jsonb language sql security definer set search_path = '' as $$
  select bakery_private.place_growth_order(p_request, auth.uid(), false);
$$;

create or replace function bakery_private.restore_order_stock(p_order_id uuid)
returns void language plpgsql set search_path = '' as $$
declare
  v_sale public.inventory_movements;
begin
  perform 1
  from public.products p
  where p.id in (
    select product_id from public.inventory_movements
    where order_id = p_order_id and kind = 'sale'
  ) order by p.id for update of p;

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
