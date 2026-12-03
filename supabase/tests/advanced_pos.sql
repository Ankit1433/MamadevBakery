\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('97000000-0000-0000-0000-000000000001', 'pos-staff@example.invalid', '{"name":"POS Staff"}'),
  ('97000000-0000-0000-0000-000000000002', 'pos-customer@example.invalid', '{"name":"POS Customer"}'),
  ('97000000-0000-0000-0000-000000000003', 'pos-other-staff@example.invalid', '{"name":"POS Other Staff"}');
insert into public.roles (user_id, role) values
  ('97000000-0000-0000-0000-000000000001', 'admin'),
  ('97000000-0000-0000-0000-000000000003', 'admin');
insert into public.products (id, category_id, name, price, mrp, cost)
select '97000000-0000-0000-0000-000000000004', category_id, 'QA POS product', 7000, 7000, 3000
from public.products order by id limit 1;
insert into public.inventory_batches (id, product_id, quantity)
values ('97000000-0000-0000-0000-000000000005', '97000000-0000-0000-0000-000000000004', 3);

set local role authenticated;
select set_config('request.jwt.claim.sub', '97000000-0000-0000-0000-000000000001', true);
do $$
begin
  if public.advanced_pos_status() then raise exception 'POS must be off by default'; end if;
  begin
    perform public.sync_offline_counter(gen_random_uuid(), auth.uid(),
      '{"97000000-0000-0000-0000-000000000004":1}', '{"97000000-0000-0000-0000-000000000004":7000}');
    raise exception 'Disabled POS accepted a new sale.';
  exception when insufficient_privilege then null;
  end;
end;
$$;
reset role;
insert into public.store_settings (key,value) values ('advanced_pos','true'::jsonb)
on conflict (key) do update set value=excluded.value;

set local role authenticated;
select set_config('request.jwt.claim.sub', '97000000-0000-0000-0000-000000000002', true);
do $$
begin
  begin
    perform public.sync_offline_counter(gen_random_uuid(), auth.uid(),
      '{"97000000-0000-0000-0000-000000000004":1}', '{"97000000-0000-0000-0000-000000000004":7000}');
    raise exception 'Customer could settle a counter sale.';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.get_counter_credit_note(gen_random_uuid());
    raise exception 'Customer could read counter credit notes.';
  exception when insufficient_privilege then null;
  end;
  perform public.place_order(
    '{"request_id":"qa-pos-online","fulfillment":"pickup","items":{"97000000-0000-0000-0000-000000000004":1}}');
end;
$$;

select set_config('request.jwt.claim.sub', '97000000-0000-0000-0000-000000000001', true);
do $$
declare
  draft constant uuid := '97000000-0000-0000-0000-000000000006';
  cancelled constant uuid := '97000000-0000-0000-0000-000000000007';
  items constant jsonb := '{"97000000-0000-0000-0000-000000000004":2}';
  prices constant jsonb := '{"97000000-0000-0000-0000-000000000004":7000}';
  result jsonb;
  note jsonb;
  order_id uuid;
begin
  begin
    perform public.sync_offline_counter(draft, auth.uid(),
      '{"97000000-0000-0000-0000-000000000004":3}', prices);
    raise exception 'A stale draft oversold the product.';
  exception when raise_exception then
    if sqlerrm = 'A stale draft oversold the product.' then raise; end if;
  end;
  begin
    perform public.sync_offline_counter(draft, auth.uid(), items,
      '{"97000000-0000-0000-0000-000000000004":6000}');
    raise exception 'A stale draft sold at a changed price.';
  exception when sqlstate 'PT409' then null;
  end;
  result := public.sync_offline_counter(draft, auth.uid(), items, prices);
  order_id := (result ->> 'id')::uuid;
  if (result -> 'paid') is distinct from 'true'::jsonb
    or (result #>> '{quote,subtotal}')::bigint is distinct from 14000::bigint
    or (public.sync_offline_counter(draft, auth.uid(), items, prices) ->> 'id')::uuid is distinct from order_id then
    raise exception 'The offline receipt did not reconcile exactly once.';
  end if;
  begin
    perform public.cancel_offline_counter(draft, auth.uid());
    raise exception 'A completed draft could be cancelled.';
  exception when sqlstate 'PT409' then null;
  end;
  begin
    perform public.sync_offline_counter(draft, auth.uid(),
      '{"97000000-0000-0000-0000-000000000004":1}', prices);
    raise exception 'An accepted draft was editable.';
  exception when sqlstate 'PT409' then null;
  end;
  perform public.cancel_offline_counter(cancelled, auth.uid());
  perform public.cancel_offline_counter(cancelled, auth.uid());
  begin
    perform public.sync_offline_counter(cancelled, auth.uid(), items, prices);
    raise exception 'A cancelled draft was accepted.';
  exception when sqlstate 'PT409' then null;
  end;
  note := public.record_counter_return(order_id, 'QA full refund');
  if (note ->> 'amount')::bigint is distinct from 14000::bigint
    or public.record_counter_return(order_id, 'QA full refund') is distinct from note then
    raise exception 'Counter credit note was not correct and idempotent.';
  end if;
  begin
    perform public.record_counter_return(order_id, 'Different note');
    raise exception 'Credit note could be rewritten.';
  exception when sqlstate 'PT409' then null;
  end;

  perform set_config('request.jwt.claim.sub','97000000-0000-0000-0000-000000000003',true);
  begin
    perform public.sync_offline_counter(draft, auth.uid(), items, prices);
    raise exception 'Another staff account replayed an existing draft.';
  exception when insufficient_privilege then null;
  end;
end;
$$;

reset role;
do $$
begin
  if (select quantity from public.inventory_batches where id = '97000000-0000-0000-0000-000000000005') <> 0
    or (select count(*) from bakery_private.offline_counter_uploads
      where client_id = '97000000-0000-0000-0000-000000000006') <> 1
    or (select count(*) from public.refunds r join public.payments p on p.id = r.payment_id
      join bakery_private.offline_counter_uploads u on u.order_id = p.order_id
      where u.client_id = '97000000-0000-0000-0000-000000000006' and r.amount = 14000) <> 1 then
    raise exception 'Offline sell-through, credit note, or stock totals changed incorrectly.';
  end if;
end;
$$;
rollback;
