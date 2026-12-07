#!/bin/bash
# Builds Explorer.app into ./build. Pass "install" to also copy it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --product Explorer
BIN="$(swift build -c release --show-bin-path)/Explorer"

APP=build/Explorer.app
mkdir -p build
if [ ! -f build/AppIcon.icns ]; then
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Explorer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Sign with the same local certificate every build, so macOS keeps the folder permissions
# (an ad-hoc signature changes with every build and makes macOS ask again). See scripts/signing-identity.sh.
if KEYCHAIN="$(scripts/signing-identity.sh)"; then
  codesign --force --keychain "$KEYCHAIN" --sign "Explorer Local Signing" "$APP"
else
  echo "warning: no local signing certificate; signing ad hoc (macOS will ask for folder access again)" >&2
  codesign --force --sign - "$APP"
fi
echo "Built $APP"

if [ "${1:-}" = "install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Explorer.app"
  ditto "$APP" "$HOME/Applications/Explorer.app"
  echo "Installed to ~/Applications/Explorer.app"
fi
