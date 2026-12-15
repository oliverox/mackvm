//! Wire protocol (version 1). Keep in sync with mac/MacKVM.swift.
//!
//! Handshake over TCP:
//!   server -> client : "MKVM1" || Ns (32 random bytes)
//!   client -> server : Nc (32 random bytes)
//!   keys             : HKDF-SHA256(ikm = PSK, salt = Ns||Nc, info = "mackvm c2s" | "mackvm s2c"), 32 bytes each
//!   client -> server : frame(HELLO)   server -> client : frame(HELLO)
//! Frame: u16 big-endian length || AES-256-GCM(ciphertext || 16-byte tag)
//! Nonce: 4 zero bytes || u64 big-endian counter, per direction, starting at 0.
//!
//! Messages (first byte = type, integers big-endian):
//!   0x00 HELLO                       "hello"
//!   0x01 KEY      u16 mac_keycode, u8 down
//!   0x02 MOTION   i32 dx, i32 dy
//!   0x03 BUTTON   u8 button (0 left, 1 right, 2 middle, 3 back, 4 forward), u8 down
//!   0x04 SCROLL   i32 vertical, i32 horizontal, u8 continuous (1 = pixel deltas, 0 = line deltas)
//!   0x05 RELEASE  (release everything held)
//!   0x06 PING     (server answers with PING)

use aes_gcm::aead::Aead;
use aes_gcm::{Aes256Gcm, KeyInit, Nonce};
use hkdf::Hkdf;
use sha2::Sha256;
use std::io::{self, Read, Write};

pub const MAGIC: &[u8; 5] = b"MKVM1";

#[allow(dead_code)]
pub const T_HELLO: u8 = 0x00;
pub const T_KEY: u8 = 0x01;
pub const T_MOTION: u8 = 0x02;
pub const T_BUTTON: u8 = 0x03;
pub const T_SCROLL: u8 = 0x04;
pub const T_RELEASE: u8 = 0x05;
pub const T_PING: u8 = 0x06;

pub struct Sealer {
    cipher: Aes256Gcm,
    ctr: u64,
}

impl Sealer {
    pub fn new(key: &[u8; 32]) -> Self {
        Sealer { cipher: Aes256Gcm::new_from_slice(key).unwrap(), ctr: 0 }
    }
    fn next_nonce(&mut self) -> [u8; 12] {
        let mut n = [0u8; 12];
        n[4..].copy_from_slice(&self.ctr.to_be_bytes());
        self.ctr += 1;
        n
    }
    pub fn seal(&mut self, pt: &[u8]) -> Vec<u8> {
        let n = self.next_nonce();
        self.cipher.encrypt(Nonce::from_slice(&n), pt).expect("encrypt")
    }
    pub fn open(&mut self, ct: &[u8]) -> Option<Vec<u8>> {
        let n = self.next_nonce();
        self.cipher.decrypt(Nonce::from_slice(&n), ct).ok()
    }
}

pub fn derive(psk: &[u8; 32], ns: &[u8; 32], nc: &[u8; 32]) -> ([u8; 32], [u8; 32]) {
    let mut salt = [0u8; 64];
    salt[..32].copy_from_slice(ns);
    salt[32..].copy_from_slice(nc);
    let hk = Hkdf::<Sha256>::new(Some(&salt), psk);
    let mut c2s = [0u8; 32];
    let mut s2c = [0u8; 32];
    hk.expand(b"mackvm c2s", &mut c2s).unwrap();
    hk.expand(b"mackvm s2c", &mut s2c).unwrap();
    (c2s, s2c)
}

pub fn write_frame<W: Write>(w: &mut W, s: &mut Sealer, pt: &[u8]) -> io::Result<()> {
    let ct = s.seal(pt);
    let mut buf = Vec::with_capacity(ct.len() + 2);
    buf.extend_from_slice(&(ct.len() as u16).to_be_bytes());
    buf.extend_from_slice(&ct);
    w.write_all(&buf)
}

pub fn read_frame<R: Read>(r: &mut R, s: &mut Sealer) -> io::Result<Vec<u8>> {
    let mut len = [0u8; 2];
    r.read_exact(&mut len)?;
    let len = u16::from_be_bytes(len) as usize;
    if len < 16 {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "short frame"));
    }
    let mut ct = vec![0u8; len];
    r.read_exact(&mut ct)?;
    s.open(&ct).ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "decrypt failed (wrong psk?)"))
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

pub fn unhex32(s: &str) -> Option<[u8; 32]> {
    let s = s.trim();
    if s.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for i in 0..32 {
        out[i] = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(out)
}

/// Deterministic test vector, printed by `mackvmd vector`; the Mac app's
/// `--selftest` must print identical lines.
pub fn test_vector() -> String {
    let psk: [u8; 32] = std::array::from_fn(|i| i as u8);
    let ns: [u8; 32] = std::array::from_fn(|i| 0x40 + i as u8);
    let nc: [u8; 32] = std::array::from_fn(|i| 0x80 + i as u8);
    let (c2s, s2c) = derive(&psk, &ns, &nc);
    let mut s = Sealer::new(&c2s);
    let f0 = s.seal(b"\x00hello");
    let f1 = s.seal(&[T_KEY, 0x00, 0x31, 0x01]);
    format!("c2s {}\ns2c {}\nf0 {}\nf1 {}", hex(&c2s), hex(&s2c), hex(&f0), hex(&f1))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn roundtrip() {
        let psk = [7u8; 32];
        let (c2s, _) = derive(&psk, &[1; 32], &[2; 32]);
        let mut a = Sealer::new(&c2s);
        let mut b = Sealer::new(&c2s);
        let mut buf = Vec::new();
        write_frame(&mut buf, &mut a, b"\x05").unwrap();
        write_frame(&mut buf, &mut a, b"\x06").unwrap();
        let mut r = &buf[..];
        assert_eq!(read_frame(&mut r, &mut b).unwrap(), b"\x05");
        assert_eq!(read_frame(&mut r, &mut b).unwrap(), b"\x06");
    }
}
