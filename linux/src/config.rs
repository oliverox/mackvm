//! Config file: ~/.config/mackvm/config, simple `key = value` lines.

use crate::keymap::CmdKey;
use crate::proto::{hex, unhex32};
use std::path::{Path, PathBuf};

pub struct Config {
    pub listen: String,
    pub psk: [u8; 32],
    pub cmd_key: CmdKey,
    pub swap_iso: bool,
    pub pointer_scale: f64,
    pub scroll_scale: f64,
    pub invert_scroll: bool,
}

pub fn default_path() -> PathBuf {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").expect("HOME")).join(".config"));
    base.join("mackvm").join("config")
}

pub fn load(path: &Path) -> Result<Config, String> {
    let text = std::fs::read_to_string(path)
        .map_err(|e| format!("cannot read {}: {e} (run `mackvmd init` first)", path.display()))?;
    let mut c = Config {
        listen: "0.0.0.0:4799".into(),
        psk: [0; 32],
        cmd_key: CmdKey::Super,
        swap_iso: false,
        pointer_scale: 1.0,
        scroll_scale: 2.0,
        invert_scroll: false,
    };
    let mut have_psk = false;
    for (n, line) in text.lines().enumerate() {
        let line = line.split('#').next().unwrap().trim();
        if line.is_empty() {
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            return Err(format!("line {}: expected key = value", n + 1));
        };
        let (k, v) = (k.trim(), v.trim());
        let bad = |what: &str| format!("line {}: bad {what}: {v}", n + 1);
        match k {
            "listen" => c.listen = v.to_string(),
            "psk" => {
                c.psk = unhex32(v).ok_or_else(|| bad("psk (want 64 hex chars)"))?;
                have_psk = true;
            }
            "cmd_key" => {
                c.cmd_key = match v {
                    "super" => CmdKey::Super,
                    "ctrl" => CmdKey::Ctrl,
                    _ => return Err(bad("cmd_key (super|ctrl)")),
                }
            }
            "swap_iso" => c.swap_iso = v.parse().map_err(|_| bad("swap_iso"))?,
            "pointer_scale" => c.pointer_scale = v.parse().map_err(|_| bad("pointer_scale"))?,
            "scroll_scale" => c.scroll_scale = v.parse().map_err(|_| bad("scroll_scale"))?,
            "invert_scroll" => c.invert_scroll = v.parse().map_err(|_| bad("invert_scroll"))?,
            // keys used only by the Mac side are allowed so one file can be shared
            "host" | "port" | "ddc_to_remote" | "ddc_to_local" | "forward_media_keys" => {}
            _ => eprintln!("config line {}: unknown key {k}, ignored", n + 1),
        }
    }
    if !have_psk {
        return Err("config has no psk".into());
    }
    Ok(c)
}

pub fn init(path: &Path) -> Result<(), String> {
    if path.exists() {
        return Err(format!("{} already exists", path.display()));
    }
    let mut psk = [0u8; 32];
    getrandom::getrandom(&mut psk).map_err(|e| e.to_string())?;
    let text = format!(
        "# mackvm server config\n\
         listen = 0.0.0.0:4799\n\
         # shared secret: copy this exact value into the Mac's ~/.config/mackvm/config\n\
         psk = {}\n\
         # what the Mac's Cmd key becomes: super | ctrl\n\
         cmd_key = super\n\
         # swap the ISO section key and grave key (ISO Mac keyboards)\n\
         swap_iso = false\n\
         # multiplier for pointer motion and trackpad scrolling\n\
         pointer_scale = 1.0\n\
         scroll_scale = 2.0\n\
         invert_scroll = false\n",
        hex(&psk)
    );
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
        .map_err(|e| e.to_string())?;
    f.write_all(text.as_bytes()).map_err(|e| e.to_string())?;
    println!("wrote {}", path.display());
    Ok(())
}
