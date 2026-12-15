//! Minimal /dev/uinput wrapper: creates one virtual keyboard and one virtual
//! pointer. Works under any Wayland compositor because the kernel exposes them
//! as ordinary evdev devices that libinput picks up.

use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::io::AsRawFd;

pub const EV_SYN: u16 = 0x00;
pub const EV_KEY: u16 = 0x01;
pub const EV_REL: u16 = 0x02;
pub const SYN_REPORT: u16 = 0;

pub const REL_X: u16 = 0x00;
pub const REL_Y: u16 = 0x01;
pub const REL_HWHEEL: u16 = 0x06;
pub const REL_WHEEL: u16 = 0x08;
pub const REL_WHEEL_HI_RES: u16 = 0x0b;
pub const REL_HWHEEL_HI_RES: u16 = 0x0c;

pub const BTN_LEFT: u16 = 0x110;
pub const BTN_RIGHT: u16 = 0x111;
pub const BTN_MIDDLE: u16 = 0x112;
pub const BTN_SIDE: u16 = 0x113;
pub const BTN_EXTRA: u16 = 0x114;

const UINPUT_MAX_NAME_SIZE: usize = 80;
const BUS_VIRTUAL: u16 = 0x06;

// ioctl numbers: _IOW('U', nr, int) = (1<<30) | (4<<16) | (0x55<<8) | nr
const UI_SET_EVBIT: libc::c_ulong = 0x4004_5564;
const UI_SET_KEYBIT: libc::c_ulong = 0x4004_5565;
const UI_SET_RELBIT: libc::c_ulong = 0x4004_5566;
// _IOW('U', 3, struct uinput_setup) with sizeof == 92
const UI_DEV_SETUP: libc::c_ulong = 0x405c_5503;
const UI_DEV_CREATE: libc::c_ulong = 0x5501;
const UI_DEV_DESTROY: libc::c_ulong = 0x5502;

#[repr(C)]
struct InputId {
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
}

#[repr(C)]
struct UinputSetup {
    id: InputId,
    name: [u8; UINPUT_MAX_NAME_SIZE],
    ff_effects_max: u32,
}

#[repr(C)]
struct InputEvent {
    time: libc::timeval,
    type_: u16,
    code: u16,
    value: i32,
}

pub struct Device {
    file: File,
}

fn ioctl_int(fd: i32, req: libc::c_ulong, val: libc::c_int) -> io::Result<()> {
    let r = unsafe { libc::ioctl(fd, req as _, val) };
    if r < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

impl Device {
    pub fn create(name: &str, product: u16, keys: &[u16], rels: &[u16]) -> io::Result<Device> {
        let file = OpenOptions::new()
            .write(true)
            .custom_flags(libc::O_NONBLOCK)
            .open("/dev/uinput")
            .map_err(|e| {
                io::Error::new(
                    e.kind(),
                    format!("cannot open /dev/uinput ({e}). Is the udev rule installed? See install-root.sh"),
                )
            })?;
        let fd = file.as_raw_fd();

        if !keys.is_empty() {
            ioctl_int(fd, UI_SET_EVBIT, EV_KEY as _)?;
            for &k in keys {
                ioctl_int(fd, UI_SET_KEYBIT, k as _)?;
            }
        }
        if !rels.is_empty() {
            ioctl_int(fd, UI_SET_EVBIT, EV_REL as _)?;
            for &r in rels {
                ioctl_int(fd, UI_SET_RELBIT, r as _)?;
            }
        }

        let mut setup = UinputSetup {
            id: InputId { bustype: BUS_VIRTUAL, vendor: 0x4d4b, product, version: 1 },
            name: [0; UINPUT_MAX_NAME_SIZE],
            ff_effects_max: 0,
        };
        let n = name.len().min(UINPUT_MAX_NAME_SIZE - 1);
        setup.name[..n].copy_from_slice(&name.as_bytes()[..n]);
        let r = unsafe { libc::ioctl(fd, UI_DEV_SETUP as _, &setup as *const UinputSetup) };
        if r < 0 {
            return Err(io::Error::last_os_error());
        }
        let r = unsafe { libc::ioctl(fd, UI_DEV_CREATE as _) };
        if r < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(Device { file })
    }

    pub fn emit(&mut self, type_: u16, code: u16, value: i32) -> io::Result<()> {
        let ev = InputEvent { time: libc::timeval { tv_sec: 0, tv_usec: 0 }, type_, code, value };
        let bytes = unsafe {
            std::slice::from_raw_parts(&ev as *const InputEvent as *const u8, std::mem::size_of::<InputEvent>())
        };
        self.file.write_all(bytes)
    }

    pub fn syn(&mut self) -> io::Result<()> {
        self.emit(EV_SYN, SYN_REPORT, 0)
    }
}

impl Drop for Device {
    fn drop(&mut self) {
        unsafe {
            libc::ioctl(self.file.as_raw_fd(), UI_DEV_DESTROY as _);
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn struct_sizes() {
        assert_eq!(std::mem::size_of::<super::UinputSetup>(), 92);
        assert_eq!(std::mem::size_of::<super::InputEvent>(), 24);
    }
}
