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
