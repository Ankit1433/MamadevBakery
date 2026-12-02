#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
container="bakery-pg-qa-$$"
verify_restore=false
case "${1:-}" in
  '') ;;
  --verify-restore) verify_restore=true ;;
  *) printf 'Usage: %s [--verify-restore]\n' "$0" >&2; exit 64 ;;
esac

cleanup() {
  docker rm -f "$container" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

docker run -d --name "$container"   -e POSTGRES_HOST_AUTH_METHOD=trust   postgres:17-alpine -c wal_level=logical >/dev/null

# Do not open a host port for this disposable database.
for attempt in {1..60}; do
  if docker exec "$container" pg_isready -U postgres -q; then
    break
  fi
  if [[ "$attempt" == 60 ]]; then
    docker logs "$container"
    exit 1
  fi
  sleep 1
done

cat >"$work/psql" <<'PSQL'
#!/usr/bin/env bash
exec docker exec -i "$BAKERY_QA_CONTAINER" psql -U postgres -d "${BAKERY_QA_DATABASE:-postgres}" "$@"
PSQL
chmod +x "$work/psql"
export BAKERY_QA_CONTAINER="$container"
export BAKERY_PSQL="$work/psql"

"$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <"$root/scripts/qa/postgres-stubs.sql"
for migration in "$root"/supabase/migrations/*.sql; do
  "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <"$migration"
done
"$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <"$root/supabase/seed.sql"

"$root/scripts/qa/db-regression.sh"
"$root/supabase/tests/growth_concurrency.sh"

if "$verify_restore"; then
  "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <<'SQL'
insert into auth.users (id, email, raw_user_meta_data)
values ('90000000-0000-0000-0000-000000000061', 'qa-restore@example.invalid', '{"name":"QA Restore"}');
set role authenticated;
set request.jwt.claim.sub = '90000000-0000-0000-0000-000000000061';
select public.place_order(
  '{"fulfillment":"pickup","request_id":"qa-before-backup","items":{"20000000-0000-0000-0000-000000000001":1}}'
)->>'id' as stored_order_id;
SQL
  docker exec "$container" pg_dump -U postgres --format=custom --no-owner postgres >"$work/bakery.dump"
  docker exec "$container" createdb -U postgres --template=template0 bakery_restore
  docker exec -i "$container" pg_restore -U postgres --no-owner --exit-on-error \
    --single-transaction --dbname=bakery_restore <"$work/bakery.dump"

  BAKERY_QA_DATABASE=bakery_restore "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <<'SQL'
set role authenticated;
set request.jwt.claim.sub = '90000000-0000-0000-0000-000000000061';
do $$
declare
  receipt jsonb := public.list_orders(false)->0;
begin
  if receipt->>'status' is distinct from 'placed'
      or receipt #>> '{quote,subtotal}' is distinct from '4500'
      or receipt #>> '{history,0,status}' is distinct from 'placed'
      or public.is_admin() then
    raise exception 'Customer history or authorization changed during restore';
  end if;
  if not exists (
    select 1 from jsonb_array_elements(public.list_products()) product
    where product->>'id' = '20000000-0000-0000-0000-000000000001'
      and (product->>'stock')::integer = 31
  ) then
    raise exception 'The restored catalogue did not preserve the deduction';
  end if;
end
$$;
SQL
  BAKERY_QA_DATABASE=bakery_restore "$root/scripts/qa/db-regression.sh"
  echo 'Recovery drill restored a customer order, order history, inventory, and authorization controls.'
fi
