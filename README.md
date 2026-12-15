# mackvm

Use the Mac's keyboard and trackpad on Omarchy. Ctrl+Option+Cmd+Space toggles which
machine receives input and switches the AOC monitor's input over DDC.

- `linux/`: `mackvmd`, a Rust daemon (systemd user service) that creates virtual
  keyboard/pointer devices via /dev/uinput. Config: `~/.config/mackvm/config`.
- `mac/`: MacKVM, a Swift menu-bar app. See MAC_SETUP.md.

## Omarchy setup
    linux/install.sh                 # build, install ~/.local/bin/mackvmd, enable service
    sudo linux/install-root.sh       # udev rule for /dev/uinput + ufw rule for port 4799
    mackvmd show-psk                 # shared key for the Mac config
    journalctl --user -u mackvmd -f  # logs

Tuning (in ~/.config/mackvm/config, then `systemctl --user restart mackvmd`):
`pointer_scale`, `scroll_scale`, `invert_scroll`, `cmd_key = super|ctrl`, `swap_iso`.
Hyprland treats the pointer as `mackvm-pointer` (flat accel, set in ~/.config/hypr/input.lua).

Protocol is documented in linux/src/proto.rs. `mackvmd test-client HOST:4799` acts as a fake
Mac (wiggles the pointer); `mackvmd vector` prints the crypto test vector.
