# mackvm

**Use your Mac's keyboard and trackpad on a Linux machine with one hotkey, and have
your monitor switch with it.**

You have a Mac and a Linux box sharing one external monitor. When the monitor shows
the Linux machine, you shouldn't have to reach for a second keyboard and mouse. Press
**⌃⌥⌘ Space** on the Mac and three things happen:

1. The monitor switches to the Linux input (over DDC/CI, using [`m1ddc`](https://github.com/waydabber/m1ddc)).
2. The Mac's keyboard and trackpad stop controlling the Mac and are sent to Linux instead.
3. You're working on Linux as if the keyboard were plugged into it.

Press **⌃⌥⌘ Space** again and the monitor, keyboard and trackpad all come back to the Mac.

It's a software KVM switch that works by hotkey rather than by screen edges. It was built for a
MacBook (lid open) plus an [Omarchy](https://omarchy.org/) laptop (lid closed) on one
monitor, but the Linux side works on any Linux desktop.

```
 ┌──────────────┐   encrypted TCP (LAN)   ┌──────────────────┐
 │  Mac         │ ──────────────────────▶ │  Linux           │
 │  MacKVM.app  │  keys, pointer, scroll  │  mackvmd         │
 │  (menu bar)  │                         │  → /dev/uinput   │
 └──────┬───────┘                         └──────────────────┘
        │ m1ddc: "switch input"
        ▼
 ┌──────────────┐
 │   Monitor    │  USB-C ⇄ HDMI
 └──────────────┘
```

## Why not Synergy / Barrier / Deskflow / lan-mouse?

Those are great tools, but they're built around moving the cursor off the edge of one
screen onto another. That doesn't fit this setup: there's one monitor, and only one
machine is on it at a time. mackvm is deliberately small:

- **Hotkey switching.** No screen layout and no cursor crossing edges.
- **Switches the monitor too.** One keypress moves your screen and your input together.
- **Works on any Wayland compositor.** The Linux side creates kernel-level virtual
  devices through `/dev/uinput`, so it works on Hyprland, Sway, GNOME, KDE or X11. It
  doesn't need RemoteDesktop portals or libei, which some compositors don't fully support.
- **Small.** About 1,700 lines of Rust and Swift, with no runtime dependencies beyond the OS.

## What's in this repo

| Folder   | What it is | Runs on |
|----------|-----------|---------|
| `mac/`   | **MacKVM**: a Swift menu-bar app that captures the keyboard and trackpad with a CGEventTap, sends them to Linux, and runs the monitor-switch commands. | macOS 12+ (tested on Apple Silicon) |
| `linux/` | **mackvmd**: a Rust daemon (systemd user service) that receives the events and replays them through a virtual keyboard and virtual pointer. | Any Linux with `/dev/uinput` (tested on Omarchy / Hyprland) |

## Features

- **Toggle hotkey:** ⌃⌥⌘ Space, the same on both sides.
- **Keyboard:** every key, including function keys, the keypad, and volume/media/brightness keys.
  Cmd → Super (or Ctrl), Option → Alt, Ctrl → Ctrl. Linux handles key repeat, so it uses
  your Linux repeat settings.
- **Trackpad:** pointer movement, click, right-click, middle/back/forward buttons,
  drag, and smooth two-finger scrolling (vertical and horizontal) using high-resolution wheel events.
- **Monitor switching:** runs any shell command on each switch, normally `m1ddc set input N`.
  When you plug the Mac into the monitor while the Mac has the input, it runs `ddc_to_local`
  so the screen follows the keyboard (turn off with `switch_on_connect = false`).
- **Encrypted:** your keystrokes (including passwords) cross the network, so the link uses
  AES-256-GCM with per-session keys derived (HKDF-SHA256) from a pre-shared key.
- **Nothing gets stuck:** held keys and buttons are released on every switch, on disconnect, and
  after 4 seconds without a heartbeat. If the link drops while you're on Linux, the Mac takes
  its keyboard back and switches the monitor back.
- **Menu bar status:** shows which machine has input and whether the link is up, with a warning
  when macOS Secure Input is on or when the monitor-switch command fails (for example, when the
  Mac can no longer see the monitor; replugging the USB-C cable usually fixes that).

## Setup

You'll need the Mac and the Linux machine on the same network, a monitor connected to both,
and ideally a monitor with DDC/CI enabled (check its on-screen menu) if you want it to switch
inputs automatically.

### 1. Linux (receiver)

Requires Rust (`cargo`).

```sh
git clone https://github.com/oliverox/mackvm && cd mackvm/linux
./install.sh                 # builds, installs ~/.local/bin/mackvmd, enables the user service
sudo ./install-root.sh       # udev rule so your session can use /dev/uinput, plus a ufw rule for port 4799
mackvmd show-psk             # prints the shared key; you'll paste it into the Mac config
```

`install-root.sh` allows port 4799 from `192.168.0.0/16`. If your LAN uses another range,
pass it: `sudo ./install-root.sh 10.0.0.0/8`. If sudo can't prompt for a password (no
terminal), `pkexec bash "$PWD/install-root.sh"` shows a graphical password prompt instead.

Check it's running:

```sh
journalctl --user -u mackvmd -f        # "listening on 0.0.0.0:4799 (virtual devices ready)"
mackvmd test-client 127.0.0.1:4799     # acts as a fake Mac: your cursor should trace a small square
```

**Hyprland users:** macOS already applies pointer acceleration, so turn libinput's off for
the virtual pointer:

```lua
-- ~/.config/hypr/input.lua (Lua config)
hl.device({ name = "mackvm-pointer", accel_profile = "flat", sensitivity = 0 })
```
```ini
# hyprland.conf (classic config)
device {
    name = mackvm-pointer
    accel_profile = flat
    sensitivity = 0
}
```

### 2. Mac (sender)

Requires the Xcode command line tools (`xcode-select --install`) and, for monitor
switching, `brew install m1ddc`.

```sh
cd mackvm/mac
./make-cert.sh   # optional, once: a local signing certificate so rebuilds keep their permissions
./install.sh     # builds MacKVM.app, installs it to ~/Applications, starts it at login
```

Then:

1. **Edit `~/.config/mackvm/config`** (menu bar → *Edit Config…*):
   ```ini
   host = omarchy.local          # hostname or IP of the Linux machine
   port = 4799
   psk = <output of `mackvmd show-psk`>
   ddc_to_remote = /opt/homebrew/bin/m1ddc set input 17   # monitor input for Linux (HDMI1 is usually 17)
   ddc_to_local  = /opt/homebrew/bin/m1ddc set input 27   # monitor input for the Mac (USB-C: often 27, but see below)
   forward_media_keys = true
   switch_on_connect = true   # plugging the Mac into the monitor switches it to the Mac
   ```
2. **Grant permissions:** System Settings → Privacy & Security → enable MacKVM under
   **Accessibility** and **Input Monitoring**.
3. Use **Restart MacKVM** from the menu bar. The keyboard icon should show no ⚠︎.
4. Press **⌃⌥⌘ Space**.

`build.sh` ends with a self-test that prints a crypto test vector. It must match
`mackvmd vector` on Linux. If it doesn't, the two sides can't talk.

### Finding your monitor's input numbers

DDC input values vary by monitor. Common ones are DP1 = 15, DP2 = 16, HDMI1 = 17,
HDMI2 = 18 and USB-C = 27, but monitors often differ. Try `m1ddc set input <n>` from the Mac
and watch the screen; `m1ddc get input` isn't reliable on every monitor. Also check that the
"back to Mac" command still works **while the monitor is showing the Linux input**. Some
monitors ignore DDC on an inactive input, and then you'd have to switch back with the monitor's button.

Known values:

| Monitor | Mac (USB-C) | Linux (HDMI1) | Notes |
|---------|-------------|---------------|-------|
| AOC U27B3CF | 18 | 17 | Ignores 27. Both work from the Mac even when HDMI1 is showing; `get input` always reports 17. |

PRs adding monitors are welcome.

## Configuration (Linux)

`~/.config/mackvm/config`, then `systemctl --user restart mackvmd`:

| Key | Default | Meaning |
|-----|---------|---------|
| `listen` | `0.0.0.0:4799` | Address to listen on |
| `psk` | (generated) | 64-hex-char shared key; must match the Mac |
| `cmd_key` | `super` | What the Mac's Cmd key becomes: `super` or `ctrl` (if `ctrl`, Ctrl becomes Super) |
| `swap_iso` | `false` | Swap the § and ` keys on ISO Mac keyboards |
| `pointer_scale` | `1.0` | Pointer speed multiplier |
| `scroll_scale` | `2.0` | Trackpad scroll speed multiplier |
| `invert_scroll` | `false` | Flip scroll direction |

## Limitations

- **Gestures:** three-finger swipes, pinch-to-zoom and other trackpad gestures aren't forwarded yet.
- **Secure Input:** when a Mac password field (or an app like a terminal with "Secure Keyboard
  Entry") has focus, macOS doesn't hand keystrokes to event taps, so typing stays on the
  Mac. The menu bar warns you when this is on.
- **Keyboard layout:** physical keys are sent, and Linux applies its own layout. Use the same layout on both.
- **Permissions after rebuilding:** without `make-cert.sh` the app is ad-hoc signed, so every rebuild
  changes its signature: remove MacKVM from Accessibility / Input Monitoring and add it again after
  rebuilding. With the certificate from `make-cert.sh`, rebuilds keep their permissions.
- **One direction only:** the Mac controls Linux, not the other way round.

## Security

The Linux daemon accepts input only from a client that proves it knows the pre-shared key.
Each connection derives fresh keys from random nonces from both sides, and every frame is
authenticated, so a stranger on your LAN can't inject keystrokes or read what you type.
That said, anyone holding the PSK can type on your Linux machine. Keep the config files
private (they're created `chmod 600`) and only open the port to your local network.

The protocol is documented at the top of [`linux/src/proto.rs`](linux/src/proto.rs).

## How it works

**Mac:** a HID-level `CGEventTap` sees every keyboard, mouse, scroll and media-key event.
While switched to Linux it drops them on the Mac (returns `NULL`), detaches the cursor
(`CGAssociateMouseAndMouseCursorPosition`), and sends compact messages over a Network.framework
TCP connection with Nagle's algorithm off.

**Linux:** `mackvmd` creates two virtual devices, `mackvm keyboard` and `mackvm pointer`,
and translates macOS keycodes to evdev codes. Your compositor and libinput treat them like
any USB keyboard and mouse.

## License

[MIT](LICENSE)
