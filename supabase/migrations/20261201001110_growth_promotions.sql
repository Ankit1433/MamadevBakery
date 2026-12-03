-- Keep the original stock locks, quote validation and price snapshots. Check
-- margins from those exact server-priced lines for cash, Razorpay and recurring orders.
alter function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  rename to validate_growth_order_snapshot;
revoke all on function bakery_private.validate_growth_order_snapshot(jsonb, boolean, uuid)
  from public, anon, authenticated, service_role;

create function bakery_private.validate_growth_order(p_request jsonb, p_lock boolean, p_customer_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_result jsonb := bakery_private.validate_growth_order_snapshot(p_request, p_lock, p_customer_id);
  v_discount bigint := (v_result #>> '{quote,discount}')::bigint;
  v_cost bigint;
  v_underpriced_combo boolean;
begin
  select sum(line.quantity * line.unit_cost),
    coalesce(bool_or(combo.id is not null and line.unit_price < line.unit_cost), false)
  into v_cost, v_underpriced_combo
  from jsonb_to_recordset(v_result -> 'lines') as line(
    product_id uuid, quantity bigint, unit_cost bigint, unit_price bigint
  )
  left join public.combos combo on combo.product_id = line.product_id;

  if v_underpriced_combo then
    raise exception 'A combo in the basket is temporarily unavailable.' using errcode = '22023';
  end if;
  if v_discount > 0 and (v_result #>> '{quote,subtotal}')::bigint - v_discount < v_cost then
    raise exception 'This coupon is unavailable for the basket.' using errcode = '22023';
  end if;
  return v_result;
end;
$$;
revoke all on function bakery_private.validate_growth_order(jsonb, boolean, uuid)
  from public, anon, authenticated, service_role;

alter function public.save_growth_combo(jsonb) set schema bakery_private;
alter function bakery_private.save_growth_combo(jsonb) rename to save_growth_combo_recipe;
revoke all on function bakery_private.save_growth_combo_recipe(jsonb)
  from public, anon, authenticated, service_role;

create function public.save_growth_combo(p_combo jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.save_growth_combo_recipe(p_combo);
  if exists (
    select 1 from public.combos combo join public.products product on product.id = combo.product_id
    where combo.product_id = (p_combo ->> 'product_id')::uuid and combo.active
      and product.price < bakery_private.combo_cost(combo.id)
  ) then
    raise exception 'Set the combo selling price at or above its total component cost.'
      using errcode = '22023';
  end if;
end;
$$;
revoke all on function public.save_growth_combo(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.save_growth_combo(jsonb) to authenticated;

alter table public.bulk_order_requests drop constraint bulk_order_requests_kind_check;
alter table public.bulk_order_requests add constraint bulk_order_requests_kind_check
  check (kind in ('bulk', 'office', 'celebration', 'birthday', 'festival'));

create or replace function public.submit_growth_bulk(p_kind text, p_message text, p_contact text, p_needed_on date)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_contact text := trim(coalesce(p_contact, ''));
  v_id uuid;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if not bakery_private.flag('bulk_orders') then
    raise exception 'Special order requests are currently unavailable.' using errcode = '22023';
  end if;
  if p_kind is null or p_kind not in ('bulk', 'office', 'celebration', 'birthday', 'festival')
    or length(trim(coalesce(p_message, ''))) not between 8 and 2000
    or v_contact !~ '^[0-9+() -]{10,20}$'
    or length(regexp_replace(v_contact, '[^0-9]', '', 'g')) not between 10 and 15
    or (p_needed_on is not null and p_needed_on not between v_today and v_today + 365)
    or (p_kind in ('birthday', 'festival') and p_needed_on is null) then
    raise exception 'Enter the contact number, order details and requested future date.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-bulk:' || v_user::text, 0));
  if (select count(*) from public.bulk_order_requests
    where user_id = v_user and created_at >= now() - interval '24 hours') >= 10 then
    raise exception 'Too many special order requests today.' using errcode = 'P0001';
  end if;
  insert into public.bulk_order_requests (user_id, kind, message, contact, needed_on)
  values (v_user, p_kind, trim(p_message), v_contact, p_needed_on) returning id into v_id;
  return v_id;
end;
$$;
