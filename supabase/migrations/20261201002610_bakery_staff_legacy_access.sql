-- Upgrade only these reviewed call sites. Every other existing privileged
-- operation keeps its full administrator check and does not gain a grant.
do $$
declare
  endpoint record;
  definition text;
  original constant text := 'bakery_private.require_admin()';
begin
  for endpoint in
    select * from (values
      ('bakery_private.validate_growth_order_snapshot(jsonb,boolean,uuid)', 'counter'),
      ('bakery_private.place_growth_order_checkout(jsonb,uuid,boolean)', 'counter'),
      ('public.advanced_pos_status()', 'counter'),
      ('public.sync_offline_counter(uuid,uuid,jsonb,jsonb)', 'counter'),
      ('public.cancel_offline_counter(uuid,uuid)', 'counter'),
      ('public.place_retail_counter_order(uuid,jsonb,text,uuid,bigint)', 'counter'),
      ('public.get_counter_retail_sale(uuid)', 'counter'),
      ('public.get_counter_invoice(uuid)', 'counter'),
      ('public.retail_counter_features()', 'counter'),
      ('public.list_delivery_operations()', 'orders'),
      ('public.dispatch_manual_deliveries(uuid[],text,text)', 'orders'),
      ('public.complete_manual_delivery(uuid,text)', 'orders'),
      ('public.update_order(uuid,text)', 'orders'),
      ('public.mark_paid(uuid)', 'orders'),
      ('public.assign_delivery(uuid,text,text)', 'orders'),
      ('public.get_counter_item_returns(uuid)', 'returns'),
      ('public.preview_counter_item_return(uuid,jsonb)', 'returns'),
      ('public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)', 'returns'),
      ('public.get_counter_credit_note(uuid)', 'returns'),
      ('public.record_counter_return(uuid,text)', 'returns'),
      ('public.save_category(jsonb)', 'inventory'),
      ('public.save_product(jsonb)', 'inventory'),
      ('public.adjust_stock(uuid,integer,text,timestamp with time zone)', 'inventory'),
      ('public.list_inventory_movements(uuid)', 'inventory'),
      ('public.list_shop_inventory_batches(uuid)', 'inventory'),
      ('public.submit_shop_stock_count(uuid,uuid,integer,integer,text)', 'inventory'),
      ('public.list_shop_stock_counts(uuid)', 'inventory'),
      ('public.discard_shop_inventory(uuid,uuid,integer,text,text)', 'inventory'),
      ('public.preview_shop_products(jsonb)', 'inventory'),
      ('public.import_shop_products(jsonb)', 'inventory'),
      ('public.import_shop_opening_stock(uuid,jsonb,boolean)', 'inventory'),
      ('public.list_shop_suppliers()', 'purchases'),
      ('public.list_shop_purchases()', 'purchases'),
      ('public.list_shop_purchase_orders()', 'purchases'),
      ('public.create_shop_purchase_order(jsonb)', 'purchases'),
      ('public.receive_shop_purchase(jsonb)', 'purchases'),
      ('public.receive_shop_purchase_order(uuid,jsonb)', 'purchases'),
      ('public.receive_shop_purchase_shipment(uuid,jsonb)', 'purchases'),
      ('bakery_private.receive_shop_purchase_internal(jsonb)', 'purchases')
    ) policy(signature, capability)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if length(definition) - length(replace(definition, original, '')) <> length(original) then
      raise exception 'Unexpected authorization guard in %', endpoint.signature;
    end if;
    execute replace(definition, original, format('bakery_private.require_staff(%L)', endpoint.capability));
  end loop;
end
$$;

-- The full report still shows saved cost. Narrow role responses never inherit
-- it through an old counter RPC that requests the original staff projection.
do $$
declare
  definition text := pg_get_functiondef('bakery_private.order_data(public.orders,boolean)'::regprocedure);
  original constant text := 'case when p_show_cost then line.unit_cost else 0 end';
begin
  if strpos(definition, original) = 0 then
    raise exception 'Expected order cost projection was not found';
  end if;
  execute replace(definition, original,
    'case when p_show_cost and public.is_admin() then line.unit_cost else 0 end');
end
$$;

do $$
declare
  definition text := pg_get_functiondef('public.list_products(boolean)'::regprocedure);
  original constant text := 'public.is_admin() as admin';
begin
  if strpos(definition, original) = 0 then
    raise exception 'Expected inventory catalogue projection was not found';
  end if;
  execute replace(definition, original, 'public.staff_can(''inventory'') as admin');
end
$$;

create or replace function public.list_orders(p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_full boolean := public.is_admin();
begin
  if v_user is null then
    raise exception 'Sign in to view orders.' using errcode = '42501';
  end if;
  if not coalesce(p_all, false) then
    return coalesce((
      select jsonb_agg(bakery_private.order_data(o, false) order by o.created_at desc, o.id)
      from public.orders o where o.user_id = v_user
    ), '[]'::jsonb);
  end if;

  perform bakery_private.require_staff('orders');
  return coalesce((
    select jsonb_agg(
      case
        when v_full then bakery_private.order_data(o, true)
        when o.fulfillment in ('delivery','society')
          and o.status not in ('delivered','cancelled','refunded')
          then bakery_private.order_data(o, false)
            || jsonb_build_object('customer', split_part(o.customer, '@', 1))
        else bakery_private.order_data(o, false)
          || jsonb_build_object('customer',
               case when o.fulfillment = 'counter' then 'Counter sale'
                    when o.status not in ('delivered','cancelled','refunded')
                      then split_part(o.customer, '@', 1) else '' end,
               'address', '', 'phone', '', 'instructions', '')
      end order by o.created_at desc, o.id)
    from public.orders o
    where v_full or o.fulfillment <> 'counter' or o.created_by = v_user
  ), '[]'::jsonb);
end;
$$;

-- Product photos are managed by inventory accounts. Direct order and profile
-- policies remain full-admin-only so the scoped list above cannot be bypassed.
alter policy product_images_staff_select on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_insert on storage.objects
  with check (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_update on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')))
  with check (bucket_id = 'product-images' and (select public.staff_can('inventory')));
alter policy product_images_staff_delete on storage.objects
  using (bucket_id = 'product-images' and (select public.staff_can('inventory')));

-- Inventory purchase lists include invoice/receipt amounts needed to receive
-- a shipment. Supplier balances, customer finances and reports remain closed.
-- Account tender on the counter uses an audited, exact lookup for limited roles.
create or replace function public.counter_retail_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('counter');
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  return jsonb_build_object('units', coalesce((
    select jsonb_agg(to_jsonb(u) order by u.product_id, u.label, u.id)
    from bakery_private.counter_units u
  ), '[]'::jsonb), 'accounts', coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
      'email', u.email, 'limit', a.credit_limit,
      'udhar_balance', bakery_private.retail_account_balance(a.id, false),
      'store_credit', bakery_private.retail_account_balance(a.id, true))
      order by lower(coalesce(nullif(p.name, ''), u.email)), a.id)
    from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
    left join public.profiles p on p.id = a.user_id
    where public.staff_can('accounting')
  ), '[]'::jsonb));
end;
$$;

create function public.lookup_counter_customer(p_email text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_account jsonb;
begin
  perform bakery_private.require_staff('counter');
  if not bakery_private.flag('retail_counter')
    or length(trim(coalesce(p_email, ''))) not between 3 and 254 then
    return null;
  end if;
  select jsonb_build_object(
    'id', a.id, 'customer', coalesce(nullif(p.name, ''), u.email),
    'email', u.email, 'limit', a.credit_limit,
    'udhar_balance', bakery_private.retail_account_balance(a.id, false),
    'store_credit', bakery_private.retail_account_balance(a.id, true)
  ) into v_account
  from bakery_private.shop_credit_accounts a join auth.users u on u.id = a.user_id
  left join public.profiles p on p.id = a.user_id
  where lower(u.email) = lower(trim(p_email))
    and not bakery_private.has_staff_identity(u.id)
    and (a.credit_limit > 0 or bakery_private.retail_account_balance(a.id, true) > 0);
  if v_account is not null then
    perform bakery_private.audit('counter.account_looked_up', (v_account ->> 'id')::uuid);
  end if;
  return v_account;
end;
$$;
revoke all on function public.lookup_counter_customer(text) from public, anon, authenticated, service_role;
grant execute on function public.lookup_counter_customer(text) to authenticated;

-- Do not let one client delete an active or disabled staff identity through
-- the customer account flow. Also exclude staff from approval as new debtors.
do $$
declare
  definition text;
  signature text;
begin
  foreach signature in array array['public.customer_account_deletion_available()', 'public.delete_customer_account(uuid)'] loop
    definition := pg_get_functiondef(signature::regprocedure);
    if strpos(definition, 'public.is_admin()') = 0 then
      raise exception 'Expected staff identity guard was not found in %', signature;
    end if;
    execute replace(definition, 'public.is_admin()', 'bakery_private.has_staff_identity(auth.uid())');
  end loop;
  definition := pg_get_functiondef('public.approve_shop_credit(text,bigint)'::regprocedure);
  if strpos(definition, 'exists (select 1 from public.roles where user_id = v_user and role = ''admin'')') = 0 then
    raise exception 'Expected debtor role guard was not found';
  end if;
  execute replace(definition, 'exists (select 1 from public.roles where user_id = v_user and role = ''admin'')',
    'bakery_private.has_staff_identity(v_user)');

  definition := pg_get_functiondef(
    'public.record_counter_item_return(uuid,uuid,jsonb,text,jsonb,uuid,bigint,bigint)'::regprocedure
  );
  if strpos(definition, 'if not bakery_private.flag(''retail_counter'') then') = 0 then
    raise exception 'Expected counter return validation was not found';
  end if;
  execute replace(definition, 'if not bakery_private.flag(''retail_counter'') then',
    'if p_store_credit_account is not null then
    perform bakery_private.require_staff(''accounting'');
  end if;
  if not bakery_private.flag(''retail_counter'') then');
end
$$;
