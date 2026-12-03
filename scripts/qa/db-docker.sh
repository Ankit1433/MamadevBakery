#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
container="bakery-pg-qa-$$"
api_container="bakery-api-qa-$$"
network="bakery-db-qa-$$"
verify_restore=false
verify_api=false
verify_upgrade=false
for option in "$@"; do
  case "$option" in
    --verify-restore) verify_restore=true ;;
    --verify-api) verify_api=true ;;
    --verify-upgrade) verify_upgrade=true ;;
    *) printf 'Usage: %s [--verify-restore] [--verify-api] [--verify-upgrade]\n' "$0" >&2; exit 64 ;;
  esac
done

cleanup() {
  local status=$?
  if "$verify_api"; then
    if (( status != 0 )); then docker logs "$api_container" >&2 || true; fi
    docker rm -f "$api_container" >/dev/null 2>&1 || true
  fi
  docker rm -f "$container" >/dev/null 2>&1 || true
  if "$verify_api"; then docker network rm "$network" >/dev/null 2>&1 || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

network_args=()
if "$verify_api"; then
  docker network create "$network" >/dev/null
  network_args=(--network "$network")
fi
docker run -d --name "$container" "${network_args[@]}" \
  -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17-alpine -c wal_level=logical >/dev/null

# Do not open a host port for this disposable database.
for attempt in {1..60}; do
  if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres -q; then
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
if "$verify_upgrade"; then
  # Clone only the local component stubs. Preserve an independent empty target
  # for the subsequent clean-install, API, and recovery checks.
  docker exec "$container" createdb -U postgres --template=postgres bakery_upgrade
  (
    cd "$root"
    export BAKERY_QA_DATABASE=bakery_upgrade
    sha256sum --check --quiet scripts/qa/baseline-7018197.sha256
    mapfile -t baseline < <(awk '{print $2}' scripts/qa/baseline-7018197.sha256)
    current=(supabase/migrations/*.sql)
    if [[ "${#baseline[@]}" != 21 || "${current[*]:0:21}" != "${baseline[*]}" ]]; then
      printf 'The migration list must begin with the original 21 staging migrations.\n' >&2
      exit 1
    fi

    apply_migration() {
      local migration=$1 file=${1##*/}
      local version=${file%%_*} name=${file#*_}
      name=${name%.sql}
      if [[ ! "$version" =~ ^[0-9]{14}$ ]]; then
        printf 'Unexpected migration filename: %s\n' "$file" >&2
        return 1
      fi
      {
        cat "$migration"
        printf '\n%s\n' "insert into supabase_migrations.schema_migrations (version, name) values (:'version', :'name');"
      } | "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 -v "version=$version" -v "name=$name" \
        --single-transaction --file=-
    }

    "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <<'SQL'
create schema supabase_migrations;
create table supabase_migrations.schema_migrations (
  version text primary key,
  statements text[],
  name text
);
SQL
    for migration in "${baseline[@]}"; do apply_migration "$migration"; done
    "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <supabase/seed.sql
    "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <scripts/qa/upgrade-before.sql
    for migration in "${current[@]:21}"; do apply_migration "$migration"; done
    "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <scripts/qa/upgrade-after.sql
    actual=$("$BAKERY_PSQL" -X -At -v ON_ERROR_STOP=1 \
      -c 'select version from supabase_migrations.schema_migrations order by version')
    expected=$(printf '%s\n' "${current[@]}" | sed -E 's@^supabase/migrations/([0-9]{14})_.*$@\1@')
    if [[ "$actual" != "$expected" ]]; then
      printf 'The recorded migration versions do not match the original baseline and incremental files.\n' >&2
      exit 1
    fi
    printf 'Verified the 21-migration baseline and %d incremental migrations.\n' "$(( ${#current[@]} - 21 ))"
  )
fi
for migration in "$root"/supabase/migrations/*.sql; do
  "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <"$migration"
done
"$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <"$root/supabase/seed.sql"

"$root/scripts/qa/db-regression.sh"
"$root/supabase/tests/growth_concurrency.sh"
if [[ "$("$BAKERY_PSQL" -X -At -v ON_ERROR_STOP=1 \
    -c "select to_regprocedure('public.sync_offline_counter(uuid,uuid,jsonb,jsonb)') is not null")" == t ]]; then
  "$root/scripts/qa/db-regression.sh" --offline-counter
fi

if "$verify_api"; then
  # Exercise the same explicit grants that new hosted projects need when automatic
  # API grants are off. The fixture identities exist only in this disposable stack.
  "$BAKERY_PSQL" -X -v ON_ERROR_STOP=1 <<'SQL'
create role authenticator login noinherit;
grant anon, authenticated, service_role to authenticator;
insert into auth.users (id, email, raw_user_meta_data) values
  ('90000000-0000-0000-0000-000000000071', 'api-buyer@example.invalid', '{"name":"API Buyer"}'),
  ('90000000-0000-0000-0000-000000000072', 'api-other@example.invalid', '{"name":"API Other","role":"admin"}'),
  ('90000000-0000-0000-0000-000000000073', 'api-staff@example.invalid', '{"name":"API Staff"}');
insert into public.roles (user_id, role)
values ('90000000-0000-0000-0000-000000000073', 'admin');
SQL
  secret=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
  docker run -d --name "$api_container" --network "$network" -p 127.0.0.1::3000 \
    -e "PGRST_DB_URI=postgresql://authenticator@$container:5432/postgres" \
    -e PGRST_DB_SCHEMAS=public -e PGRST_DB_ANON_ROLE=anon \
    -e "PGRST_JWT_SECRET=$secret" postgrest/postgrest:v14.10 >/dev/null
  address=$(docker port "$api_container" 3000/tcp)
  BAKERY_QA_JWT_SECRET="$secret" python3 "$root/scripts/qa/postgrest_smoke.py" "http://$address"
fi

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
