#!/bin/zsh
# Launches the built app on a given screen and saves a window screenshot.
# Usage: scripts/screenshot.sh <screen> <out.png> [extra args...]
set -euo pipefail
cd "$(dirname "$0")/.."
SCREEN="$1"; OUT="$2"; shift 2
pkill -x CleanAnalog 2>/dev/null || true
sleep 0.5
open dist/CleanAnalog.app --args -startScreen "$SCREEN" "$@"
sleep "${WAIT:-3}"
WID=$(swift scripts/window-id.swift)
screencapture -x -o -l "$WID" "$OUT"
echo "$OUT"
