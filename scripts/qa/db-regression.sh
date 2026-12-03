#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
psql=("${BAKERY_PSQL:-psql}" -X -v ON_ERROR_STOP=1)
mode=${1:-}
case "$mode" in
  ''|--offline-counter) ;;
  *) printf 'Usage: %s [--offline-counter]\n' "$0" >&2; exit 64 ;;
esac
work=$(mktemp -d)

cleanup() {
  local result=$?
  if [[ -n "${first_pid:-}" ]]; then kill "$first_pid" 2>/dev/null || true; fi
  if [[ -n "${second_pid:-}" ]]; then kill "$second_pid" 2>/dev/null || true; fi
  if [[ "$result" != 0 ]]; then
    for log in "$work"/{first,second}.log; do
      if [[ -f "$log" ]]; then cat "$log" >&2; fi
    done
  fi
  if [[ -f "$work/cleanup.sql" ]]; then
    if ! "${psql[@]}" -q <"$work/cleanup.sql"; then result=1; fi
  fi
  rm -rf "$work"
  exit "$result"
}
trap cleanup EXIT

if [[ "$mode" != --offline-counter ]]; then
  for fixture in "$root"/supabase/tests/*.sql; do
    printf 'Running database fixture %s\n' "${fixture##*/}"
    "${psql[@]}" <"$fixture"
  done
fi

read -r product customer staff < <(
  "${psql[@]}" -At -c "select concat_ws(' ', gen_random_uuid(), gen_random_uuid(), gen_random_uuid())"
)
test -n "$product"
test -n "$customer"
test -n "$staff"
first_session="bakery-qa-order-$product"
second_session="bakery-qa-counter-$product"
counter_statement="select public.place_order('{\"fulfillment\":\"counter\",\"request_id\":\"qa-race-counter\",\"items\":{\"$product\":1}}');"
prepare_counter=''
cleanup_counter=''
restore_counter=''
counter_name='connected counter checkout'
if [[ "$mode" == --offline-counter ]]; then
  original_flag=$("${psql[@]}" -Atc "select value from public.store_settings where key='advanced_pos'")
  case "$original_flag" in
    '') restore_counter="delete from public.store_settings where key = 'advanced_pos';" ;;
    true|false) restore_counter="update public.store_settings set value = '$original_flag'::jsonb where key = 'advanced_pos';" ;;
    *) printf 'Unexpected advanced_pos setting before the offline race.\n' >&2; exit 1 ;;
  esac
  prepare_counter="insert into public.store_settings (key, value) values ('advanced_pos', 'true'::jsonb)
    on conflict (key) do update set value=excluded.value;"
  counter_statement="select public.sync_offline_counter('$product', '$staff', '{\"$product\":1}', '{\"$product\":4500}');"
  cleanup_counter="delete from bakery_private.offline_counter_uploads where client_id = '$product';"
  counter_name='offline counter synchronization'
fi

"${psql[@]}" -q <<SQL
begin;
insert into auth.users (id, email, raw_user_meta_data) values
  ('$customer', '$customer@example.invalid', '{"name":"QA Buyer"}'),
  ('$staff', '$staff@example.invalid', '{"name":"QA Cashier"}');
insert into public.roles (user_id, role) values ('$staff', 'admin');
insert into public.products (id, category_id, name, price, mrp)
values ('$product', '10000000-0000-0000-0000-000000000001', 'QA Last Item', 4500, 4800);
insert into public.inventory_batches (product_id, quantity) values ('$product', 1);
$prepare_counter
commit;
SQL

cat >"$work/cleanup.sql" <<SQL
begin;
create temporary table qa_order_ids on commit drop as
  select id from public.orders where created_by in ('$customer', '$staff');
$cleanup_counter
delete from public.audit_logs where actor_id in ('$customer', '$staff');
delete from public.inventory_movements where product_id = '$product';
delete from public.refunds
  where payment_id in (select id from public.payments where order_id in (select id from qa_order_ids));
delete from public.payments where order_id in (select id from qa_order_ids);
delete from public.deliveries where order_id in (select id from qa_order_ids);
delete from public.coupon_redemptions where order_id in (select id from qa_order_ids);
delete from public.order_status_history where order_id in (select id from qa_order_ids);
delete from public.order_items where order_id in (select id from qa_order_ids);
delete from public.orders where id in (select id from qa_order_ids);
delete from public.inventory_batches where product_id = '$product';
delete from public.products where id = '$product';
delete from auth.users where id in ('$customer', '$staff');
$restore_counter
commit;
SQL

wait_for_query() {
  local query=$1
  local expected=$2
  local result
  for attempt in {1..75}; do
    result=$("${psql[@]}" -At -c "$query")
    if [[ "$result" == "$expected" ]]; then return 0; fi
    sleep 0.1
  done
  printf 'Timed out waiting for expected PostgreSQL session state.\n' >&2
  return 1
}

# Keep the customer transaction open across sessions until the counter sale
# is observed waiting on its database lock.
mkfifo "$work/first.sql"
exec {first_input}<>"$work/first.sql"
"${psql[@]}" <"$work/first.sql" >"$work/first.log" 2>&1 &
first_pid=$!

cat >&"$first_input" <<SQL
set application_name = '$first_session';
begin;
set local idle_in_transaction_session_timeout = '30s';
set local role authenticated;
set local request.jwt.claim.sub = '$customer';
select public.place_order('{"fulfillment":"pickup","request_id":"qa-race-online","items":{"$product":1}}');
select pg_advisory_xact_lock(hashtextextended('$product', 0));
SQL

wait_for_query "select not pg_try_advisory_lock(hashtextextended('$product', 0))" t

"${psql[@]}" >"$work/second.log" 2>&1 <<SQL &
\set VERBOSITY verbose
set application_name = '$second_session';
begin;
set local statement_timeout = '20s';
set local role authenticated;
set local request.jwt.claim.sub = '$staff';
$counter_statement
commit;
SQL
second_pid=$!

wait_for_query "select exists (
  select 1 from pg_stat_activity a
  join pg_stat_activity blocker on blocker.pid = any (pg_blocking_pids(a.pid))
  where a.application_name = '$second_session' and blocker.application_name = '$first_session'
)" t

printf 'commit;\n\\q\n' >&"$first_input"
wait "$first_pid"
unset first_pid
exec {first_input}>&-

if wait "$second_pid"; then
  printf 'Both checkout sessions succeeded with one available item.\n' >&2
  exit 1
fi
unset second_pid
grep -Fq "P0001: Insufficient stock for QA Last Item." "$work/second.log"

summary=$("${psql[@]}" -At <<SQL
select concat_ws('|',
  (select count(*) from public.orders where created_by in ('$customer', '$staff')),
  (select sum(quantity) from public.inventory_batches where product_id = '$product'),
  (select sum(delta) from public.inventory_movements where product_id = '$product' and kind = 'sale')
);
SQL
)
if [[ "$summary" != '1|0|-1' ]]; then
  printf 'Expected exactly one order, zero stock and one stock deduction, got %s.\n' "$summary" >&2
  exit 1
fi
printf 'Concurrent pickup and %s shared the last unit correctly.\n' "$counter_name"
