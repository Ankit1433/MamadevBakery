#!/usr/bin/env bash
set -euo pipefail
umask 077

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
: "${BAKERY_QA_CONTAINER:?Run the archive fixture via db-docker.sh}"
[[ "${BAKERY_QA_DATABASE:-}" == bakery_upgrade_30 ]]
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
ref=fixtureproject000001
backup="$root/deploy/staging_backup.sh"

# Build the operator archive format from the already populated, migrated
# local fixture. The exported schemas match the hosted capture helper.
printf '%s\n' "$ref" >"$work/source-project-ref.txt"
printf '%s\n' 802e3fdbafca4ab12d006fbf716336ef5b548e9a >"$work/app-revision.txt"
"$BAKERY_PSQL" -X -qAt -v ON_ERROR_STOP=1 \
  -c 'select version from supabase_migrations.schema_migrations order by version' >"$work/migration-history.txt"
docker exec "$BAKERY_QA_CONTAINER" pg_dump -U postgres --format=custom --no-owner \
  --schema=public --schema=bakery_private --schema=auth --schema=storage \
  --schema=extensions --schema=supabase_migrations "$BAKERY_QA_DATABASE" >"$work/bakery.dump"
(cd "$work" && sha256sum bakery.dump app-revision.txt source-project-ref.txt migration-history.txt >SHA256SUMS)

"$backup" verify "$work"
"$backup" check "$ref" "$work"
if "$backup" check fixtureproject000002 "$work" >"$work/check.log" 2>&1; then
  printf 'An unrelated project accepted the restored archive.\n' >&2
  exit 1
fi
grep -Fq 'Backup target does not match staging.' "$work/check.log"

printf '\n' >>"$work/migration-history.txt"
if "$backup" check "$ref" "$work" >"$work/check.log" 2>&1; then
  printf 'A changed archive manifest retained its restore proof.\n' >&2
  exit 1
fi
grep -Fq 'Backup manifest does not match the archive and metadata.' "$work/check.log"
printf 'Staging archive fixture preserved restored access and rejected mismatched project and tampered history.\n'
