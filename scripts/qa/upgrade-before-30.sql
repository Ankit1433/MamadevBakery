-- Preserve real records introduced after the first hosted baseline.
begin;

insert into public.store_settings (key, value) values ('advanced_pos', 'true')
on conflict (key) do update set value = excluded.value;

set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000003';
do $$
declare
  receipt jsonb;
  credit_account uuid;
  business_day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  receipt := public.sync_offline_counter(
    '91000000-0000-0000-0000-000000000008', auth.uid(),
    '{"91000000-0000-0000-0000-000000000005":2}',
    '{"91000000-0000-0000-0000-000000000005":5000}'
  );
  perform public.record_counter_return((receipt ->> 'id')::uuid, 'v1.2 historical counter return');
  credit_account := public.approve_shop_credit('upgrade-buyer@example.invalid', 25000);
  perform public.record_shop_credit_entry(
    '91000000-0000-0000-0000-000000000009', credit_account,
    business_day, 3000, 'v1.2 historical credit sale'
  );
end;
$$;
reset role;

alter view bakery_upgrade_qa.live_records rename to legacy_records;
create view bakery_upgrade_qa.live_records as
  select * from bakery_upgrade_qa.legacy_records
  union all select 'offline counter upload', to_jsonb(u)
  from bakery_private.offline_counter_uploads u
  where u.client_id = '91000000-0000-0000-0000-000000000008'
  union all select 'counter credit note', to_jsonb(n)
  from bakery_private.counter_credit_notes n join bakery_private.offline_counter_uploads u using (order_id)
  where u.client_id = '91000000-0000-0000-0000-000000000008'
  union all select 'counter refund', to_jsonb(r)
  from public.refunds r join bakery_private.counter_credit_notes n on n.refund_id = r.id
  join bakery_private.offline_counter_uploads u using (order_id)
  where u.client_id = '91000000-0000-0000-0000-000000000008'
  union all select 'credit account', to_jsonb(a)
  from bakery_private.shop_credit_accounts a
  where a.user_id = '91000000-0000-0000-0000-000000000001'
  union all select 'credit entry', to_jsonb(e)
  from bakery_private.shop_credit_entries e
  where e.id = '91000000-0000-0000-0000-000000000009';

truncate bakery_upgrade_qa.previous_records;
insert into bakery_upgrade_qa.previous_records select * from bakery_upgrade_qa.live_records;
commit;
