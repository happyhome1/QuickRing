#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=release
if [[ "${1:-}" == "--debug" ]]; then mode=debug; fi
bash Scripts/ui.sh
flags=(-c "$mode" -j 4)
if [[ "$mode" == "release" ]]; then
  # Keep the checkout path out of debug information before copying either executable.
  flags+=(-debug-info-format none -Xswiftc -file-prefix-map -Xswiftc "$(pwd -P)=.")
fi
swift build "${flags[@]}" --product QuickRing
swift build "${flags[@]}" --product QuickRingFeishu
out=".build/$mode"
if [[ "$mode" == "release" ]]; then out="output/macOS-0.2"; fi
mkdir -p "$out"
if [[ -d "$out/QuickRing.app" ]]; then
  while read -r pid; do
    if [[ "$(ps -p "$pid" -o command=)" = "$PWD/$out/QuickRing.app/Contents/MacOS/QuickRing"* ]]; then
      echo "Quit the running build of QuickRing before replacing it." >&2
      exit 1
    fi
  done < <(pgrep -x QuickRing || true)
fi
if [[ ! -f .build/QuickRing.icns || Scripts/Icon.swift -nt .build/QuickRing.icns || AppHost/Emblem.swift -nt .build/QuickRing.icns ]]; then
  mkdir -p .build/QuickRing.iconset
  xcrun swiftc AppHost/Emblem.swift Scripts/Icon.swift -parse-as-library -o .build/icons
  .build/icons .build/QuickRing.iconset
  iconutil -c icns .build/QuickRing.iconset -o .build/QuickRing.icns
fi
stage="$(mktemp -d .build/package.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/QuickRing.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res/UI" "$res/Skills"
cp ".build/$mode/QuickRing" "$app/Contents/MacOS/"
cp Assets/Info.plist "$app/Contents/"
cp .build/QuickRing.icns "$res/"
cp .build/ui/{index.html,app.js,motion.js,ring.css,panel.css} "$res/UI/"
cp Assets/Skills/*.md "$res/Skills/"
helper="$app/Contents/XPCServices/local.quickring.desktop.Feishu.xpc"
mkdir -p "$helper/Contents/MacOS"
cp ".build/$mode/QuickRingFeishu" "$helper/Contents/MacOS/"
cp Assets/Feishu-Info.plist "$helper/Contents/Info.plist"
if [[ "$mode" == "release" ]]; then
  # Mach-O debug map entries include the builder's absolute source paths.
  # Strip only the packaged copies and sign the final bytes, inner bundle first.
  for file in "$app/Contents/MacOS/QuickRing" "$helper/Contents/MacOS/QuickRingFeishu"; do
    if codesign -d "$file" >/dev/null 2>&1; then codesign --remove-signature "$file"; fi
    xcrun strip -S -x "$file"
  done
fi
codesign --force --sign - --timestamp=none "$helper"
plutil -lint "$app/Contents/Info.plist" "$helper/Contents/Info.plist" Assets/QuickRing.entitlements
codesign --force --sign - --timestamp=none --entitlements Assets/QuickRing.entitlements "$app"
codesign --verify --strict --deep "$app"
if [[ "$mode" == "release" ]]; then
  node Scripts/inspect-app.cjs "$app"
  python3 Scripts/package-app.py "$app" "$stage/QuickRing.zip"
fi
# Only replace the dedicated build product after inspection and archiving succeed.
if [[ -d "$out/QuickRing.app" ]]; then mv "$out/QuickRing.app" "$stage/old.app"; fi
mv "$app" "$out/QuickRing.app"
if [[ "$mode" == "release" ]]; then
  mv "$stage/QuickRing.zip" "$out/QuickRing-0.2.0-macOS-$(uname -m).zip"
fi
echo "Built $out/QuickRing.app"
