-- Mamadev Bakery 1.2.0 upgrade from 21 staging migrations. Source 8cf6b87ad231de895eb44e2e908bac27bb4d9bac.
-- Review the target and take a restorable backup before applying.
-- The upgrade preserves existing data and does not run the sample seed.

begin;

do $bakery_staging$
begin
  if (select array_agg(version order by version) from supabase_migrations.schema_migrations) is distinct from array[
    '20261201000100',
    '20261201000200',
    '20261201000300',
    '20261201000400',
    '20261201000500',
    '20261201000600',
    '20261201000610',
    '20261201000620',
    '20261201000630',
    '20261201000640',
    '20261201000700',
    '20261201000800',
    '20261201000810',
    '20261201000900',
    '20261201001000',
    '20261201001100',
    '20261201001110',
    '20261201001200',
    '20261201001210',
    '20261201001300',
    '20261201001400'
  ]::text[] then
    raise exception 'Unexpected migration history. This upgrade requires the original 21 versions and applies once.';
  end if;
end
$bakery_staging$;

-- 20261201001600_advanced_counter.sql
-- Offline drafts are provisional and leave sellable stock untouched until this RPC commits.
create table bakery_private.offline_counter_uploads (
  client_id uuid primary key,
  staff_id uuid not null references auth.users,
  payload jsonb not null,
  order_id uuid not null unique references public.orders,
  synced_at timestamptz not null default now()
);
alter table bakery_private.offline_counter_uploads enable row level security;
revoke all on bakery_private.offline_counter_uploads from public, anon, authenticated, service_role;


create table bakery_private.offline_counter_cancellations (
  client_id uuid primary key,
  staff_id uuid not null references auth.users,
  cancelled_at timestamptz not null default now()
);
alter table bakery_private.offline_counter_cancellations enable row level security;
revoke all on bakery_private.offline_counter_cancellations from public, anon, authenticated, service_role;

create function public.advanced_pos_status()
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.flag('advanced_pos');
end;
$$;

create function public.sync_offline_counter(
  p_client_id uuid, p_staff_id uuid, p_items jsonb, p_unit_prices jsonb
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  staff uuid := bakery_private.require_admin();
  request_key text := 'pos:' || p_client_id;
  payload jsonb;
  request jsonb;
  accepted bakery_private.offline_counter_uploads;
  validated jsonb;
  placed jsonb;
  existing_order public.orders;
begin
  if staff is distinct from p_staff_id then
    raise exception 'Sign in as the staff member who created this draft.' using errcode = '42501';
  end if;
  if p_client_id is null
    or jsonb_typeof(p_items) is distinct from 'object'
    or jsonb_typeof(p_unit_prices) is distinct from 'object'
    or octet_length(p_items::text) + octet_length(p_unit_prices::text) > 20000
  then
    raise exception 'Invalid offline counter draft.' using errcode = '22023';
  end if;
  if not exists (select 1 from jsonb_each(p_items))
      or (select count(*) from jsonb_each(p_items)) > 50
      or exists (
        select 1 from jsonb_each(p_items) i
        full join jsonb_each(p_unit_prices) p using (key)
        where i.value is null or p.value is null
          or i.key !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
          or jsonb_typeof(i.value) <> 'number' or i.value::text !~ '^[1-9][0-9]?$'
          or jsonb_typeof(p.value) <> 'number' or p.value::text !~ '^[1-9][0-9]{0,8}$'
      )
  then
    raise exception 'Each offline counter item needs a quantity and a positive unit price.' using errcode = '22023';
  end if;

  payload := jsonb_build_object('items', p_items, 'unit_prices', p_unit_prices);
  -- Serialize the same client ID even if another staff session tries to reuse it.
  perform pg_advisory_xact_lock(hashtextextended('offline-counter:' || p_client_id, 0));
  select * into accepted from bakery_private.offline_counter_uploads where client_id = p_client_id;
  if found then
    if accepted.staff_id is distinct from staff then
      raise exception 'This counter draft belongs to another staff member.' using errcode = '42501';
    end if;
    if accepted.payload is distinct from payload then
      raise exception 'This counter draft has already been submitted with different items.' using errcode = 'PT409';
    end if;
    select * into strict existing_order from public.orders where id = accepted.order_id;
    return bakery_private.order_data(existing_order, true);
  end if;

  if exists (select 1 from bakery_private.offline_counter_cancellations where client_id = p_client_id) then
    raise exception 'This offline counter draft was cancelled.' using errcode = 'PT409';
  end if;

  if not bakery_private.flag('advanced_pos') then
    raise exception 'Advanced counter billing is disabled for this store.' using errcode = '42501';
  end if;

  -- Match the placement lock order before stock checks. A legacy caller still
  -- using place_order cannot share this request ID unnoticed.
  perform pg_advisory_xact_lock(hashtextextended(staff::text || ':' || request_key, 0));
  if exists (select 1 from public.orders where created_by = staff and request_id = request_key) then
    raise exception 'This counter draft request ID already exists.' using errcode = 'PT409';
  end if;

  request := jsonb_build_object('request_id', request_key, 'fulfillment', 'counter',
    'payment', 'cash', 'items', p_items);
  validated := bakery_private.validate_growth_order(request, true, staff);
  if exists (
    select 1 from jsonb_array_elements(validated -> 'lines') as line(item)
    where (item -> 'unit_price') is distinct from (p_unit_prices -> (item ->> 'product_id'))
  ) then
    raise exception 'The price changed after this draft was held. Review the current price before collecting cash.'
      using errcode = 'PT409';
  end if;

  -- The same transaction holds the product and component locks through the
  -- existing placement path, which deducts batches and writes the cash ledger.
  placed := bakery_private.place_growth_order(request, staff, false);
  insert into bakery_private.offline_counter_uploads (client_id, staff_id, payload, order_id)
    values (p_client_id, staff, payload, (placed ->> 'id')::uuid);
  return placed;
end;
$$;

revoke all on function public.advanced_pos_status(), public.sync_offline_counter(uuid,uuid,jsonb,jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.advanced_pos_status(), public.sync_offline_counter(uuid,uuid,jsonb,jsonb)
  to authenticated;

create function public.cancel_offline_counter(p_client_id uuid, p_staff_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  staff uuid := bakery_private.require_admin();
  existing_staff uuid;
begin
  if staff is distinct from p_staff_id then
    raise exception 'Sign in as the staff member who created this draft.' using errcode = '42501';
  end if;
  if p_client_id is null then
    raise exception 'Invalid offline counter draft.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('offline-counter:' || p_client_id, 0));
  if exists (select 1 from bakery_private.offline_counter_uploads where client_id = p_client_id) then
    raise exception 'This sale was recorded. Retry sync to retrieve its receipt.' using errcode = 'PT409';
  end if;
  select staff_id into existing_staff from bakery_private.offline_counter_cancellations
    where client_id = p_client_id;
  if found then
    if existing_staff is distinct from staff then
      raise exception 'This counter draft belongs to another staff member.' using errcode = '42501';
    end if;
    return;
  end if;
  if not bakery_private.flag('advanced_pos') then
    raise exception 'Advanced counter billing is disabled for this store.' using errcode = '42501';
  end if;
  insert into bakery_private.offline_counter_cancellations (client_id, staff_id)
    values (p_client_id, staff);
end;
$$;

revoke all on function public.cancel_offline_counter(uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.cancel_offline_counter(uuid,uuid) to authenticated;


-- 20261201001610_counter_returns.sql
-- Full manual counter refunds reuse the single existing refund ledger entry.
-- The credit note adds the return context. Returned food is not restocked.
create table bakery_private.counter_credit_notes (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references public.orders,
  refund_id uuid not null unique references public.refunds,
  staff_id uuid not null references auth.users,
  reason text not null check (length(trim(reason)) between 1 and 200),
  created_at timestamptz not null default now()
);
alter table bakery_private.counter_credit_notes enable row level security;
revoke all on bakery_private.counter_credit_notes from public, anon, authenticated, service_role;

create function public.get_counter_credit_note(p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (
    select jsonb_build_object('id', n.id, 'order_id', n.order_id,
      'reason', n.reason, 'amount', r.amount, 'created_at', n.created_at,
      'method', p.method)
    from bakery_private.counter_credit_notes n
    join public.refunds r on r.id = n.refund_id
    join public.payments p on p.id = r.payment_id
    where n.order_id = p_order_id
  );
end;
$$;

create function public.record_counter_return(p_order_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  staff uuid := bakery_private.require_admin();
  sale public.orders;
  payment public.payments;
  refund public.refunds;
  reason text := trim(coalesce(p_reason, ''));
  note bakery_private.counter_credit_notes;
begin
  if length(reason) not between 1 and 200 then
    raise exception 'Enter a return reason of up to 200 characters.' using errcode = '22023';
  end if;
  select * into sale from public.orders where id = p_order_id for update;
  if not found or sale.fulfillment <> 'counter' then
    raise exception 'Only a counter sale can be returned here.' using errcode = '22023';
  end if;

  select * into note from bakery_private.counter_credit_notes where order_id = p_order_id;
  if found then
    if note.reason <> reason then
      raise exception 'The credit note already records a different return reason.' using errcode = 'PT409';
    end if;
    return public.get_counter_credit_note(p_order_id);
  end if;
  if not bakery_private.flag('advanced_pos') then
    raise exception 'Advanced counter billing is disabled for this store.' using errcode = '42501';
  end if;

  select * into strict payment from public.payments where order_id = p_order_id for update;
  if not sale.paid or sale.status <> 'delivered' or payment.provider <> 'manual'
      or payment.status <> 'paid' then
    raise exception 'Only a completed, paid counter sale can be returned here.' using errcode = '22023';
  end if;
  perform public.update_order(p_order_id, 'refunded');
  select * into strict refund from public.refunds where payment_id = payment.id;
  insert into bakery_private.counter_credit_notes (order_id, refund_id, staff_id, reason)
    values (p_order_id, refund.id, staff, reason);
  return public.get_counter_credit_note(p_order_id);
end;
$$;
revoke all on function public.record_counter_return(uuid,text), public.get_counter_credit_note(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.record_counter_return(uuid,text), public.get_counter_credit_note(uuid)
  to authenticated;


-- 20261201001700_shop_partial_receiving.sql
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


-- 20261201001710_shop_financial_ledgers.sql
create table bakery_private.shop_supplier_payment_entries (
  id uuid primary key,
  purchase_id uuid not null references public.inventory_purchases,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000000),
  reference text not null check (length(reference) between 1 and 120),
  reverses_id uuid unique references bakery_private.shop_supplier_payment_entries,
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((amount < 0) = (reverses_id is not null))
);
create index shop_supplier_payment_purchase_idx on bakery_private.shop_supplier_payment_entries(purchase_id);

create table bakery_private.shop_credit_accounts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users on delete set null,
  credit_limit bigint not null check (credit_limit between 0 and 1000000000),
  approved_by uuid references auth.users on delete set null,
  approved_at timestamptz not null default now()
);

create table bakery_private.shop_credit_entries (
  id uuid primary key,
  account_id uuid not null references bakery_private.shop_credit_accounts,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000),
  reference text not null check (length(reference) between 1 and 120),
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
create unique index shop_credit_reference_idx on bakery_private.shop_credit_entries(account_id, lower(reference));
create index shop_credit_entries_day_idx on bakery_private.shop_credit_entries(occurred_on);

create table bakery_private.shop_expense_entries (
  id uuid primary key,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000),
  category text not null check (category in ('rent', 'utilities', 'payroll', 'supplies', 'other')),
  reference text not null check (length(reference) between 1 and 120),
  reverses_id uuid unique references bakery_private.shop_expense_entries,
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((amount < 0) = (reverses_id is not null))
);
create index shop_expense_entries_day_idx on bakery_private.shop_expense_entries(occurred_on);

alter table bakery_private.shop_supplier_payment_entries enable row level security;
alter table bakery_private.shop_credit_accounts enable row level security;
alter table bakery_private.shop_credit_entries enable row level security;
alter table bakery_private.shop_expense_entries enable row level security;
revoke all on bakery_private.shop_supplier_payment_entries, bakery_private.shop_credit_accounts,
  bakery_private.shop_credit_entries, bakery_private.shop_expense_entries from public, anon, authenticated, service_role;

create function bakery_private.validate_shop_ledger_entry(p_id uuid, p_day date, p_reference text)
returns void language plpgsql set search_path = '' as $$
begin
  if p_id is null or p_day is null or not isfinite(p_day) or p_day < date '2000-01-01'
      or p_day > (now() at time zone 'Asia/Kolkata')::date
      or length(trim(coalesce(p_reference, ''))) not between 1 and 120 then
    raise exception 'Enter a valid transaction date and reference.' using errcode = '22023';
  end if;
end;
$$;

create function public.record_shop_supplier_payment(
  p_id uuid, p_purchase_id uuid, p_day date, p_amount bigint, p_reference text, p_reverses uuid default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''));
  v_invoice public.inventory_purchases;
  v_existing bakery_private.shop_supplier_payment_entries;
  v_original bakery_private.shop_supplier_payment_entries;
  v_paid bigint;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between 1 and 1000000000000 then
    raise exception 'Enter a positive payment amount.' using errcode = '22023';
  end if;
  select * into v_invoice from public.inventory_purchases where id = p_purchase_id for update;
  if not found or p_day < v_invoice.purchased_on then
    raise exception 'Choose an invoice and a date on or after purchase.' using errcode = '22023';
  end if;
  select * into v_existing from bakery_private.shop_supplier_payment_entries where id = p_id;
  if found then
    if (v_existing.purchase_id, v_existing.occurred_on, abs(v_existing.amount), v_existing.reference, v_existing.reverses_id)
        is distinct from (p_purchase_id, p_day, p_amount, v_reference, p_reverses) then
      raise exception 'Supplier payment retry does not match the ledger.' using errcode = '22023';
    end if;
    return p_id;
  end if;
  if p_reverses is not null then
    select * into v_original from bakery_private.shop_supplier_payment_entries
    where id = p_reverses and purchase_id = p_purchase_id and amount > 0;
    if not found or p_amount <> v_original.amount or p_day < v_original.occurred_on then
      raise exception 'Give the full original payment amount and a valid reversal date.' using errcode = '22023';
    end if;
  else
    select coalesce(sum(amount), 0) into v_paid
    from bakery_private.shop_supplier_payment_entries where purchase_id = p_purchase_id;
    if p_amount > v_invoice.total - v_paid then
      raise exception 'Payment exceeds the balance of the supplier invoice.' using errcode = '22023';
    end if;
  end if;
  insert into bakery_private.shop_supplier_payment_entries
    (id, purchase_id, occurred_on, amount, reference, reverses_id, recorded_by)
  values (p_id, p_purchase_id, p_day, case when p_reverses is null then p_amount else -p_amount end,
    v_reference, p_reverses, v_actor);
  perform bakery_private.audit('supplier.payment_recorded', p_id, jsonb_build_object('purchase_id', p_purchase_id));
  return p_id;
end;
$$;

create function public.approve_shop_credit(p_email text, p_limit bigint)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_user uuid;
  v_account uuid;
  v_balance bigint;
begin
  if p_limit is null or p_limit not between 0 and 1000000000
      or length(trim(coalesce(p_email, ''))) not between 3 and 254 then
    raise exception 'Enter a customer email and valid credit limit.' using errcode = '22023';
  end if;
  select u.id into v_user
  from auth.users u join public.customers c on c.user_id = u.id
  where lower(u.email) = lower(trim(p_email));
  if v_user is null or exists (select 1 from public.roles where user_id = v_user and role = 'admin') then
    raise exception 'Use an existing customer account.' using errcode = '22023';
  end if;
  insert into bakery_private.shop_credit_accounts(user_id, credit_limit, approved_by)
  values (v_user, 0, v_actor) on conflict (user_id) do nothing;
  select id into v_account from bakery_private.shop_credit_accounts where user_id = v_user for update;
  select coalesce(sum(amount), 0) into v_balance from bakery_private.shop_credit_entries where account_id = v_account;
  if p_limit <> 0 and p_limit < v_balance then
    raise exception 'The new credit limit is below the outstanding balance. Use zero to pause new charges.' using errcode = '22023';
  end if;
  update bakery_private.shop_credit_accounts set credit_limit = p_limit, approved_by = v_actor, approved_at = now()
  where id = v_account;
  perform bakery_private.audit('credit.limit_approved', v_account, jsonb_build_object('credit_limit',p_limit));
  return v_account;
end;
$$;

create function public.record_shop_credit_entry(
  p_id uuid, p_account_id uuid, p_day date, p_amount bigint, p_reference text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''));
  v_account bakery_private.shop_credit_accounts;
  v_existing bakery_private.shop_credit_entries;
  v_balance bigint;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between -1000000000 and 1000000000 or p_amount = 0 then
    raise exception 'Enter a valid Udhar transaction amount.' using errcode = '22023';
  end if;
  select * into v_account from bakery_private.shop_credit_accounts where id = p_account_id for update;
  if not found then raise exception 'Choose an approved account.' using errcode = '22023'; end if;
  select * into v_existing from bakery_private.shop_credit_entries where id = p_id;
  if found then
    if (v_existing.account_id, v_existing.occurred_on, v_existing.amount, v_existing.reference)
        is distinct from (p_account_id, p_day, p_amount, v_reference) then
      raise exception 'Udhar retry does not match the saved transaction.' using errcode = '22023';
    end if;
    return p_id;
  end if;
  select coalesce(sum(amount), 0) into v_balance
  from bakery_private.shop_credit_entries where account_id = p_account_id;
  if (p_amount > 0 and (v_account.user_id is null or v_account.credit_limit = 0 or
      v_balance + p_amount > v_account.credit_limit)) or v_balance + p_amount < 0 then
    raise exception 'Transaction exceeds approved credit or the outstanding balance.' using errcode = '22023';
  end if;
  insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
  values (p_id, p_account_id, p_day, p_amount, v_reference, v_actor);
  perform bakery_private.audit('credit.entry_recorded', p_id, jsonb_build_object('account_id', p_account_id));
  return p_id;
end;
$$;

create function public.record_shop_expense(
  p_id uuid, p_day date, p_category text, p_amount bigint, p_reference text, p_reverses uuid default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''));
  v_existing bakery_private.shop_expense_entries;
  v_original bakery_private.shop_expense_entries;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between 1 and 1000000000 or p_category is null
      or p_category not in ('rent', 'utilities', 'payroll', 'supplies', 'other') then
    raise exception 'Enter a valid expense amount and category.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:shop-expense:' || p_id, 0));
  select * into v_existing from bakery_private.shop_expense_entries where id = p_id;
  if found then
    if (v_existing.occurred_on, v_existing.category, abs(v_existing.amount), v_existing.reference, v_existing.reverses_id)
        is distinct from (p_day, p_category, p_amount, v_reference, p_reverses) then
      raise exception 'Expense retry does not match the saved entry.' using errcode = '22023';
    end if;
    return p_id;
  end if;
  if p_reverses is not null then
    select * into v_original from bakery_private.shop_expense_entries
    where id = p_reverses and category = p_category and amount = p_amount;
    if not found or p_day < v_original.occurred_on then
      raise exception 'Reverse a matching expense on or after its recorded date.' using errcode = '22023';
    end if;
  end if;
  insert into bakery_private.shop_expense_entries(id, occurred_on, amount, category, reference, reverses_id, recorded_by)
  values (p_id, p_day, case when p_reverses is null then p_amount else -p_amount end,
    p_category, v_reference, p_reverses, v_actor);
  perform bakery_private.audit('expense.entry_recorded', p_id);
  return p_id;
end;
$$;

create function public.shop_financial_snapshot()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'payables', coalesce((
      select jsonb_agg(to_jsonb(invoice) order by invoice.purchased_on desc, invoice.id)
      from (
        select p.id, s.name as supplier, p.invoice_number, p.purchased_on, p.total,
          balance.paid, p.total - balance.paid as due
        from public.inventory_purchases p
        join public.suppliers s on s.id = p.supplier_id
        cross join lateral (
          select coalesce(sum(amount), 0) as paid from bakery_private.shop_supplier_payment_entries where purchase_id = p.id
        ) balance
        order by (p.total = balance.paid), p.purchased_on desc, p.created_at desc, p.id limit 100
      ) invoice
    ), '[]'::jsonb),
    'supplier_payments', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.created_at desc, p.id)
      from (select e.id, e.purchase_id, e.occurred_on, e.amount, e.reference, e.created_at, i.invoice_number,
                   exists (select 1 from bakery_private.shop_supplier_payment_entries where reverses_id = e.id) as reversed
            from bakery_private.shop_supplier_payment_entries e join public.inventory_purchases i on i.id = e.purchase_id
            order by e.created_at desc, e.id limit 100) p
    ), '[]'::jsonb),
    'credit_accounts', coalesce((
      select jsonb_agg(to_jsonb(a) order by a.approved_at desc, a.id)
      from (
        select c.id, coalesce(nullif(p.name, ''), u.email, 'Removed customer') as customer,
          c.credit_limit, c.user_id is not null as active, c.approved_at,
          (select coalesce(sum(amount), 0) from bakery_private.shop_credit_entries where account_id = c.id) as balance
        from bakery_private.shop_credit_accounts c left join public.profiles p on p.id = c.user_id
        left join auth.users u on u.id = c.user_id
        order by c.approved_at desc, c.id limit 100
      ) a
    ), '[]'::jsonb),
    'credit_entries', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.created_at desc, c.id)
      from (
        select e.id, e.account_id, e.occurred_on, e.amount, e.reference, e.created_at,
          coalesce(nullif(p.name, ''), u.email, 'Removed customer') as customer
        from bakery_private.shop_credit_entries e join bakery_private.shop_credit_accounts a on a.id = e.account_id
        left join public.profiles p on p.id = a.user_id left join auth.users u on u.id = a.user_id
        order by e.created_at desc, e.id limit 100
      ) c
    ), '[]'::jsonb),
    'expenses', coalesce((
      select jsonb_agg(to_jsonb(e) order by e.created_at desc, e.id)
      from (select x.id, x.occurred_on, x.amount, x.category, x.reference, x.created_at,
              exists (select 1 from bakery_private.shop_expense_entries where reverses_id = x.id) as reversed
            from bakery_private.shop_expense_entries x order by created_at desc, id limit 100) e
    ), '[]'::jsonb)
  );
end;
$$;

revoke execute on function bakery_private.validate_shop_ledger_entry(uuid,date,text),
  public.record_shop_supplier_payment(uuid,uuid,date,bigint,text,uuid),
  public.approve_shop_credit(text,bigint), public.record_shop_credit_entry(uuid,uuid,date,bigint,text),
  public.record_shop_expense(uuid,date,text,bigint,text,uuid), public.shop_financial_snapshot()
  from public, anon, authenticated, service_role;
grant execute on function public.record_shop_supplier_payment(uuid,uuid,date,bigint,text,uuid),
  public.approve_shop_credit(text,bigint), public.record_shop_credit_entry(uuid,uuid,date,bigint,text),
  public.record_shop_expense(uuid,date,text,bigint,text,uuid), public.shop_financial_snapshot()
  to authenticated;


-- 20261201001720_shop_physical_counts.sql
create table bakery_private.shop_stock_counts (
  id uuid primary key,
  batch_id uuid not null references public.inventory_batches,
  expected integer not null check (expected >= 0),
  counted integer not null check (counted between 0 and 1000000),
  movement_id bigint,
  note text not null check (length(note) between 1 and 150),
  submitted_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
create index shop_stock_counts_batch_idx on bakery_private.shop_stock_counts(batch_id, created_at desc);

create table bakery_private.shop_stock_count_reviews (
  count_id uuid primary key references bakery_private.shop_stock_counts,
  decision text not null check (decision in ('approved', 'rejected')),
  reviewed_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
alter table bakery_private.shop_stock_counts enable row level security;
alter table bakery_private.shop_stock_count_reviews enable row level security;
revoke all on bakery_private.shop_stock_counts, bakery_private.shop_stock_count_reviews
  from public, anon, authenticated, service_role;

create function public.submit_shop_stock_count(
  p_id uuid, p_batch_id uuid, p_expected integer, p_counted integer, p_note text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_existing bakery_private.shop_stock_counts;
  v_quantity integer;
  v_movement bigint;
  v_note text := trim(coalesce(p_note, ''));
begin
  if p_id is null or p_batch_id is null or p_expected is null or p_expected < 0
      or p_counted is null or p_counted not between 0 and 1000000 or length(v_note) not between 1 and 150 then
    raise exception 'Enter the physical count and a note.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:stock-count:' || p_id, 0));
  select * into v_existing from bakery_private.shop_stock_counts where id = p_id;
  if found then
    if (v_existing.batch_id, v_existing.expected, v_existing.counted, v_existing.note, v_existing.submitted_by)
        is distinct from (p_batch_id, p_expected, p_counted, v_note, v_actor) then
      raise exception 'Stock count retry does not match the saved count.' using errcode = '22023';
    end if;
    return p_id;
  end if;
  perform p.id from public.products p join public.inventory_batches b on p.id = b.product_id
  where b.id = p_batch_id for update of p;
  select quantity into v_quantity from public.inventory_batches where id = p_batch_id for update;
  if not found or v_quantity <> p_expected then
    raise exception 'Stock changed since this batch was opened. Refresh and count again.' using errcode = '22023';
  end if;
  select max(id) into v_movement from public.inventory_movements where batch_id = p_batch_id;
  insert into bakery_private.shop_stock_counts(id, batch_id, expected, counted, movement_id, note, submitted_by)
  values (p_id, p_batch_id, p_expected, p_counted, v_movement, v_note, v_actor);
  perform bakery_private.audit('inventory.count_submitted', p_id, jsonb_build_object('batch_id', p_batch_id));
  return p_id;
end;
$$;

create function public.review_shop_stock_count(p_id uuid, p_decision text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_count bakery_private.shop_stock_counts;
  v_review bakery_private.shop_stock_count_reviews;
  v_batch public.inventory_batches;
  v_movement bigint;
begin
  if p_decision is null or p_decision not in ('approved', 'rejected') then
    raise exception 'Select approval or rejection.' using errcode = '22023';
  end if;
  select * into v_count from bakery_private.shop_stock_counts where id = p_id for update;
  if not found then raise exception 'The stock count is unavailable.' using errcode = '22023'; end if;
  select * into v_review from bakery_private.shop_stock_count_reviews where count_id = p_id;
  if found then
    if v_review.decision = p_decision and v_review.reviewed_by = v_actor then return; end if;
    raise exception 'This stock count already has a final decision.' using errcode = '22023';
  end if;
  if p_decision = 'approved' then
    if v_count.submitted_by is null or v_count.submitted_by = v_actor then
      raise exception 'Ask a different staff account to approve this count.' using errcode = '42501';
    end if;
    -- Match checkout's product-before-batch lock order and reject a stale physical snapshot.
    perform p.id from public.products p join public.inventory_batches b on b.product_id = p.id
    where b.id = v_count.batch_id for update of p;
    select * into v_batch from public.inventory_batches where id = v_count.batch_id for update;
    select max(id) into v_movement from public.inventory_movements where batch_id = v_count.batch_id;
    if v_batch.quantity is distinct from v_count.expected
        or v_movement is distinct from v_count.movement_id then
      raise exception 'Stock moved after this count. Reject it and submit a fresh count.' using errcode = '22023';
    end if;
    if v_count.counted <> v_count.expected then
      update public.inventory_batches set quantity = v_count.counted where id = v_batch.id;
      insert into public.inventory_movements(batch_id, product_id, actor_id, delta, kind, reason)
      values (v_batch.id, v_batch.product_id, v_actor, v_count.counted - v_count.expected, 'adjustment',
        'Approved physical count · ' || v_count.note);
    end if;
  end if;
  insert into bakery_private.shop_stock_count_reviews(count_id, decision, reviewed_by)
  values (p_id, p_decision, v_actor);
  perform bakery_private.audit('inventory.count_reviewed', p_id, jsonb_build_object('decision', p_decision));
end;
$$;

create function public.list_shop_stock_counts(p_product_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by (x.decision <> 'pending'), x.created_at desc, x.id)
    from (
      select c.id, c.batch_id, c.expected, c.counted, c.note, c.created_at,
        c.submitted_by = auth.uid() as submitted_by_me, coalesce(r.decision, 'pending') as decision,
        r.created_at as reviewed_at
      from bakery_private.shop_stock_counts c join public.inventory_batches b on b.id = c.batch_id
      left join bakery_private.shop_stock_count_reviews r on r.count_id = c.id
      where b.product_id = p_product_id
      order by (r.decision is not null), c.created_at desc, c.id limit 100
    ) x
  ), '[]'::jsonb);
end;
$$;

create function public.get_shop_stock_valuation()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (
    with values_by_product as (
      select p.id, p.name as product, p.active, p.low_stock,
        coalesce(sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()), 0) as available,
        coalesce(sum(b.quantity::bigint * coalesce(receipt.unit_cost, p.cost)), 0) as total_value,
        coalesce(sum(b.quantity::bigint * coalesce(receipt.unit_cost, p.cost))
          filter (where b.expires_at <= now()), 0) as expired_value,
        coalesce(sum(b.quantity) filter (where receipt.batch_id is null), 0) as estimated_units
      from public.products p left join public.inventory_batches b on b.product_id = p.id and b.quantity > 0
      left join public.inventory_purchase_items receipt on receipt.batch_id = b.id
      group by p.id
    ), recommendations as (
      select *, greatest(low_stock::bigint + 1 - available, 0) as suggested_units
      from values_by_product where active and available <= low_stock
    )
    select jsonb_build_object(
      'total_value', coalesce(sum(total_value),0), 'expired_value', coalesce(sum(expired_value),0),
      'estimated_units', coalesce(sum(estimated_units),0),
      'recommendations', coalesce((
        select jsonb_agg(to_jsonb(row) order by row.available, row.product, row.id)
        from (select id, product, available, low_stock, suggested_units from recommendations
              order by available, product, id limit 100) row
      ), '[]'::jsonb)
    ) from values_by_product
  );
end;
$$;

revoke execute on function public.submit_shop_stock_count(uuid,uuid,integer,integer,text),
  public.review_shop_stock_count(uuid,text), public.list_shop_stock_counts(uuid), public.get_shop_stock_valuation()
  from public, anon, authenticated, service_role;
grant execute on function public.submit_shop_stock_count(uuid,uuid,integer,integer,text),
  public.review_shop_stock_count(uuid,text), public.list_shop_stock_counts(uuid), public.get_shop_stock_valuation()
  to authenticated;


-- 20261201001730_shop_catalogue_preview.sql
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


-- 20261201001800_growth_loyalty_redemption.sql
insert into public.store_settings (key, value) values ('loyalty_redemption', 'false')
on conflict (key) do nothing;

alter table public.loyalty_transactions drop constraint loyalty_transactions_kind_check;
alter table public.loyalty_transactions add constraint loyalty_transactions_kind_check
  check (kind in ('manual', 'order_earn', 'order_reversal', 'referral_earn', 'referral_reversal',
    'redeem', 'redemption_reversal'));
alter table public.loyalty_transactions add column expires_at timestamptz;
alter table public.loyalty_transactions add constraint loyalty_award_expiry_valid
  check (expires_at is null or (points > 0 and expires_at > created_at));
alter table public.loyalty_transactions add constraint loyalty_redemption_direction_valid
  check ((kind <> 'redeem' or (points < 0 and order_id is not null))
    and (kind <> 'redemption_reversal' or (points > 0 and order_id is not null)));

-- Each spent point belongs to an original grant. Refunding a spend releases
-- that allocation only, so it cannot renew a grant or widen eligibility.
create table bakery_private.loyalty_allocations (
  source_id uuid not null references public.loyalty_transactions on delete cascade,
  redemption_id uuid not null references public.loyalty_transactions on delete cascade,
  points integer not null check (points > 0),
  primary key (source_id, redemption_id),
  check (source_id <> redemption_id)
);
create index loyalty_allocations_redemption_idx on bakery_private.loyalty_allocations (redemption_id);
alter table bakery_private.loyalty_allocations enable row level security;
revoke all on bakery_private.loyalty_allocations from public, anon, authenticated, service_role;

create function bakery_private.loyalty_grants(p_user uuid)
returns table (grant_id uuid, earned_at timestamptz, expiry timestamptz, unspent bigint, spent bigint, revoked boolean)
language sql stable set search_path = '' as $$
  select grant_event.id, grant_event.created_at, grant_event.expires_at,
    grant_event.points - coalesce(allocation.points_spent, 0), coalesce(allocation.points_spent, 0),
    exists (
      select 1 from public.loyalty_transactions reversal
      where reversal.user_id = p_user and reversal.order_id = grant_event.order_id
        and reversal.kind = case grant_event.kind when 'order_earn' then 'order_reversal'
          when 'referral_earn' then 'referral_reversal' end
    )
  from public.loyalty_transactions grant_event
  left join lateral (
    select sum(e.points) as points_spent
    from bakery_private.loyalty_allocations e
    join public.loyalty_transactions debit on debit.id = e.redemption_id
    where e.source_id = grant_event.id and debit.user_id = p_user and debit.kind = 'redeem'
      and not exists (
        select 1 from public.loyalty_transactions returned
        where returned.user_id = p_user and returned.order_id = debit.order_id
          and returned.kind = 'redemption_reversal'
      )
  ) allocation on true
  where grant_event.user_id = p_user and grant_event.points > 0
    and grant_event.kind in ('manual', 'order_earn', 'referral_earn');
$$;

create function bakery_private.loyalty_balance(p_user uuid)
returns bigint language sql stable set search_path = '' as $$
  -- Reversed grants lose any unused points. Only their previously spent
  -- points become debt. Naturally expired, unused points never become debt.
  select greatest(0, coalesce((
    select sum(case when g.revoked then -g.spent
      when g.expiry is null or g.expiry > now() then g.unspent else 0 end)
    from bakery_private.loyalty_grants(p_user) g
  ), 0) + coalesce((
    select sum(points) from public.loyalty_transactions
    where user_id = p_user and kind = 'manual' and points < 0
  ), 0))::bigint;
$$;

create function bakery_private.checkout_loyalty_points(p_request jsonb)
returns integer language plpgsql immutable set search_path = '' as $$
declare
  v_points jsonb := p_request -> 'loyalty_points';
begin
  if v_points is null then
    return 0;
  end if;
  if jsonb_typeof(v_points) <> 'number' or v_points::text !~ '^(0|[1-9][0-9]{0,5})$' then
    raise exception 'Enter a valid number of bakery points.' using errcode = '22023';
  end if;
  return v_points::text::int;
end;
$$;

create function bakery_private.allocate_loyalty_points(p_order uuid, p_user uuid, p_points int)
returns void language plpgsql set search_path = '' as $$
declare
  v_debit uuid;
  v_remaining int := p_points;
  v_spend int;
  v_grant record;
begin
  insert into public.loyalty_transactions (user_id, order_id, points, kind)
  values (p_user, p_order, -p_points, 'redeem')
  returning id into v_debit;

  for v_grant in
    select * from bakery_private.loyalty_grants(p_user) g
    where not g.revoked and g.unspent > 0 and (g.expiry is null or g.expiry > now())
    order by g.expiry nulls last, g.earned_at, g.grant_id
  loop
    v_spend := least(v_remaining, v_grant.unspent)::int;
    insert into bakery_private.loyalty_allocations (source_id, redemption_id, points)
    values (v_grant.grant_id, v_debit, v_spend);
    v_remaining := v_remaining - v_spend;
    exit when v_remaining = 0;
  end loop;
  if v_remaining <> 0 then
    raise exception 'The available bakery points have changed. Check your order total again.' using errcode = '22023';
  end if;
end;
$$;

alter function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  rename to validate_growth_order_promotions;

create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_result jsonb := bakery_private.validate_growth_order_promotions(p_request, p_lock, p_customer_id);
  v_value bigint;
  v_subtotal bigint;
  v_cost bigint;
begin
  if v_points = 0 then
    return v_result;
  end if;

  if p_customer_id is null then
    raise exception 'Sign in to redeem bakery points.' using errcode = '42501';
  end if;
  if not bakery_private.flag('loyalty_redemption') or not bakery_private.flag('loyalty')
    or v_result ->> 'fulfillment' = 'counter'
    or coalesce(p_request ->> 'request_id', '') like 'rzp:%'
    or coalesce(p_request ->> 'request_id', '') like 'recurring:%' then
    raise exception 'Bakery points are available only for one-time cash customer orders.' using errcode = '22023';
  end if;
  if v_result ->> 'coupon_code' is not null then
    raise exception 'Choose a coupon or bakery points for this order.' using errcode = '22023';
  end if;
  if p_lock then
    -- A single short write lock also covers referral events that can affect
    -- two wallets. Acquire it after slot, product and coupon locks.
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  end if;
  if v_points > bakery_private.loyalty_balance(p_customer_id) then
    raise exception 'There are not enough bakery points available.' using errcode = '22023';
  end if;
  v_value := v_points::bigint * 100;
  v_subtotal := (v_result #>> '{quote,subtotal}')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> 'lines') as line(quantity bigint, unit_cost bigint);
  if v_value > v_subtotal / 5 or v_value > v_subtotal - v_cost then
    raise exception 'Fewer bakery points can be used for this basket.' using errcode = '22023';
  end if;
  return jsonb_set(v_result, '{quote,discount}', to_jsonb(v_value));
end;
$$;

alter function bakery_private.place_growth_order(jsonb, uuid, boolean)
  rename to place_growth_order_checkout;

create function bakery_private.place_growth_order(p_request jsonb, v_user uuid, p_recurring boolean)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_key text := trim(coalesce(p_request ->> 'request_id', ''));
  v_prior uuid;
  v_prior_points int;
  v_result jsonb;
begin
  -- Compare both parts of the original order contract on retries. The
  -- existing checkout function still compares every other canonical field.
  if v_user is not null and length(v_key) between 1 and 120
    and jsonb_typeof(p_request) = 'object' and octet_length(p_request::text) <= 32000 then
    perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || v_key, 0));
    select id into v_prior from public.orders where created_by = v_user and request_id = v_key;
    if v_prior is not null then
      select coalesce((select -points from public.loyalty_transactions
        where order_id = v_prior and user_id = v_user and kind = 'redeem'), 0) into v_prior_points;
      if v_points <> v_prior_points then
        raise exception 'This request ID has already been used for a different basket.' using errcode = '22023';
      end if;
    end if;
  end if;
  if p_recurring and v_points > 0 then
    raise exception 'Bakery points are available only for one-time cash customer orders.' using errcode = '22023';
  end if;
  v_result := bakery_private.place_growth_order_checkout(p_request, v_user, p_recurring);
  if v_prior is null and v_points > 0 then
    perform bakery_private.allocate_loyalty_points((v_result ->> 'id')::uuid, v_user, v_points);
  end if;
  return v_result;
end;
$$;

revoke all on function bakery_private.loyalty_grants(uuid),
  bakery_private.loyalty_balance(uuid), bakery_private.checkout_loyalty_points(jsonb),
  bakery_private.allocate_loyalty_points(uuid, uuid, int),
  bakery_private.validate_growth_order(jsonb, boolean, uuid),
  bakery_private.validate_growth_order_promotions(jsonb, boolean, uuid),
  bakery_private.place_growth_order(jsonb, uuid, boolean),
  bakery_private.place_growth_order_checkout(jsonb, uuid, boolean)
from public, anon, authenticated, service_role;

create or replace function bakery_private.growth_order_event()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_points int;
  v_referrer uuid;
begin
  if new.status in ('cancelled', 'refunded') then
    if new.coupon_code is not null then
      perform 1 from public.coupons where code = new.coupon_code for update;
      update public.coupon_redemptions set released_at = now()
      where order_id = new.id and released_at is null;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points, case kind
      when 'order_earn' then 'order_reversal'
      when 'referral_earn' then 'referral_reversal'
      else 'redemption_reversal' end
    from public.loyalty_transactions
    where order_id = new.id and kind in ('order_earn', 'referral_earn', 'redeem')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> 'delivered' or not new.paid
    or (old.status = 'delivered' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('loyalty:' || new.user_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('bakery-loyalty-ledger', 0));
  if bakery_private.flag('loyalty') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = 'loyalty_paise_per_point'
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
      values (new.user_id, new.id, v_points, 'order_earn', now() + interval '365 days')
      on conflict do nothing;
    end if;
  end if;
  if bakery_private.flag('referrals') then
    if not exists (
      select 1 from public.orders
      where user_id = new.user_id and status = 'delivered' and paid and id <> new.id
    ) then
      update public.referrals set awarded_order_id = new.id
      where referred_id = new.user_id and awarded_order_id is null
      returning referrer_id into v_referrer;
    end if;
    if v_referrer is not null then
      v_points := coalesce((
        select value::integer from public.store_settings where key = 'referral_bonus_points'
      ), 50);
      if v_points > 0 then
        insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
        values (new.user_id, new.id, v_points, 'referral_earn', now() + interval '365 days'),
          (v_referrer, new.id, v_points, 'referral_earn', now() + interval '365 days') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.growth_customer_data()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_code text;
  v_attempt integer;
begin
  if bakery_private.flag('referrals') then
    select code into v_code from public.referral_codes where user_id = v_user;
    for v_attempt in 1..4 loop
      exit when v_code is not null;
      insert into public.referral_codes (user_id, code)
      values (v_user, upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12)))
      on conflict do nothing;
      select code into v_code from public.referral_codes where user_id = v_user;
    end loop;
  end if;
  return jsonb_build_object(
    'loyalty_points', bakery_private.loyalty_balance(v_user),
    'referral_code', v_code,
    'referral_claimed', exists(select 1 from public.referrals where referred_id = v_user),
    'plans', coalesce((
      select jsonb_agg(to_jsonb(sub) - 'user_id' order by sub.next_on, sub.id)
      from (select * from public.subscriptions where user_id = v_user and active order by next_on limit 10) sub
    ), '[]'::jsonb),
    'enquiries', coalesce((
      select jsonb_agg(to_jsonb(req) - 'user_id' - 'staff_note' order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests where user_id = v_user order by created_at desc limit 20) req
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders'
  ]) as flag(key);
$$;

create or replace function public.save_growth_flags(p_flags jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_flag record;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_flags) is distinct from 'object' then
    raise exception 'Feature settings must be an object.' using errcode = '22023';
  end if;
  for v_flag in select key, value from jsonb_each(p_flags) order by key loop
    if v_flag.key not in (
      'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders'
    ) or jsonb_typeof(v_flag.value) <> 'boolean' then
      raise exception 'Invalid growth feature setting.' using errcode = '22023';
    end if;
    if v_flag.key = 'combos' then
      perform pg_advisory_xact_lock(hashtextextended('bakery-combo-recipes', 0));
    end if;
    insert into public.store_settings (key, value) values (v_flag.key, v_flag.value)
    on conflict (key) do update set value = excluded.value;
  end loop;
  perform bakery_private.audit('growth.flags_saved', null, p_flags);
end;
$$;



-- 20261201001810_growth_retention.sql
insert into public.store_settings (key, value) values
  ('growth_memberships', 'false'), ('growth_feedback', 'false'), ('growth_campaigns', 'false')
on conflict (key) do nothing;

create table bakery_private.growth_membership_programs (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(title) between 2 and 80),
  details text not null check (length(details) between 2 and 400),
  active boolean not null default false,
  created_at timestamptz not null default now()
);

create table bakery_private.growth_memberships (
  user_id uuid primary key references auth.users on delete cascade,
  program_id uuid not null references bakery_private.growth_membership_programs,
  joined_at timestamptz not null default now()
);

create table bakery_private.growth_feedback (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  order_id uuid references public.orders on delete set null,
  kind text not null check (kind in ('feedback', 'complaint')),
  rating int not null check (rating between 1 and 5),
  message text not null check (length(message) between 8 and 800),
  response text not null default '' check (length(response) <= 800),
  resolved_at timestamptz,
  created_at timestamptz not null default now()
);
create index growth_feedback_user_idx on bakery_private.growth_feedback (user_id, created_at desc);
create index growth_feedback_queue_idx on bakery_private.growth_feedback (created_at desc);
create unique index growth_feedback_order_idx on bakery_private.growth_feedback (user_id, order_id, kind)
where order_id is not null;

create table bakery_private.growth_campaigns (
  id uuid primary key default gen_random_uuid(),
  coupon_code text not null references public.coupons(code) on update cascade,
  title_en text not null check (length(title_en) between 2 and 80),
  title_gu text not null check (length(title_gu) between 2 and 80),
  title_hi text not null check (length(title_hi) between 2 and 80),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  active boolean not null default false,
  check (ends_at > starts_at and ends_at <= starts_at + interval '90 days')
);

alter table bakery_private.growth_membership_programs enable row level security;
alter table bakery_private.growth_memberships enable row level security;
alter table bakery_private.growth_feedback enable row level security;
alter table bakery_private.growth_campaigns enable row level security;
revoke all on bakery_private.growth_membership_programs, bakery_private.growth_memberships,
  bakery_private.growth_feedback, bakery_private.growth_campaigns
from public, anon, authenticated, service_role;

create function public.save_growth_membership(p_id uuid, p_title text, p_details text, p_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(p_id, gen_random_uuid());
begin
  perform bakery_private.require_admin();
  if length(trim(coalesce(p_title, ''))) not between 2 and 80
      or length(trim(coalesce(p_details, ''))) not between 2 and 400 or p_active is null then
    raise exception 'Enter a membership name and its benefits.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_membership_programs (id, title, details, active)
  values (v_id, trim(p_title), trim(p_details), p_active)
  on conflict (id) do update set title = excluded.title, details = excluded.details, active = excluded.active;
  perform bakery_private.audit('growth.membership_saved', v_id);
  return v_id;
end;
$$;

create function public.set_my_growth_membership(p_program_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  if p_program_id is null then
    delete from bakery_private.growth_memberships where user_id = v_user;
    return;
  end if;
  if not bakery_private.flag('growth_memberships') then
    raise exception 'Membership is currently unavailable.' using errcode = '22023';
  end if;
  perform 1 from bakery_private.growth_membership_programs where id = p_program_id and active for share;
  if not found then
    raise exception 'This membership is currently unavailable.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_memberships (user_id, program_id)
  values (v_user, p_program_id)
  on conflict (user_id) do update set program_id = excluded.program_id, joined_at = now()
  where growth_memberships.program_id is distinct from excluded.program_id;
end;
$$;

create function public.submit_growth_feedback(p_kind text, p_rating int, p_message text, p_order_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
begin
  if not bakery_private.flag('growth_feedback') or p_kind is null
    or p_kind not in ('feedback','complaint') or p_rating is null or p_rating not between 1 and 5
    or length(trim(coalesce(p_message, ''))) not between 8 and 800 then
    raise exception 'Choose feedback or a complaint and enter a rating and message.' using errcode = '22023';
  end if;
  if p_order_id is not null and not exists (
    select 1 from public.orders where id = p_order_id and user_id = v_user
  ) then
    raise exception 'This order is unavailable.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-feedback:' || v_user::text, 0));
  if (select count(*) from bakery_private.growth_feedback
    where user_id = v_user and created_at > now() - interval '24 hours') >= 5 then
    raise exception 'Wait before sending more feedback.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_feedback (user_id, order_id, kind, rating, message)
  values (v_user, p_order_id, p_kind, p_rating, trim(p_message))
  on conflict do nothing returning id into v_id;
  if v_id is null then
    raise exception 'You already sent this kind of feedback for the order.' using errcode = '22023';
  end if;
  return v_id;
end;
$$;

create function public.resolve_growth_feedback(p_id uuid, p_response text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if length(trim(coalesce(p_response, ''))) not between 2 and 800 then
    raise exception 'Enter a response before resolving feedback.' using errcode = '22023';
  end if;
  update bakery_private.growth_feedback set response = trim(p_response), resolved_at = now()
  where id = p_id and resolved_at is null;
  if not found then
    raise exception 'This feedback is unavailable or already resolved.' using errcode = '22023';
  end if;
  perform bakery_private.audit('growth.feedback_resolved', p_id);
end;
$$;

create function public.save_growth_campaign(p_campaign jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := coalesce(nullif(p_campaign ->> 'id', '')::uuid, gen_random_uuid());
  v_code text := upper(trim(coalesce(p_campaign ->> 'coupon_code', '')));
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_campaign) is distinct from 'object' or octet_length(p_campaign::text) > 6000 then
    raise exception 'Enter valid festival campaign details.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.coupons where code = v_code) then
    raise exception 'Choose an existing coupon for this campaign.' using errcode = '22023';
  end if;
  insert into bakery_private.growth_campaigns
    (id, coupon_code, title_en, title_gu, title_hi, starts_at, ends_at, active)
  values (v_id, v_code, trim(p_campaign ->> 'title_en'), trim(p_campaign ->> 'title_gu'), trim(p_campaign ->> 'title_hi'),
    (p_campaign ->> 'starts_at')::timestamptz, (p_campaign ->> 'ends_at')::timestamptz,
    coalesce((p_campaign ->> 'active')::boolean, false))
  on conflict (id) do update set
    coupon_code = excluded.coupon_code, title_en = excluded.title_en, title_gu = excluded.title_gu,
    title_hi = excluded.title_hi, starts_at = excluded.starts_at, ends_at = excluded.ends_at, active = excluded.active;
  perform bakery_private.audit('growth.campaign_saved', v_id);
  return v_id;
exception when check_violation or not_null_violation or data_exception then
  raise exception 'Enter titles in English, Gujarati and Hindi and a valid campaign period of up to 90 days.'
    using errcode = '22023';
end;
$$;

create function public.list_growth_campaigns()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', campaign.id, 'coupon_code', campaign.coupon_code, 'title_en', campaign.title_en,
    'title_gu', campaign.title_gu, 'title_hi', campaign.title_hi,
    'ends_at', least(campaign.ends_at, coalesce(coupon.ends_at, campaign.ends_at))
  ) order by campaign.ends_at, campaign.id), '[]'::jsonb)
  from (
    select c.* from bakery_private.growth_campaigns c
    where c.active and c.starts_at <= now() and c.ends_at > now()
      and bakery_private.flag('growth_campaigns') and bakery_private.flag('coupons')
    order by c.ends_at, c.id limit 30
  ) campaign
  join public.coupons coupon on coupon.code = campaign.coupon_code and coupon.active
    and coupon.starts_at <= now() and (coupon.ends_at is null or coupon.ends_at > now())
    and (coupon.global_limit is null or coupon.global_limit > (
      select count(*) from public.coupon_redemptions redemption
      where redemption.coupon_code = coupon.code and redemption.released_at is null
    ));
$$;

create function public.get_growth_retention()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  return jsonb_build_object(
    'programs', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.title, p.id) from (
        select id, title, details from bakery_private.growth_membership_programs
        where active and bakery_private.flag('growth_memberships')
        order by title, id limit 30
      ) p
    ), '[]'::jsonb),
    'membership', (select jsonb_build_object('id', p.id, 'title', p.title, 'details', p.details, 'active', p.active)
      from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
      where m.user_id = v_user),
    'feedback', coalesce((
      select jsonb_agg(to_jsonb(f) - 'user_id' order by f.created_at desc, f.id)
      from (select * from bakery_private.growth_feedback where user_id = v_user
        order by created_at desc, id limit 20) f
    ), '[]'::jsonb)
  );
end;
$$;

create function public.get_growth_retention_admin()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'programs', coalesce((
      select jsonb_agg(to_jsonb(p) || jsonb_build_object('member_count', (
        select count(*) from bakery_private.growth_memberships m where m.program_id = p.id
      )) order by p.title, p.id)
      from (select * from bakery_private.growth_membership_programs order by title, id limit 100) p
    ), '[]'::jsonb),
    'feedback', coalesce((
      select jsonb_agg((to_jsonb(f) - 'user_id') || jsonb_build_object('open', f.resolved_at is null)
        order by f.resolved_at is not null, f.created_at desc, f.id)
      from (select * from bakery_private.growth_feedback
        order by resolved_at is not null, created_at desc, id limit 100) f
    ), '[]'::jsonb),
    'campaigns', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.starts_at desc, c.id)
      from (select * from bakery_private.growth_campaigns order by starts_at desc, id limit 100) c
    ), '[]'::jsonb)
  );
end;
$$;

create index growth_memberships_program_idx on bakery_private.growth_memberships (program_id);

revoke all on function public.save_growth_membership(uuid, text, text, boolean), public.set_my_growth_membership(uuid),
  public.submit_growth_feedback(text, integer, text, uuid), public.resolve_growth_feedback(uuid, text),
  public.save_growth_campaign(jsonb), public.list_growth_campaigns(),
  public.get_growth_retention(), public.get_growth_retention_admin() from public, anon, authenticated, service_role;
grant execute on function public.save_growth_membership(uuid, text, text, boolean), public.set_my_growth_membership(uuid),
  public.submit_growth_feedback(text, integer, text, uuid), public.resolve_growth_feedback(uuid, text),
  public.save_growth_campaign(jsonb), public.get_growth_retention(), public.get_growth_retention_admin() to authenticated;
grant execute on function public.list_growth_campaigns() to anon, authenticated;

create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
    'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns'
  ]) as flag(key);
$$;

create or replace function public.save_growth_flags(p_flags jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_flag record;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_flags) is distinct from 'object' then
    raise exception 'Feature settings must be an object.' using errcode = '22023';
  end if;
  for v_flag in select key, value from jsonb_each(p_flags) order by key loop
    if v_flag.key not in (
      'coupons', 'combos', 'society_delivery', 'loyalty', 'loyalty_redemption', 'referrals',
      'recurring_orders', 'bulk_orders', 'personalized_catalogue', 'birthday_reminders', 'growth_memberships', 'growth_feedback', 'growth_campaigns'
    ) or jsonb_typeof(v_flag.value) <> 'boolean' then
      raise exception 'Invalid growth feature setting.' using errcode = '22023';
    end if;
    if v_flag.key = 'combos' then
      perform pg_advisory_xact_lock(hashtextextended('bakery-combo-recipes', 0));
    end if;
    insert into public.store_settings (key, value) values (v_flag.key, v_flag.value)
    on conflict (key) do update set value = excluded.value;
  end loop;
  perform bakery_private.audit('growth.flags_saved', null, p_flags);
end;
$$;


-- 20261201001900_bakery_business_analytics.sql
create table bakery_private.analytics_sales_targets (
  month date primary key check (isfinite(month) and extract(day from month) = 1),
  target_paise bigint not null check (target_paise between 1 and 100000000000),
  updated_at timestamptz not null default now()
);

alter table bakery_private.analytics_sales_targets enable row level security;
revoke all on bakery_private.analytics_sales_targets from public, anon, authenticated, service_role;

insert into public.store_settings (key, value) values ('business_analytics', 'false')
on conflict (key) do nothing;

create function public.set_bakery_analytics_enabled(p_enabled boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if p_enabled is null then
    raise exception 'Choose whether to enable analytics.' using errcode = '22023';
  end if;
  insert into public.store_settings (key, value) values ('business_analytics', to_jsonb(p_enabled))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit('analytics.availability', null, jsonb_build_object('enabled', p_enabled));
end;
$$;

create function public.set_bakery_sales_target(p_month date, p_target_paise bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    raise exception 'Business analytics is disabled.' using errcode = '55000';
  end if;
  if p_month is null or not isfinite(p_month) or extract(day from p_month) <> 1
      or p_month < (now() at time zone 'Asia/Kolkata')::date - 1095
      or p_month > (now() at time zone 'Asia/Kolkata')::date + 366
      or p_target_paise is not null and p_target_paise not between 1 and 100000000000 then
    raise exception 'Choose a reporting month and a valid target in paise.' using errcode = '22023';
  end if;
  if p_target_paise is null then
    delete from bakery_private.analytics_sales_targets where month = p_month;
  else
    insert into bakery_private.analytics_sales_targets (month, target_paise)
    values (p_month, p_target_paise)
    on conflict (month) do update set target_paise = excluded.target_paise, updated_at = now();
  end if;
  perform bakery_private.audit('analytics.target_changed', null,
    jsonb_build_object('month', p_month, 'target_paise', p_target_paise));
end;
$$;

-- The inventory/accounting migration normally supplies this ledger. A standalone
-- BI migration still reports the recorded sales and leaves operating results null.
create function bakery_private.analytics_expenses(p_from date, p_to date)
returns table (day date, amount numeric)
language plpgsql stable set search_path = '' as $$
begin
  if to_regclass('bakery_private.shop_expense_entries') is not null then
    return query execute 'select occurred_on, sum(amount) from bakery_private.shop_expense_entries
      where occurred_on between $1 and $2 group by occurred_on' using p_from, p_to;
  end if;
end;
$$;

create function public.get_bakery_analytics(p_from date, p_to date, p_period text default 'day')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_previous date;
  v_scan_day date;
  v_scan_start timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_target_month date;
  v_expense_ledger boolean := to_regclass('bakery_private.shop_expense_entries') is not null;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('business_analytics') then
    return jsonb_build_object('enabled', false);
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to > v_today or p_from < v_today - 1095 or p_to - p_from > 365
      or p_period is null or p_period not in ('day', 'week', 'month', 'year') then
    raise exception 'Select a reporting range of up to 366 days within the past three years.' using errcode = '22023';
  end if;
  v_previous := p_from - (p_to - p_from + 1);
  v_target_month := date_trunc('month', p_to::timestamp)::date;
  v_scan_day := least(v_previous, v_today - 90, v_target_month);
  v_scan_start := v_scan_day::timestamp at time zone 'Asia/Kolkata';
  v_start := p_from::timestamp at time zone 'Asia/Kolkata';
  v_end := least(now(), (p_to + 1)::timestamp at time zone 'Asia/Kolkata');

  return (
    with candidates as (
      select p.order_id from public.payments p where p.paid_at >= v_scan_start and p.paid_at <= now()
      union
      select h.order_id from public.order_status_history h
        where h.status = 'delivered' and h.at >= v_scan_start and h.at <= now()
    ), recognized as materialized (
      select o.id, o.user_id, o.created_at, o.subtotal, o.discount, o.delivery, o.total, o.fulfillment,
        (greatest(p.paid_at, completed.at) at time zone 'Asia/Kolkata')::date as day, d.actual_cost
      from candidates q join public.orders o on o.id = q.order_id
      join public.payments p on p.order_id = o.id and p.paid_at is not null
      cross join lateral (
        select min(h.at) as at from public.order_status_history h where h.order_id = o.id and h.status = 'delivered'
      ) completed
      left join public.deliveries d on d.order_id = o.id
      where completed.at <= now() and p.paid_at <= now() and greatest(p.paid_at, completed.at) >= v_scan_start
    ), selected_sales as materialized (
      select * from recognized where day between p_from and p_to
    ), fulfilled_refunds as materialized (
      select r.id, o.id as order_id, (r.recorded_at at time zone 'Asia/Kolkata')::date as day,
        r.amount, case when o.total = 0 then 0 else floor(r.amount::numeric * o.delivery / o.total) end as delivery_refund
      from public.refunds r join public.payments p on p.id = r.payment_id and p.paid_at is not null
      join public.orders o on o.id = p.order_id
      where r.recorded_at >= v_scan_start and r.recorded_at <= now()
        and p.paid_at <= r.recorded_at
        and exists (select 1 from public.order_status_history h
          where h.order_id = o.id and h.status = 'delivered' and h.at <= r.recorded_at)
    ), lines as materialized (
      select s.id as order_id, s.day, i.product_id, i.name, i.quantity,
        i.quantity::bigint * i.unit_price as merchandise,
        i.quantity::bigint * i.unit_cost as line_cost,
        floor(running.gross * s.discount / s.subtotal)
          - floor((running.gross - i.quantity::bigint * i.unit_price) * s.discount / s.subtotal) as discount
      from selected_sales s
      join (
        select i.*, sum(i.quantity::bigint * i.unit_price) over (
          partition by i.order_id order by i.product_id rows unbounded preceding
        ) as gross
        from public.order_items i join selected_sales incl on incl.id = i.order_id
      ) running on running.order_id = s.id
      cross join lateral (select running.product_id, running.name, running.quantity,
        running.unit_price, running.unit_cost) i
    ), sales_by_day as (
      select day, count(*) as orders, sum(subtotal - discount) as merchandise, sum(delivery) as delivery,
        sum(total) filter (where fulfillment = 'counter') as counter,
        sum(total) filter (where fulfillment <> 'counter') as online
      from recognized where day between v_previous and p_to or day between v_target_month and p_to
      group by day
    ), refunds_by_day as (
      select day, sum(amount) as amount, sum(delivery_refund) as delivery_refund
      from fulfilled_refunds group by day
    ), picked_days as (
      select (p_from + d) as day from generate_series(0, p_to - p_from) days(d)
    ), trends as (
      select date_trunc(p_period, calendar.day::timestamp)::date as period,
        coalesce(sum(s.orders), 0) as orders, coalesce(sum(s.merchandise), 0) as merchandise,
        coalesce(sum(s.delivery), 0) as delivery, coalesce(sum(r.amount), 0) as refunds,
        coalesce(sum(s.merchandise + s.delivery), 0) - coalesce(sum(r.amount), 0) as net_sales
      from picked_days calendar left join sales_by_day s using (day) left join refunds_by_day r using (day)
      group by 1
    ), product_summary as (
      select l.product_id, p.category_id, p.name, sum(l.quantity) as units,
        sum(l.merchandise - l.discount) as merchandise, sum(l.line_cost) as cost
      from lines l join public.products p on p.id = l.product_id
      group by l.product_id, p.category_id, p.name
    ), category_summary as (
      select c.name, sum(s.units) as units, sum(s.merchandise) as merchandise, sum(s.cost) as cost
      from product_summary s join public.categories c on c.id = s.category_id group by c.id, c.name
    ), scope as (
      select coalesce(sum(merchandise), 0) as merchandise, coalesce(sum(delivery), 0) as delivery,
        coalesce(sum(orders), 0) as orders, coalesce(sum(counter), 0) as counter_sales,
        coalesce(sum(online), 0) as online_sales
      from sales_by_day where day between p_from and p_to
    ), scope_refunds as (
      select coalesce(sum(amount), 0) as refunds from refunds_by_day where day between p_from and p_to
    ), selected_costs as (
      select coalesce(sum(line_cost), 0) as cost from lines
    ), expenses as (
      select coalesce(sum(amount), 0) as expense from bakery_private.analytics_expenses(p_from, p_to)
    ), delivery_details as (
      select count(*) as delivered, count(actual_cost) as priced,
        coalesce(sum(delivery) filter (where actual_cost is not null), 0) as priced_fees,
        coalesce(sum(actual_cost), 0) as recorded_costs
      from selected_sales where fulfillment in ('delivery', 'society')
    ), priced_delivery_refunds as (
      select coalesce(sum(r.delivery_refund), 0) as amount
      from fulfilled_refunds r join public.deliveries d on d.order_id = r.order_id and d.actual_cost is not null
      where r.day between p_from and p_to
    ), prior_period as (
      select coalesce((select sum(merchandise + delivery) from sales_by_day where day >= v_previous and day < p_from), 0)
        - coalesce((select sum(amount) from refunds_by_day where day >= v_previous and day < p_from), 0) as net_sales
    ), target as (
      select (select target_paise from bakery_private.analytics_sales_targets where month = v_target_month) as goal,
        coalesce((select sum(merchandise + delivery) from sales_by_day where day between v_target_month and p_to), 0)
        - coalesce((select sum(amount) from refunds_by_day where day between v_target_month and p_to), 0) as achieved
    ), recent_consumption as materialized (
      select m.product_id, r.day, sum(-m.delta) as units
      from recognized r join public.inventory_movements m on m.order_id = r.id
      where r.day >= v_today - 30 and m.kind = 'sale' and m.delta < 0
      group by m.product_id, r.day
    ), demand as (
      select product_id, count(*) filter (where day >= v_today - 28 and day < v_today) as days_with_sales,
        coalesce(sum(units) filter (where day >= v_today - 28 and day < v_today), 0) as units_28
      from recent_consumption group by product_id
    ), shop_demand as (
      select count(distinct day) as days_with_sales from recognized where day >= v_today - 28 and day < v_today
    ), stock as (
      select product_id,
        coalesce(sum(quantity) filter (where expires_at is null or expires_at > now()), 0) as sellable,
        coalesce(sum(quantity) filter (where expires_at <= now()), 0) as expired,
        coalesce(sum(quantity) filter (where (expires_at is null or expires_at > now())
          and created_at < ((v_today - 30)::timestamp at time zone 'Asia/Kolkata')), 0) as older_sellable
      from public.inventory_batches where quantity > 0 group by product_id
    ), inventory_disposals as (
      select b.product_id, sum(d.quantity) as expiry_loss
      from bakery_private.stock_disposals d join public.inventory_batches b on b.id = d.batch_id
      where d.reason = 'expired' and d.created_at >= v_start and d.created_at < v_end group by b.product_id
    ), inventory_period_movements as (
      select m.batch_id,
        sum(m.delta::bigint) as after_open,
        coalesce(sum(m.delta::bigint) filter (where m.created_at >= v_end), 0) as after_close
      from public.inventory_movements m where m.created_at >= v_start group by m.batch_id
    ), inventory_boundaries as (
      select b.product_id,
        sum(case when b.created_at < v_start then b.quantity - coalesce(m.after_open, 0) else 0 end) as opening,
        sum(case when b.created_at < v_end then b.quantity - coalesce(m.after_close, 0) else 0 end) as closing
      from public.inventory_batches b left join inventory_period_movements m on m.batch_id = b.id
      where b.created_at < v_end group by b.product_id
    ), inventory_sales as (
      select m.product_id, sum(-m.delta::bigint) as units
      from selected_sales r join public.inventory_movements m on m.order_id = r.id
      where m.kind = 'sale' and m.delta < 0 group by m.product_id
    ), inventory as (
      select p.id, p.name, p.low_stock, coalesce(s.sellable, 0) as available,
        coalesce(s.expired, 0) as expired, coalesce(d.expiry_loss, 0) as expiry_loss,
        coalesce(d.expiry_loss, 0) * p.cost::bigint as estimated_expiry_loss_paise,
        coalesce(s.older_sellable, 0) > 0 and recent.product_id is null as dead_stock,
        coalesce(s.sellable, 0) <= p.low_stock as low,
        case when boundaries.opening + boundaries.closing > 0
          then round(2 * coalesce(sales.units, 0)::numeric / (boundaries.opening + boundaries.closing), 2) end as turnover
      from public.products p left join stock s on s.product_id = p.id
      left join inventory_disposals d on d.product_id = p.id
      left join inventory_boundaries boundaries on boundaries.product_id = p.id
      left join inventory_sales sales on sales.product_id = p.id
      left join (select distinct product_id from recent_consumption) recent on recent.product_id = p.id
      where p.active or d.product_id is not null
    ), estimates as (
      select p.id, p.name, coalesce(d.days_with_sales, 0) as selling_days, coalesce(s.sellable, 0) as available,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14 then ceil(d.units_28 / 4.0) end as expected_week,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14
          then greatest(ceil(d.units_28 / 4.0) + p.low_stock - coalesce(s.sellable, 0), 0) end as suggested_purchase
      from public.products p cross join shop_demand shop left join demand d on d.product_id = p.id
      left join stock s on s.product_id = p.id
      where p.active and (coalesce(s.sellable, 0) > 0 or d.product_id is not null)
    ), customer_signals as (
      select user_id, max(day) as latest, count(*) as frequency, sum(total) as paid_value
      from recognized where user_id is not null and day >= v_today - 89 group by user_id
    ), segments as (
      select case when latest < v_today - 30 then 'at_risk' when paid_value >= 500000 then 'high_spend'
        when frequency >= 3 then 'repeat' else 'recent' end as segment, count(*) as customers
      from customer_signals group by 1
    ), pairs as (
      select a.product_id as a_id, b.product_id as b_id, count(*) as together
      from selected_sales s join public.order_items a on a.order_id = s.id
      join public.order_items b on b.order_id = s.id and a.product_id < b.product_id
      group by a.product_id, b.product_id having count(*) >= 3
      order by together desc, a_id, b_id limit 15
    ), hours as (
      select extract(hour from created_at at time zone 'Asia/Kolkata')::integer as hour, count(*) as orders
      from selected_sales group by 1
    ), weekdays as (
      select extract(isodow from created_at at time zone 'Asia/Kolkata')::integer as weekday, count(*) as orders
      from selected_sales group by 1
    )
    select jsonb_build_object(
      'enabled', true, 'from', p_from, 'to', p_to, 'previous_from', v_previous, 'previous_to', p_from - 1,
      'summary', to_jsonb(scope) || to_jsonb(scope_refunds) || to_jsonb(selected_costs) || jsonb_build_object(
        'gross_margin', scope.merchandise - selected_costs.cost,
        'net_sales', scope.merchandise + scope.delivery - scope_refunds.refunds,
        'previous_net_sales', prior_period.net_sales,
        'operating_expenses', case when v_expense_ledger then expenses.expense end,
        'operating_result', case when v_expense_ledger and delivery_details.delivered = delivery_details.priced then
          scope.merchandise + scope.delivery - scope_refunds.refunds - selected_costs.cost
            - delivery_details.recorded_costs - expenses.expense end
      ),
      'target', to_jsonb(target) || jsonb_build_object('month', v_target_month),
      'delivery', to_jsonb(delivery_details) || jsonb_build_object('priced_refunds', priced_delivery_refunds.amount,
        'contribution', delivery_details.priced_fees - priced_delivery_refunds.amount - delivery_details.recorded_costs),
      'trend', coalesce((select jsonb_agg(to_jsonb(t) order by t.period) from trends t), '[]'::jsonb),
      'products', coalesce((select jsonb_agg(to_jsonb(p) order by p.merchandise desc, p.product_id) from (
        select s.*, merchandise - cost as margin from product_summary s order by merchandise desc, product_id limit 100
      ) p), '[]'::jsonb),
      'categories', coalesce((select jsonb_agg(to_jsonb(c) order by c.merchandise desc, c.name) from (
        select s.*, merchandise - cost as margin from category_summary s order by merchandise desc, name limit 100
      ) c), '[]'::jsonb),
      'peak_hours', coalesce((select jsonb_agg(to_jsonb(h) order by h.hour) from hours h), '[]'::jsonb),
      'weekdays', coalesce((select jsonb_agg(to_jsonb(w) order by w.weekday) from weekdays w), '[]'::jsonb),
      'inventory', coalesce((select jsonb_agg(to_jsonb(i) order by i.dead_stock desc, i.low desc, i.expired desc, i.name, i.id) from (
        select * from inventory s order by dead_stock desc, low desc, expired desc, name, id limit 100
      ) i), '[]'::jsonb),
      'forecasts', coalesce((select jsonb_agg(to_jsonb(f) order by f.suggested_purchase desc nulls last, f.name, f.id) from (
        select * from estimates s order by suggested_purchase desc nulls last, name, id limit 100
      ) f), '[]'::jsonb),
      'segments', coalesce((select jsonb_agg(to_jsonb(s) order by s.segment) from segments s), '[]'::jsonb),
      'pairs', coalesce((select jsonb_agg(jsonb_build_object('first', a.name, 'second', b.name, 'together', pair.together)
        order by pair.together desc, pair.a_id, pair.b_id)
        from pairs pair join public.products a on a.id = pair.a_id join public.products b on b.id = pair.b_id), '[]'::jsonb)
    ) from scope cross join scope_refunds cross join selected_costs cross join expenses
      cross join prior_period cross join target cross join delivery_details cross join priced_delivery_refunds
  );
end;
$$;

revoke execute on function bakery_private.analytics_expenses(date, date),
  public.set_bakery_analytics_enabled(boolean), public.set_bakery_sales_target(date, bigint),
  public.get_bakery_analytics(date, date, text) from public, anon, authenticated, service_role;
grant execute on function public.set_bakery_analytics_enabled(boolean), public.set_bakery_sales_target(date, bigint),
  public.get_bakery_analytics(date, date, text) to authenticated;

insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001600', 'advanced_counter', '{"-- Offline drafts are provisional and leave sellable stock untouched until this RPC commits.
create table bakery_private.offline_counter_uploads (
  client_id uuid primary key,
  staff_id uuid not null references auth.users,
  payload jsonb not null,
  order_id uuid not null unique references public.orders,
  synced_at timestamptz not null default now()
)","alter table bakery_private.offline_counter_uploads enable row level security","revoke all on bakery_private.offline_counter_uploads from public, anon, authenticated, service_role","create table bakery_private.offline_counter_cancellations (
  client_id uuid primary key,
  staff_id uuid not null references auth.users,
  cancelled_at timestamptz not null default now()
)","alter table bakery_private.offline_counter_cancellations enable row level security","revoke all on bakery_private.offline_counter_cancellations from public, anon, authenticated, service_role","create function public.advanced_pos_status()
returns boolean language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.flag(''advanced_pos'');
end;
$$","create function public.sync_offline_counter(
  p_client_id uuid, p_staff_id uuid, p_items jsonb, p_unit_prices jsonb
)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  staff uuid := bakery_private.require_admin();
  request_key text := ''pos:'' || p_client_id;
  payload jsonb;
  request jsonb;
  accepted bakery_private.offline_counter_uploads;
  validated jsonb;
  placed jsonb;
  existing_order public.orders;
begin
  if staff is distinct from p_staff_id then
    raise exception ''Sign in as the staff member who created this draft.'' using errcode = ''42501'';
  end if;
  if p_client_id is null
    or jsonb_typeof(p_items) is distinct from ''object''
    or jsonb_typeof(p_unit_prices) is distinct from ''object''
    or octet_length(p_items::text) + octet_length(p_unit_prices::text) > 20000
  then
    raise exception ''Invalid offline counter draft.'' using errcode = ''22023'';
  end if;
  if not exists (select 1 from jsonb_each(p_items))
      or (select count(*) from jsonb_each(p_items)) > 50
      or exists (
        select 1 from jsonb_each(p_items) i
        full join jsonb_each(p_unit_prices) p using (key)
        where i.value is null or p.value is null
          or i.key !~ ''^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$''
          or jsonb_typeof(i.value) <> ''number'' or i.value::text !~ ''^[1-9][0-9]?$''
          or jsonb_typeof(p.value) <> ''number'' or p.value::text !~ ''^[1-9][0-9]{0,8}$''
      )
  then
    raise exception ''Each offline counter item needs a quantity and a positive unit price.'' using errcode = ''22023'';
  end if;

  payload := jsonb_build_object(''items'', p_items, ''unit_prices'', p_unit_prices);
  -- Serialize the same client ID even if another staff session tries to reuse it.
  perform pg_advisory_xact_lock(hashtextextended(''offline-counter:'' || p_client_id, 0));
  select * into accepted from bakery_private.offline_counter_uploads where client_id = p_client_id;
  if found then
    if accepted.staff_id is distinct from staff then
      raise exception ''This counter draft belongs to another staff member.'' using errcode = ''42501'';
    end if;
    if accepted.payload is distinct from payload then
      raise exception ''This counter draft has already been submitted with different items.'' using errcode = ''PT409'';
    end if;
    select * into strict existing_order from public.orders where id = accepted.order_id;
    return bakery_private.order_data(existing_order, true);
  end if;

  if exists (select 1 from bakery_private.offline_counter_cancellations where client_id = p_client_id) then
    raise exception ''This offline counter draft was cancelled.'' using errcode = ''PT409'';
  end if;

  if not bakery_private.flag(''advanced_pos'') then
    raise exception ''Advanced counter billing is disabled for this store.'' using errcode = ''42501'';
  end if;

  -- Match the placement lock order before stock checks. A legacy caller still
  -- using place_order cannot share this request ID unnoticed.
  perform pg_advisory_xact_lock(hashtextextended(staff::text || '':'' || request_key, 0));
  if exists (select 1 from public.orders where created_by = staff and request_id = request_key) then
    raise exception ''This counter draft request ID already exists.'' using errcode = ''PT409'';
  end if;

  request := jsonb_build_object(''request_id'', request_key, ''fulfillment'', ''counter'',
    ''payment'', ''cash'', ''items'', p_items);
  validated := bakery_private.validate_growth_order(request, true, staff);
  if exists (
    select 1 from jsonb_array_elements(validated -> ''lines'') as line(item)
    where (item -> ''unit_price'') is distinct from (p_unit_prices -> (item ->> ''product_id''))
  ) then
    raise exception ''The price changed after this draft was held. Review the current price before collecting cash.''
      using errcode = ''PT409'';
  end if;

  -- The same transaction holds the product and component locks through the
  -- existing placement path, which deducts batches and writes the cash ledger.
  placed := bakery_private.place_growth_order(request, staff, false);
  insert into bakery_private.offline_counter_uploads (client_id, staff_id, payload, order_id)
    values (p_client_id, staff, payload, (placed ->> ''id'')::uuid);
  return placed;
end;
$$","revoke all on function public.advanced_pos_status(), public.sync_offline_counter(uuid,uuid,jsonb,jsonb)
  from public, anon, authenticated, service_role","grant execute on function public.advanced_pos_status(), public.sync_offline_counter(uuid,uuid,jsonb,jsonb)
  to authenticated","create function public.cancel_offline_counter(p_client_id uuid, p_staff_id uuid)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  staff uuid := bakery_private.require_admin();
  existing_staff uuid;
begin
  if staff is distinct from p_staff_id then
    raise exception ''Sign in as the staff member who created this draft.'' using errcode = ''42501'';
  end if;
  if p_client_id is null then
    raise exception ''Invalid offline counter draft.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''offline-counter:'' || p_client_id, 0));
  if exists (select 1 from bakery_private.offline_counter_uploads where client_id = p_client_id) then
    raise exception ''This sale was recorded. Retry sync to retrieve its receipt.'' using errcode = ''PT409'';
  end if;
  select staff_id into existing_staff from bakery_private.offline_counter_cancellations
    where client_id = p_client_id;
  if found then
    if existing_staff is distinct from staff then
      raise exception ''This counter draft belongs to another staff member.'' using errcode = ''42501'';
    end if;
    return;
  end if;
  if not bakery_private.flag(''advanced_pos'') then
    raise exception ''Advanced counter billing is disabled for this store.'' using errcode = ''42501'';
  end if;
  insert into bakery_private.offline_counter_cancellations (client_id, staff_id)
    values (p_client_id, staff);
end;
$$","revoke all on function public.cancel_offline_counter(uuid,uuid) from public, anon, authenticated, service_role","grant execute on function public.cancel_offline_counter(uuid,uuid) to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001610', 'counter_returns', '{"-- Full manual counter refunds reuse the single existing refund ledger entry.
-- The credit note adds the return context. Returned food is not restocked.
create table bakery_private.counter_credit_notes (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references public.orders,
  refund_id uuid not null unique references public.refunds,
  staff_id uuid not null references auth.users,
  reason text not null check (length(trim(reason)) between 1 and 200),
  created_at timestamptz not null default now()
)","alter table bakery_private.counter_credit_notes enable row level security","revoke all on bakery_private.counter_credit_notes from public, anon, authenticated, service_role","create function public.get_counter_credit_note(p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return (
    select jsonb_build_object(''id'', n.id, ''order_id'', n.order_id,
      ''reason'', n.reason, ''amount'', r.amount, ''created_at'', n.created_at,
      ''method'', p.method)
    from bakery_private.counter_credit_notes n
    join public.refunds r on r.id = n.refund_id
    join public.payments p on p.id = r.payment_id
    where n.order_id = p_order_id
  );
end;
$$","create function public.record_counter_return(p_order_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  staff uuid := bakery_private.require_admin();
  sale public.orders;
  payment public.payments;
  refund public.refunds;
  reason text := trim(coalesce(p_reason, ''''));
  note bakery_private.counter_credit_notes;
begin
  if length(reason) not between 1 and 200 then
    raise exception ''Enter a return reason of up to 200 characters.'' using errcode = ''22023'';
  end if;
  select * into sale from public.orders where id = p_order_id for update;
  if not found or sale.fulfillment <> ''counter'' then
    raise exception ''Only a counter sale can be returned here.'' using errcode = ''22023'';
  end if;

  select * into note from bakery_private.counter_credit_notes where order_id = p_order_id;
  if found then
    if note.reason <> reason then
      raise exception ''The credit note already records a different return reason.'' using errcode = ''PT409'';
    end if;
    return public.get_counter_credit_note(p_order_id);
  end if;
  if not bakery_private.flag(''advanced_pos'') then
    raise exception ''Advanced counter billing is disabled for this store.'' using errcode = ''42501'';
  end if;

  select * into strict payment from public.payments where order_id = p_order_id for update;
  if not sale.paid or sale.status <> ''delivered'' or payment.provider <> ''manual''
      or payment.status <> ''paid'' then
    raise exception ''Only a completed, paid counter sale can be returned here.'' using errcode = ''22023'';
  end if;
  perform public.update_order(p_order_id, ''refunded'');
  select * into strict refund from public.refunds where payment_id = payment.id;
  insert into bakery_private.counter_credit_notes (order_id, refund_id, staff_id, reason)
    values (p_order_id, refund.id, staff, reason);
  return public.get_counter_credit_note(p_order_id);
end;
$$","revoke all on function public.record_counter_return(uuid,text), public.get_counter_credit_note(uuid)
  from public, anon, authenticated, service_role","grant execute on function public.record_counter_return(uuid,text), public.get_counter_credit_note(uuid)
  to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001700', 'shop_partial_receiving', '{"create table bakery_private.shop_purchase_receipts (
  purchase_id uuid primary key references public.inventory_purchases,
  purchase_order_id uuid not null references bakery_private.shop_purchase_orders,
  request_id uuid not null unique,
  receipt_payload jsonb not null
)","create table bakery_private.shop_purchase_receipt_lines (
  purchase_id uuid not null references bakery_private.shop_purchase_receipts,
  invoice_line integer not null,
  order_line integer not null check (order_line between 1 and 100),
  quantity integer not null check (quantity between 1 and 100000),
  primary key (purchase_id, invoice_line),
  foreign key (purchase_id, invoice_line) references public.inventory_purchase_items
)","create index shop_purchase_receipts_order_idx
  on bakery_private.shop_purchase_receipts (purchase_order_id)","alter table bakery_private.shop_purchase_receipts enable row level security","alter table bakery_private.shop_purchase_receipt_lines enable row level security","revoke all on bakery_private.shop_purchase_receipts, bakery_private.shop_purchase_receipt_lines
  from public, anon, authenticated, service_role","-- Preserve the established invoice transaction for both invoice entry points.
alter function public.receive_shop_purchase(jsonb) set schema bakery_private","alter function bakery_private.receive_shop_purchase(jsonb) rename to receive_shop_purchase_internal","revoke execute on function bakery_private.receive_shop_purchase_internal(jsonb)
  from public, anon, authenticated, service_role","create function public.receive_shop_purchase(p_request jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if p_request ? ''purchase_order_id'' then
    raise exception ''Receive linked invoices through the purchase order.'' using errcode = ''22023'';
  end if;
  return bakery_private.receive_shop_purchase_internal(p_request);
end;
$$","create or replace function public.receive_shop_purchase_order(p_id uuid, p_receipt jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_order bakery_private.shop_purchase_orders;
  v_request jsonb;
  v_expiries jsonb := p_receipt -> ''expiries'';
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_receipt) is distinct from ''object'' or octet_length(p_receipt::text) > 10000
      or jsonb_typeof(v_expiries) is distinct from ''array'' then
    raise exception ''Enter the invoice and batch expiry dates.'' using errcode = ''22023'';
  end if;

  select * into v_order from bakery_private.shop_purchase_orders where id = p_id for update;
  if not found or v_order.status = ''cancelled'' then
    raise exception ''The purchase order is unavailable for receiving.'' using errcode = ''22023'';
  end if;
  if exists (select 1 from bakery_private.shop_purchase_receipts where purchase_order_id = p_id) then
    raise exception ''Use the latest staff app to receive a remaining shipment.'' using errcode = ''22023'';
  end if;
  if jsonb_array_length(v_expiries) <> jsonb_array_length(v_order.lines)
      or exists (
        select 1 from jsonb_array_elements(v_expiries) expiry
        where jsonb_typeof(expiry) not in (''null'', ''string'')
      ) then
    raise exception ''Provide an expiry date or no expiry for each line.'' using errcode = ''22023'';
  end if;

  select jsonb_build_object(
    ''request_id'', v_order.id, ''purchase_order_id'', v_order.id, ''supplier_id'', v_order.supplier_id,
    ''invoice_number'', trim(coalesce(p_receipt ->> ''invoice_number'', '''')),
    ''purchased_on'', (p_receipt ->> ''purchased_on'')::date,
    ''lines'', jsonb_agg(line || jsonb_build_object(''expires_on'', (v_expiries ->> ((line_number - 1)::int))::date)
      order by line_number)
  ) into v_request
  from jsonb_array_elements(v_order.lines) with ordinality input(line, line_number);

  v_id := bakery_private.receive_shop_purchase_internal(v_request);
  if v_order.status = ''ordered'' then
    update bakery_private.shop_purchase_orders set status = ''received'', receipt_id = v_id where id = p_id;
    perform bakery_private.audit(''purchase_order.received'', p_id, jsonb_build_object(''receipt_id'', v_id));
  end if;
  return v_id;
end;
$$","create function bakery_private.purchase_order_received_lines(p_order_id uuid)
returns table (order_line integer, quantity bigint)
language sql stable set search_path = '''' as $$
  select l.order_line, sum(l.quantity)
  from bakery_private.shop_purchase_receipts r
  join bakery_private.shop_purchase_receipt_lines l on l.purchase_id = r.purchase_id
  where r.purchase_order_id = p_order_id group by l.order_line;
$$","create function public.receive_shop_purchase_shipment(p_id uuid, p_receipt jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_order bakery_private.shop_purchase_orders;
  v_existing bakery_private.shop_purchase_receipts;
  v_request_id uuid := (p_receipt ->> ''request_id'')::uuid;
  v_lines jsonb := p_receipt -> ''lines'';
  v_invoice_lines jsonb;
  v_id uuid;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_receipt) is distinct from ''object'' or octet_length(p_receipt::text) > 50000
      or v_request_id is null or jsonb_typeof(v_lines) is distinct from ''array'' then
    raise exception ''Enter a valid shipment invoice.'' using errcode = ''22023'';
  end if;
  if jsonb_array_length(v_lines) not between 1 and 100 then
    raise exception ''Enter 1 to 100 shipment lines.'' using errcode = ''22023'';
  end if;

  select * into v_order from bakery_private.shop_purchase_orders where id = p_id for update;
  if not found then
    raise exception ''The purchase order is unavailable.'' using errcode = ''22023'';
  end if;
  select * into v_existing from bakery_private.shop_purchase_receipts where request_id = v_request_id;
  if found then
    if (v_existing.purchase_order_id, v_existing.receipt_payload) is distinct from (p_id, p_receipt) then
      raise exception ''Shipment retry does not match the saved invoice.'' using errcode = ''22023'';
    end if;
    return v_existing.purchase_id;
  end if;
  if v_order.status <> ''ordered'' then
    raise exception ''Only orders awaiting stock can receive a shipment.'' using errcode = ''22023'';
  end if;

  if exists (
    select 1 from jsonb_to_recordset(v_lines) as incoming(line_number integer, quantity integer)
    where incoming.line_number is null or incoming.line_number not between 1 and jsonb_array_length(v_order.lines)
      or incoming.quantity is null or incoming.quantity not between 1 and 100000
  ) then
    raise exception ''Enter a positive quantity for a valid purchase order line.'' using errcode = ''22023'';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(v_lines) as incoming(line_number integer, quantity integer)
    left join bakery_private.purchase_order_received_lines(p_id) received
      on received.order_line = incoming.line_number
    group by incoming.line_number, received.quantity
    having sum(incoming.quantity) + coalesce(received.quantity, 0)
      > (v_order.lines -> (incoming.line_number - 1) ->> ''quantity'')::integer
  ) then
    raise exception ''Shipment exceeds the remaining order quantity. Refresh and review the invoice.'' using errcode = ''22023'';
  end if;

  select jsonb_agg(jsonb_build_object(
    ''product_id'', v_order.lines -> (((line ->> ''line_number'')::int) - 1) -> ''product_id'',
    ''quantity'', line -> ''quantity'', ''unit_cost'', line -> ''unit_cost'', ''expires_on'', line -> ''expires_on''
  ) order by invoice_line) into v_invoice_lines
  from jsonb_array_elements(v_lines) with ordinality incoming(line, invoice_line);

  v_id := bakery_private.receive_shop_purchase_internal(jsonb_build_object(
    ''request_id'', v_request_id, ''purchase_order_id'', p_id, ''supplier_id'', v_order.supplier_id,
    ''invoice_number'', p_receipt ->> ''invoice_number'', ''purchased_on'', p_receipt ->> ''purchased_on'',
    ''lines'', v_invoice_lines
  ));
  insert into bakery_private.shop_purchase_receipts (purchase_id, purchase_order_id, request_id, receipt_payload)
  values (v_id, p_id, v_request_id, p_receipt);
  insert into bakery_private.shop_purchase_receipt_lines (purchase_id, invoice_line, order_line, quantity)
  select v_id, invoice_line, (line ->> ''line_number'')::int, (line ->> ''quantity'')::int
  from jsonb_array_elements(v_lines) with ordinality incoming(line, invoice_line);

  if not exists (
    select 1
    from jsonb_array_elements(v_order.lines) with ordinality ordered(line, line_number)
    left join bakery_private.purchase_order_received_lines(p_id) received on received.order_line = line_number
    where coalesce(received.quantity, 0) < (line ->> ''quantity'')::integer
  ) then
    update bakery_private.shop_purchase_orders set status = ''received'', receipt_id = v_id where id = p_id;
  end if;
  perform bakery_private.audit(''purchase_order.shipment_received'', p_id, jsonb_build_object(''receipt_id'', v_id));
  return v_id;
end;
$$","create or replace function public.list_shop_purchase_orders()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      ''id'', po.id, ''supplier'', s.name, ''status'', po.status,
      ''created_at'', po.created_at, ''receipt_id'', po.receipt_id,
      ''receipt_count'', (select count(*) from bakery_private.shop_purchase_receipts where purchase_order_id = po.id),
      ''lines'', (
        select jsonb_agg(line || jsonb_build_object(
          ''product'', coalesce(p.name, ''Unavailable product''), ''line_number'', line_number,
          ''received_quantity'', case when po.status = ''received'' then (line ->> ''quantity'')::int
            else coalesce(received.quantity, 0) end,
          ''remaining_quantity'', case when po.status <> ''ordered'' then 0
            else (line ->> ''quantity'')::int - coalesce(received.quantity, 0) end
        ) order by line_number)
        from jsonb_array_elements(po.lines) with ordinality input(line, line_number)
        left join public.products p on p.id = (line ->> ''product_id'')::uuid
        left join bakery_private.purchase_order_received_lines(po.id) received on received.order_line = line_number
      )
    ) order by (po.status <> ''ordered''), po.created_at desc, po.id desc)
    from (
      select * from bakery_private.shop_purchase_orders
      order by (status <> ''ordered''), created_at desc, id desc limit 100
    ) po
    join public.suppliers s on s.id = po.supplier_id
  ), ''[]''::jsonb);
end;
$$","revoke execute on function bakery_private.purchase_order_received_lines(uuid),
  public.receive_shop_purchase(jsonb), public.receive_shop_purchase_shipment(uuid, jsonb)
  from public, anon, authenticated, service_role","grant execute on function public.receive_shop_purchase(jsonb), public.receive_shop_purchase_shipment(uuid, jsonb)
  to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001710', 'shop_financial_ledgers', '{"create table bakery_private.shop_supplier_payment_entries (
  id uuid primary key,
  purchase_id uuid not null references public.inventory_purchases,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000000),
  reference text not null check (length(reference) between 1 and 120),
  reverses_id uuid unique references bakery_private.shop_supplier_payment_entries,
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((amount < 0) = (reverses_id is not null))
)","create index shop_supplier_payment_purchase_idx on bakery_private.shop_supplier_payment_entries(purchase_id)","create table bakery_private.shop_credit_accounts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users on delete set null,
  credit_limit bigint not null check (credit_limit between 0 and 1000000000),
  approved_by uuid references auth.users on delete set null,
  approved_at timestamptz not null default now()
)","create table bakery_private.shop_credit_entries (
  id uuid primary key,
  account_id uuid not null references bakery_private.shop_credit_accounts,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000),
  reference text not null check (length(reference) between 1 and 120),
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
)","create unique index shop_credit_reference_idx on bakery_private.shop_credit_entries(account_id, lower(reference))","create index shop_credit_entries_day_idx on bakery_private.shop_credit_entries(occurred_on)","create table bakery_private.shop_expense_entries (
  id uuid primary key,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000),
  category text not null check (category in (''rent'', ''utilities'', ''payroll'', ''supplies'', ''other'')),
  reference text not null check (length(reference) between 1 and 120),
  reverses_id uuid unique references bakery_private.shop_expense_entries,
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((amount < 0) = (reverses_id is not null))
)","create index shop_expense_entries_day_idx on bakery_private.shop_expense_entries(occurred_on)","alter table bakery_private.shop_supplier_payment_entries enable row level security","alter table bakery_private.shop_credit_accounts enable row level security","alter table bakery_private.shop_credit_entries enable row level security","alter table bakery_private.shop_expense_entries enable row level security","revoke all on bakery_private.shop_supplier_payment_entries, bakery_private.shop_credit_accounts,
  bakery_private.shop_credit_entries, bakery_private.shop_expense_entries from public, anon, authenticated, service_role","create function bakery_private.validate_shop_ledger_entry(p_id uuid, p_day date, p_reference text)
returns void language plpgsql set search_path = '''' as $$
begin
  if p_id is null or p_day is null or not isfinite(p_day) or p_day < date ''2000-01-01''
      or p_day > (now() at time zone ''Asia/Kolkata'')::date
      or length(trim(coalesce(p_reference, ''''))) not between 1 and 120 then
    raise exception ''Enter a valid transaction date and reference.'' using errcode = ''22023'';
  end if;
end;
$$","create function public.record_shop_supplier_payment(
  p_id uuid, p_purchase_id uuid, p_day date, p_amount bigint, p_reference text, p_reverses uuid default null
)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''''));
  v_invoice public.inventory_purchases;
  v_existing bakery_private.shop_supplier_payment_entries;
  v_original bakery_private.shop_supplier_payment_entries;
  v_paid bigint;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between 1 and 1000000000000 then
    raise exception ''Enter a positive payment amount.'' using errcode = ''22023'';
  end if;
  select * into v_invoice from public.inventory_purchases where id = p_purchase_id for update;
  if not found or p_day < v_invoice.purchased_on then
    raise exception ''Choose an invoice and a date on or after purchase.'' using errcode = ''22023'';
  end if;
  select * into v_existing from bakery_private.shop_supplier_payment_entries where id = p_id;
  if found then
    if (v_existing.purchase_id, v_existing.occurred_on, abs(v_existing.amount), v_existing.reference, v_existing.reverses_id)
        is distinct from (p_purchase_id, p_day, p_amount, v_reference, p_reverses) then
      raise exception ''Supplier payment retry does not match the ledger.'' using errcode = ''22023'';
    end if;
    return p_id;
  end if;
  if p_reverses is not null then
    select * into v_original from bakery_private.shop_supplier_payment_entries
    where id = p_reverses and purchase_id = p_purchase_id and amount > 0;
    if not found or p_amount <> v_original.amount or p_day < v_original.occurred_on then
      raise exception ''Give the full original payment amount and a valid reversal date.'' using errcode = ''22023'';
    end if;
  else
    select coalesce(sum(amount), 0) into v_paid
    from bakery_private.shop_supplier_payment_entries where purchase_id = p_purchase_id;
    if p_amount > v_invoice.total - v_paid then
      raise exception ''Payment exceeds the balance of the supplier invoice.'' using errcode = ''22023'';
    end if;
  end if;
  insert into bakery_private.shop_supplier_payment_entries
    (id, purchase_id, occurred_on, amount, reference, reverses_id, recorded_by)
  values (p_id, p_purchase_id, p_day, case when p_reverses is null then p_amount else -p_amount end,
    v_reference, p_reverses, v_actor);
  perform bakery_private.audit(''supplier.payment_recorded'', p_id, jsonb_build_object(''purchase_id'', p_purchase_id));
  return p_id;
end;
$$","create function public.approve_shop_credit(p_email text, p_limit bigint)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_user uuid;
  v_account uuid;
  v_balance bigint;
begin
  if p_limit is null or p_limit not between 0 and 1000000000
      or length(trim(coalesce(p_email, ''''))) not between 3 and 254 then
    raise exception ''Enter a customer email and valid credit limit.'' using errcode = ''22023'';
  end if;
  select u.id into v_user
  from auth.users u join public.customers c on c.user_id = u.id
  where lower(u.email) = lower(trim(p_email));
  if v_user is null or exists (select 1 from public.roles where user_id = v_user and role = ''admin'') then
    raise exception ''Use an existing customer account.'' using errcode = ''22023'';
  end if;
  insert into bakery_private.shop_credit_accounts(user_id, credit_limit, approved_by)
  values (v_user, 0, v_actor) on conflict (user_id) do nothing;
  select id into v_account from bakery_private.shop_credit_accounts where user_id = v_user for update;
  select coalesce(sum(amount), 0) into v_balance from bakery_private.shop_credit_entries where account_id = v_account;
  if p_limit <> 0 and p_limit < v_balance then
    raise exception ''The new credit limit is below the outstanding balance. Use zero to pause new charges.'' using errcode = ''22023'';
  end if;
  update bakery_private.shop_credit_accounts set credit_limit = p_limit, approved_by = v_actor, approved_at = now()
  where id = v_account;
  perform bakery_private.audit(''credit.limit_approved'', v_account, jsonb_build_object(''credit_limit'',p_limit));
  return v_account;
end;
$$","create function public.record_shop_credit_entry(
  p_id uuid, p_account_id uuid, p_day date, p_amount bigint, p_reference text
)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''''));
  v_account bakery_private.shop_credit_accounts;
  v_existing bakery_private.shop_credit_entries;
  v_balance bigint;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between -1000000000 and 1000000000 or p_amount = 0 then
    raise exception ''Enter a valid Udhar transaction amount.'' using errcode = ''22023'';
  end if;
  select * into v_account from bakery_private.shop_credit_accounts where id = p_account_id for update;
  if not found then raise exception ''Choose an approved account.'' using errcode = ''22023''; end if;
  select * into v_existing from bakery_private.shop_credit_entries where id = p_id;
  if found then
    if (v_existing.account_id, v_existing.occurred_on, v_existing.amount, v_existing.reference)
        is distinct from (p_account_id, p_day, p_amount, v_reference) then
      raise exception ''Udhar retry does not match the saved transaction.'' using errcode = ''22023'';
    end if;
    return p_id;
  end if;
  select coalesce(sum(amount), 0) into v_balance
  from bakery_private.shop_credit_entries where account_id = p_account_id;
  if (p_amount > 0 and (v_account.user_id is null or v_account.credit_limit = 0 or
      v_balance + p_amount > v_account.credit_limit)) or v_balance + p_amount < 0 then
    raise exception ''Transaction exceeds approved credit or the outstanding balance.'' using errcode = ''22023'';
  end if;
  insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
  values (p_id, p_account_id, p_day, p_amount, v_reference, v_actor);
  perform bakery_private.audit(''credit.entry_recorded'', p_id, jsonb_build_object(''account_id'', p_account_id));
  return p_id;
end;
$$","create function public.record_shop_expense(
  p_id uuid, p_day date, p_category text, p_amount bigint, p_reference text, p_reverses uuid default null
)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''''));
  v_existing bakery_private.shop_expense_entries;
  v_original bakery_private.shop_expense_entries;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between 1 and 1000000000 or p_category is null
      or p_category not in (''rent'', ''utilities'', ''payroll'', ''supplies'', ''other'') then
    raise exception ''Enter a valid expense amount and category.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery:shop-expense:'' || p_id, 0));
  select * into v_existing from bakery_private.shop_expense_entries where id = p_id;
  if found then
    if (v_existing.occurred_on, v_existing.category, abs(v_existing.amount), v_existing.reference, v_existing.reverses_id)
        is distinct from (p_day, p_category, p_amount, v_reference, p_reverses) then
      raise exception ''Expense retry does not match the saved entry.'' using errcode = ''22023'';
    end if;
    return p_id;
  end if;
  if p_reverses is not null then
    select * into v_original from bakery_private.shop_expense_entries
    where id = p_reverses and category = p_category and amount = p_amount;
    if not found or p_day < v_original.occurred_on then
      raise exception ''Reverse a matching expense on or after its recorded date.'' using errcode = ''22023'';
    end if;
  end if;
  insert into bakery_private.shop_expense_entries(id, occurred_on, amount, category, reference, reverses_id, recorded_by)
  values (p_id, p_day, case when p_reverses is null then p_amount else -p_amount end,
    p_category, v_reference, p_reverses, v_actor);
  perform bakery_private.audit(''expense.entry_recorded'', p_id);
  return p_id;
end;
$$","create function public.shop_financial_snapshot()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    ''payables'', coalesce((
      select jsonb_agg(to_jsonb(invoice) order by invoice.purchased_on desc, invoice.id)
      from (
        select p.id, s.name as supplier, p.invoice_number, p.purchased_on, p.total,
          balance.paid, p.total - balance.paid as due
        from public.inventory_purchases p
        join public.suppliers s on s.id = p.supplier_id
        cross join lateral (
          select coalesce(sum(amount), 0) as paid from bakery_private.shop_supplier_payment_entries where purchase_id = p.id
        ) balance
        order by (p.total = balance.paid), p.purchased_on desc, p.created_at desc, p.id limit 100
      ) invoice
    ), ''[]''::jsonb),
    ''supplier_payments'', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.created_at desc, p.id)
      from (select e.id, e.purchase_id, e.occurred_on, e.amount, e.reference, e.created_at, i.invoice_number,
                   exists (select 1 from bakery_private.shop_supplier_payment_entries where reverses_id = e.id) as reversed
            from bakery_private.shop_supplier_payment_entries e join public.inventory_purchases i on i.id = e.purchase_id
            order by e.created_at desc, e.id limit 100) p
    ), ''[]''::jsonb),
    ''credit_accounts'', coalesce((
      select jsonb_agg(to_jsonb(a) order by a.approved_at desc, a.id)
      from (
        select c.id, coalesce(nullif(p.name, ''''), u.email, ''Removed customer'') as customer,
          c.credit_limit, c.user_id is not null as active, c.approved_at,
          (select coalesce(sum(amount), 0) from bakery_private.shop_credit_entries where account_id = c.id) as balance
        from bakery_private.shop_credit_accounts c left join public.profiles p on p.id = c.user_id
        left join auth.users u on u.id = c.user_id
        order by c.approved_at desc, c.id limit 100
      ) a
    ), ''[]''::jsonb),
    ''credit_entries'', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.created_at desc, c.id)
      from (
        select e.id, e.account_id, e.occurred_on, e.amount, e.reference, e.created_at,
          coalesce(nullif(p.name, ''''), u.email, ''Removed customer'') as customer
        from bakery_private.shop_credit_entries e join bakery_private.shop_credit_accounts a on a.id = e.account_id
        left join public.profiles p on p.id = a.user_id left join auth.users u on u.id = a.user_id
        order by e.created_at desc, e.id limit 100
      ) c
    ), ''[]''::jsonb),
    ''expenses'', coalesce((
      select jsonb_agg(to_jsonb(e) order by e.created_at desc, e.id)
      from (select x.id, x.occurred_on, x.amount, x.category, x.reference, x.created_at,
              exists (select 1 from bakery_private.shop_expense_entries where reverses_id = x.id) as reversed
            from bakery_private.shop_expense_entries x order by created_at desc, id limit 100) e
    ), ''[]''::jsonb)
  );
end;
$$","revoke execute on function bakery_private.validate_shop_ledger_entry(uuid,date,text),
  public.record_shop_supplier_payment(uuid,uuid,date,bigint,text,uuid),
  public.approve_shop_credit(text,bigint), public.record_shop_credit_entry(uuid,uuid,date,bigint,text),
  public.record_shop_expense(uuid,date,text,bigint,text,uuid), public.shop_financial_snapshot()
  from public, anon, authenticated, service_role","grant execute on function public.record_shop_supplier_payment(uuid,uuid,date,bigint,text,uuid),
  public.approve_shop_credit(text,bigint), public.record_shop_credit_entry(uuid,uuid,date,bigint,text),
  public.record_shop_expense(uuid,date,text,bigint,text,uuid), public.shop_financial_snapshot()
  to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001720', 'shop_physical_counts', '{"create table bakery_private.shop_stock_counts (
  id uuid primary key,
  batch_id uuid not null references public.inventory_batches,
  expected integer not null check (expected >= 0),
  counted integer not null check (counted between 0 and 1000000),
  movement_id bigint,
  note text not null check (length(note) between 1 and 150),
  submitted_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
)","create index shop_stock_counts_batch_idx on bakery_private.shop_stock_counts(batch_id, created_at desc)","create table bakery_private.shop_stock_count_reviews (
  count_id uuid primary key references bakery_private.shop_stock_counts,
  decision text not null check (decision in (''approved'', ''rejected'')),
  reviewed_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
)","alter table bakery_private.shop_stock_counts enable row level security","alter table bakery_private.shop_stock_count_reviews enable row level security","revoke all on bakery_private.shop_stock_counts, bakery_private.shop_stock_count_reviews
  from public, anon, authenticated, service_role","create function public.submit_shop_stock_count(
  p_id uuid, p_batch_id uuid, p_expected integer, p_counted integer, p_note text
)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_existing bakery_private.shop_stock_counts;
  v_quantity integer;
  v_movement bigint;
  v_note text := trim(coalesce(p_note, ''''));
begin
  if p_id is null or p_batch_id is null or p_expected is null or p_expected < 0
      or p_counted is null or p_counted not between 0 and 1000000 or length(v_note) not between 1 and 150 then
    raise exception ''Enter the physical count and a note.'' using errcode = ''22023'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery:stock-count:'' || p_id, 0));
  select * into v_existing from bakery_private.shop_stock_counts where id = p_id;
  if found then
    if (v_existing.batch_id, v_existing.expected, v_existing.counted, v_existing.note, v_existing.submitted_by)
        is distinct from (p_batch_id, p_expected, p_counted, v_note, v_actor) then
      raise exception ''Stock count retry does not match the saved count.'' using errcode = ''22023'';
    end if;
    return p_id;
  end if;
  perform p.id from public.products p join public.inventory_batches b on p.id = b.product_id
  where b.id = p_batch_id for update of p;
  select quantity into v_quantity from public.inventory_batches where id = p_batch_id for update;
  if not found or v_quantity <> p_expected then
    raise exception ''Stock changed since this batch was opened. Refresh and count again.'' using errcode = ''22023'';
  end if;
  select max(id) into v_movement from public.inventory_movements where batch_id = p_batch_id;
  insert into bakery_private.shop_stock_counts(id, batch_id, expected, counted, movement_id, note, submitted_by)
  values (p_id, p_batch_id, p_expected, p_counted, v_movement, v_note, v_actor);
  perform bakery_private.audit(''inventory.count_submitted'', p_id, jsonb_build_object(''batch_id'', p_batch_id));
  return p_id;
end;
$$","create function public.review_shop_stock_count(p_id uuid, p_decision text)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_count bakery_private.shop_stock_counts;
  v_review bakery_private.shop_stock_count_reviews;
  v_batch public.inventory_batches;
  v_movement bigint;
begin
  if p_decision is null or p_decision not in (''approved'', ''rejected'') then
    raise exception ''Select approval or rejection.'' using errcode = ''22023'';
  end if;
  select * into v_count from bakery_private.shop_stock_counts where id = p_id for update;
  if not found then raise exception ''The stock count is unavailable.'' using errcode = ''22023''; end if;
  select * into v_review from bakery_private.shop_stock_count_reviews where count_id = p_id;
  if found then
    if v_review.decision = p_decision and v_review.reviewed_by = v_actor then return; end if;
    raise exception ''This stock count already has a final decision.'' using errcode = ''22023'';
  end if;
  if p_decision = ''approved'' then
    if v_count.submitted_by is null or v_count.submitted_by = v_actor then
      raise exception ''Ask a different staff account to approve this count.'' using errcode = ''42501'';
    end if;
    -- Match checkout''s product-before-batch lock order and reject a stale physical snapshot.
    perform p.id from public.products p join public.inventory_batches b on b.product_id = p.id
    where b.id = v_count.batch_id for update of p;
    select * into v_batch from public.inventory_batches where id = v_count.batch_id for update;
    select max(id) into v_movement from public.inventory_movements where batch_id = v_count.batch_id;
    if v_batch.quantity is distinct from v_count.expected
        or v_movement is distinct from v_count.movement_id then
      raise exception ''Stock moved after this count. Reject it and submit a fresh count.'' using errcode = ''22023'';
    end if;
    if v_count.counted <> v_count.expected then
      update public.inventory_batches set quantity = v_count.counted where id = v_batch.id;
      insert into public.inventory_movements(batch_id, product_id, actor_id, delta, kind, reason)
      values (v_batch.id, v_batch.product_id, v_actor, v_count.counted - v_count.expected, ''adjustment'',
        ''Approved physical count · '' || v_count.note);
    end if;
  end if;
  insert into bakery_private.shop_stock_count_reviews(count_id, decision, reviewed_by)
  values (p_id, p_decision, v_actor);
  perform bakery_private.audit(''inventory.count_reviewed'', p_id, jsonb_build_object(''decision'', p_decision));
end;
$$","create function public.list_shop_stock_counts(p_product_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by (x.decision <> ''pending''), x.created_at desc, x.id)
    from (
      select c.id, c.batch_id, c.expected, c.counted, c.note, c.created_at,
        c.submitted_by = auth.uid() as submitted_by_me, coalesce(r.decision, ''pending'') as decision,
        r.created_at as reviewed_at
      from bakery_private.shop_stock_counts c join public.inventory_batches b on b.id = c.batch_id
      left join bakery_private.shop_stock_count_reviews r on r.count_id = c.id
      where b.product_id = p_product_id
      order by (r.decision is not null), c.created_at desc, c.id limit 100
    ) x
  ), ''[]''::jsonb);
end;
$$","create function public.get_shop_stock_valuation()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return (
    with values_by_product as (
      select p.id, p.name as product, p.active, p.low_stock,
        coalesce(sum(b.quantity) filter (where b.expires_at is null or b.expires_at > now()), 0) as available,
        coalesce(sum(b.quantity::bigint * coalesce(receipt.unit_cost, p.cost)), 0) as total_value,
        coalesce(sum(b.quantity::bigint * coalesce(receipt.unit_cost, p.cost))
          filter (where b.expires_at <= now()), 0) as expired_value,
        coalesce(sum(b.quantity) filter (where receipt.batch_id is null), 0) as estimated_units
      from public.products p left join public.inventory_batches b on b.product_id = p.id and b.quantity > 0
      left join public.inventory_purchase_items receipt on receipt.batch_id = b.id
      group by p.id
    ), recommendations as (
      select *, greatest(low_stock::bigint + 1 - available, 0) as suggested_units
      from values_by_product where active and available <= low_stock
    )
    select jsonb_build_object(
      ''total_value'', coalesce(sum(total_value),0), ''expired_value'', coalesce(sum(expired_value),0),
      ''estimated_units'', coalesce(sum(estimated_units),0),
      ''recommendations'', coalesce((
        select jsonb_agg(to_jsonb(row) order by row.available, row.product, row.id)
        from (select id, product, available, low_stock, suggested_units from recommendations
              order by available, product, id limit 100) row
      ), ''[]''::jsonb)
    ) from values_by_product
  );
end;
$$","revoke execute on function public.submit_shop_stock_count(uuid,uuid,integer,integer,text),
  public.review_shop_stock_count(uuid,text), public.list_shop_stock_counts(uuid), public.get_shop_stock_valuation()
  from public, anon, authenticated, service_role","grant execute on function public.submit_shop_stock_count(uuid,uuid,integer,integer,text),
  public.review_shop_stock_count(uuid,text), public.list_shop_stock_counts(uuid), public.get_shop_stock_valuation()
  to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001730', 'shop_catalogue_preview', '{"create function bakery_private.checked_shop_products(p_rows jsonb)
returns table(product_name text, category_id uuid, barcode text, price integer, mrp integer, unit_cost integer)
language plpgsql stable set search_path = '''' as $$
declare
  v_row record;
  v_category uuid;
  v_count integer := 0;
  v_codes text[] := ''{}'';
  v_code text;
  v_name text;
  v_category_name text;
begin
  if jsonb_typeof(p_rows) is distinct from ''array'' or octet_length(p_rows::text) > 250000 then
    raise exception ''Invalid product import.'' using errcode = ''22023'';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 200 then
    raise exception ''Import 1 to 200 products per file.'' using errcode = ''22023'';
  end if;
  for v_row in
    select * from jsonb_to_recordset(p_rows)
      as item(name text, category text, barcode text, price integer, mrp integer, cost integer)
  loop
    v_count := v_count + 1;
    v_code := trim(coalesce(v_row.barcode, ''''));
    v_name := trim(coalesce(v_row.name, ''''));
    v_category_name := trim(coalesce(v_row.category, ''''));
    select c.id into v_category from public.categories c
    where lower(trim(c.name)) = lower(v_category_name);
    if v_category is null or length(v_name) not between 1 and 140 or v_name ~ ''[[:cntrl:]]''
      or length(v_category_name) not between 1 and 120 or v_category_name ~ ''[[:cntrl:]]''
      or v_code !~ ''^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$''
      or v_row.price is null or v_row.mrp is null or v_row.cost is null
      or v_row.price not between 1 and 100000000 or v_row.mrp not between v_row.price and 100000000
      or v_row.cost not between 0 and 100000000 then
      raise exception ''Product row % has an invalid category, product name, barcode or price.'', v_count
        using errcode = ''22023'';
    end if;
    if v_code = any(v_codes) or exists (select 1 from public.products p where p.barcode = v_code) then
      raise exception ''Product row % repeats an existing or imported barcode.'', v_count using errcode = ''23505'';
    end if;
    v_codes := array_append(v_codes, v_code);
    return query select v_name, v_category, v_code, v_row.price, v_row.mrp, v_row.cost;
  end loop;
end;
$$","create function public.preview_shop_products(p_rows jsonb)
returns integer language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return (select count(*)::integer from bakery_private.checked_shop_products(p_rows));
end;
$$","create or replace function public.import_shop_products(p_rows jsonb)
returns integer language plpgsql security definer set search_path = '''' as $$
declare
  v_count integer;
begin
  perform bakery_private.require_admin();
  insert into public.products (name, category_id, barcode, price, mrp, cost, active)
  select x.product_name, x.category_id, x.barcode, x.price, x.mrp, x.unit_cost, false
  from bakery_private.checked_shop_products(p_rows) x;
  get diagnostics v_count = row_count;
  perform bakery_private.audit(''products.imported'', null, jsonb_build_object(''count'', v_count));
  return v_count;
end;
$$","revoke execute on function bakery_private.checked_shop_products(jsonb), public.preview_shop_products(jsonb)
from public, anon, authenticated, service_role","grant execute on function public.preview_shop_products(jsonb) to authenticated"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001800', 'growth_loyalty_redemption', '{"insert into public.store_settings (key, value) values (''loyalty_redemption'', ''false'')
on conflict (key) do nothing","alter table public.loyalty_transactions drop constraint loyalty_transactions_kind_check","alter table public.loyalty_transactions add constraint loyalty_transactions_kind_check
  check (kind in (''manual'', ''order_earn'', ''order_reversal'', ''referral_earn'', ''referral_reversal'',
    ''redeem'', ''redemption_reversal''))","alter table public.loyalty_transactions add column expires_at timestamptz","alter table public.loyalty_transactions add constraint loyalty_award_expiry_valid
  check (expires_at is null or (points > 0 and expires_at > created_at))","alter table public.loyalty_transactions add constraint loyalty_redemption_direction_valid
  check ((kind <> ''redeem'' or (points < 0 and order_id is not null))
    and (kind <> ''redemption_reversal'' or (points > 0 and order_id is not null)))","-- Each spent point belongs to an original grant. Refunding a spend releases
-- that allocation only, so it cannot renew a grant or widen eligibility.
create table bakery_private.loyalty_allocations (
  source_id uuid not null references public.loyalty_transactions on delete cascade,
  redemption_id uuid not null references public.loyalty_transactions on delete cascade,
  points integer not null check (points > 0),
  primary key (source_id, redemption_id),
  check (source_id <> redemption_id)
)","create index loyalty_allocations_redemption_idx on bakery_private.loyalty_allocations (redemption_id)","alter table bakery_private.loyalty_allocations enable row level security","revoke all on bakery_private.loyalty_allocations from public, anon, authenticated, service_role","create function bakery_private.loyalty_grants(p_user uuid)
returns table (grant_id uuid, earned_at timestamptz, expiry timestamptz, unspent bigint, spent bigint, revoked boolean)
language sql stable set search_path = '''' as $$
  select grant_event.id, grant_event.created_at, grant_event.expires_at,
    grant_event.points - coalesce(allocation.points_spent, 0), coalesce(allocation.points_spent, 0),
    exists (
      select 1 from public.loyalty_transactions reversal
      where reversal.user_id = p_user and reversal.order_id = grant_event.order_id
        and reversal.kind = case grant_event.kind when ''order_earn'' then ''order_reversal''
          when ''referral_earn'' then ''referral_reversal'' end
    )
  from public.loyalty_transactions grant_event
  left join lateral (
    select sum(e.points) as points_spent
    from bakery_private.loyalty_allocations e
    join public.loyalty_transactions debit on debit.id = e.redemption_id
    where e.source_id = grant_event.id and debit.user_id = p_user and debit.kind = ''redeem''
      and not exists (
        select 1 from public.loyalty_transactions returned
        where returned.user_id = p_user and returned.order_id = debit.order_id
          and returned.kind = ''redemption_reversal''
      )
  ) allocation on true
  where grant_event.user_id = p_user and grant_event.points > 0
    and grant_event.kind in (''manual'', ''order_earn'', ''referral_earn'');
$$","create function bakery_private.loyalty_balance(p_user uuid)
returns bigint language sql stable set search_path = '''' as $$
  -- Reversed grants lose any unused points. Only their previously spent
  -- points become debt. Naturally expired, unused points never become debt.
  select greatest(0, coalesce((
    select sum(case when g.revoked then -g.spent
      when g.expiry is null or g.expiry > now() then g.unspent else 0 end)
    from bakery_private.loyalty_grants(p_user) g
  ), 0) + coalesce((
    select sum(points) from public.loyalty_transactions
    where user_id = p_user and kind = ''manual'' and points < 0
  ), 0))::bigint;
$$","create function bakery_private.checkout_loyalty_points(p_request jsonb)
returns integer language plpgsql immutable set search_path = '''' as $$
declare
  v_points jsonb := p_request -> ''loyalty_points'';
begin
  if v_points is null then
    return 0;
  end if;
  if jsonb_typeof(v_points) <> ''number'' or v_points::text !~ ''^(0|[1-9][0-9]{0,5})$'' then
    raise exception ''Enter a valid number of bakery points.'' using errcode = ''22023'';
  end if;
  return v_points::text::int;
end;
$$","create function bakery_private.allocate_loyalty_points(p_order uuid, p_user uuid, p_points int)
returns void language plpgsql set search_path = '''' as $$
declare
  v_debit uuid;
  v_remaining int := p_points;
  v_spend int;
  v_grant record;
begin
  insert into public.loyalty_transactions (user_id, order_id, points, kind)
  values (p_user, p_order, -p_points, ''redeem'')
  returning id into v_debit;

  for v_grant in
    select * from bakery_private.loyalty_grants(p_user) g
    where not g.revoked and g.unspent > 0 and (g.expiry is null or g.expiry > now())
    order by g.expiry nulls last, g.earned_at, g.grant_id
  loop
    v_spend := least(v_remaining, v_grant.unspent)::int;
    insert into bakery_private.loyalty_allocations (source_id, redemption_id, points)
    values (v_grant.grant_id, v_debit, v_spend);
    v_remaining := v_remaining - v_spend;
    exit when v_remaining = 0;
  end loop;
  if v_remaining <> 0 then
    raise exception ''The available bakery points have changed. Check your order total again.'' using errcode = ''22023'';
  end if;
end;
$$","alter function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  rename to validate_growth_order_promotions","create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '''' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_result jsonb := bakery_private.validate_growth_order_promotions(p_request, p_lock, p_customer_id);
  v_value bigint;
  v_subtotal bigint;
  v_cost bigint;
begin
  if v_points = 0 then
    return v_result;
  end if;

  if p_customer_id is null then
    raise exception ''Sign in to redeem bakery points.'' using errcode = ''42501'';
  end if;
  if not bakery_private.flag(''loyalty_redemption'') or not bakery_private.flag(''loyalty'')
    or v_result ->> ''fulfillment'' = ''counter''
    or coalesce(p_request ->> ''request_id'', '''') like ''rzp:%''
    or coalesce(p_request ->> ''request_id'', '''') like ''recurring:%'' then
    raise exception ''Bakery points are available only for one-time cash customer orders.'' using errcode = ''22023'';
  end if;
  if v_result ->> ''coupon_code'' is not null then
    raise exception ''Choose a coupon or bakery points for this order.'' using errcode = ''22023'';
  end if;
  if p_lock then
    -- A single short write lock also covers referral events that can affect
    -- two wallets. Acquire it after slot, product and coupon locks.
    perform pg_advisory_xact_lock(hashtextextended(''bakery-loyalty-ledger'', 0));
  end if;
  if v_points > bakery_private.loyalty_balance(p_customer_id) then
    raise exception ''There are not enough bakery points available.'' using errcode = ''22023'';
  end if;
  v_value := v_points::bigint * 100;
  v_subtotal := (v_result #>> ''{quote,subtotal}'')::bigint;
  select coalesce(sum(line.quantity * line.unit_cost), 0) into v_cost
    from jsonb_to_recordset(v_result -> ''lines'') as line(quantity bigint, unit_cost bigint);
  if v_value > v_subtotal / 5 or v_value > v_subtotal - v_cost then
    raise exception ''Fewer bakery points can be used for this basket.'' using errcode = ''22023'';
  end if;
  return jsonb_set(v_result, ''{quote,discount}'', to_jsonb(v_value));
end;
$$","alter function bakery_private.place_growth_order(jsonb, uuid, boolean)
  rename to place_growth_order_checkout","create function bakery_private.place_growth_order(p_request jsonb, v_user uuid, p_recurring boolean)
returns jsonb language plpgsql set search_path = '''' as $$
declare
  v_points int := bakery_private.checkout_loyalty_points(p_request);
  v_key text := trim(coalesce(p_request ->> ''request_id'', ''''));
  v_prior uuid;
  v_prior_points int;
  v_result jsonb;
begin
  -- Compare both parts of the original order contract on retries. The
  -- existing checkout function still compares every other canonical field.
  if v_user is not null and length(v_key) between 1 and 120
    and jsonb_typeof(p_request) = ''object'' and octet_length(p_request::text) <= 32000 then
    perform pg_advisory_xact_lock(hashtextextended(v_user::text || '':'' || v_key, 0));
    select id into v_prior from public.orders where created_by = v_user and request_id = v_key;
    if v_prior is not null then
      select coalesce((select -points from public.loyalty_transactions
        where order_id = v_prior and user_id = v_user and kind = ''redeem''), 0) into v_prior_points;
      if v_points <> v_prior_points then
        raise exception ''This request ID has already been used for a different basket.'' using errcode = ''22023'';
      end if;
    end if;
  end if;
  if p_recurring and v_points > 0 then
    raise exception ''Bakery points are available only for one-time cash customer orders.'' using errcode = ''22023'';
  end if;
  v_result := bakery_private.place_growth_order_checkout(p_request, v_user, p_recurring);
  if v_prior is null and v_points > 0 then
    perform bakery_private.allocate_loyalty_points((v_result ->> ''id'')::uuid, v_user, v_points);
  end if;
  return v_result;
end;
$$","revoke all on function bakery_private.loyalty_grants(uuid),
  bakery_private.loyalty_balance(uuid), bakery_private.checkout_loyalty_points(jsonb),
  bakery_private.allocate_loyalty_points(uuid, uuid, int),
  bakery_private.validate_growth_order(jsonb, boolean, uuid),
  bakery_private.validate_growth_order_promotions(jsonb, boolean, uuid),
  bakery_private.place_growth_order(jsonb, uuid, boolean),
  bakery_private.place_growth_order_checkout(jsonb, uuid, boolean)
from public, anon, authenticated, service_role","create or replace function bakery_private.growth_order_event()
returns trigger language plpgsql set search_path = '''' as $$
declare
  v_points int;
  v_referrer uuid;
begin
  if new.status in (''cancelled'', ''refunded'') then
    if new.coupon_code is not null then
      perform 1 from public.coupons where code = new.coupon_code for update;
      update public.coupon_redemptions set released_at = now()
      where order_id = new.id and released_at is null;
    end if;
    perform pg_advisory_xact_lock(hashtextextended(''bakery-loyalty-ledger'', 0));
    insert into public.loyalty_transactions (user_id, order_id, points, kind)
    select user_id, new.id, -points, case kind
      when ''order_earn'' then ''order_reversal''
      when ''referral_earn'' then ''referral_reversal''
      else ''redemption_reversal'' end
    from public.loyalty_transactions
    where order_id = new.id and kind in (''order_earn'', ''referral_earn'', ''redeem'')
    on conflict do nothing;
    return new;
  end if;

  if new.user_id is null or new.status <> ''delivered'' or not new.paid
    or (old.status = ''delivered'' and old.paid) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''loyalty:'' || new.user_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended(''bakery-loyalty-ledger'', 0));
  if bakery_private.flag(''loyalty'') then
    v_points := least((new.subtotal - new.discount) / greatest(1, coalesce((
      select value::integer from public.store_settings where key = ''loyalty_paise_per_point''
    ), 1000)), 2147483647)::integer;
    if v_points > 0 then
      insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
      values (new.user_id, new.id, v_points, ''order_earn'', now() + interval ''365 days'')
      on conflict do nothing;
    end if;
  end if;
  if bakery_private.flag(''referrals'') then
    if not exists (
      select 1 from public.orders
      where user_id = new.user_id and status = ''delivered'' and paid and id <> new.id
    ) then
      update public.referrals set awarded_order_id = new.id
      where referred_id = new.user_id and awarded_order_id is null
      returning referrer_id into v_referrer;
    end if;
    if v_referrer is not null then
      v_points := coalesce((
        select value::integer from public.store_settings where key = ''referral_bonus_points''
      ), 50);
      if v_points > 0 then
        insert into public.loyalty_transactions (user_id, order_id, points, kind, expires_at)
        values (new.user_id, new.id, v_points, ''referral_earn'', now() + interval ''365 days''),
          (v_referrer, new.id, v_points, ''referral_earn'', now() + interval ''365 days'') on conflict do nothing;
      end if;
    end if;
  end if;
  return new;
end;
$$","create or replace function public.growth_customer_data()
returns jsonb language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_code text;
  v_attempt integer;
begin
  if bakery_private.flag(''referrals'') then
    select code into v_code from public.referral_codes where user_id = v_user;
    for v_attempt in 1..4 loop
      exit when v_code is not null;
      insert into public.referral_codes (user_id, code)
      values (v_user, upper(substr(replace(gen_random_uuid()::text, ''-'', ''''), 1, 12)))
      on conflict do nothing;
      select code into v_code from public.referral_codes where user_id = v_user;
    end loop;
  end if;
  return jsonb_build_object(
    ''loyalty_points'', bakery_private.loyalty_balance(v_user),
    ''referral_code'', v_code,
    ''referral_claimed'', exists(select 1 from public.referrals where referred_id = v_user),
    ''plans'', coalesce((
      select jsonb_agg(to_jsonb(sub) - ''user_id'' order by sub.next_on, sub.id)
      from (select * from public.subscriptions where user_id = v_user and active order by next_on limit 10) sub
    ), ''[]''::jsonb),
    ''enquiries'', coalesce((
      select jsonb_agg(to_jsonb(req) - ''user_id'' - ''staff_note'' order by req.created_at desc, req.id)
      from (select * from public.bulk_order_requests where user_id = v_user order by created_at desc limit 20) req
    ), ''[]''::jsonb)
  );
end;
$$","create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''loyalty_redemption'', ''referrals'',
    ''recurring_orders'', ''bulk_orders'', ''personalized_catalogue'', ''birthday_reminders''
  ]) as flag(key);
$$","create or replace function public.save_growth_flags(p_flags jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_flag record;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_flags) is distinct from ''object'' then
    raise exception ''Feature settings must be an object.'' using errcode = ''22023'';
  end if;
  for v_flag in select key, value from jsonb_each(p_flags) order by key loop
    if v_flag.key not in (
      ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''loyalty_redemption'', ''referrals'',
      ''recurring_orders'', ''bulk_orders'', ''personalized_catalogue'', ''birthday_reminders''
    ) or jsonb_typeof(v_flag.value) <> ''boolean'' then
      raise exception ''Invalid growth feature setting.'' using errcode = ''22023'';
    end if;
    if v_flag.key = ''combos'' then
      perform pg_advisory_xact_lock(hashtextextended(''bakery-combo-recipes'', 0));
    end if;
    insert into public.store_settings (key, value) values (v_flag.key, v_flag.value)
    on conflict (key) do update set value = excluded.value;
  end loop;
  perform bakery_private.audit(''growth.flags_saved'', null, p_flags);
end;
$$"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001810', 'growth_retention', '{"insert into public.store_settings (key, value) values
  (''growth_memberships'', ''false''), (''growth_feedback'', ''false''), (''growth_campaigns'', ''false'')
on conflict (key) do nothing","create table bakery_private.growth_membership_programs (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(title) between 2 and 80),
  details text not null check (length(details) between 2 and 400),
  active boolean not null default false,
  created_at timestamptz not null default now()
)","create table bakery_private.growth_memberships (
  user_id uuid primary key references auth.users on delete cascade,
  program_id uuid not null references bakery_private.growth_membership_programs,
  joined_at timestamptz not null default now()
)","create table bakery_private.growth_feedback (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  order_id uuid references public.orders on delete set null,
  kind text not null check (kind in (''feedback'', ''complaint'')),
  rating int not null check (rating between 1 and 5),
  message text not null check (length(message) between 8 and 800),
  response text not null default '''' check (length(response) <= 800),
  resolved_at timestamptz,
  created_at timestamptz not null default now()
)","create index growth_feedback_user_idx on bakery_private.growth_feedback (user_id, created_at desc)","create index growth_feedback_queue_idx on bakery_private.growth_feedback (created_at desc)","create unique index growth_feedback_order_idx on bakery_private.growth_feedback (user_id, order_id, kind)
where order_id is not null","create table bakery_private.growth_campaigns (
  id uuid primary key default gen_random_uuid(),
  coupon_code text not null references public.coupons(code) on update cascade,
  title_en text not null check (length(title_en) between 2 and 80),
  title_gu text not null check (length(title_gu) between 2 and 80),
  title_hi text not null check (length(title_hi) between 2 and 80),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  active boolean not null default false,
  check (ends_at > starts_at and ends_at <= starts_at + interval ''90 days'')
)","alter table bakery_private.growth_membership_programs enable row level security","alter table bakery_private.growth_memberships enable row level security","alter table bakery_private.growth_feedback enable row level security","alter table bakery_private.growth_campaigns enable row level security","revoke all on bakery_private.growth_membership_programs, bakery_private.growth_memberships,
  bakery_private.growth_feedback, bakery_private.growth_campaigns
from public, anon, authenticated, service_role","create function public.save_growth_membership(p_id uuid, p_title text, p_details text, p_active boolean)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid := coalesce(p_id, gen_random_uuid());
begin
  perform bakery_private.require_admin();
  if length(trim(coalesce(p_title, ''''))) not between 2 and 80
      or length(trim(coalesce(p_details, ''''))) not between 2 and 400 or p_active is null then
    raise exception ''Enter a membership name and its benefits.'' using errcode = ''22023'';
  end if;
  insert into bakery_private.growth_membership_programs (id, title, details, active)
  values (v_id, trim(p_title), trim(p_details), p_active)
  on conflict (id) do update set title = excluded.title, details = excluded.details, active = excluded.active;
  perform bakery_private.audit(''growth.membership_saved'', v_id);
  return v_id;
end;
$$","create function public.set_my_growth_membership(p_program_id uuid)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  if p_program_id is null then
    delete from bakery_private.growth_memberships where user_id = v_user;
    return;
  end if;
  if not bakery_private.flag(''growth_memberships'') then
    raise exception ''Membership is currently unavailable.'' using errcode = ''22023'';
  end if;
  perform 1 from bakery_private.growth_membership_programs where id = p_program_id and active for share;
  if not found then
    raise exception ''This membership is currently unavailable.'' using errcode = ''22023'';
  end if;
  insert into bakery_private.growth_memberships (user_id, program_id)
  values (v_user, p_program_id)
  on conflict (user_id) do update set program_id = excluded.program_id, joined_at = now()
  where growth_memberships.program_id is distinct from excluded.program_id;
end;
$$","create function public.submit_growth_feedback(p_kind text, p_rating int, p_message text, p_order_id uuid default null)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
begin
  if not bakery_private.flag(''growth_feedback'') or p_kind is null
    or p_kind not in (''feedback'',''complaint'') or p_rating is null or p_rating not between 1 and 5
    or length(trim(coalesce(p_message, ''''))) not between 8 and 800 then
    raise exception ''Choose feedback or a complaint and enter a rating and message.'' using errcode = ''22023'';
  end if;
  if p_order_id is not null and not exists (
    select 1 from public.orders where id = p_order_id and user_id = v_user
  ) then
    raise exception ''This order is unavailable.'' using errcode = ''42501'';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(''bakery-feedback:'' || v_user::text, 0));
  if (select count(*) from bakery_private.growth_feedback
    where user_id = v_user and created_at > now() - interval ''24 hours'') >= 5 then
    raise exception ''Wait before sending more feedback.'' using errcode = ''22023'';
  end if;
  insert into bakery_private.growth_feedback (user_id, order_id, kind, rating, message)
  values (v_user, p_order_id, p_kind, p_rating, trim(p_message))
  on conflict do nothing returning id into v_id;
  if v_id is null then
    raise exception ''You already sent this kind of feedback for the order.'' using errcode = ''22023'';
  end if;
  return v_id;
end;
$$","create function public.resolve_growth_feedback(p_id uuid, p_response text)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if length(trim(coalesce(p_response, ''''))) not between 2 and 800 then
    raise exception ''Enter a response before resolving feedback.'' using errcode = ''22023'';
  end if;
  update bakery_private.growth_feedback set response = trim(p_response), resolved_at = now()
  where id = p_id and resolved_at is null;
  if not found then
    raise exception ''This feedback is unavailable or already resolved.'' using errcode = ''22023'';
  end if;
  perform bakery_private.audit(''growth.feedback_resolved'', p_id);
end;
$$","create function public.save_growth_campaign(p_campaign jsonb)
returns uuid language plpgsql security definer set search_path = '''' as $$
declare
  v_id uuid := coalesce(nullif(p_campaign ->> ''id'', '''')::uuid, gen_random_uuid());
  v_code text := upper(trim(coalesce(p_campaign ->> ''coupon_code'', '''')));
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_campaign) is distinct from ''object'' or octet_length(p_campaign::text) > 6000 then
    raise exception ''Enter valid festival campaign details.'' using errcode = ''22023'';
  end if;
  if not exists (select 1 from public.coupons where code = v_code) then
    raise exception ''Choose an existing coupon for this campaign.'' using errcode = ''22023'';
  end if;
  insert into bakery_private.growth_campaigns
    (id, coupon_code, title_en, title_gu, title_hi, starts_at, ends_at, active)
  values (v_id, v_code, trim(p_campaign ->> ''title_en''), trim(p_campaign ->> ''title_gu''), trim(p_campaign ->> ''title_hi''),
    (p_campaign ->> ''starts_at'')::timestamptz, (p_campaign ->> ''ends_at'')::timestamptz,
    coalesce((p_campaign ->> ''active'')::boolean, false))
  on conflict (id) do update set
    coupon_code = excluded.coupon_code, title_en = excluded.title_en, title_gu = excluded.title_gu,
    title_hi = excluded.title_hi, starts_at = excluded.starts_at, ends_at = excluded.ends_at, active = excluded.active;
  perform bakery_private.audit(''growth.campaign_saved'', v_id);
  return v_id;
exception when check_violation or not_null_violation or data_exception then
  raise exception ''Enter titles in English, Gujarati and Hindi and a valid campaign period of up to 90 days.''
    using errcode = ''22023'';
end;
$$","create function public.list_growth_campaigns()
returns jsonb language sql stable security definer set search_path = '''' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    ''id'', campaign.id, ''coupon_code'', campaign.coupon_code, ''title_en'', campaign.title_en,
    ''title_gu'', campaign.title_gu, ''title_hi'', campaign.title_hi,
    ''ends_at'', least(campaign.ends_at, coalesce(coupon.ends_at, campaign.ends_at))
  ) order by campaign.ends_at, campaign.id), ''[]''::jsonb)
  from (
    select c.* from bakery_private.growth_campaigns c
    where c.active and c.starts_at <= now() and c.ends_at > now()
      and bakery_private.flag(''growth_campaigns'') and bakery_private.flag(''coupons'')
    order by c.ends_at, c.id limit 30
  ) campaign
  join public.coupons coupon on coupon.code = campaign.coupon_code and coupon.active
    and coupon.starts_at <= now() and (coupon.ends_at is null or coupon.ends_at > now())
    and (coupon.global_limit is null or coupon.global_limit > (
      select count(*) from public.coupon_redemptions redemption
      where redemption.coupon_code = coupon.code and redemption.released_at is null
    ));
$$","create function public.get_growth_retention()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
declare
  v_user uuid := bakery_private.growth_actor();
begin
  return jsonb_build_object(
    ''programs'', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.title, p.id) from (
        select id, title, details from bakery_private.growth_membership_programs
        where active and bakery_private.flag(''growth_memberships'')
        order by title, id limit 30
      ) p
    ), ''[]''::jsonb),
    ''membership'', (select jsonb_build_object(''id'', p.id, ''title'', p.title, ''details'', p.details, ''active'', p.active)
      from bakery_private.growth_memberships m join bakery_private.growth_membership_programs p on p.id = m.program_id
      where m.user_id = v_user),
    ''feedback'', coalesce((
      select jsonb_agg(to_jsonb(f) - ''user_id'' order by f.created_at desc, f.id)
      from (select * from bakery_private.growth_feedback where user_id = v_user
        order by created_at desc, id limit 20) f
    ), ''[]''::jsonb)
  );
end;
$$","create function public.get_growth_retention_admin()
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    ''programs'', coalesce((
      select jsonb_agg(to_jsonb(p) || jsonb_build_object(''member_count'', (
        select count(*) from bakery_private.growth_memberships m where m.program_id = p.id
      )) order by p.title, p.id)
      from (select * from bakery_private.growth_membership_programs order by title, id limit 100) p
    ), ''[]''::jsonb),
    ''feedback'', coalesce((
      select jsonb_agg((to_jsonb(f) - ''user_id'') || jsonb_build_object(''open'', f.resolved_at is null)
        order by f.resolved_at is not null, f.created_at desc, f.id)
      from (select * from bakery_private.growth_feedback
        order by resolved_at is not null, created_at desc, id limit 100) f
    ), ''[]''::jsonb),
    ''campaigns'', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.starts_at desc, c.id)
      from (select * from bakery_private.growth_campaigns order by starts_at desc, id limit 100) c
    ), ''[]''::jsonb)
  );
end;
$$","create index growth_memberships_program_idx on bakery_private.growth_memberships (program_id)","revoke all on function public.save_growth_membership(uuid, text, text, boolean), public.set_my_growth_membership(uuid),
  public.submit_growth_feedback(text, integer, text, uuid), public.resolve_growth_feedback(uuid, text),
  public.save_growth_campaign(jsonb), public.list_growth_campaigns(),
  public.get_growth_retention(), public.get_growth_retention_admin() from public, anon, authenticated, service_role","grant execute on function public.save_growth_membership(uuid, text, text, boolean), public.set_my_growth_membership(uuid),
  public.submit_growth_feedback(text, integer, text, uuid), public.resolve_growth_feedback(uuid, text),
  public.save_growth_campaign(jsonb), public.get_growth_retention(), public.get_growth_retention_admin() to authenticated","grant execute on function public.list_growth_campaigns() to anon, authenticated","create or replace function public.growth_flags()
returns jsonb language sql stable security definer set search_path = '''' as $$
  select jsonb_object_agg(key, bakery_private.flag(key))
  from unnest(array[
    ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''loyalty_redemption'', ''referrals'',
    ''recurring_orders'', ''bulk_orders'', ''personalized_catalogue'', ''birthday_reminders'', ''growth_memberships'', ''growth_feedback'', ''growth_campaigns''
  ]) as flag(key);
$$","create or replace function public.save_growth_flags(p_flags jsonb)
returns void language plpgsql security definer set search_path = '''' as $$
declare
  v_flag record;
begin
  perform bakery_private.require_admin();
  if jsonb_typeof(p_flags) is distinct from ''object'' then
    raise exception ''Feature settings must be an object.'' using errcode = ''22023'';
  end if;
  for v_flag in select key, value from jsonb_each(p_flags) order by key loop
    if v_flag.key not in (
      ''coupons'', ''combos'', ''society_delivery'', ''loyalty'', ''loyalty_redemption'', ''referrals'',
      ''recurring_orders'', ''bulk_orders'', ''personalized_catalogue'', ''birthday_reminders'', ''growth_memberships'', ''growth_feedback'', ''growth_campaigns''
    ) or jsonb_typeof(v_flag.value) <> ''boolean'' then
      raise exception ''Invalid growth feature setting.'' using errcode = ''22023'';
    end if;
    if v_flag.key = ''combos'' then
      perform pg_advisory_xact_lock(hashtextextended(''bakery-combo-recipes'', 0));
    end if;
    insert into public.store_settings (key, value) values (v_flag.key, v_flag.value)
    on conflict (key) do update set value = excluded.value;
  end loop;
  perform bakery_private.audit(''growth.flags_saved'', null, p_flags);
end;
$$"}');
insert into supabase_migrations.schema_migrations (version, name, statements) values ('20261201001900', 'bakery_business_analytics', '{"create table bakery_private.analytics_sales_targets (
  month date primary key check (isfinite(month) and extract(day from month) = 1),
  target_paise bigint not null check (target_paise between 1 and 100000000000),
  updated_at timestamptz not null default now()
)","alter table bakery_private.analytics_sales_targets enable row level security","revoke all on bakery_private.analytics_sales_targets from public, anon, authenticated, service_role","insert into public.store_settings (key, value) values (''business_analytics'', ''false'')
on conflict (key) do nothing","create function public.set_bakery_analytics_enabled(p_enabled boolean)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if p_enabled is null then
    raise exception ''Choose whether to enable analytics.'' using errcode = ''22023'';
  end if;
  insert into public.store_settings (key, value) values (''business_analytics'', to_jsonb(p_enabled))
  on conflict (key) do update set value = excluded.value;
  perform bakery_private.audit(''analytics.availability'', null, jsonb_build_object(''enabled'', p_enabled));
end;
$$","create function public.set_bakery_sales_target(p_month date, p_target_paise bigint)
returns void language plpgsql security definer set search_path = '''' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag(''business_analytics'') then
    raise exception ''Business analytics is disabled.'' using errcode = ''55000'';
  end if;
  if p_month is null or not isfinite(p_month) or extract(day from p_month) <> 1
      or p_month < (now() at time zone ''Asia/Kolkata'')::date - 1095
      or p_month > (now() at time zone ''Asia/Kolkata'')::date + 366
      or p_target_paise is not null and p_target_paise not between 1 and 100000000000 then
    raise exception ''Choose a reporting month and a valid target in paise.'' using errcode = ''22023'';
  end if;
  if p_target_paise is null then
    delete from bakery_private.analytics_sales_targets where month = p_month;
  else
    insert into bakery_private.analytics_sales_targets (month, target_paise)
    values (p_month, p_target_paise)
    on conflict (month) do update set target_paise = excluded.target_paise, updated_at = now();
  end if;
  perform bakery_private.audit(''analytics.target_changed'', null,
    jsonb_build_object(''month'', p_month, ''target_paise'', p_target_paise));
end;
$$","-- The inventory/accounting migration normally supplies this ledger. A standalone
-- BI migration still reports the recorded sales and leaves operating results null.
create function bakery_private.analytics_expenses(p_from date, p_to date)
returns table (day date, amount numeric)
language plpgsql stable set search_path = '''' as $$
begin
  if to_regclass(''bakery_private.shop_expense_entries'') is not null then
    return query execute ''select occurred_on, sum(amount) from bakery_private.shop_expense_entries
      where occurred_on between $1 and $2 group by occurred_on'' using p_from, p_to;
  end if;
end;
$$","create function public.get_bakery_analytics(p_from date, p_to date, p_period text default ''day'')
returns jsonb language plpgsql stable security definer set search_path = '''' as $$
declare
  v_today date := (now() at time zone ''Asia/Kolkata'')::date;
  v_previous date;
  v_scan_day date;
  v_scan_start timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_target_month date;
  v_expense_ledger boolean := to_regclass(''bakery_private.shop_expense_entries'') is not null;
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag(''business_analytics'') then
    return jsonb_build_object(''enabled'', false);
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from > p_to or p_to > v_today or p_from < v_today - 1095 or p_to - p_from > 365
      or p_period is null or p_period not in (''day'', ''week'', ''month'', ''year'') then
    raise exception ''Select a reporting range of up to 366 days within the past three years.'' using errcode = ''22023'';
  end if;
  v_previous := p_from - (p_to - p_from + 1);
  v_target_month := date_trunc(''month'', p_to::timestamp)::date;
  v_scan_day := least(v_previous, v_today - 90, v_target_month);
  v_scan_start := v_scan_day::timestamp at time zone ''Asia/Kolkata'';
  v_start := p_from::timestamp at time zone ''Asia/Kolkata'';
  v_end := least(now(), (p_to + 1)::timestamp at time zone ''Asia/Kolkata'');

  return (
    with candidates as (
      select p.order_id from public.payments p where p.paid_at >= v_scan_start and p.paid_at <= now()
      union
      select h.order_id from public.order_status_history h
        where h.status = ''delivered'' and h.at >= v_scan_start and h.at <= now()
    ), recognized as materialized (
      select o.id, o.user_id, o.created_at, o.subtotal, o.discount, o.delivery, o.total, o.fulfillment,
        (greatest(p.paid_at, completed.at) at time zone ''Asia/Kolkata'')::date as day, d.actual_cost
      from candidates q join public.orders o on o.id = q.order_id
      join public.payments p on p.order_id = o.id and p.paid_at is not null
      cross join lateral (
        select min(h.at) as at from public.order_status_history h where h.order_id = o.id and h.status = ''delivered''
      ) completed
      left join public.deliveries d on d.order_id = o.id
      where completed.at <= now() and p.paid_at <= now() and greatest(p.paid_at, completed.at) >= v_scan_start
    ), selected_sales as materialized (
      select * from recognized where day between p_from and p_to
    ), fulfilled_refunds as materialized (
      select r.id, o.id as order_id, (r.recorded_at at time zone ''Asia/Kolkata'')::date as day,
        r.amount, case when o.total = 0 then 0 else floor(r.amount::numeric * o.delivery / o.total) end as delivery_refund
      from public.refunds r join public.payments p on p.id = r.payment_id and p.paid_at is not null
      join public.orders o on o.id = p.order_id
      where r.recorded_at >= v_scan_start and r.recorded_at <= now()
        and p.paid_at <= r.recorded_at
        and exists (select 1 from public.order_status_history h
          where h.order_id = o.id and h.status = ''delivered'' and h.at <= r.recorded_at)
    ), lines as materialized (
      select s.id as order_id, s.day, i.product_id, i.name, i.quantity,
        i.quantity::bigint * i.unit_price as merchandise,
        i.quantity::bigint * i.unit_cost as line_cost,
        floor(running.gross * s.discount / s.subtotal)
          - floor((running.gross - i.quantity::bigint * i.unit_price) * s.discount / s.subtotal) as discount
      from selected_sales s
      join (
        select i.*, sum(i.quantity::bigint * i.unit_price) over (
          partition by i.order_id order by i.product_id rows unbounded preceding
        ) as gross
        from public.order_items i join selected_sales incl on incl.id = i.order_id
      ) running on running.order_id = s.id
      cross join lateral (select running.product_id, running.name, running.quantity,
        running.unit_price, running.unit_cost) i
    ), sales_by_day as (
      select day, count(*) as orders, sum(subtotal - discount) as merchandise, sum(delivery) as delivery,
        sum(total) filter (where fulfillment = ''counter'') as counter,
        sum(total) filter (where fulfillment <> ''counter'') as online
      from recognized where day between v_previous and p_to or day between v_target_month and p_to
      group by day
    ), refunds_by_day as (
      select day, sum(amount) as amount, sum(delivery_refund) as delivery_refund
      from fulfilled_refunds group by day
    ), picked_days as (
      select (p_from + d) as day from generate_series(0, p_to - p_from) days(d)
    ), trends as (
      select date_trunc(p_period, calendar.day::timestamp)::date as period,
        coalesce(sum(s.orders), 0) as orders, coalesce(sum(s.merchandise), 0) as merchandise,
        coalesce(sum(s.delivery), 0) as delivery, coalesce(sum(r.amount), 0) as refunds,
        coalesce(sum(s.merchandise + s.delivery), 0) - coalesce(sum(r.amount), 0) as net_sales
      from picked_days calendar left join sales_by_day s using (day) left join refunds_by_day r using (day)
      group by 1
    ), product_summary as (
      select l.product_id, p.category_id, p.name, sum(l.quantity) as units,
        sum(l.merchandise - l.discount) as merchandise, sum(l.line_cost) as cost
      from lines l join public.products p on p.id = l.product_id
      group by l.product_id, p.category_id, p.name
    ), category_summary as (
      select c.name, sum(s.units) as units, sum(s.merchandise) as merchandise, sum(s.cost) as cost
      from product_summary s join public.categories c on c.id = s.category_id group by c.id, c.name
    ), scope as (
      select coalesce(sum(merchandise), 0) as merchandise, coalesce(sum(delivery), 0) as delivery,
        coalesce(sum(orders), 0) as orders, coalesce(sum(counter), 0) as counter_sales,
        coalesce(sum(online), 0) as online_sales
      from sales_by_day where day between p_from and p_to
    ), scope_refunds as (
      select coalesce(sum(amount), 0) as refunds from refunds_by_day where day between p_from and p_to
    ), selected_costs as (
      select coalesce(sum(line_cost), 0) as cost from lines
    ), expenses as (
      select coalesce(sum(amount), 0) as expense from bakery_private.analytics_expenses(p_from, p_to)
    ), delivery_details as (
      select count(*) as delivered, count(actual_cost) as priced,
        coalesce(sum(delivery) filter (where actual_cost is not null), 0) as priced_fees,
        coalesce(sum(actual_cost), 0) as recorded_costs
      from selected_sales where fulfillment in (''delivery'', ''society'')
    ), priced_delivery_refunds as (
      select coalesce(sum(r.delivery_refund), 0) as amount
      from fulfilled_refunds r join public.deliveries d on d.order_id = r.order_id and d.actual_cost is not null
      where r.day between p_from and p_to
    ), prior_period as (
      select coalesce((select sum(merchandise + delivery) from sales_by_day where day >= v_previous and day < p_from), 0)
        - coalesce((select sum(amount) from refunds_by_day where day >= v_previous and day < p_from), 0) as net_sales
    ), target as (
      select (select target_paise from bakery_private.analytics_sales_targets where month = v_target_month) as goal,
        coalesce((select sum(merchandise + delivery) from sales_by_day where day between v_target_month and p_to), 0)
        - coalesce((select sum(amount) from refunds_by_day where day between v_target_month and p_to), 0) as achieved
    ), recent_consumption as materialized (
      select m.product_id, r.day, sum(-m.delta) as units
      from recognized r join public.inventory_movements m on m.order_id = r.id
      where r.day >= v_today - 30 and m.kind = ''sale'' and m.delta < 0
      group by m.product_id, r.day
    ), demand as (
      select product_id, count(*) filter (where day >= v_today - 28 and day < v_today) as days_with_sales,
        coalesce(sum(units) filter (where day >= v_today - 28 and day < v_today), 0) as units_28
      from recent_consumption group by product_id
    ), shop_demand as (
      select count(distinct day) as days_with_sales from recognized where day >= v_today - 28 and day < v_today
    ), stock as (
      select product_id,
        coalesce(sum(quantity) filter (where expires_at is null or expires_at > now()), 0) as sellable,
        coalesce(sum(quantity) filter (where expires_at <= now()), 0) as expired,
        coalesce(sum(quantity) filter (where (expires_at is null or expires_at > now())
          and created_at < ((v_today - 30)::timestamp at time zone ''Asia/Kolkata'')), 0) as older_sellable
      from public.inventory_batches where quantity > 0 group by product_id
    ), inventory_disposals as (
      select b.product_id, sum(d.quantity) as expiry_loss
      from bakery_private.stock_disposals d join public.inventory_batches b on b.id = d.batch_id
      where d.reason = ''expired'' and d.created_at >= v_start and d.created_at < v_end group by b.product_id
    ), inventory_period_movements as (
      select m.batch_id,
        sum(m.delta::bigint) as after_open,
        coalesce(sum(m.delta::bigint) filter (where m.created_at >= v_end), 0) as after_close
      from public.inventory_movements m where m.created_at >= v_start group by m.batch_id
    ), inventory_boundaries as (
      select b.product_id,
        sum(case when b.created_at < v_start then b.quantity - coalesce(m.after_open, 0) else 0 end) as opening,
        sum(case when b.created_at < v_end then b.quantity - coalesce(m.after_close, 0) else 0 end) as closing
      from public.inventory_batches b left join inventory_period_movements m on m.batch_id = b.id
      where b.created_at < v_end group by b.product_id
    ), inventory_sales as (
      select m.product_id, sum(-m.delta::bigint) as units
      from selected_sales r join public.inventory_movements m on m.order_id = r.id
      where m.kind = ''sale'' and m.delta < 0 group by m.product_id
    ), inventory as (
      select p.id, p.name, p.low_stock, coalesce(s.sellable, 0) as available,
        coalesce(s.expired, 0) as expired, coalesce(d.expiry_loss, 0) as expiry_loss,
        coalesce(d.expiry_loss, 0) * p.cost::bigint as estimated_expiry_loss_paise,
        coalesce(s.older_sellable, 0) > 0 and recent.product_id is null as dead_stock,
        coalesce(s.sellable, 0) <= p.low_stock as low,
        case when boundaries.opening + boundaries.closing > 0
          then round(2 * coalesce(sales.units, 0)::numeric / (boundaries.opening + boundaries.closing), 2) end as turnover
      from public.products p left join stock s on s.product_id = p.id
      left join inventory_disposals d on d.product_id = p.id
      left join inventory_boundaries boundaries on boundaries.product_id = p.id
      left join inventory_sales sales on sales.product_id = p.id
      left join (select distinct product_id from recent_consumption) recent on recent.product_id = p.id
      where p.active or d.product_id is not null
    ), estimates as (
      select p.id, p.name, coalesce(d.days_with_sales, 0) as selling_days, coalesce(s.sellable, 0) as available,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14 then ceil(d.units_28 / 4.0) end as expected_week,
        case when d.days_with_sales >= 7 and shop.days_with_sales >= 14
          then greatest(ceil(d.units_28 / 4.0) + p.low_stock - coalesce(s.sellable, 0), 0) end as suggested_purchase
      from public.products p cross join shop_demand shop left join demand d on d.product_id = p.id
      left join stock s on s.product_id = p.id
      where p.active and (coalesce(s.sellable, 0) > 0 or d.product_id is not null)
    ), customer_signals as (
      select user_id, max(day) as latest, count(*) as frequency, sum(total) as paid_value
      from recognized where user_id is not null and day >= v_today - 89 group by user_id
    ), segments as (
      select case when latest < v_today - 30 then ''at_risk'' when paid_value >= 500000 then ''high_spend''
        when frequency >= 3 then ''repeat'' else ''recent'' end as segment, count(*) as customers
      from customer_signals group by 1
    ), pairs as (
      select a.product_id as a_id, b.product_id as b_id, count(*) as together
      from selected_sales s join public.order_items a on a.order_id = s.id
      join public.order_items b on b.order_id = s.id and a.product_id < b.product_id
      group by a.product_id, b.product_id having count(*) >= 3
      order by together desc, a_id, b_id limit 15
    ), hours as (
      select extract(hour from created_at at time zone ''Asia/Kolkata'')::integer as hour, count(*) as orders
      from selected_sales group by 1
    ), weekdays as (
      select extract(isodow from created_at at time zone ''Asia/Kolkata'')::integer as weekday, count(*) as orders
      from selected_sales group by 1
    )
    select jsonb_build_object(
      ''enabled'', true, ''from'', p_from, ''to'', p_to, ''previous_from'', v_previous, ''previous_to'', p_from - 1,
      ''summary'', to_jsonb(scope) || to_jsonb(scope_refunds) || to_jsonb(selected_costs) || jsonb_build_object(
        ''gross_margin'', scope.merchandise - selected_costs.cost,
        ''net_sales'', scope.merchandise + scope.delivery - scope_refunds.refunds,
        ''previous_net_sales'', prior_period.net_sales,
        ''operating_expenses'', case when v_expense_ledger then expenses.expense end,
        ''operating_result'', case when v_expense_ledger and delivery_details.delivered = delivery_details.priced then
          scope.merchandise + scope.delivery - scope_refunds.refunds - selected_costs.cost
            - delivery_details.recorded_costs - expenses.expense end
      ),
      ''target'', to_jsonb(target) || jsonb_build_object(''month'', v_target_month),
      ''delivery'', to_jsonb(delivery_details) || jsonb_build_object(''priced_refunds'', priced_delivery_refunds.amount,
        ''contribution'', delivery_details.priced_fees - priced_delivery_refunds.amount - delivery_details.recorded_costs),
      ''trend'', coalesce((select jsonb_agg(to_jsonb(t) order by t.period) from trends t), ''[]''::jsonb),
      ''products'', coalesce((select jsonb_agg(to_jsonb(p) order by p.merchandise desc, p.product_id) from (
        select s.*, merchandise - cost as margin from product_summary s order by merchandise desc, product_id limit 100
      ) p), ''[]''::jsonb),
      ''categories'', coalesce((select jsonb_agg(to_jsonb(c) order by c.merchandise desc, c.name) from (
        select s.*, merchandise - cost as margin from category_summary s order by merchandise desc, name limit 100
      ) c), ''[]''::jsonb),
      ''peak_hours'', coalesce((select jsonb_agg(to_jsonb(h) order by h.hour) from hours h), ''[]''::jsonb),
      ''weekdays'', coalesce((select jsonb_agg(to_jsonb(w) order by w.weekday) from weekdays w), ''[]''::jsonb),
      ''inventory'', coalesce((select jsonb_agg(to_jsonb(i) order by i.dead_stock desc, i.low desc, i.expired desc, i.name, i.id) from (
        select * from inventory s order by dead_stock desc, low desc, expired desc, name, id limit 100
      ) i), ''[]''::jsonb),
      ''forecasts'', coalesce((select jsonb_agg(to_jsonb(f) order by f.suggested_purchase desc nulls last, f.name, f.id) from (
        select * from estimates s order by suggested_purchase desc nulls last, name, id limit 100
      ) f), ''[]''::jsonb),
      ''segments'', coalesce((select jsonb_agg(to_jsonb(s) order by s.segment) from segments s), ''[]''::jsonb),
      ''pairs'', coalesce((select jsonb_agg(jsonb_build_object(''first'', a.name, ''second'', b.name, ''together'', pair.together)
        order by pair.together desc, pair.a_id, pair.b_id)
        from pairs pair join public.products a on a.id = pair.a_id join public.products b on b.id = pair.b_id), ''[]''::jsonb)
    ) from scope cross join scope_refunds cross join selected_costs cross join expenses
      cross join prior_period cross join target cross join delivery_details cross join priced_delivery_refunds
  );
end;
$$","revoke execute on function bakery_private.analytics_expenses(date, date),
  public.set_bakery_analytics_enabled(boolean), public.set_bakery_sales_target(date, bigint),
  public.get_bakery_analytics(date, date, text) from public, anon, authenticated, service_role","grant execute on function public.set_bakery_analytics_enabled(boolean), public.set_bakery_sales_target(date, bigint),
  public.get_bakery_analytics(date, date, text) to authenticated"}');

notify pgrst, 'reload schema';
commit;

select 'Mamadev Bakery staging upgraded' as result,
       (select count(*) from supabase_migrations.schema_migrations) as migrations_applied;
