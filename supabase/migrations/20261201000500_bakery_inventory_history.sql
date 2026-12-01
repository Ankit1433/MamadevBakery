create function public.list_inventory_movements(p_product_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'delta', recent.delta,
      'kind', recent.kind,
      'reason', recent.reason,
      'created_at', recent.created_at,
      'expires_at', batch.expires_at,
      'order_id', recent.order_id
    ) order by recent.created_at desc, recent.id desc)
    from (
      select id, batch_id, delta, kind, reason, created_at, order_id
      from public.inventory_movements
      where product_id = p_product_id
      order by created_at desc, id desc
      limit 100
    ) recent
    left join public.inventory_batches batch on batch.id = recent.batch_id
  ), '[]'::jsonb);
end;
$$;

revoke execute on function public.list_inventory_movements(uuid) from public, anon, authenticated, service_role;
grant execute on function public.list_inventory_movements(uuid) to authenticated;
