#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
APP="$ROOT/Smap Viewer.app"

swift build -c release --package-path "$ROOT"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.build/release/SmapViewer" "$APP/Contents/MacOS/SmapViewer"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null

print "Готово: $APP"
