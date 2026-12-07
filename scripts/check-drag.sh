#!/bin/bash
# Checks that dragging files out of Explorer gives other apps what Finder gives them: a file URL
# per file plus the legacy filename list (read by Cocoa, Electron/Chrome, Adobe, Java... apps).
# Run it after a macOS update or after changing drag code. It opens an Explorer window for about
# a minute (scripted, with its own settings: your pinned folders and Recent list are untouched).
#
#   scripts/check-drag.sh [path/to/Explorer.app]     (default: build/Explorer.app)
#
# The details view is checked twice: as it runs normally, and with only the drag-start safety net
# (as if a future SwiftUI broke the first hook), so a regression in either layer shows up.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:-build/Explorer.app}"
BIN="$APP/Contents/MacOS/Explorer"
[ -x "$BIN" ] || { echo "No app at $APP (run ./build.sh first)"; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/files"
for name in alpha.png beta.png; do
  sips -s format png /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericDocumentIcon.icns \
    --out "$WORK/files/$name" >/dev/null 2>&1 || echo x > "$WORK/files/$name"
done
echo "text" > "$WORK/files/gamma.txt"
FILES="$(cd "$WORK/files" && pwd -P)"

run() { # run <hook mode> <script file>
  rm -f "$WORK/debug-log.txt"
  EXPLORER_DRAG_HOOK="$1" EXPLORER_DEBUG_SCRIPT="$2" "$BIN" >/dev/null 2>&1 &
  local pid=$!
  for _ in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  kill "$pid" 2>/dev/null || true
  cat "$WORK/debug-log.txt" 2>/dev/null || true
}

open_folder() { # the steps that open the test folder in a view (22 = details, 19 = large icons)
  printf 'wait 2\nkey 37 ctrl\ntype %s\nkey 36\nwait 1\nkey %s cmd shift\nwait 1.5\n' "$FILES" "$1"
}
# One case per launch: after a scripted drag the next scripted click doesn't register.
{ open_folder 22; printf 'key 0 ctrl\nwait 0.5\ndragrow 0 400 0\nwait 1.5\nassertdrag details-all alpha.png,beta.png,gamma.txt\ndragstatus\n'; } > "$WORK/details-all.txt"
{ open_folder 22; printf 'clickrow 0\nwait 0.5\ndragrow 1 400 0\nwait 1.5\nassertdrag details-unselected-row beta.png\n'; } > "$WORK/details-one.txt"
{ open_folder 19; printf 'key 0 ctrl\nwait 0.5\ndragicon alpha.png 300 200\nwait 1.5\nassertdrag icons-all alpha.png,beta.png,gamma.txt\n'; } > "$WORK/icons.txt"

OUT="$(
  run all "$WORK/details-all.txt"
  run all "$WORK/details-one.txt"
  run session "$WORK/details-all.txt" | sed 's/ details-/ safety-net-details-/'
  run session "$WORK/details-one.txt" | sed 's/ details-/ safety-net-details-/'
  run all "$WORK/icons.txt"
)"
echo "$OUT" | grep -E '^(PASS|FAIL|dragstatus)' || true

passes=$(echo "$OUT" | grep -c '^PASS' || true)
if [ "$passes" -eq 5 ] && ! echo "$OUT" | grep -q '^FAIL'; then
  echo "Drag check passed (5/5)."
else
  echo "Drag check FAILED ($passes/5 passed)."
  exit 1
fi
