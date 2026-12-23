#!/bin/bash
# Builds build/DesktopPad.app. Pass "debug" for build/debug/DesktopPad.app, which has the test hook.
set -e
cd "$(dirname "$0")"
config="${1:-release}"
swift build -c "$config"
app="build/DesktopPad.app"
[ "$config" = debug ] && app="build/debug/DesktopPad.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp assets/AppIcon.icns "$app/Contents/Resources/" # Drawn by scripts/make-icon.swift.
cp ".build/$config/DesktopPad" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
echo "Built $app"
