alter table public.subscriptions
  add column consented_at timestamptz,
  add column next_attempt_at timestamptz;

-- Rows with this schedule shape were created by the consent-checked 00630 RPC.
update public.subscriptions set consented_at = updated_at
where next_on is not null and schedule ? 'weekday_iso'
  and schedule ->> 'fulfillment' in ('pickup', 'delivery');

create or replace function public.submit_growth_recurring(p_plan jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := bakery_private.growth_actor();
  v_id uuid;
  v_address uuid;
  v_next date := (p_plan ->> 'next_on')::date;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_fulfillment text := p_plan ->> 'fulfillment';
  v_items jsonb := p_plan -> 'items';
  v_recurrence record;
begin
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  if p_plan -> 'consent' is distinct from 'true'::jsonb
    or v_next is null or v_next not between v_today and v_today + 90
    or v_fulfillment is null or v_fulfillment not in ('pickup', 'delivery')
    or jsonb_typeof(v_items) is distinct from 'object'
    or octet_length(v_items::text) > 2048 then
    raise exception 'Choose a valid first date and agree to weekly recurring orders.' using errcode = '22023';
  end if;
  if (select count(*) from jsonb_object_keys(v_items)) not between 1 and 20 then
    raise exception 'Choose between 1 and 20 products for the plan.' using errcode = '22023';
  end if;
  for v_recurrence in select key, value from jsonb_each(v_items) loop
    if v_recurrence.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      or jsonb_typeof(v_recurrence.value) <> 'number'
      or v_recurrence.value::text !~ '^[1-9][0-9]?$' then
      raise exception 'Choose a quantity from 1 to 99 for each product.' using errcode = '22023';
    end if;
    if not exists (select 1 from public.products where id = v_recurrence.key::uuid and active) then
      raise exception 'A selected product is unavailable.' using errcode = '22023';
    end if;
  end loop;
  if v_fulfillment = 'delivery' then
    v_address := (p_plan ->> 'address_id')::uuid;
    if not exists (
      select 1 from public.customer_addresses a
      join public.delivery_zones z on z.id = a.zone_id and z.active and not z.preorder_only
      where a.id = v_address and a.user_id = v_user
    ) then
      raise exception 'Choose one of your regular delivery addresses.' using errcode = '22023';
    end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-recurring:' || v_user::text, 0));
  if (select count(*) from public.subscriptions where user_id = v_user and active) >= 5 then
    raise exception 'Your account can have up to five recurring plans.' using errcode = '22023';
  end if;
  insert into public.subscriptions (user_id, address_id, schedule, items, active, next_on, consented_at)
  values (v_user, v_address, jsonb_build_object(
    'fulfillment', v_fulfillment, 'weekday_iso', extract(isodow from v_next)
  ), v_items, true, v_next, now()) returning id into v_id;
  return v_id;
end;
$$;

create function bakery_private.generate_growth_plan(p_id uuid)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_plan public.subscriptions;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_order jsonb;
begin
  if not bakery_private.flag('recurring_orders') then
    raise exception 'Recurring orders are currently unavailable.' using errcode = '22023';
  end if;
  select * into v_plan from public.subscriptions where id = p_id and active and approved and consented_at is not null for update;
  if not found or v_plan.next_on is null or v_plan.next_on > v_today
    or coalesce(v_plan.schedule ->> 'fulfillment', '') not in ('pickup', 'delivery') then
    raise exception 'This recurring plan has no approved order due.' using errcode = '22023';
  end if;
  v_order := bakery_private.place_growth_order(jsonb_build_object(
    'request_id', 'recurring:' || p_id::text || ':' || v_plan.next_on::text,
    'items', v_plan.items, 'fulfillment', v_plan.schedule ->> 'fulfillment',
    'address_id', v_plan.address_id, 'payment', 'cash', 'instructions', 'Weekly recurring order'
  ), v_plan.user_id, true);
  update public.subscriptions
  set last_order_id = (v_order ->> 'id')::uuid, next_on = v_today + (7 - ((v_today - v_plan.next_on) % 7)),
    next_attempt_at = null, updated_at = now()
  where id = p_id;
  perform bakery_private.audit('growth.recurring_generated', p_id, jsonb_build_object('order_id', v_order -> 'id'));
  return v_order;
end;
$$;

create or replace function public.generate_growth_recurring(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return bakery_private.generate_growth_plan(p_id);
end;
$$;

create function public.generate_due_growth_recurring(p_limit integer default 20)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_plan_id uuid;
  v_order jsonb;
  v_results jsonb := '[]'::jsonb;
begin
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'Process between 1 and 50 plans per run.' using errcode = '22023';
  end if;
  if not bakery_private.flag('recurring_orders') then
    return v_results;
  end if;

  -- A run holds locks for already-created orders until commit. Back off
  -- promptly for a contended product so other checkout sessions can proceed.
  perform set_config('lock_timeout', '200ms', true);

  for v_plan_id in
    select id from public.subscriptions
    where active and approved and consented_at is not null and next_on <= v_today
      and (next_attempt_at is null or next_attempt_at <= now())
    order by next_on, id
    limit p_limit
    for update skip locked
  loop
    begin
      v_order := bakery_private.generate_growth_plan(v_plan_id);
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'plan_id', v_plan_id, 'order_id', v_order -> 'id', 'result', 'created'
      ));
    exception when others then
      update public.subscriptions set next_attempt_at = now() + interval '1 hour'
      where id = v_plan_id;
      perform bakery_private.audit('growth.recurring_retry', v_plan_id, jsonb_build_object('sqlstate', sqlstate));
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'plan_id', v_plan_id, 'result', 'retry', 'sqlstate', sqlstate
      ));
    end;
  end loop;
  return v_results;
end;
$$;

revoke execute on function public.generate_due_growth_recurring(integer) from public, anon, authenticated, service_role;
grant execute on function public.generate_due_growth_recurring(integer) to service_role;
