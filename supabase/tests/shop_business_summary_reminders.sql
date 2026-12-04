begin;

insert into auth.users (id,email,raw_user_meta_data) values
  ('a1400000-0000-4000-8000-000000000001','owner-summary@example.invalid','{"name":"Summary fixture owner"}'),
  ('a1400000-0000-4000-8000-000000000002','buyer-reminders@example.invalid','{"name":"Summary fixture buyer"}'),
  ('a1400000-0000-4000-8000-000000000003','cashier-reminders@example.invalid','{}'),
  ('a1400000-0000-4000-8000-000000000004','inventory-reminders@example.invalid','{}');
insert into public.roles (user_id,role) values ('a1400000-0000-4000-8000-000000000001','admin');
insert into bakery_private.staff_members(user_id,role,active) values
 ('a1400000-0000-4000-8000-000000000001','owner',true),
 ('a1400000-0000-4000-8000-000000000003','cashier',true),
 ('a1400000-0000-4000-8000-000000000004','inventory',true);
insert into public.suppliers(id,name) values ('a1400000-0000-4000-8000-000000000010','Summary fixture supplier');
insert into bakery_private.shop_credit_accounts(id,user_id,credit_limit)
values ('a1400000-0000-4000-8000-000000000011','a1400000-0000-4000-8000-000000000002',50000);
insert into public.categories(id,name) values ('a1400000-0000-4000-8000-000000000013','Summary fixture category');
insert into public.products(id,category_id,name,price,mrp,cost,low_stock) values
 ('a1400000-0000-4000-8000-000000000014','a1400000-0000-4000-8000-000000000013','Summary fixture product',8000,8000,1000,1);
insert into public.inventory_batches(id,product_id,quantity,expires_at) values
 ('a1400000-0000-4000-8000-000000000015','a1400000-0000-4000-8000-000000000014',1,now()+interval '1 day');

do $$
declare
  business_day date := (now() at time zone 'Asia/Kolkata')::date - 2;
  day_start timestamptz := business_day::timestamp at time zone 'Asia/Kolkata';
begin
  insert into public.inventory_purchases(id,request_id,request_payload,supplier_id,invoice_number,purchased_on,total)
  values ('a1400000-0000-4000-8000-000000000012','a1400000-0000-4000-8000-000000000020','{}',
    'a1400000-0000-4000-8000-000000000010','summary-fixture-invoice',business_day-1,12000);
  insert into bakery_private.shop_supplier_payment_entries(id,purchase_id,occurred_on,amount,reference) values
    ('a1400000-0000-4000-8000-000000000021','a1400000-0000-4000-8000-000000000012',business_day,4000,'summary-fixture-partial-payment');
  insert into bakery_private.shop_credit_entries(id,account_id,occurred_on,amount,reference) values
    ('a1400000-0000-4000-8000-000000000022','a1400000-0000-4000-8000-000000000011',business_day-1,9000,'summary-fixture-udhar'),
    ('a1400000-0000-4000-8000-000000000023','a1400000-0000-4000-8000-000000000011',business_day,-2000,'summary-fixture-partial-repayment'),
    ('a1400000-0000-4000-8000-000000000024','a1400000-0000-4000-8000-000000000011',business_day+1,-500,'summary-fixture-later-repayment');
  insert into bakery_private.shop_expense_entries(id,occurred_on,amount,category,reference)
  values ('a1400000-0000-4000-8000-000000000025',business_day,200,'supplies','summary-fixture-expense');

  insert into public.orders (id,request_id,request_payload,fulfillment,status,payment,paid,subtotal,created_at) values
    ('a1400000-0000-4000-8000-000000000030','summary-counter','{}','counter','delivered','cash',true,8000,day_start),
    ('a1400000-0000-4000-8000-000000000031','summary-online','{}','pickup','delivered','upi',true,3000,day_start),
    ('a1400000-0000-4000-8000-000000000032','summary-previous-day','{}','counter','delivered','card',true,2050,day_start-interval '1 second'),
    ('a1400000-0000-4000-8000-000000000033','summary-pending','{}','pickup','placed','cash',false,1000,day_start),
    ('a1400000-0000-4000-8000-000000000034','summary-cancelled','{}','pickup','refunded','card',false,1250,day_start-interval '1 day');
  insert into public.payments(id,order_id,provider,method,status,amount,paid_at) values
    ('a1400000-0000-4000-8000-000000000040','a1400000-0000-4000-8000-000000000030','manual','cash','paid',8000,day_start),
    ('a1400000-0000-4000-8000-000000000041','a1400000-0000-4000-8000-000000000031','manual','upi','paid',3000,day_start),
    ('a1400000-0000-4000-8000-000000000042','a1400000-0000-4000-8000-000000000032','manual','card','paid',2050,day_start-interval '1 second'),
    ('a1400000-0000-4000-8000-000000000043','a1400000-0000-4000-8000-000000000034','manual','card','refunded',1250,day_start-interval '1 day');
  insert into public.order_status_history(order_id,status,at) values
    ('a1400000-0000-4000-8000-000000000030','delivered',day_start),
    ('a1400000-0000-4000-8000-000000000031','delivered',day_start),
    ('a1400000-0000-4000-8000-000000000032','delivered',day_start-interval '1 second');
  insert into public.order_items(order_id,product_id,name,quantity,unit_price,unit_cost) values
    ('a1400000-0000-4000-8000-000000000030','a1400000-0000-4000-8000-000000000014','Summary fixture product',1,8000,1000),
    ('a1400000-0000-4000-8000-000000000031','a1400000-0000-4000-8000-000000000014','Summary fixture product',1,3000,700);
  insert into public.refunds(payment_id,amount,recorded_at)
  values ('a1400000-0000-4000-8000-000000000042',2050,day_start+interval '1 hour'),
    ('a1400000-0000-4000-8000-000000000043',1250,day_start+interval '1 hour');
end;
$$;

set local role authenticated;
do $$
declare
  member uuid;
begin
  foreach member in array array[
    'a1400000-0000-4000-8000-000000000002'::uuid,
    'a1400000-0000-4000-8000-000000000003'::uuid,
    'a1400000-0000-4000-8000-000000000004'::uuid
  ] loop
    perform set_config('request.jwt.claim.sub',member::text,true);
    begin
      perform public.get_bakery_business_day(current_date);
      raise exception 'Restricted role accessed daily financial figures';
    exception when insufficient_privilege then null; end;
    begin
      perform public.list_shop_payment_reminders();
      raise exception 'Restricted role listed reminder targets';
    exception when insufficient_privilege then null; end;
    begin
      perform public.get_shop_payment_reminder_history('customer','a1400000-0000-4000-8000-000000000011');
      raise exception 'Restricted role accessed private payment history';
    exception when insufficient_privilege then null; end;
    begin
      perform public.configure_shop_payment_reminder('customer','a1400000-0000-4000-8000-000000000011',current_date,3,'en',true);
      raise exception 'Restricted role configured reminders';
    exception when insufficient_privilege then null; end;
  end loop;
end;
$$;

select set_config('request.jwt.claim.sub','a1400000-0000-4000-8000-000000000001',true);
do $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
  report_day date := today - 2;
  customer uuid := 'a1400000-0000-4000-8000-000000000011';
  invoice uuid := 'a1400000-0000-4000-8000-000000000012';
  request uuid := 'a1400000-0000-4000-8000-000000000050';
  report jsonb;
  draft jsonb;
  rows jsonb;
begin
  perform public.set_bakery_analytics_enabled(true);
  perform public.set_bakery_owner_day_goals(report_day,20000,6000);
  report := public.get_bakery_business_day(report_day);
  if not report @> '{"gross_sales_paise":11000,"counter_sales_paise":8000,"online_sales_paise":3000,
    "gross_profit_paise":7250,"recorded_expenses_paise":200,"estimated_operating_profit_paise":7050,
    "cash_collections_paise":8000,"upi_collections_paise":3000,"card_collections_paise":0,
    "udhar_outstanding_paise":7000,"suppliers_outstanding_paise":8000,"return_count":2,"payment_returns_paise":3300,
    "net_revenue_paise":8950,"refunds_paise":2050,"revenue_goal_paise":20000,"margin_goal_bps":6000}'::jsonb then
    raise exception 'Financial day or business-date boundary did not reconcile: %', report;
  end if;
  if (report->>'expiring_products')::integer < 1 or (report->>'low_stock_products')::integer < 1
      or (report->>'open_orders')::integer < 1 then
    raise exception 'Daily report omitted stock and order alerts';
  end if;

  begin
    perform public.configure_shop_payment_reminder('customer',customer,today,2,'hi',true);
    raise exception 'Reminder schedule allowed excessive cadence';
  exception when invalid_parameter_value then null; end;
  perform public.configure_shop_payment_reminder('customer',customer,today-1,7,'gu',false);
  begin
    perform public.prepare_shop_payment_reminder('customer',customer,request);
    raise exception 'Missing payment-reminder consent was ignored';
  exception when invalid_parameter_value then null; end;
  perform public.configure_shop_payment_reminder('customer',customer,today+1,7,'gu',true);
  begin
    perform public.prepare_shop_payment_reminder('customer',customer,request);
    raise exception 'Reminder was prepared before the account was due';
  exception when invalid_parameter_value then null; end;
  perform public.configure_shop_payment_reminder('customer',customer,today-1,7,'gu',true);
  perform public.configure_shop_payment_reminder('supplier',invoice,today-2,7,'hi',true);
  rows := public.list_shop_payment_reminders();
  if not rows @> jsonb_build_array(
    jsonb_build_object('target_id',customer,'outstanding',6500,'ready',true,'overdue_days',1),
    jsonb_build_object('target_id',invoice,'outstanding',8000,'ready',true,'overdue_days',2)
  ) then
    raise exception 'Payable and receivable reminder schedules did not reconcile: %', rows;
  end if;
  draft := public.prepare_shop_payment_reminder('customer',customer,request);
  if not draft @> '{"outstanding":6500,"locale":"gu","overdue_days":1}'::jsonb
    or draft is distinct from public.prepare_shop_payment_reminder('customer',customer,request) then
    raise exception 'Customer reminder draft or retry did not reuse the same snapshot: %', draft;
  end if;
  begin
    perform public.prepare_shop_payment_reminder('customer',customer,gen_random_uuid());
    raise exception 'Duplicate reminder was prepared during cooldown';
  exception when sqlstate 'PT409' then null; end;
  begin
    perform public.prepare_shop_payment_reminder('supplier',invoice,request);
    raise exception 'Draft request identifier replayed against another account';
  exception when sqlstate 'PT409' then null; end;
  if not public.prepare_shop_payment_reminder('supplier',invoice,gen_random_uuid()) @> '{"outstanding":8000,"locale":"hi"}'::jsonb then
    raise exception 'Supplier reminder did not preserve the outstanding amount and language';
  end if;
  if jsonb_array_length(public.get_shop_payment_reminder_history('customer',customer)->'drafts') <> 1
    or jsonb_array_length(public.get_shop_payment_reminder_history('customer',customer)->'payments') <> 2
    or jsonb_array_length(public.get_shop_payment_reminder_history('supplier',invoice)->'payments') <> 1 then
    raise exception 'Reminder history omitted prior drafts or partial payments';
  end if;
  perform public.configure_shop_payment_reminder('customer',customer,today-1,7,'gu',false);
  begin
    perform public.prepare_shop_payment_reminder('customer',customer,request);
    raise exception 'An old request replayed after reminder consent was withdrawn';
  exception when invalid_parameter_value then null; end;

  perform public.record_shop_supplier_payment(gen_random_uuid(),invoice,today,8000,'summary-fixture-final-repayment');
  if not public.get_shop_payment_reminder_history('supplier',invoice) @> '{"outstanding":0}'::jsonb then
    raise exception 'The prepared state did not reflect a subsequent full supplier payment';
  end if;
  begin
    perform public.prepare_shop_payment_reminder('supplier',invoice,gen_random_uuid());
    raise exception 'Settled invoice could still prepare a reminder';
  exception when invalid_parameter_value then null; end;
end;
$$;

rollback;
