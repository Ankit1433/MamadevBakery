#!/usr/bin/env bash
set -euo pipefail

[[ "${BAKERY_QA_DATABASE:-}" == bakery_retail_races ]]
: "${BAKERY_QA_CONTAINER:?Run the retail race via db-docker.sh}"
psql=("${BAKERY_PSQL:?Set the disposable database client}" -X -v ON_ERROR_STOP=1)
work=$(mktemp -d)
first_staff=94500000-0000-0000-0000-000000000001
second_staff=94500000-0000-0000-0000-000000000002
customer=94500000-0000-0000-0000-000000000003
peer=94500000-0000-0000-0000-000000000011
retail_item=94500000-0000-0000-0000-000000000004
source_item=94500000-0000-0000-0000-000000000005

cleanup() {
  local status=$?
  for pid in "${first_pid:-}" "${second_pid:-}"; do
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
  done
  if ((status != 0)); then
    for log in "$work"/*.log; do
      if [[ -f "$log" ]]; then cat "$log" >&2; fi
    done
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT

wait_for() {
  local statement=$1 attempt
  for attempt in {1..100}; do
    if [[ "$("${psql[@]}" -Atc "$statement")" == t ]]; then return; fi
    sleep 0.1
  done
  printf 'Timed out waiting for lock evidence.\n' >&2
  return 1
}

race() {
  local label=$1 first_statement=$2 second_statement=$3 error=$4
  local entry="$work/$label.input" first_session="bakery-retail-$label-first" second_session="bakery-retail-$label-second"
  local first_input
  mkfifo "$entry"
  exec {first_input}<>"$entry"
  "${psql[@]}" <"$entry" >"$work/$label.first.log" 2>&1 &
  first_pid=$!
  cat >&"$first_input" <<SQL
set application_name = '$first_session';
begin;
set local idle_in_transaction_session_timeout = '40s';
set local role authenticated;
set local request.jwt.claim.sub = '$first_staff';
$first_statement
select pg_advisory_xact_lock(hashtextextended('$first_session', 0));
SQL
  wait_for "select not pg_try_advisory_lock(hashtextextended('$first_session', 0))"

  "${psql[@]}" >"$work/$label.second.log" 2>&1 <<SQL &
\set VERBOSITY verbose
set application_name = '$second_session';
begin;
set local statement_timeout = '30s';
set local role authenticated;
set local request.jwt.claim.sub = '$second_staff';
$second_statement
commit;
SQL
  second_pid=$!
  wait_for "select exists (
    select from pg_stat_activity waiter join pg_stat_activity blocker
      on blocker.pid = any (pg_blocking_pids(waiter.pid))
    where waiter.application_name = '$second_session'
      and blocker.application_name = '$first_session'
  )"

  printf 'commit;\n\\q\n' >&"$first_input"
  wait "$first_pid"
  unset first_pid
  exec {first_input}>&-
  if wait "$second_pid"; then
    printf 'The second transaction unexpectedly succeeded in %s.\n' "$label" >&2
    return 1
  fi
  unset second_pid
  grep -Fq "$error" "$work/$label.second.log"
}

"${psql[@]}" -q <<SQL
insert into auth.users (id, email, raw_user_meta_data) values
  ('$first_staff', 'retail-race-first@example.invalid', '{"name":"Cashier One"}'),
  ('$second_staff', 'retail-race-second@example.invalid', '{"name":"Cashier Two"}'),
  ('$customer', 'retail-race-credit@example.invalid', '{"name":"Credit Shopper"}'),
  ('$peer', 'retail-race-peer@example.invalid', '{"name":"Other Shopper"}');
insert into public.roles(user_id, role) values ('$first_staff', 'admin'), ('$second_staff', 'admin');
insert into public.store_settings (key, value) values ('retail_counter', 'true')
on conflict (key) do update set value = excluded.value;
insert into public.products (id, category_id, name, price, mrp, cost) values
  ('$retail_item', '10000000-0000-0000-0000-000000000001', 'Retail race packed item', 1000, 1000, 200),
  ('$source_item', '10000000-0000-0000-0000-000000000001', 'Retail race return item', 1000, 1000, 200);
insert into public.inventory_batches (product_id, quantity) values ('$retail_item', 6), ('$source_item', 7);
SQL

read -r sale account unit < <("${psql[@]}" -qAt <<SQL
set role authenticated;
set request.jwt.claim.sub = '$first_staff';
select concat_ws(' ',
  public.place_order('{"request_id":"qa-two-returns","fulfillment":"counter","payment":"cash","items":{"$source_item":3}}')->>'id',
  public.approve_shop_credit('retail-race-credit@example.invalid', 3000),
  public.save_counter_unit(null, '$retail_item', 'QA pack', 2, true));
SQL
)
[[ -n "$sale" && -n "$account" && -n "$unit" ]]

return_one=94500000-0000-0000-0000-000000000006
return_two=94500000-0000-0000-0000-000000000007
return_items="{\"$source_item\":2}"
first_return="select public.record_counter_item_return('$sale', '$return_one', '$return_items', 'Credit this return', null, '$account');"
race return "$first_return" \
  "select public.record_counter_item_return('$sale', '$return_two', '$return_items', 'Other cashier return');" \
  'PT409: Return quantity exceeds the remaining sale quantity.'

# The returned value funds one complete purchase. Stock covers two packs, so
# the second sale must fail because the first debit committed while it waited.
order_one=94500000-0000-0000-0000-000000000008
order_two=94500000-0000-0000-0000-000000000009
pack="[{\"product_id\":\"$retail_item\",\"quantity\":1,\"unit_id\":\"$unit\",\"base_quantity\":2}]"
first_order="select public.place_retail_counter_order('$order_one', '$pack', 'store_credit', '$account', 2000);"
race credit "$first_order" \
  "select public.place_retail_counter_order('$order_two', '$pack', 'store_credit', '$account', 2000);" \
  'PT409: The sale exceeds the available store credit.'

order_three=94500000-0000-0000-0000-000000000010
race units "select public.save_counter_unit('$unit', '$retail_item', 'QA pack', 3, true);" \
  "select public.place_retail_counter_order('$order_three', '$pack', 'cash', null, 2000);" \
  'PT409: The unit conversion changed.'

# A new session retries the unchanged requests after losing both responses.
"${psql[@]}" -q -o /dev/null <<SQL
set role authenticated;
set request.jwt.claim.sub = '$first_staff';
$first_return
$first_order
reset role;
do \$\$
begin
  if (select count(*) from bakery_private.counter_item_returns where order_id = '$sale') is distinct from 1
    or (select sum(quantity) from bakery_private.counter_item_return_lines where return_id = '$return_one') is distinct from 2
    or (select sum(amount) from bakery_private.store_credit_entries where account_id = '$account') is distinct from 0
    or (select count(*) from bakery_private.store_credit_entries where account_id = '$account') is distinct from 2
    or (select sum(quantity) from public.inventory_batches where product_id = '$retail_item') is distinct from 4
    or (select sum(quantity) from public.inventory_batches where product_id = '$source_item') is distinct from 4
    or (select sum(quantity) from bakery_private.counter_retail_orders r
        join public.order_items i using (order_id) where r.request_id = '$order_one') is distinct from 2
    or (select p.amount from public.payments p join bakery_private.counter_retail_orders r using (order_id)
        where r.request_id = '$order_one') is distinct from 0
    or exists (select from bakery_private.counter_retail_orders where request_id in ('$order_two', '$order_three'))
  then
    raise exception 'Retail races or retries created inconsistent cash, credit or stock history';
  end if;
end;
\$\$;
SQL
"${psql[@]}" -q <<SQL
set role authenticated;
set request.jwt.claim.sub = '$customer';
do \$\$
begin
  if jsonb_array_length(public.get_my_store_credit() -> 'entries') <> 2 then
    raise exception 'The credit owner could not see both settled ledger entries';
  end if;
  begin
    perform public.get_counter_item_returns('$sale');
    raise exception 'A shopper unexpectedly read staff return records';
  exception when insufficient_privilege then null;
  end;
end;
\$\$;
set request.jwt.claim.sub = '$peer';
do \$\$
begin
  if public.get_my_store_credit() -> 'entries' is distinct from '[]'::jsonb then
    raise exception 'Another shopper can see the credit owner ledger';
  end if;
end;
\$\$;
SQL
# Disconnect an in-flight sale before commit, then retry the same request.
# PostgreSQL must undo every inventory write from the interrupted session.
interrupted=94500000-0000-0000-0000-000000000012
session=bakery-retail-interrupted
new_pack=${pack/base_quantity\":2/base_quantity\":3}
retry_statement="select public.place_retail_counter_order('$interrupted', '$new_pack', 'cash', null, 3000);"
mkfifo "$work/interrupted.input"
exec {first_input}<>"$work/interrupted.input"
"${psql[@]}" <"$work/interrupted.input" >"$work/interrupted.log" 2>&1 &
first_pid=$!
cat >&"$first_input" <<SQL
set application_name = '$session';
begin;
set local idle_in_transaction_session_timeout = '40s';
set local role authenticated;
set local request.jwt.claim.sub = '$first_staff';
$retry_statement
select pg_advisory_xact_lock(hashtextextended('$session', 0));
SQL
wait_for "select not pg_try_advisory_lock(hashtextextended('$session', 0))"
test "$("${psql[@]}" -Atc "select pg_terminate_backend(pid) from pg_stat_activity where application_name = '$session'")" = t
printf 'select 1;\n' >&"$first_input"
if wait "$first_pid"; then
  printf 'The disconnected sale session unexpectedly succeeded.\n' >&2
  exit 1
fi
unset first_pid
exec {first_input}>&-

test "$("${psql[@]}" -Atc "select count(*) from bakery_private.counter_retail_orders where request_id = '$interrupted'")" = 0
"${psql[@]}" -q -o /dev/null <<SQL
set role authenticated;
set request.jwt.claim.sub = '$first_staff';
$retry_statement
reset role;
do \$\$
begin
  if (select sum(quantity) from public.inventory_batches where product_id = '$retail_item') is distinct from 1
    or (select count(*) from bakery_private.counter_retail_orders where request_id = '$interrupted') <> 1
  then
    raise exception 'A disconnected sale deducted stock twice or prevented a valid retry';
  end if;
end;
\$\$;
SQL
printf 'Concurrent returns, store credit debits and unit changes respected locks. Disconnected sale and lost-response retries passed.\n'

if [[ "$("${psql[@]}" -Atc "
    select to_regprocedure('public.place_mixed_counter_order(uuid,jsonb,jsonb,uuid,bigint,bigint,boolean)') is not null
  ")" == t ]]; then
  mixed_credit_item=94500000-0000-0000-0000-000000000013
  mixed_last_item=94500000-0000-0000-0000-000000000014
  mixed_credit=94500000-0000-0000-0000-000000000016
  other_credit=94500000-0000-0000-0000-000000000017
  mixed_last=94500000-0000-0000-0000-000000000018
  other_last=94500000-0000-0000-0000-000000000019
  "${psql[@]}" -q -o /dev/null <<SQL
insert into public.products (id, category_id, name, price, mrp, cost) values
  ('$mixed_credit_item', '10000000-0000-0000-0000-000000000001', 'QA Mixed Credit Item', 2000, 2000, 400),
  ('$mixed_last_item', '10000000-0000-0000-0000-000000000001', 'QA Mixed Last Item', 2000, 2000, 400);
insert into public.inventory_batches (product_id, quantity) values
  ('$mixed_credit_item', 4), ('$mixed_last_item', 1);
set role authenticated;
set request.jwt.claim.sub = '$first_staff';
select public.save_mixed_counter_enabled(true);
select public.record_counter_item_return(
  '$sale', '94500000-0000-0000-0000-000000000015',
  jsonb_build_object('$source_item', 1), 'Fund fixture credit', null, '$account'
);
SQL

  mixed_credit_lines="[{\"product_id\":\"$mixed_credit_item\",\"quantity\":1,\"base_quantity\":1}]"
  mixed_last_lines="[{\"product_id\":\"$mixed_last_item\",\"quantity\":1,\"base_quantity\":1}]"
  cash_credit='{"cash":1000,"store_credit":1000}'
  cash_upi='{"cash":500,"upi":1500}'
  first_mixed_credit="select public.place_mixed_counter_order('$mixed_credit', '$mixed_credit_lines', '$cash_credit', '$account', 2000, 1200, false);"
  first_mixed_last="select public.place_mixed_counter_order('$mixed_last', '$mixed_last_lines', '$cash_upi', null, 2000, 700, true);"

  # Allow enough stock for both credit baskets to isolate the account lock
  # as the reason why only one of them can settle.
  race mixed-credit "$first_mixed_credit" \
    "select public.place_mixed_counter_order('$other_credit', '$mixed_credit_lines', '$cash_credit', '$account', 2000, 1200, false);" \
    'PT409: The sale exceeds the available store credit.'
  race mixed-last "$first_mixed_last" \
    "select public.place_mixed_counter_order('$other_last', '$mixed_last_lines', '$cash_upi', null, 2000, 700, true);" \
    'P0001: Insufficient stock for QA Mixed Last Item.'

  "${psql[@]}" -q -o /dev/null <<SQL
set role authenticated;
set request.jwt.claim.sub = '$first_staff';
$first_mixed_credit
$first_mixed_last
reset role;
do \$\$
begin
  if (select sum(quantity) from public.inventory_batches where product_id = '$mixed_credit_item') is distinct from 3
    or (select sum(quantity) from public.inventory_batches where product_id = '$mixed_last_item') is distinct from 0
    or (select sum(amount) from bakery_private.store_credit_entries where account_id = '$account') is distinct from 0
    or exists (select from bakery_private.counter_retail_orders where request_id in ('$other_credit', '$other_last'))
    or (select count(*) from bakery_private.counter_mixed_tenders t
        join bakery_private.counter_retail_orders r using (order_id)
        where r.request_id in ('$mixed_credit', '$mixed_last')) is distinct from 4
    or (select sum(t.amount) from bakery_private.counter_mixed_tenders t
        join bakery_private.counter_retail_orders r using (order_id)
        where r.request_id in ('$mixed_credit', '$mixed_last')) is distinct from 4000
    or (select sum(s.change_due) from bakery_private.counter_mixed_sales s
        join bakery_private.counter_retail_orders r using (order_id)
        where r.request_id in ('$mixed_credit', '$mixed_last')) is distinct from 400 then
    raise exception 'Mixed checkout contention or retries changed settled totals and stock';
  end if;
end
\$\$;
SQL
  printf 'Concurrent split payments consumed stock and customer credit once, with exact tender totals and change.\n'
fi
