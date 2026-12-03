#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/repo/deploy" "$fixture/supabase/migrations"
export BAKERY_ROLLOUT_FIXTURE="$fixture"
export SUPABASE_PUBLISHABLE_KEY=sb_publishable_fixture_only
export SUPABASE_PROJECT_REF=xioavpiakcvwxumpwvoe
export PATH="$fixture/bin:$PATH"
cp "$root/deploy/staging_rollout.sh" "$fixture/repo/deploy/"
for file in "$root"/supabase/migrations/*.sql; do
  touch "$fixture/supabase/migrations/${file##*/}"
done

cat >"$fixture/bin/git" <<'SH'
#!/usr/bin/env bash
shift 2
case "$1" in
  rev-parse) printf '%s\n' fixture-revision ;;
  merge-base|diff) exit 0 ;;
  archive) tar -c -C "$BAKERY_ROLLOUT_FIXTURE" supabase ;;
  *) exit 2 ;;
esac
SH
cat >"$fixture/bin/supabase" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
shift 2
root=$BAKERY_ROLLOUT_FIXTURE
printf 'cli %s\n' "$*" >>"$root/log"
case "$1 $2" in
  'link --project-ref'|'functions deploy') ;;
  'migration list')
    printf '\n  LOCAL | REMOTE | TIME\n  ------+--------+-----\n'
    idx=0
    for path in "$root"/supabase/migrations/*.sql; do
      name=${path##*/}
      version=${name%%_*}
      idx=$((idx + 1))
      actual=''
      if [[ -e "$root/applied" ]] || ((idx <= 21)) ||
          { [[ -e "$root/partially-applied" ]] && ((idx <= 22)); }; then actual=$version; fi
      if [[ -e "$root/different-history" ]] && ((idx == 2)); then actual=20261201000001; fi
      printf '  %s | %s |\n' "$version" "$actual"
    done
    ;;
  'db push')
    if [[ " $* " != *' --dry-run '* ]]; then touch "$root/applied"; fi
    ;;
  'functions list')
    printf '%s\n' '[{"slug":"razorpay-checkout","status":"ACTIVE"},{"slug":"razorpay-webhook","status":"ACTIVE"},{"slug":"bakery-notifications","status":"ACTIVE"}]'
    ;;
  *) exit 2 ;;
esac
SH
cat >"$fixture/repo/deploy/staging_smoke.sh" <<'SH'
#!/usr/bin/env bash
printf 'smoke\n' >>"$BAKERY_ROLLOUT_FIXTURE/log"
SH
cat >"$fixture/repo/deploy/staging_backup.sh" <<'SH'
#!/usr/bin/env bash
printf 'backup %s\n' "$1" >>"$BAKERY_ROLLOUT_FIXTURE/log"
case "$1" in
  capture)
    mkdir -p "$3"
    for path in "$BAKERY_ROLLOUT_FIXTURE"/supabase/migrations/*.sql; do
      name=${path##*/}
      printf '%s\n' "${name%%_*}"
    done | sed -n '1,21p' >"$3/migration-history.txt"
    if [[ -e "$BAKERY_ROLLOUT_FIXTURE/change-during-backup" ]]; then
      touch "$BAKERY_ROLLOUT_FIXTURE/partially-applied"
    fi ;;
  verify) touch "$BAKERY_ROLLOUT_FIXTURE/verified" ;;
  check) test -e "$BAKERY_ROLLOUT_FIXTURE/verified" ;;
esac
SH
chmod +x "$fixture/bin/"* "$fixture/repo/deploy/"*.sh
rollout=$fixture/repo/deploy/staging_rollout.sh

"$rollout" plan >"$fixture/output"
test ! -e "$fixture/applied"
expected_count=$(find "$fixture/supabase/migrations" -type f -name '*.sql' | awk 'END { print NR }')
grep -q "21 of $expected_count" "$fixture/output"

if SUPABASE_PROJECT_REF=abcdefghijklmnopqrst "$rollout" plan >"$fixture/output" 2>&1; then
  printf 'A different project was accepted.\n' >&2; exit 1
fi

touch "$fixture/different-history"
if "$rollout" apply "$fixture/backup" >"$fixture/output" 2>&1; then
  printf 'An unexpected migration history was accepted.\n' >&2; exit 1
fi
rm "$fixture/different-history"
test ! -e "$fixture/applied"

if "$rollout" apply "$fixture/backup" >"$fixture/output" 2>&1; then
  printf 'An unverified backup was accepted.\n' >&2; exit 1
fi
test ! -e "$fixture/applied"

touch "$fixture/change-during-backup"
if "$rollout" release "$fixture/backup" >"$fixture/output" 2>&1; then
  printf 'A migration history change during capture was accepted.\n' >&2; exit 1
fi
grep -q 'current migration history changed after the backup' "$fixture/output"
rm "$fixture/change-during-backup"
test ! -e "$fixture/applied"

cp "$fixture/backup/migration-history.txt" "$fixture/baseline-history"
sed -i '2s/./0/g' "$fixture/backup/migration-history.txt"
if "$rollout" apply "$fixture/backup" >"$fixture/output" 2>&1; then
  printf 'An unrelated backup history was accepted.\n' >&2; exit 1
fi
grep -q 'its reviewed prefix' "$fixture/output"
test ! -e "$fixture/applied"
mv -- "$fixture/baseline-history" "$fixture/backup/migration-history.txt"
"$rollout" apply "$fixture/backup" >"$fixture/output"
test -e "$fixture/applied"
rm "$fixture/applied" "$fixture/partially-applied"

: >"$fixture/log"
"$rollout" release "$fixture/backup" >"$fixture/output"
test -e "$fixture/applied"
cat >"$fixture/expected" <<'TXT'
smoke
cli link --project-ref xioavpiakcvwxumpwvoe --yes
cli migration list --linked
cli db push --linked --dry-run --yes
backup capture
backup verify
backup check
cli migration list --linked
cli db push --linked --yes
cli migration list --linked
cli functions deploy razorpay-checkout --project-ref xioavpiakcvwxumpwvoe --use-api
cli functions deploy razorpay-webhook --project-ref xioavpiakcvwxumpwvoe --use-api
cli functions deploy bakery-notifications --project-ref xioavpiakcvwxumpwvoe --use-api
cli functions list --project-ref xioavpiakcvwxumpwvoe --output json
smoke
TXT
diff -u "$fixture/expected" "$fixture/log"
printf 'Staging rollout plan, project/history gates, backup gate and deployment sequence passed with local fixtures.\n'
