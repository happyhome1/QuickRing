#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# The original design and test archives stay in the local design workspace.
if [[ -f Tests/baseline.sha256 ]]; then shasum -a 256 -c Tests/baseline.sha256; fi
shasum -a 256 -c Tests/resources.sha256
bash Scripts/build.sh --debug
swift build --product QuickRingChecks -j 4
.build/debug/QuickRingChecks
.build/debug/QuickRing.app/Contents/MacOS/QuickRing --self-test
node Tests/ui.cjs
node Tests/connections.cjs
node Tests/tags.cjs
bash Scripts/scope-check.sh
bash Scripts/apple-check.sh
if [[ "${1:-}" == "--long" ]]; then
  node Tests/motion.cjs --long
  swift build -c release --product QuickRingChecks -j 4
  .build/release/QuickRingChecks --bench
else
  node Tests/motion.cjs
fi
