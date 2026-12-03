#!/usr/bin/env bash
set -euo pipefail
umask 077
export LC_ALL=C

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
files=(bakery.dump app-revision.txt source-project-ref.txt migration-history.txt)

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

valid_ref() {
  [[ "$1" =~ ^[a-z0-9]{20}$ ]] || die 'Expected a 20-character Supabase project reference.'
}

read_history() {
  psql -X -qAt --set ON_ERROR_STOP=1 --dbname="$1" \
    -c 'select version from supabase_migrations.schema_migrations order by version'
}

validate_history() {
  awk '
    length($0) != 14 || $0 !~ /^[0-9]+$/ || (NR > 1 && $0 <= previous) { invalid = 1 }
    { previous = $0 }
    END { exit (NR == 0 || invalid) }
  ' "$1" || die 'Backup migration history must contain ordered, unique version numbers.'
}

verify_files() {
  local dir=$1 file recorded actual ref revision
  [[ -d "$dir" ]] || die 'Backup directory does not exist.'
  for file in "${files[@]}" SHA256SUMS; do
    [[ -f "$dir/$file" && ! -L "$dir/$file" ]] || die "Backup is missing $file."
  done
  recorded=$(cat "$dir/SHA256SUMS")
  actual=$(cd "$dir" && sha256sum "${files[@]}")
  [[ "$recorded" == "$actual" ]] || die 'Backup manifest does not match the archive and metadata.'
  ref=$(cat "$dir/source-project-ref.txt")
  valid_ref "$ref"
  revision=$(cat "$dir/app-revision.txt")
  [[ "$revision" =~ ^[a-f0-9]{40}$ ]] || die 'Backup revision is invalid.'
  validate_history "$dir/migration-history.txt"
}

verification_line() {
  local digest _
  read -r digest _ < <(cd "$1" && sha256sum SHA256SUMS)
  printf 'manifest_sha256=%s\nverification=postgresql17-application-restore\n' "$digest"
}

capture() (
  local ref=$1 dir=$2 conn metadata host port user db version temporary
  valid_ref "$ref"
  [[ "${PGSERVICE:-}" =~ ^[a-zA-Z0-9_.-]+$ ]] ||
    die 'Set PGSERVICE to a protected PostgreSQL service. Use PGPASSFILE or a private password prompt.'
  [[ ! -e "$dir" && ! -L "$dir" ]] || die 'Choose a new backup directory.'
  conn="service=$PGSERVICE sslmode=verify-full gssencmode=disable"

  # libpq verifies the certificate. psql supplies the connected host and user
  # without ever interpolating or displaying credentials.
  metadata=$(psql -X -qAt --set ON_ERROR_STOP=1 --dbname="$conn" <<'SQL'
\echo :HOST :PORT :USER :DBNAME
select current_setting('server_version_num');
SQL
  )
  read -r host port user db <<< "${metadata%%$'\n'*}"
  version=${metadata#*$'\n'}
  if [[ "$host" == "db.$ref.supabase.co" && "$user" == postgres ]]; then
    :
  elif [[ "$host" =~ ^[a-z0-9-]+\.pooler\.supabase\.com$ && "$user" == "postgres.$ref" ]]; then
    :
  else
    die 'The authenticated PostgreSQL connection does not match the expected staging project.'
  fi
  [[ "$port" == 5432 && "$db" == postgres ]] ||
    die 'Use the direct or session pooler TLS connection to the postgres database on port 5432.'
  [[ "$version" =~ ^17[0-9]{4}$ ]] || die 'This backup helper has been verified with PostgreSQL 17.'
  [[ "$(pg_dump --version)" == "pg_dump (PostgreSQL) 17."* ]] || die 'Install the PostgreSQL 17 client tools.'

  temporary=$(mktemp -d "$(dirname -- "$dir")/.bakery-backup.XXXXXX")
  trap 'rm -rf -- "$temporary"' EXIT
  git -C "$root" rev-parse HEAD > "$temporary/app-revision.txt"
  printf '%s\n' "$ref" > "$temporary/source-project-ref.txt"
  read_history "$conn" > "$temporary/migration-history.txt"
  validate_history "$temporary/migration-history.txt"

  # Auth and Storage schemas include database records and metadata. The backup
  # has no Storage object bytes and is not a full Supabase project export.
  pg_dump --dbname="$conn" --format=custom --no-owner \
    --schema=public --schema=bakery_private --schema=auth \
    --schema=storage --schema=extensions --schema=supabase_migrations \
    --file="$temporary/bakery.dump"
  pg_restore --list "$temporary/bakery.dump" > /dev/null
  read_history "$conn" > "$temporary/current-migration-history.txt"
  cmp -s "$temporary/migration-history.txt" "$temporary/current-migration-history.txt" ||
    die 'Migrations changed during capture. Wait for them to finish and capture again.'
  rm -- "$temporary/current-migration-history.txt"
  (cd "$temporary" && sha256sum "${files[@]}" > SHA256SUMS)
  mv -T --no-clobber -- "$temporary" "$dir"
  [[ ! -e "$temporary" ]] || die 'The backup destination appeared during capture.'
  trap - EXIT
  printf 'Captured the staging database archive. Run the isolated restore verification before rollout.\n'
)

verify() (
  dir=$1
  container="bakery-staging-restore-$$"
  verify_files "$dir"
  rm -f -- "$dir/restore-verified.txt"

  # No hosted target, host port, persistent volume or network is used by the drill.
  docker run -d --name "$container" --network none -e POSTGRES_HOST_AUTH_METHOD=trust \
    "${BAKERY_RESTORE_IMAGE:-postgres:17-alpine}" -c wal_level=logical > /dev/null
  # Keep failure cleanup on exit since database commands install objects.
  trap 'docker rm -fv "$container" >/dev/null 2>&1 || true' EXIT
  for attempt in {1..60}; do
    if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres -q; then break; fi
    [[ "$attempt" != 60 ]] || die 'The isolated PostgreSQL target did not start.'
    sleep 1
  done

  docker exec "$container" createdb -U postgres --template=template0 bakery_restore
  docker exec -i "$container" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d bakery_restore <<'SQL'
do $$
declare
  restore_role text;
begin
  if current_setting('server_version_num')::int not between 170000 and 179999 then
    raise exception 'PostgreSQL 17 is required for this restore drill';
  end if;
  -- Managed roles own grants in the source. Bootstrap them without login access.
  foreach restore_role in array array[
    'anon', 'authenticated', 'service_role', 'authenticator', 'dashboard_user',
    'pgbouncer', 'supabase_admin', 'supabase_auth_admin', 'supabase_storage_admin',
    'supabase_read_only_user', 'supabase_replication_admin'
  ] loop
    if not exists (select 1 from pg_roles where rolname = restore_role) then
      execute format('create role %I nologin%s', restore_role,
        case when restore_role = 'service_role' then ' bypassrls' else '' end);
    end if;
  end loop;
end;
$$;
SQL

  # Keep template0's public schema and initial grants. The archive still
  # restores any explicit ACLs, comments and objects in that schema.
  docker exec -i "$container" pg_restore --list < "$dir/bakery.dump" |
    awk '!( $4 == "SCHEMA" && $5 == "-" && $6 == "public" )' |
    docker exec -i "$container" sh -c 'cat > /tmp/bakery-restore.toc'
  docker exec -i "$container" pg_restore -U postgres --no-owner --exit-on-error \
    --use-list=/tmp/bakery-restore.toc --single-transaction --dbname=bakery_restore < "$dir/bakery.dump"
  docker exec "$container" psql -X -qAt -v ON_ERROR_STOP=1 -U postgres -d bakery_restore \
    -c 'select version from supabase_migrations.schema_migrations order by version' |
    cmp -s - "$dir/migration-history.txt" || die 'Restored migration history does not match the captured source.'

  docker exec -i "$container" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d bakery_restore <<'SQL'
do $$
declare
  ledger regclass;
begin
  if to_regclass('auth.users') is null or to_regclass('storage.objects') is null
      or to_regclass('public.inventory_movements') is null
      or to_regclass('public.order_status_history') is null then
    raise exception 'Auth, Storage, stock movement or order history is missing';
  end if;
  if has_table_privilege('anon', 'public.orders', 'select')
      or not (select relrowsecurity from pg_class where oid = 'public.orders'::regclass) then
    raise exception 'Restored orders must retain their access controls';
  end if;
  foreach ledger in array array[
    to_regclass('bakery_private.offline_counter_uploads'),
    to_regclass('bakery_private.counter_credit_notes'),
    to_regclass('bakery_private.counter_item_returns'),
    to_regclass('bakery_private.shop_credit_entries'),
    to_regclass('bakery_private.shop_supplier_payment_entries')
  ] loop
    if ledger is not null and (
      has_table_privilege('anon', ledger, 'select,insert,update,delete')
      or has_table_privilege('authenticated', ledger, 'select,insert,update,delete')
      or not (select relrowsecurity from pg_class where oid = ledger)
    ) then
      raise exception 'Restored ledger % must retain its access controls', ledger;
    end if;
  end loop;
end;
$$;
set role anon;
do $$
begin
  if jsonb_typeof(public.get_storefront_settings()) is distinct from 'object'
      or jsonb_typeof(public.list_products()) is distinct from 'array' then
    raise exception 'Restored public catalogue or shop settings are unavailable';
  end if;
end;
$$;
SQL

  # CRC/archive structure, actual restored rows, application checks and the
  # migration ledger passed. Bind this proof to the exact captured manifest.
  marker=$(mktemp "$dir/.restore-verified.XXXXXX")
  verification_line "$dir" > "$marker"
  mv -- "$marker" "$dir/restore-verified.txt"
  docker rm -fv "$container" >/dev/null
  trap - EXIT
  printf 'Verified the hashed database archive in an isolated PostgreSQL 17 restore.\n'
)

check() {
  local ref=$1 dir=$2
  valid_ref "$ref"
  verify_files "$dir"
  [[ "$(cat "$dir/source-project-ref.txt")" == "$ref" ]] || die 'Backup target does not match staging.'
  [[ -f "$dir/restore-verified.txt" && ! -L "$dir/restore-verified.txt" ]] ||
    die 'The backup has no completed restore verification.'
  [[ "$(cat "$dir/restore-verified.txt")" == "$(verification_line "$dir")" ]] ||
    die 'Restore verification does not match this backup manifest.'
  printf 'Verified staging database backup and matching restore proof.\n'
}

case "${1:-}" in
  capture) [[ $# == 3 ]] || die 'Usage: staging_backup.sh capture PROJECT_REF BACKUP_DIR'
    capture "$2" "$3" ;;
  verify) [[ $# == 2 ]] || die 'Usage: staging_backup.sh verify BACKUP_DIR'
    verify "$2" ;;
  check) [[ $# == 3 ]] || die 'Usage: staging_backup.sh check PROJECT_REF BACKUP_DIR'
    check "$2" "$3" ;;
  *) die 'Usage: staging_backup.sh {capture PROJECT_REF BACKUP_DIR | verify BACKUP_DIR | check PROJECT_REF BACKUP_DIR}' ;;
esac
