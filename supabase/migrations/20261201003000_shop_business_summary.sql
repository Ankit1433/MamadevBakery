-- Reuse the recognised sales and cash-close facts. Booked sales and
-- collections have different date and tender semantics.
create function public.get_bakery_business_day(p_day date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  report jsonb;
  starts_at timestamptz;
  ends_at timestamptz;
  movement jsonb;
begin
  perform bakery_private.require_staff('reports');
  report := public.get_bakery_owner_day(p_day);
  if report ->> 'enabled' is distinct from 'true' then
    return report;
  end if;

  starts_at := p_day::timestamp at time zone 'Asia/Kolkata';
  ends_at := least(now(), (p_day + 1)::timestamp at time zone 'Asia/Kolkata');
  movement := bakery_private.cash_figures(p_day);

  return report || (
    with settled as materialized (
      select * from bakery_private.analytics_completed_orders(starts_at, ends_at)
      where day = p_day
    ), sales as (
      select coalesce(sum(total), 0) as amount,
        coalesce(sum(total) filter (where fulfillment = 'counter'), 0) as counter,
        coalesce(sum(total) filter (where fulfillment <> 'counter'), 0) as online,
        coalesce(sum(subtotal - discount), 0) as merchandise,
        coalesce(sum(delivery), 0) as fees,
        coalesce(sum(actual_cost), 0) as delivery_cost,
        count(*) filter (where fulfillment in ('delivery', 'society') and actual_cost is null) as missing_cost
      from settled
    ), cost as (
      select coalesce(sum(i.quantity::bigint * i.unit_cost), 0) as amount
      from settled s join public.order_items i on i.order_id = s.id
    ), returns as (
      select coalesce(sum(amount), 0) as total, coalesce(sum(delivery_refund), 0) as fees
      from bakery_private.analytics_refund_events(starts_at, ends_at) where day = p_day
    ), payment_returns as (
      select coalesce(sum(events.amount), 0) as total, count(*) as count
      from (
        select r.amount from public.refunds r
        where r.recorded_at >= starts_at and r.recorded_at <= ends_at
          and (r.recorded_at at time zone 'Asia/Kolkata')::date = p_day
        union all
        select r.amount from bakery_private.counter_item_returns r
        where r.created_at >= starts_at and r.created_at <= ends_at
          and (r.created_at at time zone 'Asia/Kolkata')::date = p_day
      ) events
    ), expenses as (
      select coalesce(sum(amount), 0) as recorded
      from bakery_private.shop_expense_entries where occurred_on = p_day
    ), receivables as (
      select greatest(coalesce(sum(amount), 0), 0) as unpaid
      from bakery_private.shop_credit_entries where occurred_on <= p_day
    ), payable_transactions as (
      select purchase_id, sum(amount) as paid
      from bakery_private.shop_supplier_payment_entries
      where occurred_on <= p_day group by purchase_id
    ), payables as (
      select coalesce(sum(greatest(i.total - coalesce(t.paid, 0), 0)), 0) as unpaid
      from public.inventory_purchases i left join payable_transactions t on t.purchase_id = i.id
      where i.purchased_on <= p_day
    )
    select jsonb_build_object(
      'gross_sales_paise', sales.amount, 'counter_sales_paise', sales.counter, 'online_sales_paise', sales.online,
      'gross_profit_paise', sales.merchandise - (returns.total - returns.fees) - cost.amount,
      'recorded_expenses_paise', expenses.recorded,
      'estimated_operating_profit_paise', case when sales.missing_cost = 0 then
        sales.merchandise + sales.fees - returns.total - cost.amount - sales.delivery_cost - expenses.recorded
      end,
      'cash_collections_paise', (movement ->> 'counter_cash')::bigint + (movement ->> 'order_cash')::bigint,
      'upi_collections_paise', (movement ->> 'upi')::bigint, 'card_collections_paise', (movement ->> 'card')::bigint,
      'udhar_outstanding_paise', receivables.unpaid, 'suppliers_outstanding_paise', payables.unpaid,
      'return_count', payment_returns.count, 'payment_returns_paise', payment_returns.total
    )
    from sales cross join cost cross join returns cross join payment_returns cross join expenses
    cross join receivables cross join payables
  );
end;
$$;

revoke execute on function public.get_bakery_business_day(date) from public, anon, authenticated, service_role;
grant execute on function public.get_bakery_business_day(date) to authenticated;
