// Typed wrappers over the native headless render engine.

extern "C" {
    #[axiom]
    fn ck_bridge_render_available() -> i64;
    #[axiom]
    fn ck_bridge_render_json(req: String) -> String;
    #[axiom]
    fn ck_bridge_jsc_eval(script: String) -> String;
    #[axiom]
    fn ck_bridge_session_open(opts: String) -> i64;
    #[axiom]
    fn ck_bridge_session_cmd(sid: i64, cmd: String) -> String;
    #[axiom]
    fn ck_bridge_session_close(sid: i64) -> i64;
}

#[cfg(target_os = "macos")]
extern "C" {
    #[axiom]
    fn ck_session_idle(ms: i64);
}

/// Let WebKit deliver display updates between CLI session commands.
pub fn session_idle(ms: i64) {
    if ms <= 0 { return; }
    #[cfg(target_os = "macos")]
    unsafe { ck_session_idle(ms); }
    #[cfg(not(target_os = "macos"))]
    std::thread::sleep(std::time::Duration::from_millis(ms as u64));
}

pub fn is_available() -> bool {
    unsafe { ck_bridge_render_available() == 1 }
}

/// Run one request and return the engine's JSON response unchanged.
pub fn exec_raw_json(req_json: &str) -> String {
    unsafe { ck_bridge_render_json(req_json.to_string()) }
}

fn parse_response(raw: &str) -> Result<serde_json::Value, String> {
    let v: serde_json::Value = match serde_json::from_str(raw) {
        Ok(v) => v,
        Err(e) => return Err(format!("render: unreadable response: {}", e)),
    };
    if v["ok"].as_bool() == Some(true) {
        return Ok(v);
    }
    match v["error"].as_str() {
        Some(msg) => Err(msg.to_string()),
        None => Err("render: failed without a reason".to_string()),
    }
}

fn encode(v: &serde_json::Value) -> Result<String, String> {
    match serde_json::to_string(v) {
        Ok(s) => Ok(s),
        Err(e) => Err(format!("render: unencodable request: {}", e)),
    }
}

/// Evaluate a script without a page; the result is returned as JSON text.
pub fn jsc_eval(script: &str) -> Result<String, String> {
    let raw = unsafe { ck_bridge_jsc_eval(script.to_string()) };
    let v = parse_response(&raw)?;
    encode(&v["result"])
}

pub fn navigate_and_run(req: &serde_json::Value) -> Result<serde_json::Value, String> {
    let body = encode(req)?;
    parse_response(&exec_raw_json(&body))
}

/// Open a warm page that keeps its DOM and cookies between commands.
pub fn session_open(opts: &serde_json::Value) -> Result<i64, String> {
    let body = encode(opts)?;
    let sid = unsafe { ck_bridge_session_open(body) };
    if sid > 0 {
        Ok(sid)
    } else {
        Err("render: could not open a session".to_string())
    }
}

pub fn session_cmd(sid: i64, cmd: &serde_json::Value) -> Result<serde_json::Value, String> {
    let body = encode(cmd)?;
    let raw = unsafe { ck_bridge_session_cmd(sid, body) };
    parse_response(&raw)
}

pub fn session_close(sid: i64) {
    unsafe {
        ck_bridge_session_close(sid);
    }
}

#[test]
fn response_errors_are_reported() {
    assert!(parse_response("{\"ok\":true,\"error\":\"\"}").is_ok());
    match parse_response("{\"ok\":false,\"error\":\"boom\"}") {
        Ok(_) => assert!(false),
        Err(e) => assert_eq!(e, "boom".to_string()),
    }
    assert!(parse_response("not json").is_err());
}

#[test]
fn bare_javascript_evaluates() {
    assert_eq!(jsc_eval("6 * 7").unwrap(), "42".to_string());
    assert_eq!(jsc_eval("({a: [1, 2]})").unwrap(), "{\"a\":[1,2]}".to_string());
    assert_eq!(jsc_eval("undefined").unwrap(), "null".to_string());
    assert!(jsc_eval("throw new Error('nope')").is_err());
}

#[test]
fn unknown_session_is_an_error() {
    let cmd = serde_json::json!({});
    assert!(session_cmd(999999, &cmd).is_err());
}

#[test]
fn offscreen_animation_clock() {
    if !cfg!(target_os = "macos") { return; }
    let html = include_str!("../tests/fixtures/animation-clock.html");
    let page = navigate_and_run(&serde_json::json!({
        "html": html, "wait_ms": 500, "eval": "sample()", "want_audit": true
    })).unwrap();
    assert_eq!(page["eval_result"]["entered"].as_bool(), Some(true));
    assert_eq!(page["eval_result"]["opened"].as_bool(), Some(false));

    let sid = session_open(&serde_json::json!({"html": html})).unwrap();
    let first = session_cmd(sid, &serde_json::json!({
        "actions": [{"op": "click", "target": "button"}], "eval": "sample()"
    })).unwrap();
    session_idle(500);
    let last = session_cmd(sid, &serde_json::json!({"eval": "sample()", "screenshot_base64": true})).unwrap();
    session_close(sid);
    assert!(last["screenshot_base64"].as_str().unwrap().len() > 0);
    let a = &first["eval_result"];
    let b = &last["eval_result"];
    assert_eq!(b["opened"].as_bool(), Some(true));
    assert_eq!(b["transitioned"].as_bool(), Some(true));
    assert!(b["frames"].as_i64().unwrap() > a["frames"].as_i64().unwrap() + 2);
    if b["reduced"].as_bool() == Some(true) {
        assert_eq!(b["time"].as_i64(), Some(-1));
    } else {
        let elapsed = b["now"].as_f64().unwrap() - a["now"].as_f64().unwrap();
        let delta = b["time"].as_f64().unwrap() - a["time"].as_f64().unwrap();
        assert!(delta > elapsed * 0.6 && delta < elapsed * 1.4);
    }
}

#[test]
fn audit_skip_link_i18n() {
    if !is_available() { return; }
    let has_skip_violation = |html: &str| -> bool {
        let page = navigate_and_run(&serde_json::json!({
            "html": html, "want_audit": true
        })).unwrap();
        page["audit"]["violations"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v["rule"].as_str() == Some("skip-link"))
    };

    // Translated Spanish skip link pointing to #main-content
    assert!(!has_skip_violation(
        "<!doctype html><html lang='es'><title>Inicio</title><a href='#main-content'>Saltar al contenido principal</a><main id='main-content'><h1>Hola</h1></main></html>"
    ));
    // Unlisted language (Finnish) pointing directly to <main> landmark
    assert!(!has_skip_violation(
        "<!doctype html><html lang='fi'><title>Etusivu</title><a href='#paa'>Siirry p\u{00e4}\u{00e4}sis\u{00e4}lt\u{00f6}\u{00f6}n</a><main id='paa'><h1>Hei</h1></main></html>"
    ));
    // English skip link pointing to a non-<main> content wrapper
    assert!(!has_skip_violation(
        "<!doctype html><html lang='en'><title>Home</title><a href='#content'>Skip to content</a><div id='content'><h1>Hi</h1></div></html>"
    ));
    // Regular nav section anchor must still trigger skip-link violation
    assert!(has_skip_violation(
        "<!doctype html><html lang='en'><title>Home</title><nav><a href='#pricing'>Pricing</a></nav><main><section id='pricing'><h1>Prices</h1></section></main></html>"
    ));
    // Back-to-top link placed after <main> must still trigger skip-link violation
    assert!(has_skip_violation(
        "<!doctype html><html lang='en'><title>Home</title><main id='main-content'><h1>Hi</h1></main><footer><a href='#main-content'>Back to top</a></footer></html>"
    ));
    // Generic jump/skip links to regular sections (including prefix traps like maintenance) must still trigger skip-link violation
    assert!(has_skip_violation(
        "<!doctype html><html lang='en'><title>Home</title><nav><a href='#pricing'>Jump to pricing</a><a href='#pricing'>Skip to pricing</a><a href='#maintenance'>Jump to maintenance</a></nav><main><section id='pricing'><h1>Prices</h1></section><section id='maintenance'><h2>Status</h2></section></main></html>"
    ));
    // Footer back-to-top link with Spanish/English jump wording must still trigger skip-link violation
    assert!(has_skip_violation(
        "<!doctype html><html lang='es'><title>Inicio</title><header id='inicio'><h1>Inicio</h1></header><main><p>Hola</p></main><footer><a href='#inicio'>Saltar al inicio</a></footer></html>"
    ));
    // Skip link targeting a nonexistent ID must still trigger skip-link violation
    assert!(has_skip_violation(
        "<!doctype html><html lang='en'><title>Home</title><a href='#missing'>Skip to content</a><main><h1>Hi</h1></main></html>"
    ));
}


#[test]
fn public_document_cannot_navigate_to_loopback_unless_allowed() {
    if !is_available() || !cfg!(target_os = "macos") { return; }
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let target = format!("http://127.0.0.1:{}/secret", port);
    let handle = std::thread::spawn(move || {
        use std::io::{Read, Write};
        if let Ok((mut s, _)) = listener.accept() {
            let mut buf = [0u8; 1024];
            let _ = s.read(&mut buf);
            let body = "<!doctype html><title>Secret</title><body>secret-ok</body>";
            let resp = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
            let _ = s.write_all(resp.as_bytes());
        }
    });

    // Public base URL trying to navigate to loopback must be blocked by default.
    let blocked_html = format!("<!doctype html><script>location.href='{}';</script>", target);
    let res = navigate_and_run(&serde_json::json!({
        "url": "https://public.example.test/",
        "html": blocked_html,
        "timeout_ms": 3000
    }));
    assert!(res.is_err(), "expected public->loopback redirect to be blocked");
    let err = res.unwrap_err();
    assert!(err.contains("private network"), "unexpected error: {}", err);

    // Same redirect succeeds when allow_private_network is explicitly enabled.
    let allowed = navigate_and_run(&serde_json::json!({
        "url": "https://public.example.test/",
        "html": format!("<!doctype html><script>location.href='{}';</script>", target),
        "allow_private_network": true,
        "want_html": true,
        "timeout_ms": 3000
    })).unwrap();
    assert!(allowed["html"].as_str().unwrap_or("").contains("secret-ok"));
    let _ = handle.join();
}


#[test]
fn operator_history_back_from_public_to_loopback_succeeds() {
    if !is_available() || !cfg!(target_os = "macos") { return; }
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let local1 = format!("http://127.0.0.1:{}/page1", port);
    let local2 = format!("http://127.0.0.1:{}/page2", port);
    let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let stop_srv = stop.clone();
    let handle = std::thread::spawn(move || {
        use std::io::{Read, Write};
        while !stop_srv.load(std::sync::atomic::Ordering::SeqCst) {
            if let Ok((mut s, _)) = listener.accept() {
                if stop_srv.load(std::sync::atomic::Ordering::SeqCst) { break; }
                std::thread::spawn(move || {
                    let _ = s.set_read_timeout(Some(std::time::Duration::from_secs(2)));
                    let mut buf = [0u8; 1024];
                    let n = s.read(&mut buf).unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let body = if req.contains("/page2") {
                        "<!doctype html><title>P2</title><body>p2</body>"
                    } else {
                        "<!doctype html><title>P1</title><body>p1</body>"
                    };
                    let resp = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
                    let _ = s.write_all(resp.as_bytes());
                });
            }
        }
    });
    let sid = session_open(&serde_json::json!({"width": 800, "height": 600})).unwrap();
    assert_eq!(session_cmd(sid, &serde_json::json!({"url": local1})).unwrap()["ok"].as_bool(), Some(true));
    assert_eq!(session_cmd(sid, &serde_json::json!({"url": local2})).unwrap()["ok"].as_bool(), Some(true));
    // Now enter Public navSpace (like navigating onto a public origin) while backItem is 127.0.0.1/page1.
    assert_eq!(session_cmd(sid, &serde_json::json!({"url": "https://public.example.test/", "html": "<!doctype html><title>Pub</title><body>pub</body>"})).unwrap()["ok"].as_bool(), Some(true));
    // Operator-initiated history back must reset navSpace from the history item and reach 127.0.0.1/page1.
    let r3 = session_cmd(sid, &serde_json::json!({"navigation": "back"})).unwrap();
    assert_eq!(r3["ok"].as_bool(), Some(true), "back failed: {:?}", r3);
    assert!(r3["url"].as_str().unwrap_or("").contains("/page1"), "unexpected back url: {:?}", r3);
    session_close(sid);
    stop.store(true, std::sync::atomic::Ordering::SeqCst);
    let _ = std::net::TcpStream::connect(format!("127.0.0.1:{}", port));
    let _ = handle.join();
}
