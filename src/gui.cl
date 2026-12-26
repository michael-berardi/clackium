//! Desktop browser launcher & Bezel mirror entry points.
//! The desktop browser UI runs on Bezel (desktop/bezel.toml -> Clackium.app/Contents/MacOS/clackium-desktop).

fn data_dir_from(explicit: &str, home: &str) -> String {
    if !explicit.is_empty() {
        explicit.to_string()
    } else if home.is_empty() {
        String::new()
    } else {
        format!("{}/.local/share/clackium", home)
    }
}

fn env_or_empty(name: &str) -> String {
    std::env::var(name).unwrap_or_default()
}

fn check_mirror_args(out_png: &str, width: i64, height: i64) -> Result<(), String> {
    if out_png.is_empty() {
        return Err("mirror screenshot: output path is empty".to_string());
    }
    if width < 640 || height < 420 || width > 4096 || height > 4096 {
        return Err(format!("mirror screenshot: size {}x{} is outside 640x420..4096x4096", width, height));
    }
    Ok(())
}

pub fn find_bezel_desktop_binary() -> Option<String> {
    if let Some(exe) = std::env::args().next() {
        if let Some(idx) = exe.rfind('/') {
            let sib = format!("{}/clackium-desktop", &exe[..idx]);
            if std::fs::metadata(&sib).is_ok() {
                return Some(sib);
            }
        }
    }
    let installed = "/Applications/Clackium.app/Contents/MacOS/clackium-desktop".to_string();
    if std::fs::metadata(&installed).is_ok() {
        return Some(installed);
    }
    let local_out = ".clack-out/clackium-desktop".to_string();
    if std::fs::metadata(&local_out).is_ok() {
        return Some(local_out);
    }
    None
}

/// Launches the Bezel-powered desktop browser (Clackium.app).
pub fn run_desktop_browser(initial_url: &str, _cookie_jar_path: &str) -> i32 {
    let dir = data_dir_from(&env_or_empty("CLACKIUM_DATA_DIR"), &env_or_empty("HOME"));
    if let Some(bin) = find_bezel_desktop_binary() {
        let mut cmd = std::process::Command::new(&bin);
        if !dir.is_empty() {
            cmd.env("CLACKIUM_DATA_DIR", &dir);
        }
        if !initial_url.is_empty() {
            cmd.arg(initial_url);
        }
        match cmd.status() {
            Ok(st) => st.code().unwrap_or(0),
            Err(e) => {
                eprintln!("error: failed to launch Bezel desktop browser ({}): {}", bin, e);
                1
            }
        }
    } else {
        eprintln!("error: Clackium Bezel desktop binary not found. Install Clackium.app or run ./scripts/bundle_macos_app.sh.");
        1
    }
}

/// Captures the Bezel desktop UI offscreen via Bezel's built-in disposable `--mirror` mode.
pub fn mirror_screenshot(_url: &str, out_png: &str, width: i64, height: i64) -> Result<(), String> {
    check_mirror_args(out_png, width, height)?;
    let bin = find_bezel_desktop_binary()
        .ok_or_else(|| "mirror screenshot: Bezel desktop binary not found".to_string())?;
    let w_str = format!("{}", width);
    let h_str = format!("{}", height);
    let status = std::process::Command::new(&bin)
        .args(["--mirror", "--width", &w_str, "--height", &h_str, "--screenshot", out_png])
        .status()
        .map_err(|e| format!("mirror screenshot: {}", e))?;
    if status.success() {
        Ok(())
    } else {
        Err("mirror screenshot: bezel mirror exited non-zero".to_string())
    }
}

#[test]
fn data_dir_prefers_explicit() {
    assert_eq!(data_dir_from("/x", "/h"), "/x".to_string());
    assert_eq!(data_dir_from("", "/h"), "/h/.local/share/clackium".to_string());
    assert_eq!(data_dir_from("", ""), String::new());
}

#[test]
fn mirror_args_are_validated() {
    assert!(check_mirror_args("a.png", 1440, 920).is_ok());
    assert!(check_mirror_args("", 1440, 920).is_err());
    assert!(check_mirror_args("a.png", 100, 920).is_err());
    assert!(check_mirror_args("a.png", 1440, 9000).is_err());
}
