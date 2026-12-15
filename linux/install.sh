#!/bin/bash
# Builds mackvmd, installs it to ~/.local/bin and runs it as a systemd user service.
set -euo pipefail
cd "$(dirname "$0")"
cargo build --release
install -Dm755 target/release/mackvmd "$HOME/.local/bin/mackvmd"
[ -f "$HOME/.config/mackvm/config" ] || "$HOME/.local/bin/mackvmd" init
install -Dm644 mackvmd.service "$HOME/.config/systemd/user/mackvmd.service"
systemctl --user daemon-reload
systemctl --user enable mackvmd.service
systemctl --user restart mackvmd.service
sleep 0.5
systemctl --user --no-pager status mackvmd.service | head -5
