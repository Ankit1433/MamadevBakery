-- A counter reference supplied by a client cannot widen the cashier's scope.
-- Only the cashier's own counter records are accessible. A cashier may manage
-- customer orders through the limited order projection without raw contact data.
create function bakery_private.require_cashier_order_scope(
  p_order uuid, p_receipt_only boolean default true
)
returns void language plpgsql stable set search_path = '' as $$
begin
  if bakery_private.effective_staff_role(auth.uid()) = 'cashier' and not exists (
    select 1 from public.orders o where o.id = p_order and (
      (o.fulfillment = 'counter' and o.created_by = auth.uid())
      or (not p_receipt_only and o.fulfillment <> 'counter')
    )
  ) then
    raise exception 'That receipt is outside your cashier account.' using errcode = '42501';
  end if;
end;
$$;
revoke all on function bakery_private.require_cashier_order_scope(uuid, boolean)
from public, anon, authenticated, service_role;

do $$
declare
  endpoint record;
  definition text;
  scoped text;
begin
  for endpoint in select * from (values
    ('public.get_counter_invoice(uuid)', 'counter', 'p_order'),
    ('public.get_counter_retail_sale(uuid)', 'counter', 'p_order'),
    ('public.get_counter_item_returns(uuid)', 'returns', 'p_order_id'),
    ('public.preview_counter_item_return(uuid,jsonb)', 'returns', 'p_order_id'),
    ('public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)', 'returns', 'p_order_id'),
    ('public.get_counter_credit_note(uuid)', 'returns', 'p_order_id'),
    ('public.record_counter_return(uuid,text)', 'returns', 'p_order_id'),
    ('public.update_order(uuid,text)', 'orders', 'p_id, false'),
    ('public.mark_paid(uuid)', 'orders', 'p_id, false')
  ) scope(signature, capability, parameters)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if strpos(definition, format('bakery_private.require_staff(%L)', endpoint.capability)) = 0 then
      raise exception 'Expected staff capability is missing from %', endpoint.signature;
    end if;
    -- Insert once at the start of the executable body, before any retry can
    -- return a receipt. Existing definitions may have CRLF, indentation, or
    -- uppercase BEGIN after being installed through a SQL editor.
    scoped := regexp_replace(definition, E'^([ \t]*begin)\\M',
      E'\\1\n  ' || format('perform bakery_private.require_cashier_order_scope(%s);', endpoint.parameters),
      'in');
    if scoped = definition then
      raise exception 'Expected cashier scope insertion point was not found in %', endpoint.signature;
    end if;
    execute scoped;
  end loop;
end
$$;
