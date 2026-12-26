#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="output/macOS-0.2"
archive="$output/QuickRing-0.2.0-macOS-$(uname -m).zip"
folder="$(mktemp -d "${TMPDIR:-/tmp}/QuickRing.Verify.XXXXXXXX")"
trap 'rm -rf "$folder"' EXIT
python3 Scripts/package-app.py --verify "$output/QuickRing.app" "$archive"
ditto -x -k "$archive" "$folder"
product="$folder/QuickRing.app"
codesign --verify --deep --strict --verbose=2 "$product"
node Scripts/inspect-app.cjs "$product"
diff -qr "$product" "$output/QuickRing.app"
cmp "$product/Contents/MacOS/QuickRing" "$output/QuickRing.app/Contents/MacOS/QuickRing"
helper="Contents/XPCServices/local.quickring.desktop.Feishu.xpc"
codesign --verify --strict "$product/$helper"
cmp "$product/$helper/Contents/MacOS/QuickRingFeishu" "$output/QuickRing.app/$helper/Contents/MacOS/QuickRingFeishu"
test "$(plutil -extract CFBundleShortVersionString raw "$product/Contents/Info.plist")" = "0.2.0"
test -n "$(plutil -extract NSCalendarsFullAccessUsageDescription raw "$product/Contents/Info.plist")"
test "$(plutil -extract XPCService.JoinExistingSession raw "$product/$helper/Contents/Info.plist")" = "true"
codesign --display --entitlements - --xml "$product" > "$folder/permissions.plist"
plutil -convert json -o "$folder/permissions.json" "$folder/permissions.plist"
node - "$folder/permissions.json" <<'JS'
const assert = require("node:assert/strict")
assert.deepEqual(require(process.argv[2]),{
  "com.apple.security.app-sandbox": true,
  "com.apple.security.network.client": true,
  "com.apple.security.files.user-selected.read-write": true,
  "com.apple.security.personal-information.calendars": true,
  "com.apple.security.files.bookmarks.app-scope": true,
})
JS
long=false
feishu=false
for flag in "$@"; do
  case "$flag" in
    --long) long=true ;;
    --feishu) feishu=true ;;
    *) echo "Usage: $0 [--long] [--feishu]" >&2; exit 2 ;;
  esac
done
if [[ "$long" == true ]]; then
  "$product/Contents/MacOS/QuickRing" --self-test --idle-check
else
  "$product/Contents/MacOS/QuickRing" --self-test
fi
if [[ "$feishu" == true ]]; then
  "$product/Contents/MacOS/QuickRing" --self-test --feishu-check --list-verified
fi
shasum -a 256 "$archive"
