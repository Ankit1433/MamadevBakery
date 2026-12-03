-- Verify legacy reads and retries with the original account and request shape.
begin;
set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000001';
do $$
declare
  existing_id uuid;
  receipt jsonb;
begin
  select id into strict existing_id from public.orders where request_id = 'upgrade-existing-pickup';
  receipt := public.place_order('{
    "request_id":"upgrade-existing-pickup", "fulfillment":"pickup", "payment":"cash",
    "items":{"91000000-0000-0000-0000-000000000005":2}
  }'::jsonb);
  if public.is_admin() or receipt->>'id' is distinct from existing_id::text
    or receipt #>> '{quote,subtotal}' is distinct from '10000'
    or receipt #>> '{lines,0,unit_cost}' is distinct from '0' then
    raise exception 'Upgrade changed a historical customer receipt, a retry, or customer access';
  end if;
end $$;

set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000002';
do $$
begin
  if public.is_admin()
    or exists (select from public.orders where request_id = 'upgrade-existing-pickup')
    or exists (select from public.customer_addresses where id = '91000000-0000-0000-0000-000000000004') then
    raise exception 'Upgrade exposed an existing order or address to another customer';
  end if;
end $$;

set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000003';
do $$
begin
  if not public.is_admin() or not exists (
    select from jsonb_array_elements(public.list_orders(true)) receipt
    where receipt->>'fulfillment' = 'counter'
      and receipt #>> '{quote,subtotal}' = '5000'
      and receipt #>> '{lines,0,unit_cost}' = '2000'
  ) then
    raise exception 'Upgrade did not preserve staff access or the existing counter sale';
  end if;
end $$;
reset role;

-- Snapshot after the old client's retry so duplicate rows or stock movements
-- also fail this check. JSON containment allows additive columns and fields.
do $$
declare
  changed_kind text;
begin
  select previous.kind into changed_kind
  from bakery_upgrade_qa.previous_records previous
  where not exists (
    select from bakery_upgrade_qa.live_records current
    where current.kind = previous.kind and previous.payload <@ current.payload
  )
  limit 1;
  if found then
    raise exception 'Upgrade or old-client retry changed an existing % record', changed_kind;
  end if;
  if (select count(*) from bakery_upgrade_qa.live_records)
      <> (select count(*) from bakery_upgrade_qa.previous_records) then
    raise exception 'Upgrade or old-client retry duplicated a preserved record';
  end if;
end $$;
commit;
