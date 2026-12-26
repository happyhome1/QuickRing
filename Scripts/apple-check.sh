#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
build=$(mktemp -d "${TMPDIR:-/tmp}/QuickRingAppleTest-XXXXXXXX")
trap 'rm -rf "$build"' EXIT
swift build -c debug --target QuickRingCore -j 4 > "$build/compile.log"
# Compile the adapter unmodified except for the SDK import. The replacement store lives only in this test.
sed '/^import EventKit$/d' AppHost/AppleCalendars.swift > "$build/AppleCalendars.swift"
xcrun swiftc -parse-as-library -I .build/debug/Modules .build/debug/QuickRingCore.build/*.swift.o Tests/AppleFixture.swift "$build/AppleCalendars.swift" -o "$build/AppleFixture"
if otool -L "$build/AppleFixture" | grep -F 'EventKit.framework'; then
    echo "Unexpected EventKit dependency." >&2
    exit 1
fi
"$build/AppleFixture"
