\set ON_ERROR_STOP on
begin;
insert into auth.users (id, email) values
  ('96100000-0000-0000-0000-000000000001', 'weekly-staff@example.invalid'),
  ('96100000-0000-0000-0000-000000000002', 'weekly-buyer@example.invalid');
insert into public.roles (user_id, role) values ('96100000-0000-0000-0000-000000000001', 'admin');

set local role authenticated;
set local request.jwt.claim.sub = '96100000-0000-0000-0000-000000000001';
select public.save_growth_flags('{"recurring_orders":true}');
do $$
begin
  begin
    perform public.generate_due_growth_recurring();
    raise exception 'Staff can invoke the service automation endpoint';
  exception when insufficient_privilege then null;
  end;
end;
$$;

set local request.jwt.claim.sub = '96100000-0000-0000-0000-000000000002';
select set_config('growth.due_good', public.submit_growth_recurring(jsonb_build_object(
  'next_on', (now() at time zone 'Asia/Kolkata')::date, 'fulfillment','pickup',
  'items','{"20000000-0000-0000-0000-000000000001":1}'::jsonb,'consent',true
))::text, true);
select set_config('growth.due_bad', public.submit_growth_recurring(jsonb_build_object(
  'next_on', (now() at time zone 'Asia/Kolkata')::date, 'fulfillment','pickup',
  'items','{"20000000-0000-0000-0000-000000000001":99}'::jsonb,'consent',true
))::text, true);
select set_config('growth.due_cancelled', public.submit_growth_recurring(jsonb_build_object(
  'next_on', (now() at time zone 'Asia/Kolkata')::date, 'fulfillment','pickup',
  'items','{"20000000-0000-0000-0000-000000000001":1}'::jsonb,'consent',true
))::text, true);

set local request.jwt.claim.sub = '96100000-0000-0000-0000-000000000001';
select public.review_growth_recurring(current_setting('growth.due_good')::uuid, true);
select public.review_growth_recurring(current_setting('growth.due_bad')::uuid, true);
select public.review_growth_recurring(current_setting('growth.due_cancelled')::uuid, true);
set local request.jwt.claim.sub = '96100000-0000-0000-0000-000000000002';
select public.cancel_growth_recurring(current_setting('growth.due_cancelled')::uuid);

reset role;
insert into public.subscriptions (user_id, schedule, items, active, approved, next_on)
values ('96100000-0000-0000-0000-000000000002', '{"fulfillment":"pickup"}',
  '{"20000000-0000-0000-0000-000000000001":1}', true, true, (now() at time zone 'Asia/Kolkata')::date);
set local role service_role;
set local request.jwt.claim.sub = '';
do $$
declare
  v_result jsonb := public.generate_due_growth_recurring(10);
begin
  if jsonb_array_length(v_result) <> 2
    or not exists(select 1 from jsonb_array_elements(v_result) r
      where r ->> 'plan_id' = current_setting('growth.due_good') and r ->> 'result' = 'created')
    or not exists(select 1 from jsonb_array_elements(v_result) r
      where r ->> 'plan_id' = current_setting('growth.due_bad') and r ->> 'result' = 'retry')
    or public.generate_due_growth_recurring(10) <> '[]'::jsonb then
    raise exception 'Failed recurring plan did not isolate and back off, or due work ran twice: %', v_result;
  end if;
end;
$$;

reset role;
do $$
begin
  if (select count(*) from public.orders
      where user_id = '96100000-0000-0000-0000-000000000002' and payment = 'cash') <> 1
    or not exists (select 1 from public.subscriptions
      where id = current_setting('growth.due_good')::uuid
      and last_order_id is not null and next_on = (now() at time zone 'Asia/Kolkata')::date + 7)
  then
    raise exception 'Automated recurring order was not owned by its buyer or advanced incorrectly';
  end if;
end;
$$;
rollback;
