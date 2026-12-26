#!/bin/bash
# Builds build/DesktopPad.app. Pass "debug" for build/debug/DesktopPad.app, which has the test hook.
#
# Environment:
#   UNIVERSAL=1    build one app for both Apple silicon and Intel (needs Xcode)
#   VERSION=x.y.z  set the version (default: the latest git tag, or 0.0.0)
set -e
cd "$(dirname "$0")"
config="${1:-release}"
if [ -z "$VERSION" ]; then
    VERSION="$(git describe --tags --abbrev=0 2>/dev/null || true)"
    VERSION="${VERSION#v}"
    VERSION="${VERSION:-0.0.0}"
fi
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: VERSION must look like 1.2.3, got '$VERSION'" >&2
    exit 1
fi
flags="-c $config"
[ "$UNIVERSAL" = 1 ] && flags="$flags --arch arm64 --arch x86_64"
swift build $flags
bin="$(swift build $flags --show-bin-path)"
app="build/DesktopPad.app"
[ "$config" = debug ] && app="build/debug/DesktopPad.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$app/Contents/Info.plist"
cp assets/AppIcon.icns "$app/Contents/Resources/" # Drawn by scripts/make-icon.swift.
cp "$bin/DesktopPad" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
echo "Built $app $VERSION"
