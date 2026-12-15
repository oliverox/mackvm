#!/bin/bash
# Builds build/MacKVM.app (needs Xcode command line tools: xcode-select --install)
set -euo pipefail
cd "$(dirname "$0")"
APP=build/MacKVM.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/MacKVM" main.swift -framework Cocoa -framework Carbon
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - --identifier com.local.mackvm "$APP"
echo "built $APP"
"$APP/Contents/MacOS/MacKVM" --selftest
