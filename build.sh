#!/bin/bash
# Builds NoteTaker.app and installs it into ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
app=~/Applications/NoteTaker.app
pkill -x NoteTaker 2>/dev/null && sleep 1 || true
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/NoteTaker "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
# Ad-hoc signature: macOS asks for microphone and system audio permission again after each rebuild.
codesign --force --sign - "$app"
echo "installed $app"
