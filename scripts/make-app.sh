#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/MacWindowShare.app"
swift build -c release --package-path "$ROOT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.build/release/MacWindowShare" "$APP/Contents/MacOS/MacWindowShare"
cp "$ROOT/scripts/Info.plist" "$APP/Contents/Info.plist"

codesign --force --deep --sign - "$APP"
echo "Built $APP with local ad-hoc signing"
