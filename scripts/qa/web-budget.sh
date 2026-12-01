#!/usr/bin/env bash
set -euo pipefail

build=${1:-build/web}
script="$build/main.dart.js"
image_dir="$build/assets/assets/images"

if [[ ! -s "$script" || ! -d "$image_dir" ]]; then
  printf 'Expected a standard Flutter web release build at %s.\n' "$build" >&2
  exit 1
fi

check_bytes() {
  local label=$1 bytes=$2 maximum=$3
  printf '%s %s bytes (budget %s bytes)\n' "$label" "$bytes" "$maximum"
  if (( bytes > maximum )); then
    return 1
  fi
}

# Track first-party payload separately from the Flutter renderer and fonts.
check_bytes 'Compressed initial Dart bundle' "$(gzip -cn "$script" | wc -c)" 1048576

shopt -s nullglob
deferred_bytes=0
deferred_parts=("$build"/main.dart.js_*.part.js)
for part in "${deferred_parts[@]}"; do
  size=$(gzip -cn "$part" | wc -c)
  printf 'Compressed deferred %s %s bytes\n' "${part##*/}" "$size"
  deferred_bytes=$((deferred_bytes + size))
done
printf 'Deferred Dart parts %s, %s compressed bytes total\n' "${#deferred_parts[@]}" "$deferred_bytes"

total=0
count=0
while IFS= read -r -d '' image; do
  size=$(wc -c <"$image")
  check_bytes "Image ${image##*/}" "$size" 307200
  total=$((total + size))
  count=$((count + 1))
done < <(find "$image_dir" -type f -print0)
if (( count == 0 )); then
  printf 'No bundled bakery images found.\n' >&2
  exit 1
fi
check_bytes 'Bundled bakery images' "$total" 1572864
