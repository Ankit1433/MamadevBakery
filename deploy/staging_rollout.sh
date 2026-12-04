#!/usr/bin/env bash
set -euo pipefail
umask 077

die() { printf '%s\n' "$1" >&2; exit 1; }

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
stage_ref=xioavpiakcvwxumpwvoe
mode=${1:-}
case "$mode:$#" in
  plan:1|apply:2|release:2) ;;
  *) die 'Usage: deploy/staging_rollout.sh plan | apply BACKUP_DIR | release NEW_BACKUP_DIR' ;;
esac

if [[ "${SUPABASE_PROJECT_REF:-$stage_ref}" != "$stage_ref" ]]; then
  die 'This rollout is only for the existing Mamadev Bakery staging project.'
fi
for tool in git supabase awk jq curl tar; do
  command -v "$tool" >/dev/null || die "Install $tool before running this rollout."
done
if [[ ! "${SUPABASE_PUBLISHABLE_KEY:-}" =~ ^sb_publishable_[A-Za-z0-9_-]+$ ]]; then
  die 'Set SUPABASE_PUBLISHABLE_KEY to the existing staging project publishable key.'
fi

revision=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" merge-base --is-ancestor 4963db142bf6f93105677b1f274ae83c2a33491f "$revision" ||
  die 'Use a reviewed checkout descended from the v1.3.0 release commit.'
changed=$(git -C "$repo" diff --name-only --no-renames --diff-filter=a 4963db142bf6f93105677b1f274ae83c2a33491f "$revision" -- supabase/migrations)
[[ -z "$changed" ]] || die 'Published baseline migration files must remain intact.'
additions=$(git -C "$repo" diff --name-only --no-renames --diff-filter=A 4963db142bf6f93105677b1f274ae83c2a33491f "$revision" -- supabase/migrations)
while IFS= read -r migration; do
  [[ -n "$migration" ]] || continue
  filename=${migration##*/}
  [[ "$filename" =~ ^[0-9]{14}_.+\.sql$ && "${filename%%_*}" > 20261201002500 ]] ||
    die 'New migrations must sort after the last published baseline version.'
done <<< "$additions"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$repo" archive "$revision" supabase | tar -x -C "$work"
for migration in "$work"/supabase/migrations/*.sql; do
  filename=${migration##*/}
  printf '%s\n' "${filename%%_*}"
done | LC_ALL=C sort >"$work/expected"
local_count=$(awk 'END {print NR}' "$work/expected")
if ((local_count < 21)) || [[ -n "$(uniq -d "$work/expected")" ]]; then
  die 'Expected the published baseline and unique version numbers.'
fi

export SUPABASE_PROJECT_REF="$stage_ref"
export NO_COLOR=1

cli() { supabase --workdir "$work" "$@"; }

migration_history() {
  cli migration list --linked >"$work/history"
  cat "$work/history"
  awk -F '|' '$1 ~ /^[[:space:]0-9]*$/ && NF >= 2 {
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
    if ($2 != "") print $2
  }' "$work/history" >"$work/applied"
  applied_count=$(awk 'END {print NR}' "$work/applied")
  if ((applied_count < 21 || applied_count > local_count)) ||
      ! head -n "$applied_count" "$work/expected" | cmp -s - "$work/applied"; then
    die 'Remote migration history does not match the reviewed staging upgrade path.'
  fi
}

printf 'Preparing staging project %s from source %s.\n' "$stage_ref" "$revision"
"$repo/deploy/staging_smoke.sh"
cli link --project-ref "$stage_ref" --yes
migration_history
cli db push --linked --dry-run --yes
if [[ "$mode" == plan ]]; then
  printf 'Read-only plan complete. Staging has %s of %s expected migrations.\n' "$applied_count" "$local_count"
  exit 0
fi

backup_dir=$2
if [[ "$mode" == release ]]; then
  "$repo/deploy/staging_backup.sh" capture "$stage_ref" "$backup_dir"
  "$repo/deploy/staging_backup.sh" verify "$backup_dir"
fi
"$repo/deploy/staging_backup.sh" check "$stage_ref" "$backup_dir"
migration_history
backup_count=$(awk 'END {print NR}' "$backup_dir/migration-history.txt")
if [[ "$mode" == release ]] && ! cmp -s "$work/applied" "$backup_dir/migration-history.txt"; then
  die 'The current migration history changed after the backup. Capture a fresh backup.'
fi
if ((backup_count < 21 || backup_count > applied_count)) ||
    ! head -n "$backup_count" "$work/applied" | cmp -s - "$backup_dir/migration-history.txt"; then
  die 'The verified backup must match the current migration history or its reviewed prefix.'
fi

cli db push --linked --yes
migration_history
[[ "$applied_count" == "$local_count" ]] || die 'The staging database did not record all expected migrations.'

functions=(razorpay-checkout razorpay-webhook bakery-notifications)
for function in "${functions[@]}"; do
  cli functions deploy "$function" --project-ref "$stage_ref" --use-api
done
cli functions list --project-ref "$stage_ref" --output json >"$work/functions.json"
for function in "${functions[@]}"; do
  jq -e --arg function "$function" 'any(.[]; .slug == $function and .status == "ACTIVE")' \
    "$work/functions.json" >/dev/null || die "Deployment metadata did not confirm $function as active."
done
"$repo/deploy/staging_smoke.sh"
printf 'Staging migration and Edge rollout complete. Run authenticated acceptance next.\n'
