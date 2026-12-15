mod config;
mod inject;
mod keymap;
mod proto;
mod uinput;

use inject::{DryRun, Injector, Sink, Uinput};
use proto::*;
use std::io::{self, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

const USAGE: &str = "usage:
  mackvmd [--config PATH] [--dry-run]   run the server
  mackvmd init [--config PATH]          create a config with a fresh shared key
  mackvmd show-psk [--config PATH]      print the shared key for the Mac config
  mackvmd test-client HOST:PORT [--config PATH]
                                         connect like the Mac would and wiggle the pointer
  mackvmd vector                         print the protocol test vector";

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut cfg_path = config::default_path();
    let mut dry = false;
    let mut pos = Vec::new();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--config" => cfg_path = PathBuf::from(it.next().expect("--config needs a path")),
            "--dry-run" => dry = true,
            "-h" | "--help" => {
                println!("{USAGE}");
                return;
            }
            _ => pos.push(a.clone()),
        }
    }
    let r = match pos.first().map(String::as_str) {
        None => serve(&cfg_path, dry),
        Some("init") => config::init(&cfg_path),
        Some("show-psk") => config::load(&cfg_path).map(|c| println!("{}", hex(&c.psk))),
        Some("vector") => {
            println!("{}", test_vector());
            Ok(())
        }
        Some("test-client") => {
            let addr = pos.get(1).cloned().unwrap_or_else(|| "127.0.0.1:4799".into());
            config::load(&cfg_path).and_then(|c| test_client(&addr, &c.psk).map_err(|e| e.to_string()))
        }
        Some(other) => Err(format!("unknown command {other}\n{USAGE}")),
    };
    if let Err(e) = r {
        eprintln!("mackvmd: {e}");
        std::process::exit(1);
    }
}

fn serve(cfg_path: &PathBuf, dry: bool) -> Result<(), String> {
    let cfg = config::load(cfg_path)?;
    let sink: Box<dyn Sink> = if dry { Box::new(DryRun) } else { Box::new(Uinput::new().map_err(|e| e.to_string())?) };
    let inj = Arc::new(Mutex::new(Injector::new(sink, &cfg)));
    let gen = Arc::new(AtomicU64::new(0));
    let psk = cfg.psk;
    let listener = TcpListener::bind(&cfg.listen).map_err(|e| format!("bind {}: {e}", cfg.listen))?;
    eprintln!("mackvmd listening on {} (virtual devices ready)", cfg.listen);
    for stream in listener.incoming() {
        let Ok(stream) = stream else { continue };
        let peer = stream.peer_addr().map(|a| a.to_string()).unwrap_or_default();
        let my_gen = gen.fetch_add(1, Ordering::SeqCst) + 1;
        let (inj, gen) = (inj.clone(), gen.clone());
        std::thread::spawn(move || {
            match handle(stream, &psk, &inj, &gen, my_gen) {
                Ok(()) => eprintln!("{peer}: closed"),
                Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => eprintln!("{peer}: disconnected"),
                Err(e) => eprintln!("{peer}: {e}"),
            }
            // Never leave keys/buttons stuck when the active client goes away.
            if gen.load(Ordering::SeqCst) == my_gen {
                let _ = inj.lock().unwrap().release_all();
            }
        });
    }
    Ok(())
}

fn handle(
    mut s: TcpStream,
    psk: &[u8; 32],
    inj: &Mutex<Injector>,
    gen: &AtomicU64,
    my_gen: u64,
) -> io::Result<()> {
    s.set_nodelay(true)?;
    s.set_read_timeout(Some(Duration::from_secs(5)))?;
    let mut ns = [0u8; 32];
    getrandom::getrandom(&mut ns).map_err(|e| io::Error::other(e.to_string()))?;
    let mut hello = Vec::from(&MAGIC[..]);
    hello.extend_from_slice(&ns);
    s.write_all(&hello)?;
    let mut nc = [0u8; 32];
    s.read_exact(&mut nc)?;
    let (c2s, s2c) = derive(psk, &ns, &nc);
    let mut rx = Sealer::new(&c2s);
    let mut tx = Sealer::new(&s2c);
    let first = read_frame(&mut s, &mut rx)?;
    if first != b"\x00hello" {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "bad hello"));
    }
    write_frame(&mut s, &mut tx, b"\x00hello")?;
    eprintln!("{}: authenticated", s.peer_addr()?);
    // A newer client takes over; release whatever the previous one held.
    inj.lock().unwrap().release_all()?;
    // The Mac pings every second; treat 4s of silence as a dead link.
    s.set_read_timeout(Some(Duration::from_secs(4)))?;
    loop {
        let m = read_frame(&mut s, &mut rx)?;
        if gen.load(Ordering::SeqCst) != my_gen {
            return Err(io::Error::other("superseded by a newer connection"));
        }
        match m.first() {
            Some(&T_PING) => write_frame(&mut s, &mut tx, &[T_PING])?,
            Some(_) => {
                if let Err(e) = inj.lock().unwrap().handle(&m) {
                    eprintln!("inject error: {e}");
                }
            }
            None => {}
        }
    }
}

/// Acts like the Mac client: handshake, then move the pointer in a small square.
fn test_client(addr: &str, psk: &[u8; 32]) -> io::Result<()> {
    let mut s = TcpStream::connect(addr)?;
    s.set_nodelay(true)?;
    let mut hdr = [0u8; 37];
    s.read_exact(&mut hdr)?;
    if &hdr[..5] != MAGIC {
        return Err(io::Error::other("bad magic"));
    }
    let ns: [u8; 32] = hdr[5..].try_into().unwrap();
    let mut nc = [0u8; 32];
    getrandom::getrandom(&mut nc).map_err(|e| io::Error::other(e.to_string()))?;
    s.write_all(&nc)?;
    let (c2s, s2c) = derive(psk, &ns, &nc);
    let mut tx = Sealer::new(&c2s);
    let mut rx = Sealer::new(&s2c);
    write_frame(&mut s, &mut tx, b"\x00hello")?;
    if read_frame(&mut s, &mut rx)? != b"\x00hello" {
        return Err(io::Error::other("bad hello reply"));
    }
    println!("handshake ok; moving pointer in a square");
    let motion = |dx: i32, dy: i32| {
        let mut m = vec![T_MOTION];
        m.extend_from_slice(&dx.to_be_bytes());
        m.extend_from_slice(&dy.to_be_bytes());
        m
    };
    for (dx, dy) in [(4, 0), (0, 4), (-4, 0), (0, -4)] {
        for _ in 0..40 {
            write_frame(&mut s, &mut tx, &motion(dx, dy))?;
            std::thread::sleep(Duration::from_millis(8));
        }
    }
    write_frame(&mut s, &mut tx, &[T_PING])?;
    if read_frame(&mut s, &mut rx)? != [T_PING] {
        return Err(io::Error::other("bad ping reply"));
    }
    write_frame(&mut s, &mut tx, &[T_RELEASE])?;
    println!("ping ok; done");
    Ok(())
}
