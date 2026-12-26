#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
probe=$(mktemp -d "${TMPDIR:-/tmp}/QuickRingSandboxProbe-XXXXXXXX")
trap 'rm -rf "$probe"' EXIT
app="$probe/QuickRingScope.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Skills" "$probe/QuickRing"
cp Assets/Skills/*.md "$app/Contents/Resources/Skills/"
cp Assets/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string local.quickring.testprobe "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string QuickRingScope "$app/Contents/Info.plist"
plutil -replace CFBundleName -string QuickRingScope "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string QuickRingScope "$app/Contents/Info.plist"
swift build -c debug --target QuickRingCore -j 4 > "$probe/compile.log"
xcrun swiftc -parse-as-library -I .build/debug/Modules .build/debug/QuickRingCore.build/*.swift.o Tests/ScopeProbe.swift AppHost/VaultAccess.swift -o "$app/Contents/MacOS/QuickRingScope"
codesign --force --sign - --timestamp=none --entitlements Assets/QuickRing.entitlements "$app"
for step in connect restore; do
    if [[ "$step" == "connect" ]]; then args=("$probe/QuickRing"); else args=(--args --probe-restore); fi
    open -n -W -g -a "$app" --stdout "$probe/$step.txt" --stderr "$probe/$step.err" "${args[@]}"
    cat "$probe/$step.txt"
    grep -q '^PASS' "$probe/$step.txt" || { tail -15 "$probe/$step.err"; exit 1; }
done
