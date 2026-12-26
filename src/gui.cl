//! Desktop browser entry points. Native code lives in platform/*/clackium_gui*.

extern "C" {
    #[axiom]
    fn ck_guiffi_run(initial_url: String, cookie_jar_path: String, data_dir: String) -> i64;
    #[axiom]
    fn ck_guiffi_mirror(url: String, out_png: String, width: i64, height: i64) -> String;
}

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
    match std::env::var(name) {
        Some(v) => v,
        None => String::new(),
    }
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

/// Opens the desktop browser and blocks until it quits. Call from the main thread.
pub fn run_desktop_browser(initial_url: &str, cookie_jar_path: &str) -> i32 {
    let dir = data_dir_from(&env_or_empty("CLACKIUM_DATA_DIR"), &env_or_empty("HOME"));
    let rc = unsafe { ck_guiffi_run(initial_url.to_string(), cookie_jar_path.to_string(), dir) };
    rc as i32
}

/// Captures the whole browser window offscreen as a 2x PNG.
pub fn mirror_screenshot(url: &str, out_png: &str, width: i64, height: i64) -> Result<(), String> {
    check_mirror_args(out_png, width, height)?;
    let err = unsafe { ck_guiffi_mirror(url.to_string(), out_png.to_string(), width, height) };
    if err.is_empty() {
        Ok(())
    } else {
        Err(format!("mirror screenshot: {}", err))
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
