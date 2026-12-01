#!/usr/bin/env bash
set -euo pipefail

image=${1:-bakery-web:qa}
container="bakery-web-qa-$$"

cleanup() {
  local status=$?
  if (( status != 0 )); then docker logs "$container" >&2 || true; fi
  docker rm -f "$container" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker run -d --name "$container" --read-only --tmpfs /tmp:size=32m,mode=1777 \
  --cap-drop=ALL --security-opt=no-new-privileges \
  -p 127.0.0.1::8080 "$image" >/dev/null
address=$(docker port "$container" 8080/tcp)
url="http://$address"
for attempt in {1..40}; do
  if [[ "$(curl -sSf --max-time 3 "$url/healthz" 2>/dev/null || true)" == ok ]]; then
    break
  fi
  if [[ "$attempt" == 40 ]]; then exit 1; fi
  sleep 0.25
done

home=$(curl -sSf --max-time 10 "$url/")
[[ "$home" == *flutter_bootstrap.js* ]]
headers=$(curl -sSfI --max-time 10 -H 'Accept-Encoding: gzip' "$url/main.dart.js")
printf '%s\n' "$headers" | tr -d '\r' | grep -iq '^Cache-Control: no-cache$'
printf '%s\n' "$headers" | tr -d '\r' | grep -iq '^Content-Encoding: gzip$'
printf '%s\n' "$headers" | tr -d '\r' | grep -iq '^X-Content-Type-Options: nosniff$'
printf '%s\n' "$headers" | tr -d '\r' | grep -iq "^Content-Security-Policy: .*frame-ancestors 'none'"
for path in '/.env' '/assets/missing.webp' '/canvaskit/missing.wasm'; do
  status=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "$url$path")
  [[ "$status" == 404 ]]
done
echo 'The unprivileged web container serves the storefront, compressed scripts and correct missing-asset responses.'
