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
