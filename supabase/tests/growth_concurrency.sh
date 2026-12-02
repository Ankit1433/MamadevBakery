#!/usr/bin/env bash
set -euo pipefail

# Run against a disposable migrated and seeded PostgreSQL or Supabase database.
psql=("${BAKERY_PSQL:-psql}" -X -v ON_ERROR_STOP=1)
work=$(mktemp -d)
read -r first_buyer second_buyer staff component filler combo first_item second_item society slot < <(
  "${psql[@]}" -At -c "select string_agg(gen_random_uuid()::text, ' ') from generate_series(1, 10)"
)
prefix="growth-$first_buyer"
coupon="RACE${first_buyer:0:8}"
coupon=${coupon^^}
zone='30000000-0000-0000-0000-000000000001'
category='10000000-0000-0000-0000-000000000001'
flags=$("${psql[@]}" -At -c "select public.growth_flags()")

cleanup() {
  local result=$?
  trap - EXIT
  if [[ "$result" != 0 ]]; then
    for log in "$work"/{first,second}.log; do
      if [[ -f "$log" ]]; then cat "$log" >&2; fi
    done
  fi
  "${psql[@]}" -q >/dev/null <<SQL || result=1
select pg_terminate_backend(pid) from pg_stat_activity
where application_name like '$prefix-%';
begin;
create temporary table growth_race_orders on commit drop as
select id from public.orders where created_by in ('$first_buyer', '$second_buyer', '$staff');
delete from public.audit_logs where actor_id in ('$first_buyer', '$second_buyer', '$staff');
delete from public.refunds where payment_id in (
  select id from public.payments where order_id in (select id from growth_race_orders)
);
delete from public.payments where order_id in (select id from growth_race_orders);
delete from public.deliveries where order_id in (select id from growth_race_orders);
delete from public.inventory_movements where order_id in (select id from growth_race_orders);
delete from public.coupon_redemptions where order_id in (select id from growth_race_orders);
delete from public.order_status_history where order_id in (select id from growth_race_orders);
delete from public.order_items where order_id in (select id from growth_race_orders);
delete from public.orders where id in (select id from growth_race_orders);
delete from public.coupons where code = '$coupon';
delete from public.delivery_slots where id = '$slot';
delete from public.societies where id = '$society';
delete from public.combo_items where combo_id in (select id from public.combos where product_id = '$combo');
delete from public.combos where product_id = '$combo';
delete from public.inventory_batches where product_id in ('$component', '$filler', '$combo', '$first_item', '$second_item');
delete from public.products where id in ('$component', '$filler', '$combo', '$first_item', '$second_item');
delete from auth.users where id in ('$first_buyer', '$second_buyer', '$staff');
update public.store_settings s set value = v.value
from jsonb_each('$flags'::jsonb) v
where s.key = v.key and s.key in ('coupons', 'combos', 'society_delivery');
commit;
SQL
  rm -rf "$work"
  exit "$result"
}
trap cleanup EXIT

"${psql[@]}" -q >/dev/null <<SQL
begin;
insert into auth.users (id, email) values
  ('$first_buyer', '$first_buyer@example.invalid'),
  ('$second_buyer', '$second_buyer@example.invalid'),
  ('$staff', '$staff@example.invalid');
insert into public.roles (user_id, role) values ('$staff', 'admin');
insert into public.products (id, category_id, name, price, mrp) values
  ('$component', '$category', 'Shared last combo component', 29900, 29900),
  ('$filler', '$category', 'Second combo component', 29900, 29900),
  ('$combo', '$category', 'Race combo', 29900, 29900),
  ('$first_item', '$category', 'First race basket', 29900, 29900),
  ('$second_item', '$category', 'Second race basket', 29900, 29900);
insert into public.inventory_batches (product_id, quantity)
values ('$component', 1), ('$filler', 10), ('$first_item', 10), ('$second_item', 10);
set local role authenticated;
set local request.jwt.claim.sub = '$staff';
select public.save_growth_flags('{"combos":true,"coupons":true,"society_delivery":true}');
select public.save_growth_combo('{"product_id":"$combo","components":{"$component":1,"$filler":1}}');
select public.save_growth_coupon('{"code":"$coupon","amount":1000,"global_limit":1}');
select public.save_growth_society('{"id":"$society","name":"Growth Race $coupon","zone_id":"$zone"}');
select public.save_growth_slot(jsonb_build_object(
  'id', '$slot', 'zone_id', '$zone', 'society_id', '$society', 'capacity', 1,
  'starts_at', now() + interval '4 days', 'ends_at', now() + interval '4 days 1 hour'
));
commit;
SQL

wait_for_query() {
  local query=$1
  local output
  for attempt in {1..80}; do
    output=$("${psql[@]}" -At -c "$query")
    if [[ "$output" == t ]]; then return 0; fi
    sleep 0.1
  done
  printf 'Timed out waiting for concurrent growth checkout lock.\n' >&2
  return 1
}

run_race() {
  local name=$1
  local competitor=$2
  local first_request=$3
  local second_request=$4
  local expected_error=$5
  local first="$prefix-$name-a"
  local second="$prefix-$name-b"
  local input

  mkfifo "$work/$name.input"
  exec {input}<>"$work/$name.input"
  "${psql[@]}" <"$work/$name.input" >"$work/first.log" 2>&1 &
  local first_pid=$!
  cat >&"$input" <<SQL
set application_name = '$first';
begin;
set local idle_in_transaction_session_timeout = '30s';
set local role authenticated;
set local request.jwt.claim.sub = '$first_buyer';
select public.place_order('$first_request'::jsonb);
select pg_advisory_xact_lock(hashtextextended('$first', 0));
SQL
  wait_for_query "select not pg_try_advisory_lock(hashtextextended('$first', 0))"

  "${psql[@]}" >"$work/second.log" 2>&1 <<SQL &
\set VERBOSITY verbose
set application_name = '$second';
begin;
set local statement_timeout = '20s';
set local role authenticated;
set local request.jwt.claim.sub = '$competitor';
select public.place_order('$second_request'::jsonb);
commit;
SQL
  local second_pid=$!
  wait_for_query "select exists (
    select 1 from pg_stat_activity a
    join pg_stat_activity b on b.pid = any(pg_blocking_pids(a.pid))
    where a.application_name = '$second' and b.application_name = '$first'
  )"
  printf 'commit;\n\\q\n' >&"$input"
  wait "$first_pid"
  exec {input}>&-
  if wait "$second_pid"; then
    printf 'Both %s checkout sessions succeeded.\n' "$name" >&2
    return 1
  fi
  grep -Fq "$expected_error" "$work/second.log"
  printf 'Concurrent %s observed the database lock and accepted exactly one checkout.\n' "$name"
}

run_race combo "$staff" \
  "{\"items\":{\"$combo\":1},\"fulfillment\":\"pickup\",\"request_id\":\"race-combo\"}" \
  "{\"items\":{\"$component\":1},\"fulfillment\":\"counter\",\"request_id\":\"race-component\"}" \
  'P0001: Insufficient stock for Shared last combo component.'

run_race coupon "$second_buyer" \
  "{\"items\":{\"$first_item\":1},\"fulfillment\":\"pickup\",\"request_id\":\"race-coupon-a\",\"coupon\":\"$coupon\"}" \
  "{\"items\":{\"$second_item\":1},\"fulfillment\":\"pickup\",\"request_id\":\"race-coupon-b\",\"coupon\":\"$coupon\"}" \
  '22023: This coupon has reached its redemption limit.'

address="{\"line\":\"Growth Race $coupon, Udhna Gam, Surat\",\"phone\":\"+919000000001\",\"zone_id\":\"$zone\"}"
run_race slot "$second_buyer" \
  "{\"items\":{\"$first_item\":1},\"fulfillment\":\"society\",\"request_id\":\"race-slot-a\",\"slot\":\"$slot\",\"address\":$address}" \
  "{\"items\":{\"$second_item\":1},\"fulfillment\":\"society\",\"request_id\":\"race-slot-b\",\"slot\":\"$slot\",\"address\":$address}" \
  '22023: This delivery slot is no longer available.'

summary=$("${psql[@]}" -At <<SQL
select concat_ws('|',
  (select count(*) from public.orders where created_by in ('$first_buyer', '$second_buyer', '$staff')),
  (select quantity from public.inventory_batches where product_id = '$component'),
  (select count(*) from public.coupon_redemptions where coupon_code = '$coupon' and released_at is null),
  (select count(*) from public.orders where delivery_slot_id = '$slot')
);
SQL
)
if [[ "$summary" != '3|0|1|1' ]]; then
  printf 'Unexpected checkout persistence after concurrent growth tests: %s\n' "$summary" >&2
  exit 1
fi
