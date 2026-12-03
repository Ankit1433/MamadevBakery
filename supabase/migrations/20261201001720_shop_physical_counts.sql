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
