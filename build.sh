#!/bin/bash
# Builds NoteTaker.app and installs it into ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
app=~/Applications/NoteTaker.app
pkill -x NoteTaker 2>/dev/null && sleep 1 || true
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/NoteTaker "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
cp AppIcon.icns "$app/Contents/Resources/"
# Ad-hoc signatures change every build; pinning the requirement to the bundle id keeps macOS
# permissions (microphone, audio capture, calendars) across rebuilds.
codesign --force --sign - -r='designated => identifier "dev.re.NoteTaker"' "$app"
echo "installed $app"
