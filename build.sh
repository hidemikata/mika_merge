#!/bin/bash
# MikaMerge.app をビルドして build/ に出力する
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

if [ ! -f Resources/AppIcon.icns ]; then
    tmp=$(mktemp -d)
    swift scripts/make_icon.swift "$tmp/AppIcon.iconset"
    iconutil -c icns "$tmp/AppIcon.iconset" -o Resources/AppIcon.icns
    rm -rf "$tmp"
fi

APP=build/MikaMerge.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MikaMerge "$APP/Contents/MacOS/MikaMerge"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null
echo "Built: $(pwd)/$APP"
