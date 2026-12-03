create table bakery_private.stock_disposals (
  request_id uuid primary key,
  batch_id uuid not null references public.inventory_batches,
  quantity integer not null check (quantity between 1 and 1000000),
  reason text not null check (reason in ('damaged', 'expired')),
  note text not null check (length(note) <= 150),
  created_at timestamptz not null default now()
);

alter table bakery_private.stock_disposals enable row level security;
revoke all on bakery_private.stock_disposals from public, anon, authenticated, service_role;

create function public.discard_shop_inventory(
  p_request_id uuid, p_batch_id uuid, p_quantity integer, p_reason text, p_note text default ''
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_note text := trim(coalesce(p_note, ''));
  v_batch public.inventory_batches;
  v_previous bakery_private.stock_disposals;
begin
  if p_request_id is null or p_batch_id is null or p_quantity is null
      or p_quantity not between 1 and 1000000 or p_reason is null
      or p_reason not in ('damaged', 'expired') or length(v_note) > 150 then
    raise exception 'Enter a valid stock count and disposal reason.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('bakery:disposal:' || p_request_id, 0));
  select * into v_previous from bakery_private.stock_disposals where request_id = p_request_id;
  if found then
    if (v_previous.batch_id, v_previous.quantity, v_previous.reason, v_previous.note)
        is distinct from (p_batch_id, p_quantity, p_reason, v_note) then
      raise exception 'Stock disposal retry does not match the saved request.' using errcode = '22023';
    end if;
    return;
  end if;

  -- Checkout, cancellation, receiving and disposal all serialize on the product first.
  perform p.id from public.products p
    join public.inventory_batches b on b.product_id = p.id where b.id = p_batch_id
    for update of p;
  select * into v_batch from public.inventory_batches where id = p_batch_id for update;
  if not found or v_batch.quantity < p_quantity then
    raise exception 'This batch no longer has that many units.' using errcode = '22023';
  end if;
  if p_reason = 'expired' and (v_batch.expires_at is null or v_batch.expires_at > now()) then
    raise exception 'This batch has not expired.' using errcode = '22023';
  end if;

  update public.inventory_batches set quantity = quantity - p_quantity where id = p_batch_id;
  insert into bakery_private.stock_disposals (request_id, batch_id, quantity, reason, note)
    values (p_request_id, p_batch_id, p_quantity, p_reason, v_note);
  insert into public.inventory_movements (batch_id, product_id, actor_id, delta, kind, reason)
    values (p_batch_id, v_batch.product_id, v_actor, -p_quantity, 'adjustment',
      initcap(p_reason) || ' stock disposal' || case when v_note <> '' then ' · ' || v_note else '' end);
  perform bakery_private.audit('inventory.discarded', v_batch.product_id, jsonb_build_object(
    'batch_id', p_batch_id, 'quantity', p_quantity, 'reason', p_reason
  ));
end;
$$;

create function public.list_shop_inventory_batches(p_product_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'batch_id', b.id, 'product_id', p.id, 'product', p.name, 'barcode', p.barcode,
      'category', c.name, 'active', p.active, 'quantity', coalesce(b.quantity, 0),
      'expired', coalesce(b.expires_at <= now(), false), 'expires_at', b.expires_at,
      'received_at', b.created_at, 'invoice_number', purchase.invoice_number,
      'low_stock', p.low_stock
    ) order by lower(p.name), p.id, b.expires_at nulls last, b.created_at, b.id)
    from public.products p
    join public.categories c on c.id = p.category_id
    left join public.inventory_batches b on b.product_id = p.id and b.quantity > 0
    left join public.inventory_purchase_items line on line.batch_id = b.id
    left join public.inventory_purchases purchase on purchase.id = line.purchase_id
    where p_product_id is null or (p.id = p_product_id and b.id is not null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function public.discard_shop_inventory(uuid, uuid, integer, text, text),
  public.list_shop_inventory_batches(uuid) from public, anon, authenticated, service_role;
grant execute on function public.discard_shop_inventory(uuid, uuid, integer, text, text),
  public.list_shop_inventory_batches(uuid) to authenticated;
