-- Exercise the v1.2 client contracts against the upgraded schema.
begin;
set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000003';
do $$
declare
  receipt jsonb;
  note jsonb;
  credit_account uuid;
  business_day date := (now() at time zone 'Asia/Kolkata')::date;
begin
  receipt := public.sync_offline_counter(
    '91000000-0000-0000-0000-000000000008', auth.uid(),
    '{"91000000-0000-0000-0000-000000000005":2}',
    '{"91000000-0000-0000-0000-000000000005":5000}'
  );
  note := public.record_counter_return((receipt ->> 'id')::uuid, 'v1.2 historical counter return');
  if receipt ->> 'status' is distinct from 'refunded' or
     (note ->> 'amount')::integer is distinct from 10000 or
     note is distinct from public.get_counter_credit_note((receipt ->> 'id')::uuid) then
    raise exception 'Upgrade broke a historical offline settlement or credit-note retry';
  end if;
  select (value ->> 'id')::uuid into strict credit_account
  from jsonb_array_elements(public.shop_financial_snapshot() -> 'credit_accounts')
  where (value ->> 'balance')::bigint = 3000;
  perform public.record_shop_credit_entry(
    '91000000-0000-0000-0000-000000000009', credit_account,
    business_day, 3000, 'v1.2 historical credit sale'
  );
  if not exists (
    select from jsonb_array_elements(public.shop_financial_snapshot() -> 'credit_accounts')
    where (value ->> 'id')::uuid = credit_account and (value ->> 'balance')::bigint = 3000
  ) then
    raise exception 'The historical credit retry duplicated or changed the balance';
  end if;
end;
$$;

set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000002';
do $$
begin
  begin
    perform public.get_counter_credit_note(gen_random_uuid());
    raise exception 'A shopper can read historical staff notes';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.shop_financial_snapshot();
    raise exception 'A shopper can read historical ledgers';
  exception when insufficient_privilege then null;
  end;
end;
$$;
rollback;
