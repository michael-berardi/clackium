// Update contract v1: anonymous daily check, verified download, atomic swap with one rollback.

use std::io::{Read, Write, BufRead, IsTerminal};
#[cfg(not(target_os = "windows"))]
use std::os::unix::fs::PermissionsExt;
#[cfg(not(target_os = "windows"))]
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};

pub const VERSION: &str = "0.7.10";

const AGENT: &str = "clackium-update-check";
const DAY: u64 = 86400;
const ROLLBACK_DAYS: u64 = 7;
const LOG_LIMIT: u64 = 262144;

#[derive(Clone, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct UpdateState {
    pub checked_at: u64,
    pub latest: String,
    pub notes: String,
    pub error: String,
    pub skipped: String,
    pub noticed_at: u64,
    pub noticed_version: String,
}

#[derive(Clone, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct UpdateConfig {
    pub auto: bool,
    pub asked_auto: bool,
    pub check_disabled: bool,
}

fn now() -> u64 {
    match std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH) {
        Ok(d) => d.as_secs(),
        Err(_) => 0,
    }
}

fn home() -> String {
    let h = std::env::var("HOME").unwrap_or(String::new());
    if !h.is_empty() { return h; }
    std::env::var("USERPROFILE").unwrap_or(".".to_string())
}

fn cache_dir() -> String {
    if std::env::consts::OS == "windows" {
        let la = std::env::var("LOCALAPPDATA").unwrap_or(String::new());
        if !la.is_empty() { return format!("{}\\Clackium\\cache", la); }
    }
    let xdg = std::env::var("XDG_CACHE_HOME").unwrap_or(String::new());
    if !xdg.is_empty() {
        format!("{}/clackium", xdg)
    } else if std::env::consts::OS == "macos" {
        format!("{}/Library/Caches/clackium", home())
    } else {
        format!("{}/.cache/clackium", home())
    }
}

fn config_dir() -> String {
    if std::env::consts::OS == "windows" {
        let la = std::env::var("LOCALAPPDATA").unwrap_or(String::new());
        if !la.is_empty() { return format!("{}\\Clackium\\config", la); }
    }
    let xdg = std::env::var("XDG_CONFIG_HOME").unwrap_or(String::new());
    if !xdg.is_empty() { format!("{}/clackium", xdg) } else { format!("{}/.config/clackium", home()) }
}

fn state_path() -> String {
    format!("{}/update.json", cache_dir())
}

fn config_path() -> String {
    format!("{}/update.json", config_dir())
}

fn write_private(path: &str, text: &str) -> Result<(), String> {
    if let Some(idx) = path.rfind('/').or_else(|| path.rfind('\\')) {
        let dir = &path[..idx];
        if !dir.is_empty() {
            if let Err(e) = std::fs::create_dir_all(dir) {
                return Err(format!("cannot create {}: {}", dir, e));
            }
        }
    }
    let tmp = format!("{}.{}.tmp", path, std::process::id());
    let mut ok = std::fs::write(tmp.as_str(), text).is_ok();
    #[cfg(not(target_os = "windows"))]
    if ok {
        ok = std::fs::set_permissions(tmp.as_str(), std::fs::Permissions::from_mode(0o600)).is_ok();
    }
    if ok {
        ok = std::fs::rename(tmp.as_str(), path).is_ok();
    }
    if ok {
        Ok(())
    } else {
        let _ = std::fs::remove_file(tmp.as_str());
        Err(format!("cannot write {}", path))
    }
}

pub fn load_state(path: &str) -> UpdateState {
    let text = std::fs::read_to_string(path).unwrap_or(String::new());
    serde_json::from_str(text.as_str()).unwrap_or(UpdateState::default())
}

pub fn load_config(path: &str) -> UpdateConfig {
    let text = std::fs::read_to_string(path).unwrap_or(String::new());
    serde_json::from_str(text.as_str()).unwrap_or(UpdateConfig::default())
}

fn save_state(path: &str, s: &UpdateState) {
    if let Err(e) = write_private(path, serde_json::to_string(s).unwrap_or("{}".to_string()).as_str()) {
        eprintln!("clackium: {}", e);
    }
}

fn save_config(path: &str, c: &UpdateConfig) -> Result<(), String> {
    write_private(path, serde_json::to_string(c).unwrap_or("{}".to_string()).as_str())
}

/// Strict stable `x.y.z` (an optional leading `v`); anything else is None.
pub fn parse_version(text: &str) -> Option<(u64, u64, u64)> {
    let t = text.trim();
    let t = if t.starts_with("v") { &t[1..] } else { t };
    let parts: Vec<String> = t.split('.').map(|p| p.to_string()).collect();
    if parts.len() != 3 {
        return None;
    }
    let mut nums: Vec<u64> = Vec::new();
    for p in &parts {
        if p.is_empty() || !p.chars().all(|c| c.is_ascii_digit()) {
            return None;
        }
        nums.push(p.parse::<u64>().ok()?);
    }
    Some((nums[0], nums[1], nums[2]))
}

pub fn is_newer(candidate: &str, current: &str) -> bool {
    match (parse_version(candidate), parse_version(current)) {
        (Some(a), Some(b)) => a > b,
        _ => false,
    }
}

/// `owner/name` from the `repository` line of the package manifest.
pub fn repo_from_manifest(manifest: &str) -> Option<String> {
    for line in manifest.lines() {
        let Some((key, value)) = line.split_once('=') else { continue; };
        if key.trim() != "repository" {
            continue;
        }
        let url = value.trim().trim_matches('"');
        let slug = url.strip_prefix("https://github.com/")?.trim_end_matches('/').trim_end_matches(".git").to_string();
        let ok = slug.split('/').count() == 2
            && slug.chars().all(|c| c.is_ascii_alphanumeric() || c == '/' || c == '-' || c == '_' || c == '.');
        return if ok { Some(slug) } else { None };
    }
    None
}

fn repository() -> Result<String, String> {
    match repo_from_manifest(include_str!("../clack.toml")) {
        Some(slug) => Ok(slug),
        None => Err("this build has no release repository configured".to_string()),
    }
}

fn curl(url: &str, seconds: u64, out: &str) -> Result<String, String> {
    if std::env::consts::OS == "windows" && out.is_empty() {
        let mut opts = crate::http_client::FetchOptions::get();
        opts.timeout_ms = (seconds * 1000) as i64;
        opts.user_agent = AGENT.to_string();
        let resp = crate::http_client::fetch(url, &opts, None);
        if !resp.ok {
            return Err(if resp.error.is_empty() { format!("HTTP status {}", resp.status) } else { resp.error });
        }
        return Ok(resp.body);
    }
    let mut cmd = Command::new("curl");
    cmd.args(["--fail", "--silent", "--show-error", "--location", "--proto", "=https", "--proto-redir", "=https", "--tlsv1.2", "--user-agent", AGENT]);
    cmd.arg("--max-time").arg(format!("{}", seconds));
    if !out.is_empty() {
        cmd.arg("--output").arg(out);
    }
    cmd.arg(url);
    match cmd.output() {
        Ok(o) => {
            if o.status.success() {
                Ok(String::from_utf8_lossy(&o.stdout).to_string())
            } else {
                Err(format!("download failed: {}", String::from_utf8_lossy(&o.stderr).to_string().trim()))
            }
        }
        Err(e) => Err(format!("cannot run curl: {}", e)),
    }
}

/// Reads the version and notes from a "latest release" record; drafts and prereleases are ignored.
pub fn parse_release(body: &str) -> Result<(String, String), String> {
    let parsed: Result<serde_json::Value, serde_json::Error> = serde_json::from_str(body);
    let Ok(v) = parsed else { return Err("release record is not valid JSON".to_string()); };
    if v["draft"].as_bool() == Some(true) || v["prerelease"].as_bool() == Some(true) {
        return Err("latest release is a draft or prerelease".to_string());
    }
    let tag = v["tag_name"].as_str().unwrap_or("").to_string();
    if parse_version(tag.as_str()).is_none() {
        return Err(format!("release tag is not a stable version: {}", tag));
    }
    let notes = v["body"].as_str().unwrap_or("").chars().take(2000).collect::<String>();
    Ok((tag.trim_start_matches('v').to_string(), notes))
}

/// Performs the one anonymous request and records the outcome, including the cause of a failure.
fn check_now(seconds: u64) -> UpdateState {
    let mut state = load_state(state_path().as_str());
    state.checked_at = now();
    let fetched = repository()
        .and_then(|repo| curl(format!("https://api.github.com/repos/{}/releases/latest", repo).as_str(), seconds, ""))
        .and_then(|body| parse_release(body.as_str()));
    match fetched {
        Ok((latest, notes)) => {
            state.latest = latest;
            state.notes = notes;
            state.error = String::new();
        }
        Err(e) => state.error = e,
    }
    save_state(state_path().as_str(), &state);
    state
}

/// Release archive for this system, named as the release build script names it.
pub fn asset_name(version: &str, os: &str, arch: &str) -> String {
    let cpu = if arch == "x86_64" { "x64" } else if os == "macos" && arch == "aarch64" { "arm64" } else { arch };
    let ext = if os == "windows" { "zip" } else { "tar.gz" };
    format!("clackium-headless-{}-{}-{}.{}", version, os, cpu, ext)
}

/// The digest listed for `name` in a `SHA256SUMS` file.
pub fn expected_sum(sums: &str, name: &str) -> Option<String> {
    for line in sums.lines() {
        let fields: Vec<String> = line.split_whitespace().map(|f| f.to_string()).collect();
        if fields.len() == 2 && fields[1].trim_start_matches('*') == name && fields[0].len() == 64 {
            return Some(fields[0].to_lowercase());
        }
    }
    None
}

/// Refuses a download whose digest is not the one listed in `SHA256SUMS`.
pub fn verify_download(downloaded: &str, sums: &str, name: &str) -> Result<(), String> {
    let Some(expected) = expected_sum(sums, name) else {
        return Err(format!("SHA256SUMS has no entry for {}", name));
    };
    if std::crypto::sha256::file(downloaded)? != expected {
        return Err("checksum mismatch; nothing was installed".to_string());
    }
    Ok(())
}

/// Swaps `fresh` over `target`, keeping the old file as `<target>.previous`.
#[cfg(target_os = "windows")]
pub fn swap_in(fresh: &str, target: &str) -> Result<(), String> {
    // On Windows a running .exe cannot be overwritten in place, but can be renamed aside.
    let staged = format!("{}.new", target);
    let previous = format!("{}.previous", target);
    if std::fs::copy(fresh, staged.as_str()).is_err() {
        let _ = std::fs::remove_file(staged.as_str());
        return Err(format!("cannot stage {}", target));
    }
    let _ = std::fs::remove_file(previous.as_str());
    if std::fs::rename(target, previous.as_str()).is_err() {
        let _ = std::fs::remove_file(staged.as_str());
        return Err(format!("cannot move current {} aside", target));
    }
    if std::fs::rename(staged.as_str(), target).is_ok() {
        Ok(())
    } else {
        let _ = std::fs::rename(previous.as_str(), target);
        let _ = std::fs::remove_file(staged.as_str());
        Err(format!("cannot replace {}", target))
    }
}

#[cfg(not(target_os = "windows"))]
pub fn swap_in(fresh: &str, target: &str) -> Result<(), String> {
    // Staged next to the target so the final rename is atomic.
    let staged = format!("{}.new", target);
    let previous = format!("{}.previous", target);
    let swapped = std::fs::copy(fresh, staged.as_str()).is_ok()
        && std::fs::set_permissions(staged.as_str(), std::fs::Permissions::from_mode(0o755)).is_ok()
        && std::fs::copy(target, previous.as_str()).is_ok()
        && std::fs::rename(staged.as_str(), target).is_ok();
    if swapped {
        Ok(())
    } else {
        let _ = std::fs::remove_file(staged.as_str());
        Err(format!("cannot replace {}", target))
    }
}

pub fn rollback_file(target: &str) -> Result<(), String> {
    let previous = format!("{}.previous", target);
    if !std::path::Path::new(previous.as_str()).exists() {
        return Err("there is no previous version to restore".to_string());
    }
    if std::env::consts::OS == "windows" {
        let aside = format!("{}.rollback-tmp", target);
        let _ = std::fs::remove_file(aside.as_str());
        if let Err(e) = std::fs::rename(target, aside.as_str()) {
            return Err(format!("cannot move current {} aside: {}", target, e));
        }
        match std::fs::rename(previous.as_str(), target) {
            Ok(_) => {
                let _ = std::fs::remove_file(aside.as_str());
                Ok(())
            }
            Err(e) => {
                let _ = std::fs::rename(aside.as_str(), target);
                Err(format!("cannot restore {}: {}", target, e))
            }
        }
    } else {
        match std::fs::rename(previous.as_str(), target) {
            Ok(_) => Ok(()),
            Err(e) => Err(format!("cannot restore {}: {}", target, e)),
        }
    }
}

/// The file behind `path`, following symlinks.
pub fn resolve_exe(path: &str) -> String {
    match std::fs::canonicalize(path) {
        Ok(p) => p.display().to_string(),
        Err(_) => path.to_string(),
    }
}

pub fn is_app_bundle(path: &str) -> bool {
    resolve_exe(path).contains(".app/Contents/")
}

/// True when today's successful check can be reused instead of asking again.
fn fresh_check(state: &UpdateState, at: u64) -> bool {
    state.error.is_empty() && !state.latest.is_empty() && at < state.checked_at + DAY
}

fn current_exe() -> Result<String, String> {
    match std::env::current_exe() {
        Ok(p) => Ok(resolve_exe(p.display().to_string().as_str())),
        Err(e) => Err(format!("cannot locate the running program: {}", e)),
    }
}

fn brew_managed(exe: &str) -> bool {
    let real = match std::fs::canonicalize(exe) {
        Ok(p) => p.display().to_string(),
        Err(_) => exe.to_string(),
    };
    real.contains("/Cellar/")
}

pub fn verify_binary_signature(path: &str) -> Result<(), String> {
    if std::env::consts::OS != "macos" {
        return Ok(());
    }
    let req = "=anchor apple generic and certificate leaf[subject.OU] = \"T63VT9UAY2\"";
    match Command::new("/usr/bin/codesign").args(["--verify", "--strict", "-R", req, path]).status() {
        Ok(s) if s.success() => Ok(()),
        Ok(_) => Err("code signature or signing identity verification failed; nothing was installed".to_string()),
        Err(e) => Err(format!("cannot run codesign: {}", e)),
    }
}

fn unpack(archive: &str, dir: &str) -> Result<(), String> {
    let flag = if archive.ends_with(".zip") { "-xf" } else { "-xzf" };
    match Command::new("tar").args([flag, archive, "-C", dir]).status() {
        Ok(s) => if s.success() { Ok(()) } else { Err("cannot unpack the release archive".to_string()) },
        Err(e) => Err(format!("cannot run tar: {}", e)),
    }
}

fn download_and_install(version: &str) -> Result<(), String> {
    let exe = current_exe()?;
    if is_app_bundle(exe.as_str()) {
        return Err("this binary is inside Clackium.app; update from Clackium -> Settings -> Updates (or re-run install.sh --app)".to_string());
    }
    let repo = repository()?;
    let dir = format!("{}/download-{}", cache_dir(), crate::mcp::random_id());
    if let Err(e) = std::fs::create_dir_all(dir.as_str()) {
        return Err(format!("cannot create {}: {}", dir, e));
    }
    let base = format!("https://github.com/{}/releases/download/v{}", repo, version);
    let name = asset_name(version, std::env::consts::OS, std::env::consts::ARCH);
    let file = format!("{}/{}", dir, name);
    let result = curl(format!("{}/SHA256SUMS", base).as_str(), 60, "").and_then(|sums| {
        curl(format!("{}/{}", base, name).as_str(), 600, file.as_str())?;
        verify_download(file.as_str(), sums.as_str(), name.as_str())?;
        unpack(file.as_str(), dir.as_str())?;
        let bin = if std::env::consts::OS == "windows" { format!("{}/clackium.exe", dir) } else { format!("{}/clackium", dir) };
        verify_binary_signature(bin.as_str())?;
        swap_in(bin.as_str(), exe.as_str())
    });
    let _ = std::fs::remove_dir_all(std::path::Path::new(dir.as_str()));
    result
}

fn ask(question: &str) -> String {
    print!("{}", question);
    let _ = std::io::stdout().flush();
    let mut line = String::new();
    let _ = std::io::stdin().read_line(&mut line);
    line.trim().to_lowercase()
}

fn set_auto(mode: &str) -> i32 {
    let mut config = load_config(config_path().as_str());
    if mode == "status" {
        println!("automatic updates: {}", if config.auto { "on" } else { "off" });
        return 0;
    }
    if mode != "on" && mode != "off" {
        eprintln!("usage: clackium update --auto on|off|status");
        return 2;
    }
    config.auto = mode == "on";
    config.asked_auto = true;
    if let Err(e) = save_config(config_path().as_str(), &config) {
        eprintln!("clackium: {}", e);
        return 1;
    }
    if !config.auto {
        let _ = std::fs::remove_file(format!("{}/update.log", cache_dir()).as_str());
    }
    println!("automatic updates: {}", mode);
    0
}

pub fn run_update_cli(args: &[String]) -> i32 {
    let first = if args.is_empty() { String::new() } else { args[0].clone() };
    if first == "--auto" {
        let mode = if args.len() > 1 { args[1].clone() } else { "status".to_string() };
        return set_auto(mode.as_str());
    }
    if first == "--rollback" {
        return match current_exe().and_then(|exe| rollback_file(exe.as_str())) {
            Ok(_) => {
                println!("restored the previous version");
                0
            }
            Err(e) => {
                eprintln!("clackium: {}", e);
                1
            }
        };
    }
    // `--cached` is how the background update reuses the check that started it.
    if !first.is_empty() && first != "--check" && first != "--skip" && first != "--cached" {
        eprintln!("usage: clackium update [--check | --skip | --auto on|off|status | --rollback]");
        return 2;
    }
    let cached = load_state(state_path().as_str());
    let mut state = if first == "--cached" && fresh_check(&cached, now()) { cached } else { check_now(20) };
    if !state.error.is_empty() {
        eprintln!("clackium: update check failed: {}", state.error);
        return 1;
    }
    let newer = is_newer(state.latest.as_str(), VERSION);
    if first == "--check" {
        if newer {
            println!("clackium {} available (you have {})", state.latest, VERSION);
            return 10;
        }
        println!("clackium {} is current", VERSION);
        return 0;
    }
    if first == "--skip" {
        state.skipped = state.latest.clone();
        save_state(state_path().as_str(), &state);
        println!("skipping {}", state.latest);
        return 0;
    }
    if !newer {
        println!("clackium {} is current", VERSION);
        return 0;
    }
    println!("clackium {} -> {}", VERSION, state.latest);
    for line in state.notes.lines().take(10) {
        println!("  {}", line);
    }
    let exe = current_exe().unwrap_or(String::new());
    if brew_managed(exe.as_str()) {
        println!("installed by Homebrew; running: brew upgrade clackium");
        return match Command::new("brew").args(["upgrade", "clackium"]).status() {
            Ok(s) => if s.success() { 0 } else { 1 },
            Err(e) => {
                eprintln!("clackium: cannot run brew: {}", e);
                1
            }
        };
    }
    let interactive = std::io::stdin().is_terminal() && std::io::stdout().is_terminal();
    if interactive {
        let answer = ask(format!("Install {} now? [Y/n] ", state.latest).as_str());
        if answer == "n" || answer == "no" {
            return 0;
        }
    }
    if let Err(e) = download_and_install(state.latest.as_str()) {
        eprintln!("clackium: update failed: {}", e);
        state.error = e;
        save_state(state_path().as_str(), &state);
        return 1;
    }
    println!("installed {}", state.latest);
    let config = load_config(config_path().as_str());
    if interactive && !config.auto && !config.asked_auto {
        let answer = ask("Install future updates automatically? [y/N] ");
        let _ = set_auto(if answer == "y" || answer == "yes" { "on" } else { "off" });
    }
    0
}

/// Whether background checks and notices are allowed in this process.
pub fn notices_allowed(tty: bool, ci: &str, opt_out: &str, disabled: bool) -> bool {
    tty && ci.is_empty() && opt_out != "1" && !disabled
}

/// The notice to show now, if any: newer, not skipped, at most once a day per version.
pub fn notice_for(state: &UpdateState, current: &str, at: u64) -> Option<String> {
    if !is_newer(state.latest.as_str(), current) || state.skipped == state.latest {
        return None;
    }
    if state.noticed_version == state.latest && at < state.noticed_at + DAY {
        return None;
    }
    Some(format!(
        "clackium {} available (you have {}) · run: clackium update\n\x1b[2mturn on automatic updates: clackium update --auto on · skip: clackium update --skip\x1b[0m",
        state.latest, current
    ))
}

fn start_auto_update() {
    let Ok(exe) = current_exe() else { return; };
    let log = format!("{}/update.log", cache_dir());
    let size = match std::fs::metadata(log.as_str()) { Ok(m) => m.len(), Err(_) => 0 };
    if size > LOG_LIMIT {
        let _ = std::fs::remove_file(log.as_str());
    }
    let opened = std::fs::OpenOptions::new().create(true).append(true).open(log.as_str());
    let Ok(out) = opened else { return; };
    let Ok(err) = out.try_clone() else { return; };
    #[cfg(target_os = "windows")]
    {
        let mut cmd = Command::new(exe.as_str());
        cmd.arg("update").arg("--cached").stdin(Stdio::null()).stdout(Stdio::from(out)).stderr(Stdio::from(err));
        if let Err(e) = cmd.spawn() {
            eprintln!("clackium: cannot start the background update: {}", e);
        }
    }
    #[cfg(not(target_os = "windows"))]
    {
        let mut cmd = Command::new("nice");
        cmd.arg(exe.as_str()).arg("update").arg("--cached").stdin(Stdio::null()).stdout(Stdio::from(out)).stderr(Stdio::from(err)).process_group(0);
        if let Err(e) = cmd.spawn() {
            eprintln!("clackium: cannot start the background update: {}", e);
        }
    }
}

fn drop_old_rollback() {
    let Ok(exe) = current_exe() else { return; };
    let previous = format!("{}.previous", exe);
    let Ok(meta) = std::fs::metadata(previous.as_str()) else { return; };
    let Ok(modified) = meta.modified() else { return; };
    let Ok(age) = modified.elapsed() else { return; };
    if age.as_secs() > ROLLBACK_DAYS * DAY {
        let _ = std::fs::remove_file(previous.as_str());
    }
}

/// Called after a command finishes. Silent unless a person is at the terminal.
pub fn maybe_print_notice() {
    let config = load_config(config_path().as_str());
    let tty = std::io::stdout().is_terminal() && std::io::stderr().is_terminal();
    let ci = std::env::var("CI").unwrap_or(String::new());
    let opt_out = std::env::var("CLACKIUM_NO_UPDATE_CHECK").unwrap_or(String::new());
    if !notices_allowed(tty, ci.as_str(), opt_out.as_str(), config.check_disabled) {
        return;
    }
    drop_old_rollback();
    if repository().is_err() {
        return;
    }
    let mut state = load_state(state_path().as_str());
    if now() >= state.checked_at + DAY {
        state = check_now(3);
        if config.auto && is_newer(state.latest.as_str(), VERSION) && state.skipped != state.latest {
            start_auto_update();
            return;
        }
    }
    if let Some(text) = notice_for(&state, VERSION, now()) {
        eprintln!("{}", text);
        state.noticed_at = now();
        state.noticed_version = state.latest.clone();
        save_state(state_path().as_str(), &state);
    }
}

fn scratch() -> String {
    let dir = format!("{}/clackium-update-test-{}", std::env::temp_dir().display(), crate::mcp::random_id());
    std::fs::create_dir_all(dir.as_str()).unwrap();
    dir
}

#[test]
fn version_comparison() {
    assert!(is_newer("0.2.0", "0.1.9"));
    assert!(is_newer("v1.0.0", "0.9.9"));
    assert!(!is_newer("0.1.1", "0.1.1"));
    assert!(!is_newer("0.0.9", "0.1.1"));
    assert!(!is_newer("1.0.0-rc.1", "0.1.1"));
    assert!(!is_newer("garbage", "0.1.1"));
}

#[test]
fn asset_names_match_release_builds() {
    assert_eq!(asset_name("0.2.0", "macos", "aarch64"), "clackium-headless-0.2.0-macos-arm64.tar.gz".to_string());
    assert_eq!(asset_name("0.2.0", "linux", "x86_64"), "clackium-headless-0.2.0-linux-x64.tar.gz".to_string());
}

#[test]
fn manifest_and_release_parsing() {
    assert_eq!(repo_from_manifest("repository = \"https://github.com/o/r.git\"\n"), Some("o/r".to_string()));
    assert!(repo_from_manifest("name = \"x\"\n").is_none());
    assert!(parse_release("{\"tag_name\":\"v0.2.0\",\"prerelease\":true}").is_err());
    let (v, _) = parse_release("{\"tag_name\":\"v0.2.0\",\"body\":\"n\"}").unwrap();
    assert_eq!(v, "0.2.0".to_string());
}

#[test]
fn notice_rules_and_silence() {
    let mut s = UpdateState::default();
    s.latest = "9.0.0".to_string();
    assert!(notice_for(&s, "0.1.1", 100).is_some());
    s.noticed_version = "9.0.0".to_string();
    s.noticed_at = 100;
    assert!(notice_for(&s, "0.1.1", 101).is_none());
    assert!(notice_for(&s, "0.1.1", 100 + DAY).is_some());
    s.skipped = "9.0.0".to_string();
    assert!(notice_for(&s, "0.1.1", 100 + DAY).is_none());
    assert!(notices_allowed(true, "", "", false));
    assert!(!notices_allowed(false, "", "", false));
    assert!(!notices_allowed(true, "1", "", false));
    assert!(!notices_allowed(true, "", "1", false));
}

#[test]
fn state_and_auto_setting_persist() {
    let dir: String = scratch();
    let path = format!("{}/config.json", dir);
    let mut c = UpdateConfig::default();
    assert!(!c.auto);
    c.auto = true;
    save_config(path.as_str(), &c).unwrap();
    assert!(load_config(path.as_str()).auto);
    let mut s = UpdateState::default();
    s.error = "offline".to_string();
    save_state(path.as_str(), &s);
    assert_eq!(load_state(path.as_str()).error, "offline".to_string());
    std::fs::remove_dir_all(std::path::Path::new(dir.as_str())).unwrap();
}

#[test]
fn bad_checksum_refuses_and_rollback_restores() {
    let dir: String = scratch();
    let target = format!("{}/bin", dir);
    let new = format!("{}/download", dir);
    std::fs::write(target.as_str(), "old").unwrap();
    std::fs::write(new.as_str(), "new").unwrap();
    let wrong = format!("{}  asset\n", std::crypto::sha256::str("other"));
    assert!(verify_download(new.as_str(), wrong.as_str(), "asset").is_err());
    assert_eq!(std::fs::read_to_string(target.as_str()).unwrap(), "old".to_string());
    let right = format!("{}  asset\n", std::crypto::sha256::str("new"));
    verify_download(new.as_str(), right.as_str(), "asset").unwrap();
    swap_in(new.as_str(), target.as_str()).unwrap();
    assert_eq!(std::fs::read_to_string(target.as_str()).unwrap(), "new".to_string());
    rollback_file(target.as_str()).unwrap();
    assert_eq!(std::fs::read_to_string(target.as_str()).unwrap(), "old".to_string());
    assert!(rollback_file(target.as_str()).is_err());
    std::fs::remove_dir_all(std::path::Path::new(dir.as_str())).unwrap();
}

#[test]
fn symlinked_app_binary_is_seen_as_the_app() {
    if std::env::consts::OS == "windows" { return; }
    let dir: String = scratch();
    let inner = format!("{}/X.app/Contents/MacOS", dir);
    std::fs::create_dir_all(inner.as_str()).unwrap();
    let real = format!("{}/x", inner);
    std::fs::write(real.as_str(), "bin").unwrap();
    let link = format!("{}/x", dir);
    let status = std::process::Command::new("ln").arg("-s").arg(real.as_str()).arg(link.as_str()).status().unwrap();
    assert!(status.success());
    assert!(is_app_bundle(link.as_str()));
    std::fs::remove_dir_all(std::path::Path::new(dir.as_str())).unwrap();
}

#[test]
fn todays_check_is_reused() {
    let mut s = UpdateState::default();
    s.latest = "9.0.0".to_string();
    s.checked_at = 1000;
    assert!(fresh_check(&s, 1001));
    assert!(!fresh_check(&s, 1000 + DAY));
    s.error = "offline".to_string();
    assert!(!fresh_check(&s, 1001));
}

#[test]
fn unsigned_or_adhoc_binary_is_rejected_on_macos() {
    if std::env::consts::OS != "macos" {
        return;
    }
    let dir = format!("{}/clackium-sig-test-{}", std::env::temp_dir().display(), crate::mcp::random_id());
    std::fs::create_dir_all(dir.as_str()).unwrap();
    let fake = format!("{}/fake-bin", dir);
    std::fs::write(fake.as_str(), "#!/bin/sh\necho hi\n").unwrap();
    assert!(verify_binary_signature(fake.as_str()).is_err());
    std::fs::remove_dir_all(std::path::Path::new(dir.as_str())).unwrap();
    let installed = "/Applications/Clackium.app/Contents/MacOS/clackium";
    if std::path::Path::new(installed).exists() {
        assert!(verify_binary_signature(installed).is_ok());
    }
}
