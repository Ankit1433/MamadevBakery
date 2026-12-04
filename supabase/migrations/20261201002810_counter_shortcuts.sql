-- Return the clerk's own recent till receipts and a small product ranking.
-- Neither the accounting ledger nor shop-wide customer data is exposed.
create function public.get_my_counter_shortcuts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  clerk uuid := bakery_private.require_staff('counter');
begin
  return (
    with recent_sales as materialized (
      select o.id from public.orders o where o.created_by = clerk and o.fulfillment = 'counter'
        and o.status in ('delivered', 'refunded')
      order by o.created_at desc, o.id desc limit 8
    ), popular as (
      select items.product_id, count(*) as receipts
      from public.orders o join public.order_items items on items.order_id = o.id
      where o.created_by = clerk and o.fulfillment = 'counter'
        and o.status = 'delivered' and o.created_at >= now() - interval '30 days'
      group by items.product_id order by count(*) desc, items.product_id limit 8
    )
    select jsonb_build_object(
      'recent', coalesce((
        select jsonb_agg(bakery_private.order_data(sale, true) order by sale.created_at desc, sale.id desc)
        from recent_sales r join public.orders sale on sale.id = r.id
      ), '[]'::jsonb),
      'popular_product_ids', coalesce((
        select jsonb_agg(product_id order by receipts desc, product_id) from popular
      ), '[]'::jsonb)
    )
  );
end;
$$;
revoke all on function public.get_my_counter_shortcuts() from public, anon, authenticated, service_role;
grant execute on function public.get_my_counter_shortcuts() to authenticated;
