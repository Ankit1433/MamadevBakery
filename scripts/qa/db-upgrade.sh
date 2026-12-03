#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

count=$1
manifest=$2
release_sql_dir=$3
: "${BAKERY_QA_CONTAINER:?Run db-upgrade.sh via db-docker.sh}"
: "${BAKERY_QA_DATABASE:?Run db-upgrade.sh via db-docker.sh}"
psql=("${BAKERY_PSQL:?Set the disposable database client}" -X -v ON_ERROR_STOP=1)

sha256sum --check --quiet "$manifest"
mapfile -t baseline < <(awk '{print $2}' "$manifest")
current=(supabase/migrations/*.sql)
if [[ "${#baseline[@]}" != "$count" || "${current[*]:0:count}" != "${baseline[*]}" ]]; then
  printf 'The migration list must begin with the original %s migrations.\n' "$count" >&2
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
  } | "${psql[@]}" -v "version=$version" -v "name=$name" --single-transaction --file=-
}

"${psql[@]}" <<'SQL'
create schema supabase_migrations;
create table supabase_migrations.schema_migrations (
  version text primary key,
  statements text[],
  name text
);
SQL
for migration in "${baseline[@]}"; do apply_migration "$migration"; done
"${psql[@]}" <supabase/seed.sql
"${psql[@]}" <scripts/qa/upgrade-before.sql
if [[ "$count" == 30 ]]; then
  "${psql[@]}" <scripts/qa/upgrade-before-30.sql
fi

migration_history() {
  "${psql[@]}" -At -c 'select version from supabase_migrations.schema_migrations order by version'
}

reject_upgrade() {
  local sql=$1 output
  if output=$("${psql[@]}" --file=- <"$sql" 2>&1); then
    printf 'Expected the migration history guard to reject %s.\n' "$sql" >&2
    return 1
  fi
  if [[ "$output" != *'Unexpected migration history'* ]]; then
    printf '%s\n' "$output" >&2
    return 1
  fi
}

if [[ -n "$release_sql_dir" ]]; then
  version=$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+.*$/\1/p' pubspec.yaml)
  artifact="$release_sql_dir/MamadevBakery-Staging-Upgrade-$version-from-$count.sql"
  alternate=30
  if [[ "$count" == 30 ]]; then alternate=21; fi
  wrong_artifact="$release_sql_dir/MamadevBakery-Staging-Upgrade-$version-from-$alternate.sql"
  test -s "$artifact"
  test -s "$wrong_artifact"
  reject_upgrade "$wrong_artifact"
  "${psql[@]}" --file=- <"$artifact"
  reject_upgrade "$artifact"
else
  for migration in "${current[@]:count}"; do apply_migration "$migration"; done
fi

"${psql[@]}" <scripts/qa/upgrade-after.sql
if [[ "$count" == 30 ]]; then
  "${psql[@]}" <scripts/qa/upgrade-after-30.sql
fi
actual=$(migration_history)
expected=$(printf '%s\n' "${current[@]}" | sed -E 's@^supabase/migrations/([0-9]{14})_.*$@\1@')
if [[ "$actual" != "$expected" ]]; then
  printf 'The recorded migration versions do not match the repository migration files.\n' >&2
  exit 1
fi
printf 'Verified the %s-migration baseline and %d incremental migrations.\n' "$count" "$(( ${#current[@]} - count ))"
