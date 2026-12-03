#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
  printf 'Usage: %s PREVIOUS_SOURCE_REVISION RELEASE_SOURCE_REVISION\n' "$0" >&2
  exit 64
fi

previous=$(git rev-parse --verify "$1^{commit}")
release=$(git rev-parse --verify "$2^{commit}")
git merge-base --is-ancestor "$previous" "$release"
version=$(git show "$release:pubspec.yaml" | sed -n 's/^version: //p')
printf '# Mamadev Bakery staging %s\n\nSource revision `%s`\n\n## Changes since the preceding release\n\n' \
  "$version" "$release"
git log --reverse --no-merges --format='- %s' "$previous..$release"
printf '\n[Acceptance and operator checks](https://github.com/Ankit1433/MamadevBakery/blob/%s/docs/ACCEPTANCE.md)\n' "$release"
