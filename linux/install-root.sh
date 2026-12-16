#!/bin/bash
# Run once with sudo: lets your login session create virtual input devices
# and lets the Mac reach mackvmd through the firewall.
set -euo pipefail
# Optional argument: the LAN range allowed through ufw (default 192.168.0.0/16).
SUBNET="${1:-192.168.0.0/16}"
cat > /etc/udev/rules.d/60-mackvm-uinput.rules <<'RULE'
KERNEL=="uinput", SUBSYSTEM=="misc", TAG+="uaccess", OPTIONS+="static_node=uinput"
RULE
echo uinput > /etc/modules-load.d/mackvm-uinput.conf
modprobe uinput
udevadm control --reload-rules
udevadm trigger --action=change --sysname-match=uinput --subsystem-match=misc
if command -v ufw >/dev/null; then
  ufw allow from "$SUBNET" to any port 4799 proto tcp comment mackvm
fi
echo "done: /dev/uinput is now accessible to the logged-in user"
