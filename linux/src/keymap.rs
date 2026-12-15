//! macOS virtual keycodes (kVK_*) -> Linux evdev keycodes (KEY_*).
//! Codes >= 0x100 on the wire are macOS media keys (0x100 + NX_KEYTYPE_*).

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum CmdKey {
    Super,
    Ctrl,
}

pub struct KeyOpts {
    pub cmd_key: CmdKey,
    /// On ISO Mac keyboards the § key (left of 1) and the key beside left
    /// shift report swapped codes. Set to swap them back.
    pub swap_iso: bool,
}

const KEY_LEFTCTRL: u16 = 29;
const KEY_RIGHTCTRL: u16 = 97;
const KEY_LEFTMETA: u16 = 125;
const KEY_RIGHTMETA: u16 = 126;
const KEY_LEFTALT: u16 = 56;
const KEY_RIGHTALT: u16 = 100;
const KEY_GRAVE: u16 = 41;
const KEY_102ND: u16 = 86;

pub fn mac_to_linux(code: u16, o: &KeyOpts) -> Option<u16> {
    let k = match code {
        // modifiers
        0x37 => return Some(if o.cmd_key == CmdKey::Super { KEY_LEFTMETA } else { KEY_LEFTCTRL }),
        0x36 => return Some(if o.cmd_key == CmdKey::Super { KEY_RIGHTMETA } else { KEY_RIGHTCTRL }),
        0x3B => return Some(if o.cmd_key == CmdKey::Super { KEY_LEFTCTRL } else { KEY_LEFTMETA }),
        0x3E => return Some(if o.cmd_key == CmdKey::Super { KEY_RIGHTCTRL } else { KEY_RIGHTMETA }),
        0x3A => KEY_LEFTALT,
        0x3D => KEY_RIGHTALT,
        0x38 => 42,  // LEFTSHIFT
        0x3C => 54,  // RIGHTSHIFT
        0x39 => 58,  // CAPSLOCK
        // ISO section / grave
        0x0A => if o.swap_iso { KEY_GRAVE } else { KEY_102ND },
        0x32 => if o.swap_iso { KEY_102ND } else { KEY_GRAVE },
        // letters
        0x00 => 30, // A
        0x0B => 48, // B
        0x08 => 46, // C
        0x02 => 32, // D
        0x0E => 18, // E
        0x03 => 33, // F
        0x05 => 34, // G
        0x04 => 35, // H
        0x22 => 23, // I
        0x26 => 36, // J
        0x28 => 37, // K
        0x25 => 38, // L
        0x2E => 50, // M
        0x2D => 49, // N
        0x1F => 24, // O
        0x23 => 25, // P
        0x0C => 16, // Q
        0x0F => 19, // R
        0x01 => 31, // S
        0x11 => 20, // T
        0x20 => 22, // U
        0x09 => 47, // V
        0x0D => 17, // W
        0x07 => 45, // X
        0x10 => 21, // Y
        0x06 => 44, // Z
        // digits row
        0x12 => 2,  // 1
        0x13 => 3,  // 2
        0x14 => 4,  // 3
        0x15 => 5,  // 4
        0x17 => 6,  // 5
        0x16 => 7,  // 6
        0x1A => 8,  // 7
        0x1C => 9,  // 8
        0x19 => 10, // 9
        0x1D => 11, // 0
        0x1B => 12, // MINUS
        0x18 => 13, // EQUAL
        // punctuation
        0x21 => 26, // LEFTBRACE
        0x1E => 27, // RIGHTBRACE
        0x2A => 43, // BACKSLASH
        0x29 => 39, // SEMICOLON
        0x27 => 40, // APOSTROPHE
        0x2B => 51, // COMMA
        0x2F => 52, // DOT
        0x2C => 53, // SLASH
        // editing / whitespace
        0x24 => 28,  // ENTER
        0x30 => 15,  // TAB
        0x31 => 57,  // SPACE
        0x33 => 14,  // BACKSPACE
        0x35 => 1,   // ESC
        0x75 => 111, // DELETE (forward delete)
        0x72 => 110, // Help -> INSERT
        0x73 => 102, // HOME
        0x77 => 107, // END
        0x74 => 104, // PAGEUP
        0x79 => 109, // PAGEDOWN
        0x7B => 105, // LEFT
        0x7C => 106, // RIGHT
        0x7D => 108, // DOWN
        0x7E => 103, // UP
        // function keys
        0x7A => 59,  // F1
        0x78 => 60,  // F2
        0x63 => 61,  // F3
        0x76 => 62,  // F4
        0x60 => 63,  // F5
        0x61 => 64,  // F6
        0x62 => 65,  // F7
        0x64 => 66,  // F8
        0x65 => 67,  // F9
        0x6D => 68,  // F10
        0x67 => 87,  // F11
        0x6F => 88,  // F12
        0x69 => 183, // F13
        0x6B => 184, // F14
        0x71 => 185, // F15
        0x6A => 186, // F16
        0x40 => 187, // F17
        0x4F => 188, // F18
        0x50 => 189, // F19
        0x5A => 190, // F20
        // keypad
        0x52 => 82, // KP0
        0x53 => 79, // KP1
        0x54 => 80, // KP2
        0x55 => 81, // KP3
        0x56 => 75, // KP4
        0x57 => 76, // KP5
        0x58 => 77, // KP6
        0x59 => 71, // KP7
        0x5B => 72, // KP8
        0x5C => 73, // KP9
        0x41 => 83, // KPDOT
        0x43 => 55, // KPASTERISK
        0x45 => 78, // KPPLUS
        0x4E => 74, // KPMINUS
        0x4B => 98, // KPSLASH
        0x4C => 96, // KPENTER
        0x51 => 117, // KPEQUAL
        0x47 => 69, // Clear -> NUMLOCK
        // hardware volume keys (some keyboards send these as keycodes)
        0x48 => 115, // VOLUMEUP
        0x49 => 114, // VOLUMEDOWN
        0x4A => 113, // MUTE
        // JIS
        0x5D => 124, // YEN
        0x5E => 89,  // RO
        0x5F => 95,  // KPJPCOMMA
        0x66 => 94,  // Eisu -> MUHENKAN
        0x68 => 92,  // Kana -> HENKAN
        0x6E => 127, // context menu -> COMPOSE
        // media keys: 0x100 + NX_KEYTYPE_*
        0x100 => 115, // SOUND_UP -> VOLUMEUP
        0x101 => 114, // SOUND_DOWN -> VOLUMEDOWN
        0x102 => 225, // BRIGHTNESS_UP
        0x103 => 224, // BRIGHTNESS_DOWN
        0x107 => 113, // MUTE
        0x110 => 164, // PLAY -> PLAYPAUSE
        0x111 => 163, // NEXT -> NEXTSONG
        0x112 => 165, // PREVIOUS -> PREVIOUSSONG
        0x113 => 163, // FAST -> NEXTSONG
        0x114 => 165, // REWIND -> PREVIOUSSONG
        0x115 => 230, // ILLUMINATION_UP -> KBDILLUMUP
        0x116 => 229, // ILLUMINATION_DOWN -> KBDILLUMDOWN
        _ => return None,
    };
    Some(k)
}

/// Every evdev key code the virtual keyboard must advertise.
pub fn all_linux_keys() -> Vec<u16> {
    let o = KeyOpts { cmd_key: CmdKey::Super, swap_iso: false };
    let mut v: Vec<u16> = (0u16..0x200).filter_map(|c| mac_to_linux(c, &o)).collect();
    v.extend([KEY_LEFTCTRL, KEY_RIGHTCTRL, KEY_LEFTMETA, KEY_RIGHTMETA, KEY_GRAVE, KEY_102ND]);
    v.sort();
    v.dedup();
    v
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn mapping_is_injective_for_base_keys() {
        let o = KeyOpts { cmd_key: CmdKey::Super, swap_iso: false };
        let mut seen = std::collections::HashMap::new();
        for c in 0u16..0x80 {
            if let Some(k) = mac_to_linux(c, &o) {
                if let Some(prev) = seen.insert(k, c) {
                    panic!("mac {c:#x} and {prev:#x} both map to {k}");
                }
            }
        }
    }
    #[test]
    fn cmd_mapping() {
        let s = KeyOpts { cmd_key: CmdKey::Super, swap_iso: false };
        let c = KeyOpts { cmd_key: CmdKey::Ctrl, swap_iso: false };
        assert_eq!(mac_to_linux(0x37, &s), Some(KEY_LEFTMETA));
        assert_eq!(mac_to_linux(0x37, &c), Some(KEY_LEFTCTRL));
        assert_eq!(mac_to_linux(0x3B, &c), Some(KEY_LEFTMETA));
    }
}
