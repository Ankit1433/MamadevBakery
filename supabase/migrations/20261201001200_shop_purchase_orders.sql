create table bakery_private.shop_purchase_orders (
  id uuid primary key,
  supplier_id uuid not null references public.suppliers,
  lines jsonb not null,
  status text not null default 'ordered' check (status in ('ordered', 'received', 'cancelled')),
  receipt_id uuid unique references public.inventory_purchases,
  created_at timestamptz not null default now(),
  created_by uuid references auth.users on delete set null,
  check ((status = 'received') = (receipt_id is not null))
);

create index shop_purchase_orders_recency_idx
  on bakery_private.shop_purchase_orders (created_at desc, id desc);

alter table bakery_private.shop_purchase_orders enable row level security;
revoke all on bakery_private.shop_purchase_orders from public, anon, authenticated, service_role;

create function public.create_shop_purchase_order(p_request jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_id uuid := (p_request ->> 'request_id')::uuid;
  v_supplier uuid := (p_request ->> 'supplier_id')::uuid;
  v_lines jsonb := p_request -> 'lines';
  v_existing bakery_private.shop_purchase_orders;
begin
  if jsonb_typeof(p_request) is distinct from 'object'
      or octet_length(p_request::text) > 100000 or v_id is null
      or jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'Enter a supplier and valid purchase order lines.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_lines) not between 1 and 100 then
    raise exception 'Enter 1 to 100 purchase lines.' using errcode = '22023';
  end if;

  -- Canonicalize the input to the fields that define the order.
  select jsonb_agg(jsonb_build_object('product_id', (line ->> 'product_id')::uuid,
    'quantity', (line ->> 'quantity')::integer, 'unit_cost', (line ->> 'unit_cost')::integer)
    order by line_number)
  into v_lines
  from jsonb_array_elements(v_lines) with ordinality input(line, line_number);

  perform pg_advisory_xact_lock(hashtextextended('bakery:purchase-order:' || v_id, 0));
  select * into v_existing from bakery_private.shop_purchase_orders where id = v_id;
  if found then
    if v_existing.supplier_id is distinct from v_supplier or v_existing.lines is distinct from v_lines then
      raise exception 'Purchase order retry does not match the saved request.' using errcode = '22023';
    end if;
    return v_id;
  end if;

  perform 1 from public.suppliers where id = v_supplier and active for share;
  if not found then
    raise exception 'Choose an active supplier.' using errcode = '22023';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(v_lines) as i(product_id uuid, quantity integer, unit_cost integer)
    left join public.products p on p.id = i.product_id
    where p.id is null or i.quantity is null or i.quantity not between 1 and 100000
      or i.unit_cost is null or i.unit_cost not between 0 and 100000000
  ) then
    raise exception 'Check the product, quantity and cost on each purchase line.' using errcode = '22023';
  end if;

  insert into bakery_private.shop_purchase_orders (id, supplier_id, lines, created_by)
  values (v_id, v_supplier, v_lines, v_actor);
  perform bakery_private.audit('purchase_order.created', v_id);
  return v_id;
end;
$$;

create function public.receive_shop_purchase_order(p_id uuid, p_receipt jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_order bakery_private.shop_purchase_orders;
  v_request jsonb;
  v_expiries jsonb := p_receipt -> 'expiries';
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_receipt) is distinct from 'object' or octet_length(p_receipt::text) > 10000
      or jsonb_typeof(v_expiries) is distinct from 'array' then
    raise exception 'Enter the invoice and batch expiry dates.' using errcode = '22023';
  end if;

  select * into v_order from bakery_private.shop_purchase_orders where id = p_id for update;
  if not found or v_order.status = 'cancelled' then
    raise exception 'The purchase order is unavailable for receiving.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_expiries) <> jsonb_array_length(v_order.lines)
      or exists (
        select 1 from jsonb_array_elements(v_expiries) expiry
        where jsonb_typeof(expiry) not in ('null', 'string')
      ) then
    raise exception 'Provide an expiry date or no expiry for each line.' using errcode = '22023';
  end if;

  select jsonb_build_object(
    'request_id', v_order.id,
    'purchase_order_id', v_order.id,
    'supplier_id', v_order.supplier_id,
    'invoice_number', trim(coalesce(p_receipt ->> 'invoice_number', '')),
    'purchased_on', (p_receipt ->> 'purchased_on')::date,
    'lines', jsonb_agg(line || jsonb_build_object('expires_on', (v_expiries ->> ((line_number - 1)::int))::date)
      order by line_number)
  ) into v_request
  from jsonb_array_elements(v_order.lines) with ordinality input(line, line_number);

  -- The shared receiving transaction owns quantity, invoice, stock and cost checks.
  v_id := public.receive_shop_purchase(v_request);
  if v_order.status = 'ordered' then
    update bakery_private.shop_purchase_orders set status = 'received', receipt_id = v_id
    where id = p_id;
    perform bakery_private.audit('purchase_order.received', p_id, jsonb_build_object('receipt_id', v_id));
  end if;
  return v_id;
end;
$$;

create function public.cancel_shop_purchase_order(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_status text;
begin
  perform bakery_private.require_admin();
  select status into v_status from bakery_private.shop_purchase_orders where id = p_id for update;
  if v_status = 'cancelled' then
    return;
  end if;
  if v_status is distinct from 'ordered' then
    raise exception 'Only a pending purchase order can be cancelled.' using errcode = '22023';
  end if;
  update bakery_private.shop_purchase_orders set status = 'cancelled' where id = p_id;
  perform bakery_private.audit('purchase_order.cancelled', p_id);
end;
$$;

create function public.list_shop_purchase_orders()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', po.id, 'supplier', s.name, 'status', po.status,
      'created_at', po.created_at, 'receipt_id', po.receipt_id,
      'lines', (select jsonb_agg(line || jsonb_build_object('product', coalesce(p.name, 'Unavailable product'))
                        order by line_number)
                from jsonb_array_elements(po.lines) with ordinality input(line, line_number)
                left join public.products p on p.id = (line ->> 'product_id')::uuid)
    ) order by (po.status <> 'ordered'), po.created_at desc, po.id desc)
    from (
      select * from bakery_private.shop_purchase_orders
      order by (status <> 'ordered'), created_at desc, id desc limit 100
    ) po
    join public.suppliers s on s.id = po.supplier_id
  ), '[]'::jsonb);
end;
$$;

revoke execute on function public.create_shop_purchase_order(jsonb),
  public.receive_shop_purchase_order(uuid, jsonb), public.cancel_shop_purchase_order(uuid),
  public.list_shop_purchase_orders() from public, anon, authenticated, service_role;
grant execute on function public.create_shop_purchase_order(jsonb),
  public.receive_shop_purchase_order(uuid, jsonb), public.cancel_shop_purchase_order(uuid),
  public.list_shop_purchase_orders() to authenticated;
