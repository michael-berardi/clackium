// Multi-mode HTTP server and persistent CLI session daemon.
// Sockets are served on worker threads; every render call runs on the main thread.

use std::io::{Read, Write, BufRead};
use std::net::{TcpListener, TcpStream, Shutdown};
use std::os::unix::net::{UnixListener, UnixStream};
#[cfg(not(target_os = "windows"))]
use std::os::unix::fs::PermissionsExt;
use std::sync::mpsc::{channel, Sender};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

const MAX_HEADER: usize = 65536;
const MAX_BODY: usize = 8388608;
const MAX_CONNECTIONS: usize = 64;
const SESSION_IDLE_SECS: u64 = 1800;

#[derive(Clone)]
pub struct ServerConfig {
    pub host: String,
    pub port: u16,
    pub cdp: bool,
    pub webdriver: bool,
    pub token: String,
    pub cookie_jar_path: String,
}

#[derive(Clone)]
pub struct HttpRequest {
    pub method: String,
    pub path: String,
    pub query: String,
    pub headers: Vec<(String, String)>,
    pub body: String,
}

#[derive(Clone)]
pub struct HttpReply {
    pub status: i64,
    pub content_type: String,
    pub body: String,
}

impl HttpRequest {
    pub fn header(&self, name: &str) -> String {
        for (k, v) in &self.headers {
            if k.as_str() == name {
                return v.clone();
            }
        }
        String::new()
    }
}

/// Work sent from a connection thread to the main thread.
pub struct Job {
    pub kind: u8,
    pub conn: usize,
    pub req: HttpRequest,
    pub message: String,
    pub reply: Sender<Answer>,
}

pub struct Answer {
    pub http: HttpReply,
    pub frames: Vec<String>,
}

const JOB_HTTP: u8 = 0;
const JOB_CDP: u8 = 1;
const JOB_CDP_CLOSED: u8 = 2;

pub fn json_reply(status: i64, v: &serde_json::Value) -> HttpReply {
    HttpReply { status: status, content_type: "application/json; charset=utf-8".to_string(), body: v.to_string() }
}

pub fn error_reply(status: i64, message: &str) -> HttpReply {
    json_reply(status, &serde_json::json!({ "ok": false, "error": message }))
}

pub fn parse_request_head(head: &str) -> Result<HttpRequest, String> {
    let mut lines = head.split("\r\n");
    let first = match lines.next() { Some(l) => l.to_string(), None => String::new() };
    let parts: Vec<String> = first.split(' ').map(|s| s.to_string()).collect();
    if parts.len() != 3 || !parts[2].starts_with("HTTP/1.") {
        return Err("bad request line".to_string());
    }
    let target = parts[1].clone();
    let (path, query) = match target.split_once('?') {
        Some((p, q)) => (p.to_string(), q.to_string()),
        None => (target.clone(), String::new()),
    };
    let mut headers: Vec<(String, String)> = Vec::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.push((k.trim().to_lowercase(), v.trim().to_string()));
        }
    }
    Ok(HttpRequest { method: parts[0].clone(), path: path, query: query, headers: headers, body: String::new() })
}

fn read_request(stream: &mut TcpStream) -> Result<HttpRequest, String> {
    // Read one byte at a time so no bytes of a following WebSocket frame are consumed.
    let mut head: Vec<u8> = Vec::new();
    let mut one: Vec<u8> = vec![0u8; 1];
    let started = std::time::Instant::now();
    loop {
        if started.elapsed().as_secs() >= 15 {
            return Err("header read timeout".to_string());
        }
        match stream.read(&mut one) {
            Ok(1) => head.push(one[0]),
            _ => return Err("connection closed".to_string()),
        }
        let n = head.len();
        if n >= 4 && head[n - 4] == b'\r' && head[n - 3] == b'\n' && head[n - 2] == b'\r' && head[n - 1] == b'\n' {
            break;
        }
        if n > MAX_HEADER {
            return Err("headers too large".to_string());
        }
    }
    let mut req = parse_request_head(String::from_utf8_lossy(&head).to_string().as_str())?;
    let length: usize = req.header("content-length").parse::<usize>().unwrap_or(0);
    if length > MAX_BODY {
        return Err("body too large".to_string());
    }
    if length > 0 {
        let mut body: Vec<u8> = vec![0u8; length];
        if stream.read_exact(&mut body).is_err() {
            return Err("short body".to_string());
        }
        req.body = String::from_utf8_lossy(&body).to_string();
    }
    Ok(req)
}

fn status_text(status: i64) -> &str {
    match status {
        200 => "OK",
        202 => "Accepted",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        500 => "Internal Server Error",
        503 => "Service Unavailable",
        _ => "Status",
    }
}

fn write_reply(stream: &mut TcpStream, r: &HttpReply) {
    let head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n",
        r.status, status_text(r.status), r.content_type, r.body.len()
    );
    if stream.write_all(head.as_bytes()).is_ok() {
        let _ = stream.write_all(r.body.as_bytes());
    }
}

pub fn is_loopback_host(host: &str) -> bool {
    let h = host.to_lowercase();
    let name = if h.starts_with("[") {
        match h.split_once(']') { Some((a, _)) => format!("{}]", a), None => h.clone() }
    } else if h == "::1" {
        h.clone()
    } else {
        match h.split_once(':') { Some((a, _)) => a.to_string(), None => h.clone() }
    };
    name == "127.0.0.1" || name == "localhost" || name == "[::1]" || name == "::1"
}

fn same_secret(a: &str, b: &str) -> bool {
    // Comparing digests avoids leaking the position of the first differing byte.
    std::crypto::sha256::str(a) == std::crypto::sha256::str(b)
}

/// Refuses web pages (Origin), DNS rebinding (Host) and, when a token is set, callers without it.
pub fn authorize(cfg: &ServerConfig, req: &HttpRequest) -> Result<(), HttpReply> {
    let origin = req.header("origin");
    if !origin.is_empty() {
        let is_devtools_cdp = cfg.cdp
            && req.path.starts_with("/devtools/")
            && origin.to_lowercase() == "devtools://devtools";
        if !is_devtools_cdp {
            let rest = match origin.split_once("://") { Some((_, r)) => r.to_string(), None => String::new() };
            // Another port on this machine is another origin.
            if !is_loopback_host(rest.as_str()) || rest.to_lowercase() != req.header("host").to_lowercase() {
                return Err(error_reply(403, "cross-origin requests are refused"));
            }
        }
    }
    if cfg.token.is_empty() {
        if !is_loopback_host(req.header("host").as_str()) {
            return Err(error_reply(403, "host header must be a loopback address"));
        }
        return Ok(());
    }
    let mut given = req.header("authorization");
    if given.starts_with("Bearer ") {
        given = given[7..].to_string();
    } else {
        given = String::new();
        for pair in req.query.split('&') {
            if let Some((k, v)) = pair.split_once('=') {
                if k == "token" {
                    given = v.to_string();
                }
            }
        }
    }
    if same_secret(given.as_str(), cfg.token.as_str()) {
        Ok(())
    } else {
        Err(error_reply(401, "missing or wrong token"))
    }
}

fn ask(tx: &Sender<Job>, kind: u8, conn: usize, req: HttpRequest, message: String) -> Option<Answer> {
    let (rtx, rrx) = channel::<Answer>();
    if tx.send(Job { kind: kind, conn: conn, req: req, message: message, reply: rtx }).is_err() {
        return None;
    }
    rrx.recv().ok()
}

fn serve_socket(mut stream: TcpStream, conn: usize, req: HttpRequest, tx: Sender<Job>) {
    let key = req.header("sec-websocket-key");
    let accept = crate::ws::compute_accept_key(key.as_str());
    let head = format!(
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {}\r\n\r\n",
        accept
    );
    if stream.write_all(head.as_bytes()).is_err() {
        return;
    }
    let _ = stream.set_read_timeout(None);
    let mut pending: Vec<u8> = Vec::new();
    loop {
        let Ok(frame) = crate::ws::read_frame(&mut stream) else { break; };
        if frame.opcode == 8 {
            let _ = crate::ws::write_close(&mut stream, false);
            break;
        }
        if frame.opcode == 9 {
            let _ = crate::ws::write_pong(&mut stream, &frame.payload, false);
            continue;
        }
        if frame.opcode > 2 {
            continue;
        }
        if pending.len() + frame.payload.len() > MAX_BODY {
            break;
        }
        for byte in &frame.payload {
            pending.push(*byte);
        }
        if !frame.fin {
            continue;
        }
        let text = String::from_utf8_lossy(&pending).to_string();
        pending = Vec::new();
        let Some(answer) = ask(&tx, JOB_CDP, conn, req.clone(), text) else { break; };
        let mut failed = false;
        for out in &answer.frames {
            if crate::ws::write_text(&mut stream, out.as_str(), false).is_err() {
                failed = true;
                break;
            }
        }
        if failed {
            break;
        }
    }
    let _ = ask(&tx, JOB_CDP_CLOSED, conn, req, String::new());
}

fn serve_connection(mut stream: TcpStream, conn: usize, cfg: ServerConfig, tx: Sender<Job>) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(30)));
    let req = match read_request(&mut stream) {
        Ok(r) => r,
        Err(e) => {
            write_reply(&mut stream, &error_reply(400, e.as_str()));
            return;
        }
    };
    if let Err(reply) = authorize(&cfg, &req) {
        write_reply(&mut stream, &reply);
        return;
    }
    let upgrade = req.header("upgrade").to_lowercase() == "websocket";
    if upgrade {
        if cfg.cdp && req.path.starts_with("/devtools/") {
            serve_socket(stream, conn, req, tx);
        } else {
            write_reply(&mut stream, &error_reply(404, "no WebSocket endpoint here"));
        }
        return;
    }
    match ask(&tx, JOB_HTTP, conn, req, String::new()) {
        Some(answer) => write_reply(&mut stream, &answer.http),
        None => write_reply(&mut stream, &error_reply(503, "server is shutting down")),
    }
    let _ = stream.shutdown(Shutdown::Write);
}

pub struct Engine {
    pub browser: crate::mcp::Browser,
    pub cdp: crate::cdp::CdpState,
    pub webdriver: crate::webdriver::DriverState,
    pub requests: u64,
    pub errors: u64,
}

pub fn new_engine(cfg: &ServerConfig) -> Engine {
    let address = format!("{}:{}", cfg.host, cfg.port);
    Engine {
        browser: crate::mcp::new_browser(cfg.cookie_jar_path.as_str()),
        cdp: crate::cdp::new_state(address.as_str(), cfg.cookie_jar_path.as_str()),
        webdriver: crate::webdriver::new_state(cfg.cookie_jar_path.as_str()),
        requests: 0,
        errors: 0,
    }
}

fn tool_reply(e: &mut Engine, name: &str, body: &str) -> HttpReply {
    let text = if body.trim().is_empty() { "{}" } else { body };
    let parsed: Result<serde_json::Value, serde_json::Error> = serde_json::from_str(text);
    let Ok(args) = parsed else { return error_reply(400, "body is not valid JSON"); };
    match crate::mcp::call_tool(&mut e.browser, name, &args) {
        Ok(out) => json_reply(200, &output_json(&out)),
        Err(why) => error_reply(400, why.as_str()),
    }
}

pub fn output_json(out: &crate::mcp::ToolOutput) -> serde_json::Value {
    let mut v = serde_json::json!({ "ok": true, "result": out.text.clone() });
    if !out.data_b64.is_empty() {
        v["data"] = serde_json::json!(out.data_b64.clone());
        v["mime"] = serde_json::json!(out.mime.clone());
    }
    v
}

pub fn route(e: &mut Engine, cfg: &ServerConfig, req: &HttpRequest) -> HttpReply {
    e.requests += 1;
    let path = req.path.as_str();
    if path == "/health" {
        return json_reply(200, &serde_json::json!({ "ok": true, "version": crate::update::VERSION, "render": crate::render::is_available() }));
    }
    if path == "/metrics" {
        let body = format!(
            "# TYPE clackium_requests_total counter\nclackium_requests_total {}\n# TYPE clackium_errors_total counter\nclackium_errors_total {}\n",
            e.requests, e.errors
        );
        return HttpReply { status: 200, content_type: "text/plain; version=0.0.4".to_string(), body: body };
    }
    if path == "/mcp" {
        if req.method != "POST" {
            return error_reply(405, "use POST");
        }
        return match crate::mcp::handle_message(&mut e.browser, req.body.as_str()) {
            Some(body) => HttpReply { status: 200, content_type: "application/json".to_string(), body: body },
            None => HttpReply { status: 202, content_type: "application/json".to_string(), body: String::new() },
        };
    }
    if path == "/v1/tools" && req.method == "GET" {
        return json_reply(200, &serde_json::json!({ "ok": true, "tools": crate::mcp::tools_json() }));
    }
    if path.starts_with("/v1/") {
        if req.method != "POST" {
            return error_reply(405, "use POST with a JSON body");
        }
        return tool_reply(e, &path[4..], req.body.as_str());
    }
    if cfg.cdp && path.starts_with("/json") {
        return crate::cdp::handle_http(&mut e.cdp, req);
    }
    if cfg.webdriver && (path == "/status" || path == "/session" || path.starts_with("/session/")) {
        return crate::webdriver::handle(&mut e.webdriver, req);
    }
    error_reply(404, "not found")
}

pub fn run_server(cfg: &ServerConfig) -> i32 {
    if cfg.token.is_empty() && !is_loopback_host(cfg.host.as_str()) {
        eprintln!("clackium: a token is required to listen on {}", cfg.host);
        return 2;
    }
    let address = format!("{}:{}", cfg.host, cfg.port);
    let listener = match TcpListener::bind(address.as_str()) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("clackium: cannot listen on {}: {}", address, e);
            return 1;
        }
    };
    eprintln!("clackium: listening on http://{}", address);
    let (tx, rx) = channel::<Job>();
    let active = Arc::new(AtomicUsize::new(0));
    let accept_cfg = cfg.clone();
    let _acceptor = std::thread::spawn(move || {
        let mut next: usize = 1;
        for item in listener.incoming() {
            let Ok(mut stream) = item else { continue; };
            if active.load(Ordering::SeqCst) >= MAX_CONNECTIONS {
                write_reply(&mut stream, &error_reply(503, "too many connections"));
                continue;
            }
            active.fetch_add(1, Ordering::SeqCst);
            let conn = next;
            next += 1;
            let c = accept_cfg.clone();
            let t = tx.clone();
            let counter = active.clone();
            let _worker = std::thread::spawn(move || {
                serve_connection(stream, conn, c, t);
                counter.fetch_sub(1, Ordering::SeqCst);
            });
        }
    });
    let mut engine = new_engine(cfg);
    loop {
        let Ok(job) = rx.recv() else { break; };
        let mut answer = Answer { http: error_reply(404, "not found"), frames: Vec::new() };
        if job.kind == JOB_HTTP {
            answer.http = route(&mut engine, cfg, &job.req);
            if answer.http.status >= 400 {
                engine.errors += 1;
            }
        } else if job.kind == JOB_CDP {
            answer.frames = crate::cdp::handle_message(&mut engine.cdp, job.conn, job.req.path.as_str(), job.message.as_str());
        } else if job.kind == JOB_CDP_CLOSED {
            crate::cdp::connection_closed(&mut engine.cdp, job.conn);
        }
        let _ = job.reply.send(answer);
    }
    0
}

pub fn valid_session_name(name: &str) -> bool {
    if name.is_empty() || name.len() > 32 {
        return false;
    }
    for c in name.chars() {
        if !(c.is_ascii_alphanumeric() || c == '-' || c == '_') {
            return false;
        }
    }
    true
}

fn session_dir() -> String {
    let base = std::env::var("CLACKIUM_SESSION_DIR").unwrap_or(String::new());
    if !base.is_empty() {
        return base;
    }
    if std::env::consts::OS == "windows" {
        if let Ok(la) = std::env::var("LOCALAPPDATA") {
            if !la.is_empty() { return format!("{}\\Clackium\\sessions", la); }
        }
    }
    let home = std::env::var("HOME").ok().filter(|v| !v.is_empty())
        .or_else(|| std::env::var("USERPROFILE").ok().filter(|v| !v.is_empty()))
        .unwrap_or_else(|| ".".to_string());
    format!("{}/.local/state/clackium/sessions", home)
}

fn socket_path(name: &str) -> Result<String, String> {
    if !valid_session_name(name) {
        return Err("session names use 1-32 letters, digits, '-' or '_'".to_string());
    }
    Ok(format!("{}/{}.sock", session_dir(), name))
}

fn private_dir(dir: &str) -> Result<(), String> {
    if let Err(e) = std::fs::create_dir_all(dir) {
        return Err(format!("cannot create {}: {}", dir, e));
    }
    #[cfg(not(target_os = "windows"))]
    if let Err(e) = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700)) {
        return Err(format!("cannot restrict {}: {}", dir, e));
    }
    Ok(())
}

/// Handles one session request line. The bool asks the daemon to stop.
pub fn session_line(b: &mut crate::mcp::Browser, line: &str) -> (String, bool) {
    let parsed: Result<serde_json::Value, serde_json::Error> = serde_json::from_str(line);
    let Ok(msg) = parsed else {
        return (serde_json::json!({ "ok": false, "error": "request is not valid JSON" }).to_string(), false);
    };
    // Requests are either {"tool":..,"args":{..}} or flat {"op":..,<args>}.
    let tool = match msg["tool"].as_str() { Some(t) => t.to_string(), None => msg["op"].as_str().unwrap_or("").to_string() };
    let args = if msg["args"].is_object() { msg["args"].clone() } else { msg.clone() };
    if tool == "stop" {
        return (serde_json::json!({ "ok": true, "result": "stopped" }).to_string(), true);
    }
    if tool == "ping" {
        return (serde_json::json!({ "ok": true, "result": "pong" }).to_string(), false);
    }
    match crate::mcp::call_tool(b, tool.as_str(), &args) {
        Ok(out) => (output_json(&out).to_string(), false),
        Err(e) => (serde_json::json!({ "ok": false, "error": e }).to_string(), false),
    }
}

pub fn run_session_daemon(session_name: &str, cookie_jar_path: &str) -> i32 {
    let path = match socket_path(session_name) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("clackium: {}", e);
            return 2;
        }
    };
    if let Err(e) = private_dir(session_dir().as_str()) {
        eprintln!("clackium: {}", e);
        return 1;
    }
    if UnixStream::connect(path.as_str()).is_ok() {
        eprintln!("clackium: session '{}' is already running", session_name);
        return 1;
    }
    let _ = std::fs::remove_file(path.as_str());
    let listener = match UnixListener::bind(path.as_str()) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("clackium: cannot bind {}: {}", path, e);
            return 1;
        }
    };
    #[cfg(not(target_os = "windows"))]
    if std::fs::set_permissions(path.as_str(), std::fs::Permissions::from_mode(0o600)).is_err() {
        eprintln!("clackium: cannot secure the session socket");
        let _ = std::fs::remove_file(path.as_str());
        return 1;
    }
    if listener.set_nonblocking(true).is_err() {
        eprintln!("clackium: cannot secure the session socket");
        let _ = std::fs::remove_file(path.as_str());
        return 1;
    }
    let mut browser = crate::mcp::new_browser(cookie_jar_path);
    let mut last = Instant::now();
    loop {
        match listener.accept() {
            Ok((mut stream, _)) => {
                let _ = stream.set_nonblocking(false);
                let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
                let line = read_line(&mut stream);
                if line.is_empty() {
                    continue;
                }
                let (reply, stop) = session_line(&mut browser, line.as_str());
                let _ = stream.write_all(format!("{}\n", reply).as_bytes());
                last = Instant::now();
                if stop {
                    break;
                }
            }
            Err(_) => {
                if last.elapsed().as_secs() >= SESSION_IDLE_SECS {
                    break;
                }
                crate::render::session_idle(20);
            }
        }
    }
    browser.close();
    let _ = std::fs::remove_file(path.as_str());
    0
}

fn read_line(stream: &mut UnixStream) -> String {
    let mut reader = std::io::BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    if reader.read_line(&mut line).is_err() || line.len() > MAX_BODY {
        return String::new();
    }
    line.trim().to_string()
}

pub fn send_session_cmd(session_name: &str, cmd_json: &str) -> Result<String, String> {
    let path = socket_path(session_name)?;
    let mut stream = match UnixStream::connect(path.as_str()) {
        Ok(s) => s,
        Err(e) => return Err(format!("session '{}' is not running: {}", session_name, e)),
    };
    let _ = stream.set_read_timeout(Some(Duration::from_secs(120)));
    let line = cmd_json.replace("\n", " ");
    if stream.write_all(format!("{}\n", line).as_bytes()).is_err() {
        return Err("cannot write to the session".to_string());
    }
    let mut reply = String::new();
    if stream.read_to_string(&mut reply).is_err() || reply.is_empty() {
        return Err("no reply from the session".to_string());
    }
    Ok(reply.trim().to_string())
}

fn test_config(token: &str) -> ServerConfig {
    ServerConfig { host: "127.0.0.1".to_string(), port: 9222, cdp: true, webdriver: true, token: token.to_string(), cookie_jar_path: "/nonexistent/clackium-test-jar.json".to_string() }
}

#[test]
fn request_head_is_parsed() {
    let r = parse_request_head("POST /v1/navigate?token=a HTTP/1.1\r\nHost: localhost:9\r\n\r\n").unwrap();
    assert_eq!(r.path.as_str(), "/v1/navigate");
    assert_eq!(r.query.as_str(), "token=a");
    assert_eq!(r.header("host").as_str(), "localhost:9");
    assert!(parse_request_head("junk\r\n\r\n").is_err());
}

#[test]
fn rebinding_and_cross_origin_are_refused() {
    let open = test_config("");
    let bad_host = parse_request_head("GET /health HTTP/1.1\r\nHost: evil.example\r\n\r\n").unwrap();
    assert!(authorize(&open, &bad_host).is_err());
    let bad_origin = parse_request_head("GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: https://evil.example\r\n\r\n").unwrap();
    assert!(authorize(&open, &bad_origin).is_err());
    let good = parse_request_head("GET /health HTTP/1.1\r\nHost: [::1]:9222\r\n\r\n").unwrap();
    assert!(authorize(&open, &good).is_ok());
}

#[test]
fn token_is_required_when_set() {
    let cfg = test_config("s3cret");
    let without = parse_request_head("GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n").unwrap();
    assert!(authorize(&cfg, &without).is_err());
    let with = parse_request_head("GET /health HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer s3cret\r\n\r\n").unwrap();
    assert!(authorize(&cfg, &with).is_ok());
}

#[test]
fn session_names_and_control_lines() {
    assert!(valid_session_name("qa-1"));
    assert!(!valid_session_name("../x"));
    let mut b = crate::mcp::new_browser("/nonexistent/clackium-test-jar.json");
    let (reply, stop) = session_line(&mut b, "{\"tool\":\"stop\"}");
    assert!(stop && reply.contains("stopped"));
    let (pong, stop2) = session_line(&mut b, "{\"op\":\"ping\"}");
    assert!(!stop2 && pong.contains("pong"));
}

#[test]
fn origin_must_match_host_including_port() {
    let open = test_config("");
    let other = parse_request_head("GET /health HTTP/1.1\r\nHost: localhost:9222\r\nOrigin: http://localhost:3000\r\n\r\n").unwrap();
    assert!(authorize(&open, &other).is_err());
    let same = parse_request_head("GET /health HTTP/1.1\r\nHost: localhost:9222\r\nOrigin: http://localhost:9222\r\n\r\n").unwrap();
    assert!(authorize(&open, &same).is_ok());
}


#[test]
fn devtools_origin_allowed_only_on_cdp_devtools_path() {
    let mut cfg = test_config("");
    cfg.cdp = true;
    let ok_req = HttpRequest {
        method: "GET".to_string(),
        path: "/devtools/page/T1".to_string(),
        query: String::new(),
        headers: vec![
            ("host".to_string(), "127.0.0.1:9222".to_string()),
            ("origin".to_string(), "devtools://devtools".to_string()),
        ],
        body: String::new(),
    };
    assert!(authorize(&cfg, &ok_req).is_ok());

    let bad_path = HttpRequest { path: "/v1/eval".to_string(), ..ok_req.clone() };
    assert!(authorize(&cfg, &bad_path).is_err());

    let bad_origin = HttpRequest {
        headers: vec![
            ("host".to_string(), "127.0.0.1:9222".to_string()),
            ("origin".to_string(), "https://evil.example".to_string()),
        ],
        ..ok_req
    };
    assert!(authorize(&cfg, &bad_origin).is_err());
}
