create table bakery_private.shop_purchase_receipts (
  purchase_id uuid primary key references public.inventory_purchases,
  purchase_order_id uuid not null references bakery_private.shop_purchase_orders,
  request_id uuid not null unique,
  receipt_payload jsonb not null
);

create table bakery_private.shop_purchase_receipt_lines (
  purchase_id uuid not null references bakery_private.shop_purchase_receipts,
  invoice_line integer not null,
  order_line integer not null check (order_line between 1 and 100),
  quantity integer not null check (quantity between 1 and 100000),
  primary key (purchase_id, invoice_line),
  foreign key (purchase_id, invoice_line) references public.inventory_purchase_items
);

create index shop_purchase_receipts_order_idx
  on bakery_private.shop_purchase_receipts (purchase_order_id);

alter table bakery_private.shop_purchase_receipts enable row level security;
alter table bakery_private.shop_purchase_receipt_lines enable row level security;
revoke all on bakery_private.shop_purchase_receipts, bakery_private.shop_purchase_receipt_lines
  from public, anon, authenticated, service_role;

-- Preserve the established invoice transaction for both invoice entry points.
alter function public.receive_shop_purchase(jsonb) set schema bakery_private;
alter function bakery_private.receive_shop_purchase(jsonb) rename to receive_shop_purchase_internal;
revoke execute on function bakery_private.receive_shop_purchase_internal(jsonb)
  from public, anon, authenticated, service_role;

create function public.receive_shop_purchase(p_request jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_request ? 'purchase_order_id' then
    raise exception 'Receive linked invoices through the purchase order.' using errcode = '22023';
  end if;
  return bakery_private.receive_shop_purchase_internal(p_request);
end;
$$;

create or replace function public.receive_shop_purchase_order(p_id uuid, p_receipt jsonb)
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
  if exists (select 1 from bakery_private.shop_purchase_receipts where purchase_order_id = p_id) then
    raise exception 'Use the latest staff app to receive a remaining shipment.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_expiries) <> jsonb_array_length(v_order.lines)
      or exists (
        select 1 from jsonb_array_elements(v_expiries) expiry
        where jsonb_typeof(expiry) not in ('null', 'string')
      ) then
    raise exception 'Provide an expiry date or no expiry for each line.' using errcode = '22023';
  end if;

  select jsonb_build_object(
    'request_id', v_order.id, 'purchase_order_id', v_order.id, 'supplier_id', v_order.supplier_id,
    'invoice_number', trim(coalesce(p_receipt ->> 'invoice_number', '')),
    'purchased_on', (p_receipt ->> 'purchased_on')::date,
    'lines', jsonb_agg(line || jsonb_build_object('expires_on', (v_expiries ->> ((line_number - 1)::int))::date)
      order by line_number)
  ) into v_request
  from jsonb_array_elements(v_order.lines) with ordinality input(line, line_number);

  v_id := bakery_private.receive_shop_purchase_internal(v_request);
  if v_order.status = 'ordered' then
    update bakery_private.shop_purchase_orders set status = 'received', receipt_id = v_id where id = p_id;
    perform bakery_private.audit('purchase_order.received', p_id, jsonb_build_object('receipt_id', v_id));
  end if;
  return v_id;
end;
$$;

create function bakery_private.purchase_order_received_lines(p_order_id uuid)
returns table (order_line integer, quantity bigint)
language sql stable set search_path = '' as $$
  select l.order_line, sum(l.quantity)
  from bakery_private.shop_purchase_receipts r
  join bakery_private.shop_purchase_receipt_lines l on l.purchase_id = r.purchase_id
  where r.purchase_order_id = p_order_id group by l.order_line;
$$;

create function public.receive_shop_purchase_shipment(p_id uuid, p_receipt jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_order bakery_private.shop_purchase_orders;
  v_existing bakery_private.shop_purchase_receipts;
  v_request_id uuid := (p_receipt ->> 'request_id')::uuid;
  v_lines jsonb := p_receipt -> 'lines';
  v_invoice_lines jsonb;
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_receipt) is distinct from 'object' or octet_length(p_receipt::text) > 50000
      or v_request_id is null or jsonb_typeof(v_lines) is distinct from 'array' then
    raise exception 'Enter a valid shipment invoice.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_lines) not between 1 and 100 then
    raise exception 'Enter 1 to 100 shipment lines.' using errcode = '22023';
  end if;

  select * into v_order from bakery_private.shop_purchase_orders where id = p_id for update;
  if not found then
    raise exception 'The purchase order is unavailable.' using errcode = '22023';
  end if;
  select * into v_existing from bakery_private.shop_purchase_receipts where request_id = v_request_id;
  if found then
    if (v_existing.purchase_order_id, v_existing.receipt_payload) is distinct from (p_id, p_receipt) then
      raise exception 'Shipment retry does not match the saved invoice.' using errcode = '22023';
    end if;
    return v_existing.purchase_id;
  end if;
  if v_order.status <> 'ordered' then
    raise exception 'Only orders awaiting stock can receive a shipment.' using errcode = '22023';
  end if;

  if exists (
    select 1 from jsonb_to_recordset(v_lines) as incoming(line_number integer, quantity integer)
    where incoming.line_number is null or incoming.line_number not between 1 and jsonb_array_length(v_order.lines)
      or incoming.quantity is null or incoming.quantity not between 1 and 100000
  ) then
    raise exception 'Enter a positive quantity for a valid purchase order line.' using errcode = '22023';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(v_lines) as incoming(line_number integer, quantity integer)
    left join bakery_private.purchase_order_received_lines(p_id) received
      on received.order_line = incoming.line_number
    group by incoming.line_number, received.quantity
    having sum(incoming.quantity) + coalesce(received.quantity, 0)
      > (v_order.lines -> (incoming.line_number - 1) ->> 'quantity')::integer
  ) then
    raise exception 'Shipment exceeds the remaining order quantity. Refresh and review the invoice.' using errcode = '22023';
  end if;

  select jsonb_agg(jsonb_build_object(
    'product_id', v_order.lines -> (((line ->> 'line_number')::int) - 1) -> 'product_id',
    'quantity', line -> 'quantity', 'unit_cost', line -> 'unit_cost', 'expires_on', line -> 'expires_on'
  ) order by invoice_line) into v_invoice_lines
  from jsonb_array_elements(v_lines) with ordinality incoming(line, invoice_line);

  v_id := bakery_private.receive_shop_purchase_internal(jsonb_build_object(
    'request_id', v_request_id, 'purchase_order_id', p_id, 'supplier_id', v_order.supplier_id,
    'invoice_number', p_receipt ->> 'invoice_number', 'purchased_on', p_receipt ->> 'purchased_on',
    'lines', v_invoice_lines
  ));
  insert into bakery_private.shop_purchase_receipts (purchase_id, purchase_order_id, request_id, receipt_payload)
  values (v_id, p_id, v_request_id, p_receipt);
  insert into bakery_private.shop_purchase_receipt_lines (purchase_id, invoice_line, order_line, quantity)
  select v_id, invoice_line, (line ->> 'line_number')::int, (line ->> 'quantity')::int
  from jsonb_array_elements(v_lines) with ordinality incoming(line, invoice_line);

  if not exists (
    select 1
    from jsonb_array_elements(v_order.lines) with ordinality ordered(line, line_number)
    left join bakery_private.purchase_order_received_lines(p_id) received on received.order_line = line_number
    where coalesce(received.quantity, 0) < (line ->> 'quantity')::integer
  ) then
    update bakery_private.shop_purchase_orders set status = 'received', receipt_id = v_id where id = p_id;
  end if;
  perform bakery_private.audit('purchase_order.shipment_received', p_id, jsonb_build_object('receipt_id', v_id));
  return v_id;
end;
$$;

create or replace function public.list_shop_purchase_orders()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', po.id, 'supplier', s.name, 'status', po.status,
      'created_at', po.created_at, 'receipt_id', po.receipt_id,
      'receipt_count', (select count(*) from bakery_private.shop_purchase_receipts where purchase_order_id = po.id),
      'lines', (
        select jsonb_agg(line || jsonb_build_object(
          'product', coalesce(p.name, 'Unavailable product'), 'line_number', line_number,
          'received_quantity', case when po.status = 'received' then (line ->> 'quantity')::int
            else coalesce(received.quantity, 0) end,
          'remaining_quantity', case when po.status <> 'ordered' then 0
            else (line ->> 'quantity')::int - coalesce(received.quantity, 0) end
        ) order by line_number)
        from jsonb_array_elements(po.lines) with ordinality input(line, line_number)
        left join public.products p on p.id = (line ->> 'product_id')::uuid
        left join bakery_private.purchase_order_received_lines(po.id) received on received.order_line = line_number
      )
    ) order by (po.status <> 'ordered'), po.created_at desc, po.id desc)
    from (
      select * from bakery_private.shop_purchase_orders
      order by (status <> 'ordered'), created_at desc, id desc limit 100
    ) po
    join public.suppliers s on s.id = po.supplier_id
  ), '[]'::jsonb);
end;
$$;

revoke execute on function bakery_private.purchase_order_received_lines(uuid),
  public.receive_shop_purchase(jsonb), public.receive_shop_purchase_shipment(uuid, jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.receive_shop_purchase(jsonb), public.receive_shop_purchase_shipment(uuid, jsonb)
  to authenticated;
