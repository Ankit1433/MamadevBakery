\set ON_ERROR_STOP on
begin;

do $$
declare
  invalid_object text;
  relation_name text;
  routine_name text;
begin
  select c.relname into invalid_object
  from pg_catalog.pg_class c
  where c.relnamespace = 'public'::regnamespace
    and c.relkind in ('r', 'p')
    and not c.relrowsecurity
    and not exists (
      select 1 from pg_catalog.pg_depend d
      where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e'
    )
  limit 1;
  if found then
    raise exception 'Public table % is missing row-level security', invalid_object;
  end if;

  select p.oid::regprocedure::text into invalid_object
  from pg_catalog.pg_proc p
  where p.pronamespace in ('public'::regnamespace, 'bakery_private'::regnamespace)
    and p.prosecdef
    and not coalesce('search_path=""' = any(p.proconfig), false)
    and not exists (
      select 1 from pg_catalog.pg_depend d
      where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
    )
  limit 1;
  if found then
    raise exception 'Security-definer function % needs an empty search path', invalid_object;
  end if;

  if has_schema_privilege('anon', 'bakery_private', 'USAGE')
      or has_schema_privilege('authenticated', 'bakery_private', 'USAGE') then
    raise exception 'The private schema is exposed to the client role';
  end if;

  select c.oid::regclass::text into invalid_object
  from pg_catalog.pg_class c
  where c.relnamespace = 'bakery_private'::regnamespace
    and c.relkind in ('r', 'p')
    and (
      not c.relrowsecurity
      or has_table_privilege('anon', c.oid, 'DELETE, TRUNCATE')
      or has_table_privilege('authenticated', c.oid, 'DELETE, TRUNCATE')
      or has_any_column_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE')
      or has_any_column_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE')
    )
  limit 1;
  if found then
    raise exception 'Private table % is missing row security or has client grants', invalid_object;
  end if;

  foreach relation_name in array array[
    'roles', 'orders', 'payments', 'refunds', 'inventory_batches',
    'inventory_movements', 'store_settings', 'audit_logs'
  ]
  loop
    if has_table_privilege('anon', format('public.%I', relation_name), 'DELETE, TRUNCATE')
      or has_table_privilege('authenticated', format('public.%I', relation_name), 'DELETE, TRUNCATE')
      or has_any_column_privilege('anon', format('public.%I', relation_name), 'INSERT, UPDATE')
      or has_any_column_privilege('authenticated', format('public.%I', relation_name), 'INSERT, UPDATE')
    then
      raise exception 'Client roles have mutations on server-managed table %', relation_name;
    end if;
  end loop;

  if has_column_privilege('anon', 'public.products', 'cost', 'SELECT')
      or has_column_privilege('authenticated', 'public.products', 'cost', 'SELECT') then
    raise exception 'Clients must use the restricted catalogue RPC for product costs';
  end if;

  foreach relation_name in array array[
    'payments', 'refunds', 'payment_webhook_events', 'inventory_batches',
    'inventory_movements', 'store_settings', 'audit_logs', 'cash_movements',
    'cash_closings', 'suppliers', 'inventory_purchases', 'inventory_purchase_items'
  ]
  loop
    if has_any_column_privilege('anon', format('public.%I', relation_name), 'SELECT')
      or has_any_column_privilege(
        'authenticated', format('public.%I', relation_name), 'SELECT'
      ) then
      raise exception 'Client roles can directly read protected table %', relation_name;
    end if;
  end loop;

  foreach routine_name in array array[
    'public.confirm_razorpay_capture(text,text,text,bigint,text)',
    'public.list_razorpay_reconciliation()',
    'public.generate_due_growth_recurring(integer)',
    'public.claim_bakery_notification_deliveries(integer)'
  ]
  loop
    if has_function_privilege('anon', routine_name, 'EXECUTE')
      or has_function_privilege('authenticated', routine_name, 'EXECUTE')
      or not has_function_privilege('service_role', routine_name, 'EXECUTE') then
      raise exception 'Unexpected client or worker permissions for %', routine_name;
    end if;
  end loop;
end
$$;

insert into auth.users (id, email, raw_user_meta_data)
values (
  '90000000-0000-0000-0000-000000000060',
  'qa-profile-role@example.invalid',
  '{"name":"QA Profile","role":"admin","is_admin":true}'
);
set local role authenticated;
set local request.jwt.claim.sub = '90000000-0000-0000-0000-000000000060';
do $$
begin
  if public.is_admin() then
    raise exception 'User-editable profile metadata conferred staff permissions';
  end if;
end
$$;

rollback;
