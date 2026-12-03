#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

die() { printf '%s\n' "$1" >&2; exit 1; }

[[ $# == 2 ]] || die "Usage: $0 BASELINE_REVISION RELEASE_REVISION"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
baseline=$(git rev-parse --verify "$1^{commit}")
release=$(git rev-parse --verify "$2^{commit}")
git merge-base --is-ancestor "$baseline" "$release" ||
  die 'The baseline must be an ancestor of the release.'
mapfile -t history < <(git ls-tree -r --name-only "$baseline" -- supabase/migrations/)
mapfile -t final < <(git ls-tree -r --name-only "$release" -- supabase/migrations/)
(( ${#history[@]} > 0 && ${#final[@]} > ${#history[@]} )) ||
  die 'The release must extend a nonempty migration history.'

mapfile -t changes < <(
  git diff --name-status --no-renames "$baseline" "$release" -- supabase/migrations/
)
for change in "${changes[@]}"; do
  [[ "$change" == "A"$'\t'* ]] ||
    die 'The release modified an existing migration.'
done

last=''
versions=()
for path in "${final[@]}"; do
  file=${path#supabase/migrations/}
  [[ "$file" =~ ^([0-9]{14})_([a-z0-9_]+)\.sql$ ]] ||
    die "Unsupported migration filename $path."
  number=${BASH_REMATCH[1]}
  [[ "$number" > "$last" ]] || die 'Migration versions must be unique.'
  versions+=("$number")
  last=$number
done
for index in "${!history[@]}"; do
  [[ "${history[index]}" == "${final[index]}" ]] ||
    die 'The release inserted a migration into the baseline history.'
done

version=$(git show "$release:pubspec.yaml" | sed -n 's/^version: \([0-9]*\.[0-9]*\.[0-9]*\)+[0-9]*$/\1/p')
[[ -n "$version" ]] || die 'Could not determine the release version.'
count=${#history[@]}
baseline_versions=$(printf "'%s', " "${versions[@]:0:count}")
baseline_versions=${baseline_versions%, }
printf '%s\n' \
  "-- Mamadev Bakery $version upgrade from $count migrations." \
  "-- Source revision $release. Baseline revision $baseline." \
  '-- Review the target and verify a restorable backup before applying.' \
  '-- The upgrade preserves existing data and skips sample seed.'
cat <<SQL

begin;
lock table supabase_migrations.schema_migrations in share row exclusive mode;

do \$bakery_upgrade\$
begin
  if (select array_agg(version order by version) from supabase_migrations.schema_migrations)
     is distinct from array[$baseline_versions]::text[] then
    raise exception 'Unexpected migration history. This upgrade requires the exact $count-version baseline and applies once.';
  end if;
end
\$bakery_upgrade\$;
SQL

for path in "${final[@]:count}"; do
  file=${path#supabase/migrations/}
  number=${file%%_*}
  name=${file#*_}
  name=${name%.sql}
  body=$(git show "$release:$path")
  delimiter="\$bakery_migration_$number\$"
  [[ "$body" != *"$delimiter"* ]] ||
    die "Migration $file conflicts with the history statement delimiter."
  printf '\n-- %s\n%s\n' "$file" "$body"
  printf "insert into supabase_migrations.schema_migrations (version, name, statements)\n"
  printf "values ('%s', '%s', array[%s\n%s\n%s]::text[]);\n" \
    "$number" "$name" "$delimiter" "$body" "$delimiter"
done

cat <<'SQL'

notify pgrst, 'reload schema';
commit;

select 'Mamadev Bakery staging upgraded' as result,
       (select count(*) from supabase_migrations.schema_migrations) as migrations_applied;
SQL
