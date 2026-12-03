#!/usr/bin/env bash
set -euo pipefail

if [[ ! "${SUPABASE_PROJECT_REF:-}" =~ ^[a-z0-9]{20}$ ||
      ! "${SUPABASE_PUBLISHABLE_KEY:-}" =~ ^sb_publishable_[A-Za-z0-9_-]+$ ]]; then
  printf 'Set the staging project reference and its Supabase publishable key.\n' >&2
  exit 64
fi

api="https://${SUPABASE_PROJECT_REF}.supabase.co/rest/v1"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

request() {
  printf 'header = "apikey: %s"\n' "$SUPABASE_PUBLISHABLE_KEY" |
    curl --config - --proto '=https' --silent --show-error --max-time 20 "$@"
}

request --fail -H 'Content-Type: application/json' --data '{}' \
  "$api/rpc/get_storefront_settings" >"$work/settings"
jq -e '.accepting_orders | type == "boolean"' "$work/settings" >/dev/null
request --fail -H 'Content-Type: application/json' --data '{}' \
  "$api/rpc/list_products" >"$work/products"
jq -e 'type == "array" and all(.[]; has("price") and (.cost == 0))' \
  "$work/products" >/dev/null

status=$(request --output /dev/null --write-out '%{http_code}' \
  "$api/orders?select=id&limit=1")
case "$status" in
  401|403) printf 'Staging catalogue and order isolation smoke checks passed.\n' ;;
  *) printf 'Expected anonymous order access to be denied, received HTTP %s.\n' "$status" >&2; exit 1 ;;
esac
