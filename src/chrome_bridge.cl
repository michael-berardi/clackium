//! Cookie bridge between Clackium and a running Chrome: native messaging host, private local socket, CDP and profile reads.

use crate::cookies::{Cookie, CookieJar};
use serde_json::{json, Value};
use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::mpsc::{channel, Receiver};
use std::sync::{Arc, Mutex};
use std::time::Duration;

extern "C" {
    #[axiom]
    fn ck_peer_uid(fd: i64) -> i64;
    #[axiom]
    fn ck_cb_own_uid() -> i64;
    #[axiom]
    fn ck_cb_random_token() -> String;
    #[axiom]
    fn ck_cb_chmod(path: String, mode: i64) -> i64;
    #[axiom]
    fn ck_cb_write_file(path: String, body: String, mode: i64) -> i64;
    #[axiom]
    fn ck_chrome_read_profile_cookies(profile: String) -> String;
    #[axiom]
    fn ck_chrome_decrypt_v10_hex(password: String, hex: String) -> String;
}

/// ID of the bundled extension, fixed by the `key` in `chrome-bridge/manifest.json`.
pub const DEFAULT_EXTENSION_ID: &str = "olmfodaelmnacdidmenfknoojoifchbl";

/// The browsers `--browser all` installs for.
const ALL_BROWSERS: [&str; 5] = ["chrome", "chrome-canary", "chromium", "brave", "edge"];

const HOST_NAME: &str = "com.clackium.bridge";
const DEFAULT_CDP: &str = "http://127.0.0.1:9222";
const MAX_FROM_EXTENSION: usize = 67108864;
const MAX_TO_EXTENSION: usize = 1048576;

fn env_or(name: &str, fallback: String) -> String {
    match std::env::var(name) {
        Ok(v) => if v.is_empty() { fallback } else { v },
        Err(_) => fallback,
    }
}

fn home() -> String {
    let h = env_or("HOME", String::new());
    if !h.is_empty() { return h; }
    env_or("USERPROFILE", ".".to_string())
}

fn bridge_dir() -> String {
    if std::env::consts::OS == "windows" {
        let la = env_or("LOCALAPPDATA", String::new());
        let def = if !la.is_empty() { format!("{}\\Clackium\\bridge", la) } else { format!("{}/.local/share/clackium/bridge", home()) };
        return env_or("CLACKIUM_BRIDGE_DIR", def);
    }
    env_or("CLACKIUM_BRIDGE_DIR", format!("{}/.local/share/clackium/bridge", home()))
}

fn is_abs_path(p: &str) -> bool {
    if p.starts_with("/") || p.starts_with("\\\\") { return true; }
    let b = p.as_bytes();
    b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && (b[2] == b'\\' || b[2] == b'/')
}

/// Path of the local socket the native host serves.
pub fn default_socket_path() -> String {
    let sep = if std::env::consts::OS == "windows" { "\\" } else { "/" };
    format!("{}{}bridge.sock", bridge_dir(), sep)
}

fn token_path() -> String {
    let sep = if std::env::consts::OS == "windows" { "\\" } else { "/" };
    format!("{}{}token", bridge_dir(), sep)
}

fn text(v: &Value, key: &str) -> String {
    v[key].as_str().unwrap_or("").to_string()
}

fn flag(v: &Value, key: &str) -> bool {
    v[key].as_bool().unwrap_or(false)
}

// ---- cookies ----

fn cookie_from_value(v: &Value) -> Option<Cookie> {
    let name = v["name"].as_str()?.to_string();
    let domain = v["domain"].as_str()?.to_string();
    if domain.is_empty() {
        return None;
    }
    let mut path = text(v, "path");
    if path.is_empty() {
        path = "/".to_string();
    }
    let expires = v["expires"].as_f64().unwrap_or(0.0);
    let mut http_only = flag(v, "http_only");
    if flag(v, "httpOnly") {
        http_only = true;
    }
    let mut same_site = text(v, "same_site");
    if same_site.is_empty() {
        same_site = text(v, "sameSite");
    }
    Some(Cookie {
        name: name,
        value: text(v, "value"),
        domain: domain,
        path: path,
        expires: if expires > 0.0 { expires as i64 } else { 0 },
        secure: flag(v, "secure"),
        http_only: http_only,
        same_site: same_site,
    })
}

fn cookies_from_array(v: &Value) -> Vec<Cookie> {
    let mut out: Vec<Cookie> = Vec::new();
    if let Some(list) = v.as_array() {
        for item in list {
            if let Some(c) = cookie_from_value(item) {
                out.push(c);
            }
        }
    }
    out
}

fn cookie_value(c: &Cookie) -> Value {
    json!({
        "name": c.name.clone(), "value": c.value.clone(), "domain": c.domain.clone(), "path": c.path.clone(),
        "expires": c.expires, "secure": c.secure, "http_only": c.http_only, "same_site": c.same_site.clone()
    })
}

fn cookie_values(list: &[Cookie]) -> Vec<Value> {
    let mut out: Vec<Value> = Vec::new();
    for c in list {
        out.push(cookie_value(c));
    }
    out
}

/// True when `domain` is one of the comma-separated `list` or below one of them.
fn domain_in(domain: &str, list: &str) -> bool {
    let d = domain.trim_start_matches('.').to_lowercase();
    for part in list.split(',') {
        let p = part.trim().trim_start_matches('.').to_lowercase();
        if !p.is_empty() && (d == p || d.ends_with(&format!(".{}", p))) {
            return true;
        }
    }
    false
}

fn selected(domain: &str, include: &str, exclude: &str) -> bool {
    (include.trim().is_empty() || domain_in(domain, include)) && !domain_in(domain, exclude)
}

fn select_cookies(list: &[Cookie], include: &str, exclude: &str) -> Vec<Cookie> {
    let mut out: Vec<Cookie> = Vec::new();
    for c in list {
        if selected(&c.domain, include, exclude) {
            out.push(c.clone());
        }
    }
    out
}

fn cookie_key(c: &Cookie) -> String {
    format!("{}\t{}\t{}", c.name, c.domain, c.path)
}

// ---- native messaging framing ----

/// One message: a 4-byte little-endian length and that many bytes of JSON. `None` at a clean end of input.
fn read_message<R: Read>(r: &mut R) -> Result<Option<String>, String> {
    let mut head: Vec<u8> = vec![0u8; 4];
    let mut got = 0;
    while got < 4 {
        let n = r.read(&mut head[got..]).map_err(|e| format!("native messaging read: {}", e))?;
        if n == 0 {
            if got == 0 {
                return Ok(None);
            }
            return Err("native messaging: input ended inside a length".to_string());
        }
        got += n;
    }
    let len = (head[0] as usize) | ((head[1] as usize) << 8) | ((head[2] as usize) << 16) | ((head[3] as usize) << 24);
    if len > MAX_FROM_EXTENSION {
        return Err(format!("native messaging: a message of {} bytes is over the limit", len));
    }
    let mut body: Vec<u8> = vec![0u8; len];
    r.read_exact(&mut body).map_err(|e| format!("native messaging read: {}", e))?;
    String::from_utf8(body).map(|s| Some(s)).map_err(|_| "native messaging: a message is not UTF-8".to_string())
}

fn frame(msg: &str) -> Result<Vec<u8>, String> {
    let len = msg.len();
    if len > MAX_TO_EXTENSION {
        return Err(format!("native messaging: a message of {} bytes is over the browser's 1 MiB limit", len));
    }
    let mut out: Vec<u8> = vec![(len & 255) as u8, ((len >> 8) & 255) as u8, ((len >> 16) & 255) as u8, ((len >> 24) & 255) as u8];
    for b in msg.as_bytes() {
        out.push(*b);
    }
    Ok(out)
}

fn send_to_extension(msg: &Value) -> Result<(), String> {
    let bytes = frame(&msg.to_string())?;
    let out = std::io::stdout();
    let mut lock = out.lock();
    lock.write_all(&bytes).map_err(|e| format!("native messaging write: {}", e))?;
    lock.flush().map_err(|e| format!("native messaging write: {}", e))
}

/// Splits cookies so that each message stays below the browser's size limit.
fn batches(list: &[Value]) -> Vec<Vec<Value>> {
    let mut out: Vec<Vec<Value>> = Vec::new();
    let mut now: Vec<Value> = Vec::new();
    let mut size = 0;
    for v in list {
        let n = v.to_string().len() + 1;
        if !now.is_empty() && (size + n > MAX_TO_EXTENSION / 2 || now.len() >= 500) {
            out.push(now);
            now = Vec::new();
            size = 0;
        }
        size += n;
        now.push(v.clone());
    }
    if !now.is_empty() {
        out.push(now);
    }
    out
}

// ---- local socket, client side ----

fn read_line(stream: &UnixStream) -> Result<String, String> {
    let mut data: Vec<u8> = Vec::new();
    let mut chunk: Vec<u8> = vec![0u8; 65536];
    let mut r = stream;
    loop {
        let n = r.read(&mut chunk).map_err(|e| format!("bridge socket read: {}", e))?;
        if n == 0 {
            break;
        }
        let mut done = false;
        for i in 0..n {
            if chunk[i] == b'\n' {
                done = true;
                break;
            }
            data.push(chunk[i]);
        }
        if done {
            break;
        }
        if data.len() > MAX_FROM_EXTENSION {
            return Err("bridge socket: the message is over the size limit".to_string());
        }
    }
    String::from_utf8(data).map_err(|_| "bridge socket: the message is not UTF-8".to_string())
}

fn write_line(stream: &UnixStream, v: &Value) -> Result<(), String> {
    let mut w = stream;
    let line = format!("{}\n", v.to_string());
    w.write_all(line.as_bytes()).map_err(|e| format!("bridge socket write: {}", e))
}

#[cfg(target_os = "windows")]
fn peer_is_me(_stream: &UnixStream) -> bool {
    true
}

#[cfg(not(target_os = "windows"))]
fn peer_is_me(stream: &UnixStream) -> bool {
    let peer = unsafe { ck_peer_uid(stream.as_raw_fd() as i64) };
    peer >= 0 && peer == unsafe { ck_cb_own_uid() }
}

fn bridge_request(mut req: Value) -> Result<Value, String> {
    let token = std::fs::read_to_string(&token_path())
        .map_err(|_| "extension bridge is not running (no token file); open Chrome with the Clackium Bridge extension".to_string())?;
    let stream = UnixStream::connect(default_socket_path())
        .map_err(|e| format!("extension bridge is not running: {}", e))?;
    if !peer_is_me(&stream) {
        return Err("extension bridge: the socket belongs to another user".to_string());
    }
    stream.set_read_timeout(Some(Duration::from_secs(90))).map_err(|e| format!("bridge socket: {}", e))?;
    req["token"] = json!(token.trim().to_string());
    write_line(&stream, &req)?;
    let line = read_line(&stream)?;
    let res: Value = serde_json::from_str(&line).map_err(|e| format!("extension bridge sent bad JSON: {}", e))?;
    if !flag(&res, "ok") {
        return Err(format!("extension bridge: {}", text(&res, "error")));
    }
    Ok(res)
}

/// State of the bridge as JSON.
pub fn status_json() -> String {
    let mut out = json!({
        "ok": true,
        "socket": default_socket_path(),
        "host_name": HOST_NAME,
        "extension_id": DEFAULT_EXTENSION_ID,
        "running": false,
        "extension_connected": false
    });
    if let Ok(ep) = extension_path() {
        out["extension_path"] = json!(ep);
    }
    out["host_installed"] = json!(any_host_installed());
    match bridge_request(json!({ "op": "status" })) {
        Ok(res) => {
            out["running"] = json!(true);
            out["extension_connected"] = json!(flag(&res, "extension_connected"));
            out["live"] = json!(flag(&res, "live"));
            out["domain"] = json!(text(&res, "domain"));
        }
        Err(e) => out["detail"] = json!(e),
    }
    out.to_string()
}

// ---- install ----

fn valid_extension_id(id: &str) -> bool {
    if id.len() != 32 {
        return false;
    }
    for b in id.as_bytes() {
        if *b < b'a' || *b > b'p' {
            return false;
        }
    }
    true
}

fn win_reg_subkey(browser: &str) -> Result<&str, String> {
    match browser {
        "" | "chrome" => Ok("Google\\Chrome"),
        "chrome-beta" => Ok("Google\\Chrome Beta"),
        "chrome-canary" => Ok("Google\\Chrome SxS"),
        "chrome-for-testing" => Ok("Google\\Chrome for Testing"),
        "chromium" => Ok("Chromium"),
        "brave" => Ok("BraveSoftware\\Brave-Browser"),
        "edge" => Ok("Microsoft\\Edge"),
        _ => Err(format!("unknown browser '{}': use chrome, chrome-beta, chrome-canary, chrome-for-testing, chromium, brave, edge or all", browser)),
    }
}

fn host_manifest_dir(browser: &str) -> Result<String, String> {
    if std::env::consts::OS == "windows" {
        let _ = win_reg_subkey(browser)?;
        return Ok(env_or("CLACKIUM_NM_DIR", bridge_dir()));
    }
    let mac = cfg!(target_os = "macos");
    let sub = match browser {
        "" | "chrome" => if mac { "Google/Chrome" } else { "google-chrome" },
        "chrome-beta" => if mac { "Google/Chrome Beta" } else { "google-chrome-beta" },
        "chrome-canary" => if mac { "Google/Chrome Canary" } else { "google-chrome-unstable" },
        "chrome-for-testing" => if mac { "Google/Chrome for Testing" } else { "google-chrome-for-testing" },
        "chromium" => if mac { "Chromium" } else { "chromium" },
        "brave" => "BraveSoftware/Brave-Browser",
        "edge" => if mac { "Microsoft Edge" } else { "microsoft-edge" },
        _ => return Err(format!("unknown browser '{}': use chrome, chrome-beta, chrome-canary, chrome-for-testing, chromium, brave, edge or all", browser)),
    };
    let base = if mac { format!("{}/Library/Application Support", home()) } else { format!("{}/.config", home()) };
    Ok(env_or("CLACKIUM_NM_DIR", format!("{}/{}/NativeMessagingHosts", base, sub)))
}

fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace("'", "'\\''"))
}

fn write_file(path: &str, body: &str, mode: i64) -> Result<(), String> {
    if unsafe { ck_cb_write_file(path.to_string(), body.to_string(), mode) } != 0 {
        return Err(format!("cannot write {}", path));
    }
    Ok(())
}

fn private_dir(dir: &str) -> Result<(), String> {
    std::fs::create_dir_all(dir).map_err(|e| format!("cannot create {}: {}", dir, e))?;
    if unsafe { ck_cb_chmod(dir.to_string(), 448) } != 0 {
        return Err(format!("cannot make {} private (mode 0700)", dir));
    }
    Ok(())
}

/// True when the native messaging manifest exists for `browser` (`all`: for any of the browsers).
pub fn host_installed(browser: &str) -> bool {
    if browser == "all" {
        return any_host_installed();
    }
    match host_manifest_dir(browser) {
        Ok(dir) => std::path::Path::new(&format!("{}/{}.json", dir, HOST_NAME)).exists(),
        Err(_) => false,
    }
}

fn any_host_installed() -> bool {
    for b in ["chrome", "chrome-beta", "chrome-canary", "chrome-for-testing", "chromium", "brave", "edge"] {
        if host_installed(b) {
            return true;
        }
    }
    false
}

/// Folder of the unpacked extension that ships with this binary.
pub fn extension_path() -> Result<String, String> {
    let mut places: Vec<String> = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        let exe = exe.display().to_string();
        // An installed binary is often a symlink into the folder that holds the extension.
        let real = match std::fs::canonicalize(&exe) {
            Ok(p) => p.display().to_string(),
            Err(_) => exe,
        };
        let cut = real.rfind("/");
        if cut > 0 {
            let dir = &real[..(cut as usize)];
            places.push(format!("{}/../Resources/chrome-bridge", dir));
            places.push(format!("{}/chrome-bridge", dir));
            places.push(format!("{}/../chrome-bridge", dir));
        }
    }
    places.push(format!("{}/.local/share/clackium/chrome-bridge", home()));
    for place in &places {
        let mf = format!("{}/manifest.json", place);
        if std::path::Path::new(&mf).exists() {
            let real = match std::fs::canonicalize(place) {
                Ok(p) => p.display().to_string(),
                Err(_) => place.clone(),
            };
            let pem_path = format!("{}/extension-public-key.spki.txt", real);
            if std::path::Path::new(&pem_path).exists() {
                if let (Ok(raw_m), Ok(raw_p)) = (std::fs::read_to_string(&mf), std::fs::read_to_string(&pem_path)) {
                    if !raw_m.contains("\"key\"") {
                        let mut k = String::new();
                        for l in raw_p.lines() {
                            let t = l.trim();
                            if !t.is_empty() && !t.starts_with("-----") { k.push_str(t); }
                        }
                        let staged = format!("{}/.local/share/clackium/chrome-bridge", home());
                        let _ = std::fs::create_dir_all(&staged);
                        for f in ["background.js", "popup.html", "popup.js", "README.md"] {
                            if let Ok(b) = std::fs::read_to_string(&format!("{}/{}", real, f)) {
                                let _ = std::fs::write(&format!("{}/{}", staged, f), &b);
                            }
                        }
                        let mut out_m = Vec::new();
                        for l in raw_m.lines() {
                            out_m.push(l.to_string());
                            if l.trim_start().starts_with("\"version\":") {
                                out_m.push(format!("  \"key\": \"{}\",", k));
                            }
                        }
                        let _ = std::fs::write(&format!("{}/manifest.json", staged), &(out_m.join("\n") + "\n"));
                        return Ok(staged);
                    }
                }
            }
            return Ok(real);
        }
    }
    Err(format!("the chrome-bridge extension folder was not found; looked in {}", places.join(", ")))
}

/// Registers the native messaging host for exactly one extension. The browser starts a host without a subcommand,
/// so the manifest points at a small launcher that runs `<bin_path> bridge host`.
pub fn install_host(extension_id: &str, browser: &str, bin_path: &str) -> Result<String, String> {
    if !valid_extension_id(extension_id) {
        return Err("the extension ID must be the 32 letters a-p shown in the extension popup".to_string());
    }
    if !is_abs_path(bin_path) {
        return Err(format!("the binary path must be absolute: {}", bin_path));
    }
    let mut targets: Vec<(String, String)> = Vec::new();
    if browser == "all" {
        for b in ALL_BROWSERS {
            targets.push((b.to_string(), host_manifest_dir(b)?));
        }
    } else {
        targets.push((browser.to_string(), host_manifest_dir(browser)?));
    }
    let own = bridge_dir();
    private_dir(&own)?;
    let win = std::env::consts::OS == "windows";
    let launcher = if win { format!("{}\\native-host.cmd", own) } else { format!("{}/native-host.sh", own) };
    if win {
        write_file(&launcher, &format!("@echo off\r\n\"{}\" bridge host %*\r\n", bin_path), 493)?;
    } else {
        write_file(&launcher, &format!("#!/bin/sh\nexec {} bridge host \"$@\"\n", shell_quote(bin_path)), 493)?;
    }
    let manifest = json!({
        "name": HOST_NAME,
        "description": "Clackium cookie bridge",
        "path": launcher.clone(),
        "type": "stdio",
        "allowed_origins": vec![format!("chrome-extension://{}/", extension_id)]
    });
    let all_mode = browser == "all";
    let custom_dir = !env_or("CLACKIUM_NM_DIR", "".to_string()).is_empty();
    let mut paths: Vec<String> = Vec::new();
    let mut skipped: Vec<String> = Vec::new();
    let mut last_err = String::new();
    for (name, dir) in &targets {
        if all_mode && !custom_dir {
            let parent_exists = match std::path::Path::new(dir).parent() {
                Some(p) => p.exists(),
                None => false,
            };
            if !parent_exists {
                skipped.push(format!("{}: not installed", name));
                continue;
            }
        }
        if let Err(e) = std::fs::create_dir_all(dir) {
            let msg = format!("cannot create {}: {}", dir, e);
            if all_mode {
                skipped.push(format!("{}: {}", name, msg));
                last_err = msg;
                continue;
            }
            return Err(msg);
        }
        let path = if win { format!("{}\\{}.json", dir, HOST_NAME) } else { format!("{}/{}.json", dir, HOST_NAME) };
        if let Err(e) = write_file(&path, &manifest.to_string(), 420) {
            if all_mode {
                skipped.push(format!("{}: {}", name, e));
                last_err = e;
                continue;
            }
            return Err(e);
        }
        if win {
            if let Ok(sub) = win_reg_subkey(name) {
                let reg_key = format!("HKCU\\Software\\{}\\NativeMessagingHosts\\{}", sub, HOST_NAME);
                let _ = std::process::Command::new("reg.exe")
                    .args(["add", &reg_key, "/ve", "/t", "REG_SZ", "/d", &path, "/f"])
                    .status();
            }
        }
        paths.push(path);
    }
    if paths.is_empty() {
        return Err(if last_err.is_empty() { "no supported Chromium browser profile directory found".to_string() } else { last_err });
    }
    Ok(json!({ "ok": true, "manifest": paths[0].clone(), "manifests": paths.clone(), "skipped": skipped, "launcher": launcher, "extension_id": extension_id }).to_string())
}

// ---- native host ----

struct State {
    live: bool,
    domain: String,
    known: Map<String, String>,
    jar_seen: String,
}

fn same_token(a: &str, b: &str) -> bool {
    let x = a.as_bytes();
    let y = b.as_bytes();
    if x.len() != y.len() || x.is_empty() {
        return false;
    }
    let mut diff: u8 = 0;
    for i in 0..x.len() {
        diff = diff | (x[i] ^ y[i]);
    }
    diff == 0
}

/// Applies changes reported by the extension to the shared jar.
fn apply_changes(st: &mut State, path: &str, changes: &Value) -> usize {
    let mut jar = CookieJar::load(path);
    let mut updates: Vec<Cookie> = Vec::new();
    let mut removals: Vec<Cookie> = Vec::new();
    let mut n = 0;
    if let Some(list) = changes.as_array() {
        for ch in list {
            if let Some(c) = cookie_from_value(&ch["cookie"]) {
                let key = cookie_key(&c);
                if flag(ch, "removed") {
                    st.known.remove(&key);
                    updates.retain(|u| cookie_key(u) != key);
                    removals.push(c.clone());
                    if jar.remove(&c.name, &c.domain, &c.path) {
                        n += 1;
                    }
                } else {
                    st.known.insert(key, c.value.clone());
                    updates.push(c.clone());
                    jar.set(c);
                    n += 1;
                }
            }
        }
    }
    if n > 0 {
        if let Err(e) = jar.save_merged_with_removals(path, &updates, &removals) {
            eprintln!("clackium bridge: cannot save the cookie jar: {}", e);
        }
    }
    n
}

/// Cookies of the jar that the browser has not been told about or holds with another value.
fn unsent(st: &mut State, list: &[Cookie]) -> Vec<Cookie> {
    let mut out: Vec<Cookie> = Vec::new();
    for c in list {
        if !selected(&c.domain, &st.domain, "") {
            continue;
        }
        let key = cookie_key(c);
        let same = match st.known.get(&key) {
            Some(v) => *v == c.value,
            None => false,
        };
        if !same {
            st.known.insert(key, c.value.clone());
            out.push(c.clone());
        }
    }
    out
}

/// Live direction Clackium to browser: new and changed jar cookies are set in the browser. Removals are not mirrored,
/// so that a lost or emptied jar never signs the browser out.
fn watch_jar(state: Arc<Mutex<State>>) {
    let path = CookieJar::default_path();
    loop {
        std::thread::sleep(Duration::from_secs(2));
        let body = std::fs::read_to_string(&path).unwrap_or("".to_string());
        let mut send: Vec<Cookie> = Vec::new();
        {
            let mut st = state.lock().unwrap();
            if st.live && !body.is_empty() && body != st.jar_seen {
                st.jar_seen = body.clone();
                let jar = CookieJar::load(&path);
                send = unsent(&mut st, &jar.cookies);
            }
        }
        for batch in batches(&cookie_values(&send)) {
            if let Err(e) = send_to_extension(&json!({ "id": 0, "op": "cookies.set", "cookies": batch })) {
                eprintln!("clackium bridge: {}", e);
            }
        }
    }
}

fn ask_extension(rx: &Receiver<Value>, next: &mut i64, mut msg: Value) -> Result<Value, String> {
    *next += 1;
    let id = *next;
    msg["id"] = json!(id);
    send_to_extension(&msg)?;
    loop {
        match rx.recv_timeout(Duration::from_secs(30)) {
            Ok(res) => {
                if res["id"].as_i64().unwrap_or(0) == id {
                    if !flag(&res, "ok") {
                        return Err(text(&res, "error"));
                    }
                    return Ok(res);
                }
            }
            Err(_) => return Err("the extension did not answer".to_string()),
        }
    }
}

fn answer(req: &Value, state: &Arc<Mutex<State>>, rx: &Receiver<Value>, next: &mut i64) -> Result<Value, String> {
    let op = text(req, "op");
    match op.as_str() {
        "status" => {
            let st = state.lock().unwrap();
            Ok(json!({ "ok": true, "extension_connected": true, "live": st.live, "domain": st.domain.clone() }))
        }
        "ping" => ask_extension(rx, next, json!({ "op": "ping" })),
        "cookies.getAll" => ask_extension(rx, next, json!({ "op": "cookies.getAll", "domain": text(req, "domain") })),
        "cookies.remove" => ask_extension(rx, next, json!({ "op": "cookies.remove", "cookies": req["cookies"].clone() })),
        "cookies.set" => {
            let mut done = 0;
            let mut failed = 0;
            let list = match req["cookies"].as_array() {
                Some(a) => a.clone(),
                None => return Err("cookies.set needs a list of cookies".to_string()),
            };
            for batch in batches(&list) {
                let res = ask_extension(rx, next, json!({ "op": "cookies.set", "cookies": batch }))?;
                done += res["count"].as_i64().unwrap_or(0);
                failed += res["failed"].as_i64().unwrap_or(0);
            }
            Ok(json!({ "ok": true, "count": done, "failed": failed }))
        }
        _ => Err(format!("unknown operation '{}'", op)),
    }
}

fn serve(listener: UnixListener, token: String, state: Arc<Mutex<State>>, rx: Receiver<Value>) {
    let mut next: i64 = 0;
    loop {
        let stream = match listener.accept() {
            Ok(pair) => pair.0,
            Err(e) => {
                eprintln!("clackium bridge: accept: {}", e);
                std::thread::sleep(Duration::from_millis(200));
                continue;
            }
        };
        if !peer_is_me(&stream) {
            continue;
        }
        if stream.set_read_timeout(Some(Duration::from_secs(10))).is_err() {
            continue;
        }
        let res = match read_line(&stream) {
            Ok(line) => match serde_json::from_str::<Value>(&line) {
                Ok(req) => if same_token(&text(&req, "token"), &token) {
                    match answer(&req, &state, &rx, &mut next) {
                        Ok(v) => v,
                        Err(e) => json!({ "ok": false, "error": e }),
                    }
                } else {
                    json!({ "ok": false, "error": "unauthorized" })
                },
                Err(_) => json!({ "ok": false, "error": "bad request" }),
            },
            Err(e) => json!({ "ok": false, "error": e }),
        };
        // A client that left early is not an error of the host.
        let _ = write_line(&stream, &res);
    }
}

fn socket_is_alive(path: &str) -> bool {
    let stream = match UnixStream::connect(path.to_string()) {
        Ok(s) => s,
        Err(_) => return false,
    };
    let _ = stream.set_read_timeout(Some(Duration::from_millis(300)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(300)));
    if write_line(&stream, &json!({ "op": "probe" })).is_err() {
        return false;
    }
    match read_line(&stream) {
        Ok(line) => !line.is_empty(),
        Err(_) => false,
    }
}

fn open_socket() -> Result<(UnixListener, String), String> {
    private_dir(&bridge_dir())?;
    let path = default_socket_path();
    if socket_is_alive(&path) {
        return Err("another bridge host already serves the socket".to_string());
    }
    let _ = std::fs::remove_file(&path);
    let token = unsafe { ck_cb_random_token() };
    if token.len() != 64 {
        return Err("cannot get random bytes for the token".to_string());
    }
    let listener = UnixListener::bind(path.clone()).map_err(|e| format!("cannot listen on {}: {}", path, e))?;
    if unsafe { ck_cb_chmod(path.clone(), 384) } != 0 {
        let _ = std::fs::remove_file(&path);
        return Err(format!("cannot make {} private (mode 0600)", path));
    }
    write_file(&token_path(), &token, 384)?;
    Ok((listener, token))
}

fn serve_with_standby(state: Arc<Mutex<State>>, owned_token: Arc<Mutex<String>>, rx: Receiver<Value>) {
    loop {
        match open_socket() {
            Ok((listener, token)) => {
                {
                    let mut tok = owned_token.lock().unwrap();
                    *tok = token.clone();
                }
                let watched = state.clone();
                std::thread::spawn(move || watch_jar(watched));
                serve(listener, token, state, rx);
                return;
            }
            Err(e) => {
                if !e.contains("already serves") {
                    eprintln!("clackium bridge: {}", e);
                }
                std::thread::sleep(Duration::from_millis(750));
            }
        }
    }
}

/// Runs the native messaging host on stdin/stdout until the browser closes it. Returns the exit code.
pub fn run_native_host() -> i32 {
    let state = Arc::new(Mutex::new(State { live: true, domain: "".to_string(), known: Map::new(), jar_seen: "".to_string() }));
    let owned_token = Arc::new(Mutex::new(String::new()));
    let (tx, rx) = channel::<Value>();
    {
        let shared = state.clone();
        let tok_ref = owned_token.clone();
        std::thread::spawn(move || serve_with_standby(shared, tok_ref, rx));
    }
    let jar_path = CookieJar::default_path();
    let mut input = std::io::stdin();
    let mut code = 0;
    loop {
        let body = match read_message(&mut input) {
            Ok(Some(b)) => b,
            Ok(None) => break,
            Err(e) => {
                eprintln!("clackium bridge: {}", e);
                code = 1;
                break;
            }
        };
        let msg: Value = match serde_json::from_str(&body) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("clackium bridge: bad JSON from the extension: {}", e);
                continue;
            }
        };
        let event = text(&msg, "event");
        let mut reply: Option<Value> = None;
        if event == "hello" {
            let mut st = state.lock().unwrap();
            st.live = flag(&msg, "live");
            st.domain = text(&msg, "domain");
            // What the jar already holds is not pushed; only later changes are.
            st.jar_seen = std::fs::read_to_string(&jar_path).unwrap_or("".to_string());
            let jar = CookieJar::load(&jar_path);
            let _ = unsent(&mut st, &jar.cookies);
        } else if event == "cookiesChanged" {
            let mut st = state.lock().unwrap();
            let n = apply_changes(&mut st, &jar_path, &msg["changes"]);
            reply = Some(json!({ "event": "changesSaved", "count": n }));
        } else if event == "snapshot" {
            let mut st = state.lock().unwrap();
            let mut changes: Vec<Value> = Vec::new();
            for c in cookies_from_array(&msg["cookies"]) {
                changes.push(json!({ "removed": false, "cookie": cookie_value(&c) }));
            }
            let n = apply_changes(&mut st, &jar_path, &json!(changes));
            reply = Some(json!({ "event": "snapshotSaved", "count": n }));
        } else if text(&msg, "op") == "ping" {
            reply = Some(json!({ "event": "pong" }));
        } else if msg["id"].as_i64().unwrap_or(0) > 0 {
            let _ = tx.send(msg);
        }
        if let Some(r) = reply {
            if let Err(e) = send_to_extension(&r) {
                eprintln!("clackium bridge: {}", e);
                code = 1;
                break;
            }
        }
    }
    // Only remove the socket and token if this process still owns them (never clobber a newer host).
    let mine = owned_token.lock().unwrap().clone();
    if !mine.is_empty() {
        let on_disk = std::fs::read_to_string(&token_path()).unwrap_or("".to_string());
        if on_disk.trim() == mine {
            let _ = std::fs::remove_file(&default_socket_path());
            let _ = std::fs::remove_file(&token_path());
        }
    }
    code
}

// ---- CDP ----

/// A CDP port gives full control of a browser, so only this machine is allowed.
fn check_cdp_url(url: &str) -> Result<(), String> {
    let refused = || format!("the CDP address must be http:// or ws:// on 127.0.0.1, localhost or [::1]: {}", url);
    if url.contains("@") || url.contains("\\") || url.contains("\r") || url.contains("\n") || url.contains(" ") {
        return Err(refused());
    }
    if !(url.starts_with("http://") || url.starts_with("ws://")) {
        return Err(refused());
    }
    match crate::cookies::parse_url(url) {
        Some(u) => if u.host == "127.0.0.1" || u.host == "localhost" || u.host == "[::1]" { Ok(()) } else { Err(refused()) },
        None => Err(refused()),
    }
}

/// Splits `http://host:port[/..]` into the address to connect to.
fn http_authority(url: &str) -> Result<String, String> {
    check_cdp_url(url)?;
    let rest = url.strip_prefix("http://").unwrap_or("");
    let auth = rest.split(|c: char| c == '/' || c == '?' || c == '#').next().unwrap_or("").to_string();
    if auth.is_empty() {
        return Err(format!("the CDP address has no host: {}", url));
    }
    Ok(auth)
}

fn parse_version_reply(reply: &str) -> Option<String> {
    let start = reply.find("\r\n\r\n");
    if start < 0 {
        return None;
    }
    let body = &reply[(start as usize) + 4..];
    let v: Value = match serde_json::from_str(body.trim()) {
        Ok(v) => v,
        Err(_) => return None,
    };
    let ws = text(&v, "webSocketDebuggerUrl");
    if ws.is_empty() { None } else { Some(ws) }
}

fn browser_ws_url(cdp_url: &str) -> Result<String, String> {
    let url = if cdp_url.is_empty() { DEFAULT_CDP } else { cdp_url };
    if url.starts_with("ws://") || url.starts_with("wss://") {
        check_cdp_url(url)?;
        return Ok(url.to_string());
    }
    let auth = http_authority(url)?;
    let mut s = std::net::TcpStream::connect(auth.as_str()).map_err(|e| format!("cannot reach the CDP port {}: {}", auth, e))?;
    s.set_read_timeout(Some(Duration::from_secs(5))).map_err(|e| format!("CDP: {}", e))?;
    let req = format!("GET /json/version HTTP/1.1\r\nHost: {}\r\nConnection: close\r\n\r\n", auth);
    s.write_all(req.as_bytes()).map_err(|e| format!("CDP: {}", e))?;
    let mut data: Vec<u8> = Vec::new();
    let mut chunk: Vec<u8> = vec![0u8; 4096];
    loop {
        let n = s.read(&mut chunk).map_err(|e| format!("CDP /json/version: {}", e))?;
        if n == 0 || data.len() > 65536 {
            break;
        }
        for i in 0..n {
            data.push(chunk[i]);
        }
        // The server may keep the connection open: stop once the JSON is whole.
        if let Ok(so_far) = String::from_utf8(data.clone()) {
            if let Some(ws) = parse_version_reply(&so_far) {
                check_cdp_url(&ws)?;
                return Ok(ws);
            }
        }
    }
    Err(format!("no webSocketDebuggerUrl at {}/json/version", auth))
}

fn cdp_call(cdp_url: &str, method: &str, params: Value) -> Result<Value, String> {
    let ws = browser_ws_url(cdp_url)?;
    let mut stream = crate::ws::client_connect(&ws)?;
    stream.set_read_timeout(Some(Duration::from_secs(20))).map_err(|e| format!("CDP: {}", e))?;
    let req = json!({ "id": 1, "method": method, "params": params });
    crate::ws::write_text(&mut stream, &req.to_string(), true)?;
    let mut data: Vec<u8> = Vec::new();
    loop {
        let f = crate::ws::read_frame(&mut stream)?;
        if f.opcode == 8 {
            return Err("CDP closed the connection".to_string());
        }
        if f.opcode == 9 {
            crate::ws::write_pong(&mut stream, &f.payload, true)?;
            continue;
        }
        if f.opcode == 10 {
            continue;
        }
        for b in &f.payload {
            data.push(*b);
        }
        if data.len() > MAX_FROM_EXTENSION {
            return Err("CDP: the reply is over the size limit".to_string());
        }
        if !f.fin {
            continue;
        }
        let msg = String::from_utf8(data).map_err(|_| "CDP: the reply is not UTF-8".to_string())?;
        data = Vec::new();
        let v: Value = serde_json::from_str(&msg).map_err(|e| format!("CDP sent bad JSON: {}", e))?;
        if v["id"].as_i64().unwrap_or(0) != 1 {
            continue;
        }
        if let Some(err) = v.get("error") {
            return Err(format!("CDP {}: {}", method, text(err, "message")));
        }
        return Ok(v["result"].clone());
    }
}

fn cdp_cookie(c: &Cookie) -> Value {
    let mut v = json!({
        "name": c.name.clone(), "value": c.value.clone(), "domain": c.domain.clone(), "path": c.path.clone(),
        "secure": c.secure, "httpOnly": c.http_only
    });
    if c.expires > 0 {
        v["expires"] = json!(c.expires);
    }
    if c.same_site == "Strict" || c.same_site == "Lax" || c.same_site == "None" {
        v["sameSite"] = json!(c.same_site.clone());
    }
    v
}

// ---- pull, push, sync ----

fn parse_profile_reply(reply: &str) -> Result<(Vec<Cookie>, i64), String> {
    let v: Value = serde_json::from_str(reply).map_err(|e| format!("profile reader sent bad JSON: {}", e))?;
    if !flag(&v, "ok") {
        return Err(reply.to_string());
    }
    Ok((cookies_from_array(&v["cookies"]), v["skipped"].as_i64().unwrap_or(0)))
}

fn fetch_cookies(via: &str, cdp_url: &str, profile: &str, domain: &str) -> Result<(Vec<Cookie>, i64), String> {
    match via {
        "extension" => {
            let res = bridge_request(json!({ "op": "cookies.getAll", "domain": domain }))?;
            Ok((cookies_from_array(&res["cookies"]), 0))
        }
        "cdp" => {
            let res = cdp_call(cdp_url, "Storage.getCookies", json!({}))?;
            Ok((cookies_from_array(&res["cookies"]), 0))
        }
        "profile" => parse_profile_reply(&unsafe { ck_chrome_read_profile_cookies(profile.to_string()) }),
        "desktop" => {
            let p = crate::cookies::default_desktop_binary_cookies_path()
                .ok_or_else(|| "Clackium Desktop cookie store is only available on macOS".to_string())?;
            let list = crate::cookies::read_desktop_binary_cookies(&p)?;
            Ok((list, 0))
        }
        _ => Err(format!("unknown --via '{}': use auto, extension, cdp, profile or desktop", via)),
    }
}

/// The backends `auto` tries, in order. A CDP address that was given comes first.
fn candidates(via: &str, cdp_url: &str, can_profile: bool) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    if via != "auto" && !via.is_empty() {
        out.push(via.to_string());
        return out;
    }
    if !cdp_url.is_empty() {
        out.push("cdp".to_string());
    }
    out.push("extension".to_string());
    if can_profile {
        out.push("profile".to_string());
    }
    out
}

/// Reads cookies from Chrome into `jar`.
pub fn pull_cookies(via: &str, cdp_url: &str, profile: &str, domain: &str, exclude: &str, jar: &mut CookieJar) -> Result<String, String> {
    Ok(pull_with_remote(via, cdp_url, profile, domain, exclude, jar)?.0)
}

/// Like `pull_cookies`, also returning what the browser holds.
fn pull_with_remote(via: &str, cdp_url: &str, profile: &str, domain: &str, exclude: &str, jar: &mut CookieJar) -> Result<(String, Vec<Cookie>), String> {
    let mut errors: Vec<String> = Vec::new();
    let mut ways = candidates(via, cdp_url, true);
    if (via == "auto" || via.is_empty()) && crate::cookies::default_desktop_binary_cookies_path().is_some() {
        ways.push("desktop".to_string());
    }
    for way in ways {
        match fetch_cookies(&way, cdp_url, profile, domain) {
            Ok(got) => {
                let (list, skipped) = got;
                let wanted = select_cookies(&list, domain, exclude);
                let merged = jar.merge(&wanted, "", "");
                let summary = json!({ "ok": true, "via": way, "fetched": wanted.len(), "merged": merged, "skipped": skipped }).to_string();
                return Ok((summary, list));
            }
            Err(e) => {
                if via != "auto" && !via.is_empty() {
                    return Err(e);
                }
                errors.push(format!("{}: {}", way, e));
            }
        }
    }
    Err(errors.join("; "))
}

fn send_cookies(way: &str, cdp_url: &str, list: &[Cookie]) -> Result<(i64, i64), String> {
    match way {
        "extension" => {
            let res = bridge_request(json!({ "op": "cookies.set", "cookies": cookie_values(list) }))?;
            Ok((res["count"].as_i64().unwrap_or(0), res["failed"].as_i64().unwrap_or(0)))
        }
        "cdp" => {
            let mut params: Vec<Value> = Vec::new();
            for c in list {
                params.push(cdp_cookie(c));
            }
            cdp_call(cdp_url, "Storage.setCookies", json!({ "cookies": params }))?;
            Ok((list.len() as i64, 0))
        }
        "profile" => Err("a browser profile can only be read; push with the extension bridge or --cdp".to_string()),
        "desktop" => Err("Clackium Desktop cookie store is read-only; Clackium.app automatically imports cookies.json".to_string()),
        _ => Err(format!("unknown --via '{}': use auto, extension or cdp", way)),
    }
}

/// Writes the jar's cookies (all, or those of `domain`) into Chrome.
pub fn push_cookies(via: &str, cdp_url: &str, domain: &str, jar: &CookieJar) -> Result<String, String> {
    let list = select_cookies(&jar.cookies, domain, "");
    let mut errors: Vec<String> = Vec::new();
    for way in candidates(via, cdp_url, false) {
        match send_cookies(&way, cdp_url, &list) {
            Ok(got) => {
                let (count, failed) = got;
                return Ok(json!({ "ok": true, "via": way, "pushed": count, "failed": failed }).to_string());
            }
            Err(e) => {
                if via != "auto" && !via.is_empty() {
                    return Err(e);
                }
                errors.push(format!("{}: {}", way, e));
            }
        }
    }
    Err(errors.join("; "))
}

/// Everything about a cookie that a push would change in the browser.
fn cookie_state(c: &Cookie) -> String {
    format!("{}\t{}\t{}\t{}\t{}", c.value, c.expires, c.secure, c.http_only, c.same_site)
}

/// The cookies of `wanted` that the browser (`remote`) does not already hold identically.
fn delta(remote: &[Cookie], wanted: &[Cookie]) -> Vec<Cookie> {
    let mut remote_map: Map<String, String> = Map::new();
    for c in remote {
        // Normalised as the jar stores it.
        let mut n = c.clone();
        n.domain = n.domain.to_ascii_lowercase();
        remote_map.insert(cookie_key(&n), cookie_state(&n));
    }
    let mut out: Vec<Cookie> = Vec::new();
    for c in wanted {
        let same = match remote_map.get(&cookie_key(c)) {
            Some(v) => *v == cookie_state(c),
            None => false,
        };
        if !same {
            out.push(c.clone());
        }
    }
    out
}

/// Pulls (the browser wins where both hold a cookie), then pushes back only what the browser lacks. A profile read cannot push.
pub fn sync_cookies(via: &str, cdp_url: &str, profile: &str, domain: &str, exclude: &str, jar: &mut CookieJar) -> Result<String, String> {
    let (summary, remote) = pull_with_remote(via, cdp_url, profile, domain, exclude, jar)?;
    let pulled: Value = serde_json::from_str(&summary)
        .map_err(|e| format!("sync: {}", e))?;
    let way = text(&pulled, "via");
    let mut out = json!({ "ok": true, "via": way.clone(), "pulled": pulled.clone() });
    if way == "profile" || way == "desktop" {
        out["push_skipped"] = json!(if way == "desktop" {
            "Clackium Desktop cookie store is read-only"
        } else {
            "a browser profile can only be read"
        });
    } else {
        let wanted = select_cookies(&jar.cookies, domain, exclude);
        let to_push = delta(&remote, &wanted);
        let mut count: i64 = 0;
        let mut failed: i64 = 0;
        if !to_push.is_empty() {
            let sent = send_cookies(&way, cdp_url, &to_push)?;
            count = sent.0;
            failed = sent.1;
        }
        out["pushed"] = json!(count);
        out["failed"] = json!(failed);
    }
    Ok(out.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cookie(name: &str, value: &str, domain: &str) -> Cookie {
        Cookie { name: name.to_string(), value: value.to_string(), domain: domain.to_string(), path: "/".to_string(),
            expires: 0, secure: true, http_only: false, same_site: "Lax".to_string() }
    }

    #[test]
    fn framing_round_trip() {
        let mut bytes = frame("{\"a\":1}").unwrap();
        assert_eq!(bytes[0], 7);
        let second = frame("{}").unwrap();
        for b in &second {
            bytes.push(*b);
        }
        let mut r = std::io::Cursor::new(bytes);
        assert_eq!(read_message(&mut r).unwrap().unwrap(), "{\"a\":1}");
        assert_eq!(read_message(&mut r).unwrap().unwrap(), "{}");
        assert!(read_message(&mut r).unwrap().is_none());
    }

    #[test]
    fn framing_rejects_truncated_and_huge() {
        let mut short = std::io::Cursor::new(vec![9u8, 0, 0, 0, 1]);
        assert!(read_message(&mut short).is_err());
        let mut huge = std::io::Cursor::new(vec![255u8, 255, 255, 255]);
        assert!(read_message(&mut huge).is_err());
    }

    #[test]
    fn domain_filters() {
        assert!(domain_in(".example.com", "example.com"));
        assert!(domain_in("www.example.com", "other.test, example.com"));
        assert!(!domain_in("badexample.com", "example.com"));
        assert!(selected("a.test", "", ""));
        assert!(!selected("a.test", "", "a.test"));
        assert!(!selected("a.test", "b.test", ""));
    }

    #[test]
    fn extension_and_cdp_cookie_shapes() {
        let c = cookie_from_value(&json!({ "name": "s", "value": "v", "domain": ".example.com", "httpOnly": true,
            "sameSite": "Strict", "expires": 1900000000.5 })).unwrap();
        assert!(c.http_only);
        assert_eq!(c.path, "/");
        assert_eq!(c.expires, 1900000000);
        assert_eq!(c.same_site, "Strict");
        let session = cookie_from_value(&json!({ "name": "s", "domain": "a.test", "expires": -1 })).unwrap();
        assert_eq!(session.expires, 0);
        assert!(cdp_cookie(&session).get("expires").is_none());
        assert!(cookie_from_value(&json!({ "name": "s" })).is_none());
    }

    #[test]
    fn batches_stay_small() {
        let big = "x".repeat(200000);
        let mut list: Vec<Value> = Vec::new();
        for i in 0..7 {
            list.push(cookie_value(&cookie(&format!("c{}", i), &big, "a.test")));
        }
        let parts = batches(&list);
        assert!(parts.len() > 1);
        let mut total = 0;
        for p in &parts {
            assert!(json!(p.clone()).to_string().len() < MAX_TO_EXTENSION);
            total += p.len();
        }
        assert_eq!(total, 7);
    }

    #[test]
    fn tokens_and_ids() {
        assert!(same_token("abc", "abc"));
        assert!(!same_token("abc", "abd"));
        assert!(!same_token("", ""));
        assert_eq!(unsafe { ck_cb_random_token() }.len(), 64);
        assert!(valid_extension_id("abcdefghijklmnopabcdefghijklmnop"));
        assert!(!valid_extension_id("abc"));
        assert!(!valid_extension_id("zbcdefghijklmnopabcdefghijklmnop"));
    }

    #[test]
    fn install_rejects_bad_input() {
        assert!(install_host("bad", "chrome", "/bin/true").is_err());
        assert!(install_host("abcdefghijklmnopabcdefghijklmnop", "chrome", "relative").is_err());
        assert!(host_manifest_dir("netscape").is_err());
        assert_eq!(shell_quote("a'b"), "'a'\\''b'");
    }

    #[test]
    fn peer_uid_of_a_pair() {
        let (a, _b) = UnixStream::pair().unwrap();
        assert!(peer_is_me(&a));
    }

    #[test]
    fn live_changes_are_not_echoed() {
        let mut st = State { live: true, domain: "example.com".to_string(), known: Map::new(), jar_seen: "".to_string() };
        let mut list: Vec<Cookie> = Vec::new();
        list.push(cookie("a", "1", "example.com"));
        list.push(cookie("b", "1", "other.test"));
        assert_eq!(unsent(&mut st, &list).len(), 1);
        assert_eq!(unsent(&mut st, &list).len(), 0);
        list[0].value = "2".to_string();
        assert_eq!(unsent(&mut st, &list).len(), 1);
    }

    #[test]
    fn cdp_address_parsing() {
        assert_eq!(http_authority("http://127.0.0.1:9222/x").unwrap(), "127.0.0.1:9222");
        assert!(http_authority("ftp://x").is_err());
        let ws = parse_version_reply("HTTP/1.1 200 OK\r\n\r\n{\"webSocketDebuggerUrl\":\"ws://127.0.0.1:9222/devtools/browser/x\"}");
        assert_eq!(ws.unwrap(), "ws://127.0.0.1:9222/devtools/browser/x");
    }

    #[test]
    fn cdp_is_loopback_only() {
        for good in ["http://127.0.0.1:9222", "ws://localhost:1/devtools", "http://[::1]:9222"] {
            assert!(check_cdp_url(good).is_ok());
        }
        for bad in ["http://10.0.0.1:9222", "ws://evil.example/x", "http://127.0.0.1@evil.example", "wss://127.0.0.1:1", "http://localhost.evil.example"] {
            assert!(check_cdp_url(bad).is_err());
        }
        assert!(!check_cdp_url("ftp://x").unwrap_err().contains("wss"));
    }

    #[test]
    fn extension_changes_do_not_overwrite_the_rest_of_the_jar() {
        let dir = format!("{}/clackium-bridge-{}", std::env::temp_dir().display(), crate::mcp::random_id());
        let path = format!("{}/cookies.json", dir);
        let mut jar = CookieJar::new();
        jar.set(cookie("kept", "1", "a.test"));
        jar.save(&path).unwrap();
        let mut st = State { live: true, domain: "".to_string(), known: Map::new(), jar_seen: "".to_string() };
        let changes = json!([{ "removed": false, "cookie": cookie_value(&cookie("new", "2", "a.test")) }]);
        assert_eq!(apply_changes(&mut st, &path, &changes), 1);
        assert_eq!(CookieJar::load(&path).cookies.len(), 2);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn auto_order() {
        assert_eq!(candidates("auto", "", true).join(","), "extension,profile");
        assert_eq!(candidates("auto", "http://127.0.0.1:1", false).join(","), "cdp,extension");
        assert_eq!(candidates("profile", "", true).join(","), "profile");
    }

    #[test]
    fn desktop_backend_is_read_only() {
        assert_eq!(candidates("desktop", "", true).join(","), "desktop");
        let err = send_cookies("desktop", "", &[]).unwrap_err();
        assert!(err.contains("read-only"));
    }

    #[test]
    fn profile_errors_are_structured() {
        let e = parse_profile_reply(&unsafe { ck_chrome_read_profile_cookies("/nonexistent/profile".to_string()) }).unwrap_err();
        assert!(e.contains("\"ok\":false"));
        assert!(e.contains("--cdp"));
    }

    #[test]
    fn v10_values_decrypt() {
        if cfg!(target_os = "macos") {
            let plain = unsafe { ck_chrome_decrypt_v10_hex("test-password".to_string(), "763130f2295ee26eafb74a00737695ac40e565".to_string()) };
            assert_eq!(plain, "cookie-value");
            let bad = unsafe { ck_chrome_decrypt_v10_hex("test-password".to_string(), "7631".to_string()) };
            assert_eq!(bad, "");
        }
    }

    #[test]
    fn default_extension_id_is_valid() {
        assert!(valid_extension_id(DEFAULT_EXTENSION_ID));
    }

    #[test]
    fn sync_pushes_only_the_delta() {
        let remote = vec![cookie("same", "1", ".Example.com"), cookie("changed", "old", "a.test")];
        let mut jar = CookieJar::new();
        jar.merge(&remote, "", "");
        assert!(delta(&remote, &jar.cookies).is_empty());
        jar.set(cookie("changed", "new", "a.test"));
        jar.set(cookie("local", "3", "a.test"));
        let out = delta(&remote, &jar.cookies);
        assert_eq!(out.len(), 2);
        assert_eq!(out[0].name, "changed");
        assert_eq!(out[1].name, "local");
        let mut flagged = cookie("same", "1", "example.test");
        let held = vec![flagged.clone()];
        flagged.http_only = true;
        assert_eq!(delta(&held, &[flagged]).len(), 1);
    }

    #[test]
    fn install_all_skips_missing_browsers_with_custom_dir() {
        let dir = format!("{}/clackium-nm-{}", std::env::temp_dir().display(), crate::mcp::random_id());
        let bdir = format!("{}/bridge", dir);
        let nmdir = format!("{}/nm", dir);
        std::env::set_var("CLACKIUM_BRIDGE_DIR", &bdir);
        std::env::set_var("CLACKIUM_NM_DIR", &nmdir);
        let out = install_host(DEFAULT_EXTENSION_ID, "all", "/bin/true").unwrap();
        let v: Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["ok"], json!(true));
        assert!(v["manifests"].as_array().unwrap().len() >= 1);
        std::env::remove_var("CLACKIUM_BRIDGE_DIR");
        std::env::remove_var("CLACKIUM_NM_DIR");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn stale_socket_is_not_alive() {
        let dir = format!("{}/clackium-sock-{}", std::env::temp_dir().display(), crate::mcp::random_id());
        std::fs::create_dir_all(&dir).unwrap();
        let sock = format!("{}/stale.sock", dir);
        std::fs::write(&sock, "stale").unwrap();
        assert!(!socket_is_alive(&sock));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
