#!/bin/bash
# Builds MacKVM, installs it to ~/Applications and starts it at login.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
DEST="$HOME/Applications/MacKVM.app"
mkdir -p "$HOME/Applications"
launchctl bootout "gui/$(id -u)/com.local.mackvm" 2>/dev/null || true
pkill -x MacKVM 2>/dev/null || true
rm -rf "$DEST"
cp -R build/MacKVM.app "$DEST"

CFG="$HOME/.config/mackvm/config"
if [ ! -f "$CFG" ]; then
  mkdir -p "$(dirname "$CFG")"
  cat > "$CFG" <<CONF
# MacKVM client config
host = omarchy.local
port = 4799
# paste the value printed by \`mackvmd show-psk\` on Omarchy
psk = REPLACE_ME
# shell commands run when switching (monitor input over DDC, via m1ddc).
# Input numbers vary by monitor: HDMI1 is usually 17, USB-C often 27
# (18 on the AOC U27B3CF). Leave empty to switch the monitor by hand.
ddc_to_remote = /opt/homebrew/bin/m1ddc set input 17
ddc_to_local = /opt/homebrew/bin/m1ddc set input 27
forward_media_keys = true
CONF
  chmod 600 "$CFG"
  echo "created $CFG: fill in psk (and check the DDC input numbers)"
fi

PLIST="$HOME/Library/LaunchAgents/com.local.mackvm.plist"
mkdir -p "$(dirname "$PLIST")"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.local.mackvm</string>
  <key>ProgramArguments</key><array><string>$DEST/Contents/MacOS/MacKVM</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PL
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "MacKVM installed and started. Grant it Accessibility and Input Monitoring in System Settings > Privacy & Security."
