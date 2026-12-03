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
