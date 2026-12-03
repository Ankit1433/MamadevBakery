-- This fixture runs only in the disposable upgrade database.
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('91000000-0000-0000-0000-000000000001', 'upgrade-buyer@example.invalid', '{"name":"Upgrade Buyer"}'),
  ('91000000-0000-0000-0000-000000000002', 'upgrade-peer@example.invalid', '{"name":"Upgrade Peer"}'),
  ('91000000-0000-0000-0000-000000000003', 'upgrade-staff@example.invalid', '{"name":"Upgrade Staff"}');
insert into public.roles (user_id, role)
values ('91000000-0000-0000-0000-000000000003', 'admin');

insert into public.products (id, category_id, name, price, mrp, cost)
values ('91000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000001',
        'Retained Bakery Fixture', 5000, 5500, 2000);
insert into public.inventory_batches (id, product_id, quantity, expires_at) values
  ('91000000-0000-0000-0000-000000000006', '91000000-0000-0000-0000-000000000005', 8, now() + interval '2 days'),
  ('91000000-0000-0000-0000-000000000007', '91000000-0000-0000-0000-000000000005', 10, now() + interval '4 days');

set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000001';
insert into public.customer_addresses (id, label, line, phone, zone_id)
values ('91000000-0000-0000-0000-000000000004', 'Saved address', '12 Udhna Gam, Surat', '+919000000199',
        '30000000-0000-0000-0000-000000000001');
select public.place_order('{
  "request_id":"upgrade-existing-pickup", "fulfillment":"pickup", "payment":"cash",
  "items":{"91000000-0000-0000-0000-000000000005":2}
}'::jsonb)->>'id' as pickup_id;

set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000003';
select public.place_order('{
  "request_id":"upgrade-existing-counter", "fulfillment":"counter", "payment":"cash",
  "items":{"91000000-0000-0000-0000-000000000005":1}
}'::jsonb)->>'id' as counter_id;
reset role;

-- Snapshot actual rows rather than recomputing expected totals with the new
-- application code. Additional columns and tables may appear after upgrade.
create schema bakery_upgrade_qa;
create view bakery_upgrade_qa.live_records as
  select 'account' as kind, to_jsonb(u) as payload from auth.users u
  where u.id in ('91000000-0000-0000-0000-000000000001', '91000000-0000-0000-0000-000000000002',
                 '91000000-0000-0000-0000-000000000003')
  union all select 'role', to_jsonb(r) from public.roles r
  where r.user_id in ('91000000-0000-0000-0000-000000000001', '91000000-0000-0000-0000-000000000002',
                      '91000000-0000-0000-0000-000000000003')
  union all select 'address', to_jsonb(a) from public.customer_addresses a
  where a.id = '91000000-0000-0000-0000-000000000004'
  union all select 'product', to_jsonb(p) from public.products p
  where p.id = '91000000-0000-0000-0000-000000000005'
  union all select 'batch', to_jsonb(b) from public.inventory_batches b
  where b.product_id = '91000000-0000-0000-0000-000000000005'
  union all select 'stock movement', to_jsonb(m) from public.inventory_movements m
  where m.product_id = '91000000-0000-0000-0000-000000000005'
  union all select 'order', to_jsonb(o) from public.orders o
  where o.request_id in ('upgrade-existing-pickup', 'upgrade-existing-counter')
  union all select 'order item', to_jsonb(i) from public.order_items i join public.orders o on o.id = i.order_id
  where o.request_id in ('upgrade-existing-pickup', 'upgrade-existing-counter')
  union all select 'order activity', to_jsonb(h) from public.order_status_history h join public.orders o on o.id = h.order_id
  where o.request_id in ('upgrade-existing-pickup', 'upgrade-existing-counter')
  union all select 'payment', to_jsonb(p) from public.payments p join public.orders o on o.id = p.order_id
  where o.request_id in ('upgrade-existing-pickup', 'upgrade-existing-counter');

create table bakery_upgrade_qa.previous_records as select * from bakery_upgrade_qa.live_records;
commit;
