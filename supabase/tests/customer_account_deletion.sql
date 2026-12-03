\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('97000000-0000-0000-0000-000000000001', 'qa-deletion@example.invalid', '{"name":"Delete Me"}'),
  ('97000000-0000-0000-0000-000000000002', 'qa-account-staff@example.invalid', '{"name":"Keep Staff"}'),
  ('97000000-0000-0000-0000-000000000003', 'qa-account-other@example.invalid', '{"name":"Keep Customer"}');
insert into public.roles (user_id, role) values ('97000000-0000-0000-0000-000000000002', 'admin');

insert into public.orders (
  id, user_id, created_by, request_id, request_payload, fulfillment, status,
  payment, subtotal, customer, address, phone, instructions
) values (
  '97000000-0000-0000-0000-000000000004',
  '97000000-0000-0000-0000-000000000001', '97000000-0000-0000-0000-000000000001',
  'privacy-qa', '{"instructions":"Private instructions"}', 'delivery', 'placed', 'cash',
  4500, 'Delete Me', 'Private address', '+910000000001', 'Private instructions'
);
insert into public.deliveries (order_id, contact, proof_path)
values ('97000000-0000-0000-0000-000000000004', '+910000000001', 'private-proof');
insert into public.bulk_order_requests (id, user_id, message, contact)
values ('97000000-0000-0000-0000-000000000005', '97000000-0000-0000-0000-000000000001',
  'Private request', '+910000000001');
insert into public.notifications (user_id, title, body)
values ('97000000-0000-0000-0000-000000000001', 'Private notice', 'Private body');

do $$
begin
  if has_function_privilege('anon', 'public.delete_customer_account(uuid)', 'EXECUTE') then
    raise exception 'Unauthenticated account deletion is available';
  end if;
end
$$;

set local role authenticated;
set local request.jwt.claim.sub = '97000000-0000-0000-0000-000000000001';
select set_config('request.jwt.claims', jsonb_build_object('amr', jsonb_build_array(
  jsonb_build_object('method', 'password', 'timestamp', extract(epoch from now()) - 180)
))::text, true);

do $$
begin
  if not public.customer_account_deletion_available() then
    raise exception 'A customer cannot access their own deletion workflow';
  end if;
  begin
    perform public.delete_customer_account('97000000-0000-0000-0000-000000000001');
    raise exception 'An old password authentication authorized deletion';
  exception when sqlstate 'PT422' then null;
  end;
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('amr', jsonb_build_array(
  jsonb_build_object('method', 'password', 'timestamp', floor(extract(epoch from now())))
))::text, true);

do $$
begin
  begin
    perform public.delete_customer_account('97000000-0000-0000-0000-000000000003');
    raise exception 'A customer could delete another account';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.delete_customer_account('97000000-0000-0000-0000-000000000001');
    raise exception 'An account with an active delivery was deleted';
  exception when sqlstate 'PT409' then null;
  end;
end
$$;

set local request.jwt.claim.sub = '97000000-0000-0000-0000-000000000002';
do $$
begin
  if public.customer_account_deletion_available() then
    raise exception 'Staff account deletion is exposed';
  end if;
  begin
    perform public.delete_customer_account('97000000-0000-0000-0000-000000000002');
    raise exception 'A staff account was deleted by the customer workflow';
  exception when insufficient_privilege then null;
  end;
end
$$;

reset role;
update public.orders set status = 'delivered', paid = true
where id = '97000000-0000-0000-0000-000000000004';
set local role authenticated;
set local request.jwt.claim.sub = '97000000-0000-0000-0000-000000000001';
select public.delete_customer_account('97000000-0000-0000-0000-000000000001');

do $$
begin
  if public.customer_account_deletion_available() or exists (select 1 from public.orders
    where id = '97000000-0000-0000-0000-000000000004') then
    raise exception 'The previous customer token retained account access';
  end if;
end
$$;

reset role;
do $$
begin
  if exists (select 1 from auth.users where id = '97000000-0000-0000-0000-000000000001')
    or exists (select 1 from public.customers where user_id = '97000000-0000-0000-0000-000000000001')
    or exists (select 1 from public.notifications where title = 'Private notice')
    or (select count(*) from auth.users where id in (
      '97000000-0000-0000-0000-000000000002', '97000000-0000-0000-0000-000000000003')) <> 2 then
    raise exception 'Customer deletion failed to remove only the selected identity and preferences';
  end if;
  if not exists (select 1 from public.orders o join public.deliveries d on d.order_id = o.id
    where o.id = '97000000-0000-0000-0000-000000000004' and o.user_id is null
      and o.created_by is null and o.customer = '' and o.address = '' and o.phone = ''
      and o.instructions = '' and o.request_payload = '{}' and o.total = 4500 and o.paid
      and d.contact = '' and d.proof_path is null) then
    raise exception 'Deletion leaked personal order details or removed sales data';
  end if;
  if not exists (select 1 from public.bulk_order_requests
    where id = '97000000-0000-0000-0000-000000000005' and user_id is null and status = 'closed'
      and contact = '' and message = 'Customer account removed') then
    raise exception 'Deletion left contact information in a bulk request';
  end if;
end
$$;

rollback;
