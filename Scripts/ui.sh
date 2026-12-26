#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [ ! -x node_modules/.bin/tsc ]; then npm ci --ignore-scripts --no-audit --no-fund; fi
npm run build:ui
cp RingUI/index.html RingUI/motion.js RingUI/*.css .build/ui/
