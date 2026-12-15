//! Turns protocol messages into evdev events, tracking held keys/buttons so a
//! disconnect or switch never leaves anything stuck down.

use crate::config::Config;
use crate::keymap::{self, KeyOpts};
use crate::uinput::*;
use std::collections::BTreeSet;
use std::io;

pub trait Sink: Send {
    fn kbd(&mut self, type_: u16, code: u16, value: i32) -> io::Result<()>;
    fn ptr(&mut self, type_: u16, code: u16, value: i32) -> io::Result<()>;
    fn kbd_syn(&mut self) -> io::Result<()>;
    fn ptr_syn(&mut self) -> io::Result<()>;
}

pub struct Uinput {
    kbd: Device,
    ptr: Device,
}

impl Uinput {
    pub fn new() -> io::Result<Self> {
        let kbd = Device::create("mackvm keyboard", 1, &keymap::all_linux_keys(), &[])?;
        let ptr = Device::create(
            "mackvm pointer",
            2,
            &[BTN_LEFT, BTN_RIGHT, BTN_MIDDLE, BTN_SIDE, BTN_EXTRA],
            &[REL_X, REL_Y, REL_WHEEL, REL_HWHEEL, REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES],
        )?;
        Ok(Uinput { kbd, ptr })
    }
}

impl Sink for Uinput {
    fn kbd(&mut self, t: u16, c: u16, v: i32) -> io::Result<()> {
        self.kbd.emit(t, c, v)
    }
    fn ptr(&mut self, t: u16, c: u16, v: i32) -> io::Result<()> {
        self.ptr.emit(t, c, v)
    }
    fn kbd_syn(&mut self) -> io::Result<()> {
        self.kbd.syn()
    }
    fn ptr_syn(&mut self) -> io::Result<()> {
        self.ptr.syn()
    }
}

/// Prints events instead of injecting them (`--dry-run`).
pub struct DryRun;
impl Sink for DryRun {
    fn kbd(&mut self, t: u16, c: u16, v: i32) -> io::Result<()> {
        println!("kbd type={t} code={c} value={v}");
        Ok(())
    }
    fn ptr(&mut self, t: u16, c: u16, v: i32) -> io::Result<()> {
        println!("ptr type={t} code={c} value={v}");
        Ok(())
    }
    fn kbd_syn(&mut self) -> io::Result<()> {
        Ok(())
    }
    fn ptr_syn(&mut self) -> io::Result<()> {
        Ok(())
    }
}

pub struct Injector {
    sink: Box<dyn Sink>,
    opts: KeyOpts,
    pointer_scale: f64,
    scroll_scale: f64,
    invert_scroll: bool,
    keys_down: BTreeSet<u16>,
    buttons_down: BTreeSet<u16>,
    fx: f64,
    fy: f64,
    fv: f64,
    fh: f64,
    notch_v: i32,
    notch_h: i32,
}

fn be_i32(b: &[u8]) -> i32 {
    i32::from_be_bytes([b[0], b[1], b[2], b[3]])
}

impl Injector {
    pub fn new(sink: Box<dyn Sink>, cfg: &Config) -> Self {
        Injector {
            sink,
            opts: KeyOpts { cmd_key: cfg.cmd_key, swap_iso: cfg.swap_iso },
            pointer_scale: cfg.pointer_scale,
            scroll_scale: cfg.scroll_scale,
            invert_scroll: cfg.invert_scroll,
            keys_down: BTreeSet::new(),
            buttons_down: BTreeSet::new(),
            fx: 0.0,
            fy: 0.0,
            fv: 0.0,
            fh: 0.0,
            notch_v: 0,
            notch_h: 0,
        }
    }

    /// Apply one decrypted message. Non-input messages are ignored here.
    pub fn handle(&mut self, m: &[u8]) -> io::Result<()> {
        if m.is_empty() {
            return Ok(());
        }
        match (m[0], m.len()) {
            (crate::proto::T_KEY, 4) => {
                let code = u16::from_be_bytes([m[1], m[2]]);
                self.key(code, m[3] != 0)
            }
            (crate::proto::T_MOTION, 9) => self.motion(be_i32(&m[1..5]), be_i32(&m[5..9])),
            (crate::proto::T_BUTTON, 3) => self.button(m[1], m[2] != 0),
            (crate::proto::T_SCROLL, 10) => self.scroll(be_i32(&m[1..5]), be_i32(&m[5..9]), m[9] != 0),
            (crate::proto::T_RELEASE, _) => self.release_all(),
            _ => Ok(()),
        }
    }

    fn key(&mut self, mac: u16, down: bool) -> io::Result<()> {
        let Some(k) = keymap::mac_to_linux(mac, &self.opts) else {
            eprintln!("unmapped mac keycode {mac:#x}");
            return Ok(());
        };
        // Caps lock on macOS only reports lock-state toggles, so send a full tap.
        if mac == 0x39 {
            self.sink.kbd(EV_KEY, k, 1)?;
            self.sink.kbd_syn()?;
            self.sink.kbd(EV_KEY, k, 0)?;
            return self.sink.kbd_syn();
        }
        if down {
            self.keys_down.insert(k);
        } else if !self.keys_down.remove(&k) {
            return Ok(());
        }
        self.sink.kbd(EV_KEY, k, down as i32)?;
        self.sink.kbd_syn()
    }

    fn motion(&mut self, dx: i32, dy: i32) -> io::Result<()> {
        self.fx += dx as f64 * self.pointer_scale;
        self.fy += dy as f64 * self.pointer_scale;
        let ix = self.fx.trunc() as i32;
        let iy = self.fy.trunc() as i32;
        self.fx -= ix as f64;
        self.fy -= iy as f64;
        if ix == 0 && iy == 0 {
            return Ok(());
        }
        if ix != 0 {
            self.sink.ptr(EV_REL, REL_X, ix)?;
        }
        if iy != 0 {
            self.sink.ptr(EV_REL, REL_Y, iy)?;
        }
        self.sink.ptr_syn()
    }

    fn button(&mut self, b: u8, down: bool) -> io::Result<()> {
        let code = match b {
            0 => BTN_LEFT,
            1 => BTN_RIGHT,
            2 => BTN_MIDDLE,
            3 => BTN_SIDE,
            4 => BTN_EXTRA,
            _ => return Ok(()),
        };
        if down {
            self.buttons_down.insert(code);
        } else if !self.buttons_down.remove(&code) {
            return Ok(());
        }
        self.sink.ptr(EV_KEY, code, down as i32)?;
        self.sink.ptr_syn()
    }

    /// macOS: positive vertical = scroll up (content moves down), positive
    /// horizontal = scroll left. evdev: REL_WHEEL+ = up, REL_HWHEEL+ = right.
    fn scroll(&mut self, v: i32, h: i32, continuous: bool) -> io::Result<()> {
        let f = if continuous { self.scroll_scale } else { 120.0 };
        let sign = if self.invert_scroll { -1.0 } else { 1.0 };
        self.fv += v as f64 * f * sign;
        self.fh += -(h as f64) * f * sign;
        let iv = self.fv.trunc() as i32;
        let ih = self.fh.trunc() as i32;
        self.fv -= iv as f64;
        self.fh -= ih as f64;
        let mut any = false;
        if iv != 0 {
            self.sink.ptr(EV_REL, REL_WHEEL_HI_RES, iv)?;
            self.notch_v += iv;
            let n = self.notch_v / 120;
            if n != 0 {
                self.sink.ptr(EV_REL, REL_WHEEL, n)?;
                self.notch_v -= n * 120;
            }
            any = true;
        }
        if ih != 0 {
            self.sink.ptr(EV_REL, REL_HWHEEL_HI_RES, ih)?;
            self.notch_h += ih;
            let n = self.notch_h / 120;
            if n != 0 {
                self.sink.ptr(EV_REL, REL_HWHEEL, n)?;
                self.notch_h -= n * 120;
            }
            any = true;
        }
        if any {
            self.sink.ptr_syn()?;
        }
        Ok(())
    }

    pub fn release_all(&mut self) -> io::Result<()> {
        let keys: Vec<u16> = std::mem::take(&mut self.keys_down).into_iter().collect();
        for k in &keys {
            self.sink.kbd(EV_KEY, *k, 0)?;
        }
        if !keys.is_empty() {
            self.sink.kbd_syn()?;
        }
        let btns: Vec<u16> = std::mem::take(&mut self.buttons_down).into_iter().collect();
        for b in &btns {
            self.sink.ptr(EV_KEY, *b, 0)?;
        }
        if !btns.is_empty() {
            self.sink.ptr_syn()?;
        }
        self.fx = 0.0;
        self.fy = 0.0;
        self.fv = 0.0;
        self.fh = 0.0;
        self.notch_v = 0;
        self.notch_h = 0;
        Ok(())
    }
}
