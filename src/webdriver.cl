// W3C WebDriver endpoints over render sessions.

const ELEMENT_KEY: &str = "element-6066-11e4-a52e-4f735466cecf";
const MAX_SESSIONS: usize = 8;

pub struct DriverSession {
    pub id: String,
    pub browser: crate::mcp::Browser,
    pub implicit_ms: i64,
    pub page_load_ms: i64,
    pub script_ms: i64,
}

pub struct DriverState {
    pub jar_path: String,
    pub sessions: Vec<DriverSession>,
}

pub fn new_state(jar_path: &str) -> DriverState {
    DriverState { jar_path: jar_path.to_string(), sessions: Vec::new() }
}

pub struct DriverError {
    pub status: i64,
    pub code: String,
    pub message: String,
}

fn fail(status: i64, code: &str, message: &str) -> DriverError {
    DriverError { status: status, code: code.to_string(), message: message.to_string() }
}

fn engine_error(message: String) -> DriverError {
    DriverError { status: 500, code: "unknown error".to_string(), message: message }
}

fn value_reply(v: serde_json::Value) -> crate::server::HttpReply {
    crate::server::json_reply(200, &serde_json::json!({ "value": v }))
}

fn element(id: i64) -> serde_json::Value {
    serde_json::json!({ ELEMENT_KEY: format!("e{}", id) })
}

fn element_number(id: &str) -> Result<i64, DriverError> {
    let n = if id.starts_with("e") { id[1..].parse::<i64>().unwrap_or(0) } else { 0 };
    if n > 0 { Ok(n) } else { Err(fail(404, "no such element", "unknown element id")) }
}

/// Expression listing the matches of a WebDriver locator under `root`.
pub fn locator_script(using: &str, value: &str, root: &str) -> Option<String> {
    let v = crate::cdp::js_string(value);
    match using {
        "css selector" => Some(format!("Array.from({}.querySelectorAll({}))", root, v)),
        "tag name" => Some(format!("Array.from({}.getElementsByTagName({}))", root, v)),
        "link text" => Some(format!("Array.from({}.querySelectorAll('a')).filter(function(a){{return a.innerText.trim()==={}}})", root, v)),
        "partial link text" => Some(format!("Array.from({}.querySelectorAll('a')).filter(function(a){{return a.innerText.indexOf({})>=0}})", root, v)),
        "xpath" => Some(format!("(function(){{var r=document.evaluate({},{},null,7,null),a=[];for(var i=0;i<r.snapshotLength;i++)a.push(r.snapshotItem(i));return a}})()", v, root)),
        _ => None,
    }
}

fn find(s: &mut DriverSession, body: &serde_json::Value, root: &str, all: bool) -> Result<serde_json::Value, DriverError> {
    let using = body["using"].as_str().unwrap_or("");
    let value = body["value"].as_str().unwrap_or("");
    let Some(list) = locator_script(using, value, root) else {
        return Err(fail(400, "invalid argument", "unknown locator strategy"));
    };
    let script = format!("(function(){{{}return ({}).map(keep)}})()", crate::cdp::REGISTRY_JS, list);
    let mut waited = 0;
    loop {
        let found = s.browser.eval(script.as_str()).map_err(|e| fail(400, "invalid selector", e.as_str()))?;
        let ids: Vec<serde_json::Value> = match found.as_array() { Some(a) => a.clone(), None => Vec::new() };
        if !ids.is_empty() || waited >= s.implicit_ms {
            if all {
                let mut out: Vec<serde_json::Value> = Vec::new();
                for id in &ids {
                    out.push(element(id.as_i64().unwrap_or(0)));
                }
                return Ok(serde_json::json!(out));
            }
            if ids.is_empty() {
                return Err(fail(404, "no such element", format!("nothing matches {}", value).as_str()));
            }
            return Ok(element(ids[0].as_i64().unwrap_or(0)));
        }
        s.browser.run(&serde_json::json!({ "wait_ms": 50 })).map_err(engine_error)?;
        waited += 50;
    }
}

/// Runs `body` with `e` bound to the element; reports stale references.
fn on_element(s: &mut DriverSession, id: &str, body: &str) -> Result<serde_json::Value, DriverError> {
    let n = element_number(id)?;
    let script = format!(
        "(function(){{var e=window.__ck&&window.__ck.o[{}];if(!e||!e.isConnected)return{{stale:true}};return{{v:(function(){{{}}})()}}}})()",
        n, body
    );
    let got = s.browser.eval(script.as_str()).map_err(engine_error)?;
    if got["stale"].as_bool() == Some(true) {
        return Err(fail(404, "stale element reference", "the element is no longer in the page"));
    }
    Ok(got["v"].clone())
}

/// Marks the element so engine actions can target it with a selector.
fn element_action(s: &mut DriverSession, id: &str, op: &str, value: &str) -> Result<serde_json::Value, DriverError> {
    let n = element_number(id)?;
    let _ = on_element(s, id, format!("e.setAttribute('data-ck-el','{}')", n).as_str())?;
    let target = format!("[data-ck-el=\"{}\"]", n);
    s.browser.run(&serde_json::json!({ "actions": [{ "op": op, "target": target, "value": value }] }))
        .map_err(|e| fail(400, "element not interactable", e.as_str()))?;
    Ok(serde_json::json!(null))
}

fn argument_script(v: &serde_json::Value) -> String {
    if let Some(id) = v[ELEMENT_KEY].as_str() {
        let n = if id.starts_with("e") { id[1..].parse::<i64>().unwrap_or(0) } else { 0 };
        return format!("window.__ck.o[{}]", n);
    }
    if let Some(list) = v.as_array() {
        let parts: Vec<String> = list.iter().map(|x| argument_script(x)).collect();
        return format!("[{}]", parts.join(","));
    }
    v.to_string()
}

fn execute(s: &mut DriverSession, body: &serde_json::Value, is_async: bool) -> Result<serde_json::Value, DriverError> {
    let source = body["script"].as_str().unwrap_or("");
    let mut args: Vec<String> = Vec::new();
    if let Some(list) = body["args"].as_array() {
        for a in list {
            args.push(argument_script(a));
        }
    }
    let call = if is_async {
        format!("new Promise(function(done){{(function(){{{}\n}}).apply(null,[{}].concat([done]))}})", source, args.join(","))
    } else {
        format!("(function(){{{}\n}}).apply(null,[{}])", source, args.join(","))
    };
    let script = format!(
        "(async function(){{{}var out=function(x){{if(x instanceof Node)return{{'{}':'e'+keep(x)}};if(x&&typeof x==='object'&&typeof x.length==='number')return Array.from(x,out);return x===undefined?null:x}};return out(await {})}})()",
        crate::cdp::REGISTRY_JS, ELEMENT_KEY, call
    );
    s.browser.eval(script.as_str()).map_err(|e| fail(500, "javascript error", e.as_str()))
}

fn navigate(s: &mut DriverSession, url: &str) -> Result<serde_json::Value, DriverError> {
    if !crate::mcp::url_allowed(url) {
        return Err(fail(400, "invalid argument", "only http, https, about and data URLs are allowed"));
    }
    s.browser.run(&serde_json::json!({ "url": url, "wait_until": "load", "timeout_ms": s.page_load_ms }))
        .map_err(engine_error)?;
    Ok(serde_json::json!(null))
}

fn cookie_json(c: &crate::cookies::Cookie) -> serde_json::Value {
    let mut out = serde_json::json!({
        "name": c.name.clone(), "value": c.value.clone(), "domain": c.domain.clone(), "path": c.path.clone(),
        "secure": c.secure, "httpOnly": c.http_only,
        "sameSite": if c.same_site.is_empty() { "Lax".to_string() } else { c.same_site.clone() }
    });
    // A session cookie has no expiry.
    if c.expires > 0 {
        out["expiry"] = serde_json::json!(c.expires);
    }
    out
}

/// The cookie called `name` that the document at `url` can see.
fn named_cookie(jar: &crate::cookies::CookieJar, url: &str, name: &str) -> Option<crate::cookies::Cookie> {
    jar.for_url(url).into_iter().find(|c| c.name == name)
}

fn current_host(s: &mut DriverSession) -> String {
    let host = s.browser.eval("location.hostname").unwrap_or(serde_json::json!(""));
    host.as_str().unwrap_or("").to_string()
}

fn session_command(s: &mut DriverSession, method: &str, parts: &[String], body: &serde_json::Value) -> Result<serde_json::Value, DriverError> {
    let first = if parts.is_empty() { String::new() } else { parts[0].clone() };
    let route = format!("{} {}", method, parts.join("/"));
    match route.as_str() {
        "GET url" => return s.browser.eval("location.href").map_err(engine_error),
        "POST url" => return navigate(s, body["url"].as_str().unwrap_or("")),
        "GET title" => return s.browser.eval("document.title").map_err(engine_error),
        "GET source" => return s.browser.eval("document.documentElement.outerHTML").map_err(engine_error),
        "POST back" | "POST forward" | "POST refresh" => {
            let script = if parts[0].as_str() == "back" { "history.back()" } else if parts[0].as_str() == "forward" { "history.forward()" } else { "location.reload()" };
            s.browser.eval(script).map_err(engine_error)?;
            s.browser.run(&serde_json::json!({ "wait_until": "load", "wait_ms": 100 })).map_err(engine_error)?;
            return Ok(serde_json::json!(null));
        }
        "POST element" => return find(s, body, "document", false),
        "POST elements" => return find(s, body, "document", true),
        "GET element/active" => {
            let script = format!("(function(){{{}return document.activeElement?keep(document.activeElement):0}})()", crate::cdp::REGISTRY_JS);
            let id = s.browser.eval(script.as_str()).map_err(engine_error)?;
            return Ok(element(id.as_i64().unwrap_or(0)));
        }
        "POST execute/sync" => return execute(s, body, false),
        "POST execute/async" => return execute(s, body, true),
        "GET screenshot" => {
            let resp = s.browser.run(&serde_json::json!({ "screenshot_base64": true })).map_err(engine_error)?;
            return Ok(resp["screenshot_base64"].clone());
        }
        "POST print" => {
            let resp = s.browser.run(&serde_json::json!({ "pdf_base64": true })).map_err(engine_error)?;
            return Ok(resp["pdf_base64"].clone());
        }
        "GET cookie" => {
            let href = s.browser.eval("location.href").map_err(engine_error)?;
            let mut out: Vec<serde_json::Value> = Vec::new();
            for c in &s.browser.jar.for_url(href.as_str().unwrap_or("")) {
                out.push(cookie_json(c));
            }
            return Ok(serde_json::json!(out));
        }
        "POST cookie" => {
            let c = &body["cookie"];
            let mut domain = c["domain"].as_str().unwrap_or("").to_string();
            if domain.is_empty() {
                domain = current_host(s);
            }
            let name = c["name"].as_str().unwrap_or("").to_string();
            if name.is_empty() || domain.is_empty() {
                return Err(fail(400, "unable to set cookie", "a name and a page or domain are required"));
            }
            let cookie = crate::cookies::Cookie {
                name: name,
                value: c["value"].as_str().unwrap_or("").to_string(),
                domain: domain,
                path: c["path"].as_str().unwrap_or("/").to_string(),
                expires: c["expiry"].as_i64().unwrap_or(0),
                secure: c["secure"].as_bool().unwrap_or(false),
                http_only: c["httpOnly"].as_bool().unwrap_or(false),
                same_site: c["sameSite"].as_str().unwrap_or("").to_string(),
            };
            let json = serde_json::to_value(&cookie).unwrap_or(serde_json::json!(null));
            s.browser.store_cookies(&[cookie]);
            s.browser.run(&serde_json::json!({ "cookies": [json] })).map_err(engine_error)?;
            return Ok(serde_json::json!(null));
        }
        "DELETE cookie" => {
            let host = current_host(s);
            if !host.is_empty() {
                let _ = s.browser.clear_cookies(host.as_str());
                s.browser.close();
            }
            return Ok(serde_json::json!(null));
        }
        "GET window" => return Ok(serde_json::json!(format!("w-{}", s.id))),
        "GET window/handles" => return Ok(serde_json::json!([format!("w-{}", s.id)])),
        "GET window/rect" | "POST window/rect" | "POST window/maximize" => {
            if let Some(w) = body["width"].as_i64() { s.browser.width = w.clamp(100, 10000); }
            if let Some(h) = body["height"].as_i64() { s.browser.height = h.clamp(100, 10000); }
            return Ok(serde_json::json!({ "x": 0, "y": 0, "width": s.browser.width, "height": s.browser.height }));
        }
        "GET timeouts" => return Ok(serde_json::json!({ "implicit": s.implicit_ms, "pageLoad": s.page_load_ms, "script": s.script_ms })),
        "POST timeouts" => {
            if let Some(v) = body["implicit"].as_i64() { s.implicit_ms = v.clamp(0, 60000); }
            if let Some(v) = body["pageLoad"].as_i64() { s.page_load_ms = v.clamp(0, 300000); }
            if let Some(v) = body["script"].as_i64() { s.script_ms = v.clamp(0, 300000); }
            return Ok(serde_json::json!(null));
        }
        _ => {}
    }
    if first.as_str() == "cookie" && parts.len() == 2 {
        let name = parts[1].clone();
        let href = s.browser.eval("location.href").map_err(engine_error)?;
        let hit = named_cookie(&s.browser.jar, href.as_str().unwrap_or(""), name.as_str());
        let Some(c) = hit else { return Err(fail(404, "no such cookie", "no cookie with that name")); };
        if method == "DELETE" {
            let _ = s.browser.jar.remove(c.name.as_str(), c.domain.as_str(), c.path.as_str());
            s.browser.save_jar();
            s.browser.close();
            return Ok(serde_json::json!(null));
        }
        return Ok(cookie_json(&c));
    }
    if first.as_str() == "element" && parts.len() >= 3 {
        let id = parts[1].clone();
        let what = parts[2].clone();
        let extra = if parts.len() > 3 { crate::cdp::js_string(parts[3].as_str()) } else { String::new() };
        let root = format!("window.__ck.o[{}]", element_number(id.as_str())?);
        return match what.as_str() {
            "element" => find(s, body, root.as_str(), false),
            "elements" => find(s, body, root.as_str(), true),
            "click" => element_action(s, id.as_str(), "click", ""),
            "value" => element_action(s, id.as_str(), "type", body["text"].as_str().unwrap_or("")),
            "clear" => element_action(s, id.as_str(), "fill", ""),
            "text" => on_element(s, id.as_str(), "return e.innerText"),
            "name" => on_element(s, id.as_str(), "return e.tagName.toLowerCase()"),
            "attribute" => on_element(s, id.as_str(), format!("return e.getAttribute({})", extra).as_str()),
            "property" => on_element(s, id.as_str(), format!("return e[{}]", extra).as_str()),
            "css" => on_element(s, id.as_str(), format!("return getComputedStyle(e).getPropertyValue({})", extra).as_str()),
            "displayed" => on_element(s, id.as_str(), "var c=getComputedStyle(e);return c.visibility!=='hidden'&&c.display!=='none'&&e.getClientRects().length>0"),
            "enabled" => on_element(s, id.as_str(), "return !e.disabled"),
            "selected" => on_element(s, id.as_str(), "return !!(e.checked||e.selected)"),
            "rect" => on_element(s, id.as_str(), "var r=e.getBoundingClientRect();return{x:r.x,y:r.y,width:r.width,height:r.height}"),
            "screenshot" => {
                let n = element_number(id.as_str())?;
                let _ = on_element(s, id.as_str(), format!("e.setAttribute('data-ck-el','{}')", n).as_str())?;
                let resp = s.browser.run(&serde_json::json!({ "screenshot_base64": true, "screenshot_selector": format!("[data-ck-el=\"{}\"]", n) })).map_err(engine_error)?;
                Ok(resp["screenshot_base64"].clone())
            }
            _ => Err(fail(404, "unknown command", "unknown element command")),
        };
    }
    Err(fail(404, "unknown command", route.as_str()))
}

pub fn handle(st: &mut DriverState, req: &crate::server::HttpRequest) -> crate::server::HttpReply {
    match dispatch(st, req) {
        Ok(v) => value_reply(v),
        Err(e) => crate::server::json_reply(e.status, &serde_json::json!({ "value": { "error": e.code, "message": e.message, "stacktrace": "" } })),
    }
}

fn dispatch(st: &mut DriverState, req: &crate::server::HttpRequest) -> Result<serde_json::Value, DriverError> {
    if req.path.as_str() == "/status" {
        return Ok(serde_json::json!({ "ready": st.sessions.len() < MAX_SESSIONS, "message": "clackium" }));
    }
    let mut body = serde_json::json!({});
    if !req.body.trim().is_empty() {
        let parsed: Result<serde_json::Value, serde_json::Error> = serde_json::from_str(req.body.as_str());
        let Ok(v) = parsed else { return Err(fail(400, "invalid argument", "body is not valid JSON")); };
        body = v;
    }
    let parts: Vec<String> = req.path.split('/').filter(|p| !p.is_empty()).map(|p| p.to_string()).collect();
    if parts.len() == 1 && req.method == "POST" {
        if st.sessions.len() >= MAX_SESSIONS {
            return Err(fail(500, "session not created", "too many open sessions"));
        }
        let id = crate::mcp::random_id();
        st.sessions.push(DriverSession { id: id.clone(), browser: crate::mcp::new_browser(st.jar_path.as_str()), implicit_ms: 0, page_load_ms: 30000, script_ms: 30000 });
        return Ok(serde_json::json!({ "sessionId": id, "capabilities": {
            "browserName": "clackium", "browserVersion": crate::update::VERSION, "platformName": std::env::consts::OS,
            "acceptInsecureCerts": false, "pageLoadStrategy": "normal", "setWindowRect": true,
            "timeouts": { "implicit": 0, "pageLoad": 30000, "script": 30000 }
        } }));
    }
    if parts.len() < 2 {
        return Err(fail(404, "unknown command", "unknown path"));
    }
    let mut at: usize = st.sessions.len();
    for (i, s) in st.sessions.iter().enumerate() {
        if s.id == parts[1] {
            at = i;
        }
    }
    if at == st.sessions.len() {
        return Err(fail(404, "invalid session id", "no such session"));
    }
    if parts.len() == 2 && req.method == "DELETE" {
        st.sessions[at].browser.close();
        let _ = st.sessions.remove(at);
        return Ok(serde_json::json!(null));
    }
    let rest: Vec<String> = parts.iter().skip(2).cloned().collect();
    session_command(&mut st.sessions[at], req.method.as_str(), &rest, &body)
}

fn call(st: &mut DriverState, method: &str, path: &str, body: &str) -> crate::server::HttpReply {
    let req = crate::server::HttpRequest { method: method.to_string(), path: path.to_string(), query: String::new(), headers: Vec::new(), body: body.to_string() };
    handle(st, &req)
}

#[test]
fn session_lifecycle_and_errors() {
    let mut st = new_state("/nonexistent/clackium-test-jar.json");
    assert!(call(&mut st, "GET", "/status", "").body.contains("ready"));
    assert!(call(&mut st, "POST", "/session", "{}").body.contains("sessionId"));
    let id = st.sessions[0].id.clone();
    assert_eq!(call(&mut st, "POST", format!("/session/{}/timeouts", id).as_str(), "{\"implicit\":5}").status, 200);
    assert_eq!(st.sessions[0].implicit_ms, 5);
    assert_eq!(call(&mut st, "DELETE", format!("/session/{}", id).as_str(), "").status, 200);
    assert!(call(&mut st, "GET", format!("/session/{}/url", id).as_str(), "").body.contains("invalid session id"));
}

#[test]
fn locators_are_quoted() {
    assert!(locator_script("css selector", "a\"b", "document").unwrap().contains("\\\""));
    assert!(locator_script("made up", "x", "document").is_none());
    assert!(element_number("e12").is_ok());
    assert!(element_number("zzz").is_err());
}

#[test]
fn cookies_are_scoped_to_the_document_and_session_ones_have_no_expiry() {
    let mut jar = crate::cookies::CookieJar::new();
    jar.ingest_set_cookie("https://a.com/", "s=1");
    jar.ingest_set_cookie("https://b.com/", "s=2");
    assert_eq!(named_cookie(&jar, "https://a.com/", "s").unwrap().value, "1");
    assert!(named_cookie(&jar, "https://c.com/", "s").is_none());
    assert!(cookie_json(&jar.cookies[0]).get("expiry").is_none());
}
