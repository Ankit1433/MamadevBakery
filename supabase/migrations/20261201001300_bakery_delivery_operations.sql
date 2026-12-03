alter table public.deliveries
  add column proof_method text
    check (proof_method in ('recipient', 'authorized_handoff', 'safe_place')),
  add column proof_recorded_at timestamptz,
  add constraint delivery_proof_complete
    check ((proof_method is null) = (proof_recorded_at is null));

create index orders_dispatch_queue_idx on public.orders (status, created_at, id)
  where fulfillment in ('delivery', 'society')
    and status in ('packed', 'out_for_delivery');

create index deliveries_recent_proof_idx on public.deliveries (proof_recorded_at desc)
  where proof_recorded_at is not null;

-- Limit the proof to a delivery method and server timestamp. The existing
-- customer order history reports the transition to delivered.
create function public.list_delivery_operations()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (
    with queued as (
      select o.id, o.fulfillment, o.status, o.created_at, o.address, o.slot,
        o.delivery_slot_id, o.rider, o.courier_reference, s.name as society,
        row_number() over (partition by o.status order by o.created_at, o.id) as position
      from public.orders o
      join public.deliveries d on d.order_id = o.id and d.provider = 'manual'
      left join public.delivery_slots w on w.id = o.delivery_slot_id
      left join public.societies s on s.id = w.society_id
      where o.fulfillment in ('delivery', 'society')
        and o.status in ('packed', 'out_for_delivery')
    ),
    proofs as (
      select d.order_id, d.proof_method, d.proof_recorded_at
      from public.deliveries d
      where d.proof_recorded_at >= now() - interval '30 days'
      order by d.proof_recorded_at desc, d.order_id
      limit 20
    )
    select jsonb_build_object(
      'queue', coalesce((
        select jsonb_agg(to_jsonb(queue) - 'position' order by queue.created_at, queue.id)
        from queued queue where queue.position <= 100
      ), '[]'::jsonb),
      'has_more', exists (select 1 from queued where position > 100),
      'proofs', coalesce((
        select jsonb_agg(to_jsonb(proof) order by proof.proof_recorded_at desc, proof.order_id)
        from proofs proof
      ), '[]'::jsonb)
    )
  );
end;
$$;

create function public.dispatch_manual_deliveries(
  p_order_ids uuid[], p_rider text, p_reference text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_order public.orders;
  v_slot uuid;
  v_size integer := coalesce(cardinality(p_order_ids), 0);
  v_rider text := trim(coalesce(p_rider, ''));
  v_reference text := trim(coalesce(p_reference, ''));
begin
  perform bakery_private.require_admin();
  if v_size not between 1 and 100
    or v_size <> (select count(distinct candidate) from unnest(p_order_ids) candidate) then
    raise exception 'Select between 1 and 100 distinct deliveries.' using errcode = '22023';
  end if;
  if length(v_rider) > 120 or length(v_reference) > 200
    or (v_rider = '' and v_reference = '') then
    raise exception 'Enter a delivery rider or booking reference.' using errcode = '22023';
  end if;

  -- Use a consistent order when locking multiple orders. These are the same
  -- row locks used by cancellation, assignment, payment and status changes.
  for v_id in select candidate from unnest(p_order_ids) candidate order by candidate loop
    select o.* into v_order from public.orders o
      join public.deliveries d on d.order_id = o.id and d.provider = 'manual'
      where o.id = v_id for update of o;
    if not found or v_order.fulfillment not in ('delivery', 'society')
      or v_order.status not in ('packed', 'out_for_delivery') then
      raise exception 'One or more orders are unavailable for dispatch.' using errcode = '22023';
    end if;
    if v_size > 1 then
      if v_order.fulfillment <> 'society' or v_order.delivery_slot_id is null
        or (v_slot is not null and v_slot <> v_order.delivery_slot_id) then
        raise exception 'A dispatch batch must belong to one society delivery window.'
          using errcode = '22023';
      end if;
      v_slot := v_order.delivery_slot_id;
    end if;
    if v_order.status = 'packed' then
      perform public.assign_delivery(v_id, v_rider, v_reference);
      perform public.update_order(v_id, 'out_for_delivery');
    elsif v_order.rider <> v_rider or v_order.courier_reference <> v_reference then
      raise exception 'An order was already dispatched with a different assignment.'
        using errcode = '22023';
    end if;
  end loop;
end;
$$;

create function public.complete_manual_delivery(p_order_id uuid, p_proof_method text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_service public.deliveries;
begin
  perform bakery_private.require_admin();
  if p_proof_method is null
    or p_proof_method not in ('recipient', 'authorized_handoff', 'safe_place') then
    raise exception 'Select a delivery proof method.' using errcode = '22023';
  end if;
  select * into v_order from public.orders where id = p_order_id for update;
  if not found or v_order.fulfillment not in ('delivery', 'society') then
    raise exception 'Order is unavailable for proof of delivery.' using errcode = '22023';
  end if;
  select * into v_service from public.deliveries
    where order_id = p_order_id and provider = 'manual';
  if not found then
    raise exception 'Order is unavailable for proof of delivery.' using errcode = '22023';
  end if;
  if v_order.status = 'delivered' and v_service.proof_method = p_proof_method then
    return;
  end if;
  if v_order.status <> 'out_for_delivery' then
    raise exception 'An order must be out for delivery to record proof.' using errcode = '22023';
  end if;

  update public.deliveries
    set proof_method = p_proof_method, proof_recorded_at = now()
    where order_id = p_order_id;
  perform public.update_order(p_order_id, 'delivered');
  perform bakery_private.audit('delivery.proof_recorded', p_order_id,
    jsonb_build_object('method', p_proof_method));
end;
$$;

revoke execute on function public.list_delivery_operations(),
  public.dispatch_manual_deliveries(uuid[], text, text),
  public.complete_manual_delivery(uuid, text)
  from public, anon, authenticated;
grant execute on function public.list_delivery_operations(),
  public.dispatch_manual_deliveries(uuid[], text, text),
  public.complete_manual_delivery(uuid, text)
  to authenticated;
