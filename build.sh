#!/bin/bash
# Builds Kommit, installs it to /Applications (quitting the running copy) and launches it.
# The bundle is staged in a temp folder, so no app is left in the project.
set -euo pipefail
cd "$(dirname "$0")"
CACHE="$HOME/may/app/swift-module-cache"
mkdir -p "$CACHE"
swift build -c release --product Kommit -Xswiftc -module-cache-path -Xswiftc "$CACHE"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Kommit.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Kommit "$APP/Contents/MacOS/Kommit"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # redraw: swift scripts/make_icon.swift
codesign --force --sign - "$APP"

pkill -x Kommit 2>/dev/null || true
sleep 0.5
rm -rf /Applications/Kommit.app
cp -R "$APP" /Applications/Kommit.app
touch /Applications/Kommit.app   # refresh Finder/Dock icon cache
echo "Installed /Applications/Kommit.app"
open /Applications/Kommit.app
