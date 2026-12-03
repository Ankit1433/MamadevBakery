#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if [[ $# != 5 ]]; then
  printf 'Usage: %s APK AAB PREVIOUS_APK VERSION_NAME VERSION_CODE\n' "$0" >&2
  exit 64
fi

apk=$1 aab=$2 previous=$3 version=$4 build=$5
package=in.smartbakery.smart_bakery
tools=${BAKERY_ANDROID_BUILD_TOOLS:-${ANDROID_HOME:?Set ANDROID_HOME}/build-tools/36.0.0}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

bundletool() {
  if [[ -n "${BAKERY_BUNDLETOOL_JAR:-}" ]]; then
    java -jar "$BAKERY_BUNDLETOOL_JAR" "$@"
  else
    command bundletool "$@"
  fi
}

fingerprint() {
  "$tools/apksigner" verify --print-certs "$1" |
    awk '/^Signer #[0-9]+ certificate SHA-256 digest:/ { print tolower($NF) }'
}

reference=$(fingerprint "$previous")
[[ "$reference" =~ ^[a-f0-9]{64}$ && "$(fingerprint "$apk")" == "$reference" ]] || {
  printf 'APK must have the preceding staging APK signer.\n' >&2
  exit 1
}
"$tools/zipalign" -c -P 16 4 "$apk"
"$tools/aapt" dump badging "$previous" >"$temp/previous"
"$tools/aapt" dump badging "$apk" >"$temp/current"

# In strict mode JDK 17 reports code 4 for our pinned self-signed staging leaf.
# Other strict warnings, including unsigned entries, fail the check.
result=0
jarsigner -verify -strict "$aab" >"$temp/jarsigner" || result=$?
if [[ "$result" != 0 && "$result" != 4 ]] ||
    ! grep -Eq '^jar verified(\.|,)' "$temp/jarsigner"; then
  cat "$temp/jarsigner" >&2
  exit 1
fi
bundle_fingerprint=$(keytool -printcert -jarfile "$aab" |
  awk '/^[[:space:]]*SHA256:/ { gsub(/:/,"",$2); print tolower($2) }')
[[ "$bundle_fingerprint" == "$reference" ]] || {
  printf 'Bundle signer does not match the preceding staging APK.\n' >&2
  exit 1
}
bundletool validate --bundle="$aab" >/dev/null
bundletool dump manifest --bundle="$aab" >"$temp/manifest.xml"

python3 - "$temp" "$apk" "$aab" "$package" "$version" "$build" <<'PY'
from pathlib import Path
import re
import sys
from xml.etree import ElementTree
from zipfile import ZipFile

checks, apk, aab, package, version, build = sys.argv[1:]
checks = Path(checks)
android = '{http://schemas.android.com/apk/res/android}'

def require(ok, message):
    if not ok:
        raise SystemExit(message)

def badging(name):
    match = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'",
                      (checks / name).read_text(), re.MULTILINE)
    require(match is not None, f'Could not read APK metadata for {name}.')
    return match.groups()

old_package, old_build, _ = badging('previous')
require(old_package == package and badging('current') == (package, build, version),
        'APK identity or version is inconsistent.')
require(int(build) > int(old_build), 'The build number must increase.')
manifest = ElementTree.parse(checks / 'manifest.xml').getroot()
require((manifest.get('package'), manifest.get(android + 'versionCode'),
         manifest.get(android + 'versionName')) == (package, build, version),
        'Bundle identity or version is inconsistent.')
for file, prefix, abis in ((apk, 'lib', ('arm64-v8a',)),
                           (aab, 'base/lib', ('arm64-v8a', 'armeabi-v7a', 'x86_64'))):
    with ZipFile(file) as archive:
        entries = set(archive.namelist())
        require(all(f'{prefix}/{abi}/{lib}.so' in entries
                    for abi in abis for lib in ('libapp', 'libflutter')),
                f'Flutter native libraries are missing in {file}.')
PY

printf 'Verified signed Android staging %s (%s), package %s.\n' "$version" "$build" "$package"
sha256sum "$apk" "$aab"
