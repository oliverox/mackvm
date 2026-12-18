#!/bin/bash
# Builds build/MacKVM.app (needs Xcode command line tools: xcode-select --install)
set -euo pipefail
cd "$(dirname "$0")"
APP=build/MacKVM.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/MacKVM" main.swift -framework Cocoa -framework Carbon
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Sign with the local certificate (make-cert.sh) if there is one, so macOS keeps the app's
# permissions across rebuilds; otherwise ad-hoc, which needs them granted again after every build.
SIGN_ID="MacKVM Local Signing"
if ! security find-identity -v -p codesigning | grep -q "\"$SIGN_ID\""; then
  SIGN_ID="-"
  echo "note: signing ad-hoc; run ./make-cert.sh so rebuilds keep their permissions"
fi
codesign --force --sign "$SIGN_ID" --identifier com.local.mackvm "$APP"
echo "built $APP"
"$APP/Contents/MacOS/MacKVM" --selftest
