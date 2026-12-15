# MacKVM: Mac-side setup (brief for the Claude session on the Mac)

Omarchy (hostname `omarchy`, Hyprland) runs `mackvmd`, which listens on TCP 4799 and
injects input through /dev/uinput. This folder's `mac/` directory is the Mac
client: a menu-bar app that, after Ctrl+Option+Cmd+Space, captures the
keyboard and trackpad, blocks them on the Mac, and streams them (AES-256-GCM, pre-shared
key) to Omarchy. The same hotkey switches back. It also runs a DDC command on each switch
so the AOC U27B3CF monitor changes input (Mac = USB-C, Omarchy = HDMI1).

The Swift code has **not been compiled yet**: it was written on Linux. Expect to fix
small compile errors. Keep the wire protocol identical to `linux/src/proto.rs`.

## Steps

1. Copy the `mac/` folder to the Mac (e.g. `scp -r oliver@omarchy.local:Projects/mackvm/mac ~/mackvm-mac`,
   or however the user prefers). Needs Xcode command line tools (`xcode-select --install`).
2. `./build.sh`. It ends by running `--selftest`, whose output **must exactly equal**:
   ```
c2s b323a9fb8e2950091cfcc7b3773cbdadbf8b3092d3b9907d09d7a1ab1e905d58
s2c ed484c5e500db8643f496dbe21c131cd50846471c3876ac02b4ff302df3d6a73
f0 16b71a05ebae11912e503179eecf9837fa40031b11b8
f1 6dbf0a38f795d5481a73ecc8f3da971ba575ddf2
   ```
   If it differs, the crypto doesn't match the server. Fix the Swift side.
3. Find which network reaches Omarchy: `nc -vz omarchy.local 4799`, or try 192.168.86.240
   (wired) and 192.168.0.7 (Wi-Fi). Use whichever works as `host`.
4. Monitor input values: `brew install m1ddc`, then with the monitor on USB-C run
   `m1ddc get input` (that's the local value). HDMI1 is usually 17. Check that
   `m1ddc set input 17` switches to Omarchy. Then check that `m1ddc set input <usbc>`,
   **sent while the monitor is showing HDMI1**, brings it back. Some monitors ignore DDC on
   an inactive input. If so, note it: the user will have to switch back with the monitor button.
   If DDC doesn't work at all, check that DDC/CI is turned on in the monitor's on-screen menu.
   **Confirmed on the AOC U27B3CF (15 Dec 2026): HDMI1 = 17, USB-C = 18** (not the usual 27,
   which it ignores). Both work when sent from the Mac, including 18 while HDMI1 is showing.
   `m1ddc get input` always returns 17 on this monitor, so check switches by looking at the screen.
5. `./install.sh`: installs ~/Applications/MacKVM.app and a LaunchAgent, and creates
   ~/.config/mackvm/config. Fill in:
   - `psk`: on Omarchy, run `mackvmd show-psk` (ask the user for it, or ssh over and run it)
   - `host` from step 3, and the `ddc_to_remote` / `ddc_to_local` commands from step 4
   Then use "Restart MacKVM" from the menu bar.
6. The user grants MacKVM **Accessibility** and **Input Monitoring** in System Settings >
   Privacy & Security. Every rebuild changes the ad-hoc signature, so permissions must be
   removed and granted again after rebuilding.
7. Test: the menu bar should show a keyboard icon with no ⚠︎. Press Ctrl+Option+Cmd+Space.
   The Omarchy cursor should move with the trackpad and typing should reach Omarchy. Press
   the hotkey again to return. Logs: `log stream --predicate 'process == "MacKVM"'`.

## Behaviour notes
- Cmd → Super, Option → Alt, Ctrl → Ctrl (set on Omarchy in ~/.config/mackvm/config: `cmd_key`).
- Omarchy handles key repeat, so the Mac's auto-repeat events are dropped.
- If the link drops while controlling Omarchy, the Mac takes its input back and switches the monitor back.
- Secure Input (password fields, some terminals) stops macOS from handing keystrokes to
  event taps, so typing stays on the Mac. The menu shows a warning when it's on.
