#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
container="bakery-pg-qa-$$"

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
exec docker exec -i "$BAKERY_QA_CONTAINER" psql -U postgres "$@"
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
