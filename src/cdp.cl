// Chrome DevTools Protocol: HTTP discovery and WebSocket JSON-RPC over render sessions.

pub struct Target {
    pub id: String,
    pub context_id: String,
    pub browser: crate::mcp::Browser,
    pub url: String,
    pub title: String,
    pub loader: i64,
    pub context: i64,
    pub init_scripts: Vec<String>,
    pub worlds: Vec<String>,
}

pub struct Attachment {
    pub session_id: String,
    pub target_id: String,
    pub conn: usize,
}

pub struct CdpState {
    pub address: String,
    pub jar_path: String,
    pub browser_id: String,
    pub targets: Vec<Target>,
    pub attachments: Vec<Attachment>,
}

pub fn new_state(address: &str, jar_path: &str) -> CdpState {
    CdpState {
        address: address.to_string(),
        jar_path: jar_path.to_string(),
        browser_id: crate::mcp::random_id(),
        targets: Vec::new(),
        attachments: Vec::new(),
    }
}

fn new_target(st: &mut CdpState, url: &str, context_id: &str) -> usize {
    let id = crate::mcp::random_id().to_uppercase();
    let b = crate::mcp::new_browser(st.jar_path.as_str());
    st.targets.push(Target {
        id: id, context_id: context_id.to_string(), browser: b, url: "about:blank".to_string(), title: String::new(),
        loader: 1, context: 1, init_scripts: Vec::new(), worlds: Vec::new(),
    });
    let at = st.targets.len() - 1;
    if url != "about:blank" && !url.is_empty() && crate::mcp::url_allowed(url) {
        let _ = navigate(&mut st.targets[at], url);
    }
    at
}

fn ensure_default_target(st: &mut CdpState) {
    if st.targets.is_empty() {
        let _ = new_target(st, "about:blank", "");
    }
}

fn find_target(st: &CdpState, id: &str) -> Option<usize> {
    for (i, t) in st.targets.iter().enumerate() {
        if t.id.as_str() == id {
            return Some(i);
        }
    }
    None
}

fn close_target(st: &mut CdpState, id: &str) -> bool {
    let Some(at) = find_target(st, id) else { return false; };
    st.targets[at].browser.close();
    let _ = st.targets.remove(at);
    let mut i = 0;
    while i < st.attachments.len() {
        if st.attachments[i].target_id.as_str() == id {
            let _ = st.attachments.remove(i);
        } else {
            i += 1;
        }
    }
    true
}

pub fn connection_closed(st: &mut CdpState, conn: usize) {
    let mut i = 0;
    while i < st.attachments.len() {
        if st.attachments[i].conn == conn {
            let _ = st.attachments.remove(i);
        } else {
            i += 1;
        }
    }
}

fn target_info(st: &CdpState, at: usize) -> serde_json::Value {
    let t = &st.targets[at];
    let mut attached = false;
    for a in &st.attachments {
        if a.target_id == t.id {
            attached = true;
        }
    }
    let mut info = serde_json::json!({
        "targetId": t.id.clone(), "type": "page", "title": t.title.clone(), "url": t.url.clone(),
        "attached": attached, "canAccessOpener": false
    });
    if !t.context_id.is_empty() {
        info["browserContextId"] = serde_json::json!(t.context_id.clone());
    } else {
        info["browserContextId"] = serde_json::json!("default");
    }
    info
}

fn list_entry(st: &CdpState, at: usize) -> serde_json::Value {
    let t = &st.targets[at];
    serde_json::json!({
        "id": t.id.clone(), "type": "page", "title": t.title.clone(), "url": t.url.clone(), "description": "",
        "webSocketDebuggerUrl": format!("ws://{}/devtools/page/{}", st.address, t.id)
    })
}

pub fn version_json(st: &CdpState) -> serde_json::Value {
    let product = format!("Clackium/{}", crate::update::VERSION);
    serde_json::json!({
        "Browser": product.clone(), "Protocol-Version": "1.3", "User-Agent": product,
        "webSocketDebuggerUrl": format!("ws://{}/devtools/browser/{}", st.address, st.browser_id)
    })
}

fn domains() -> serde_json::Value {
    let mut list: Vec<serde_json::Value> = Vec::new();
    for d in ["Browser", "Target", "Page", "Runtime", "DOM", "Network", "Storage", "Emulation", "Input", "Accessibility", "Log"] {
        list.push(serde_json::json!({ "domain": d }));
    }
    serde_json::json!({ "version": { "major": "1", "minor": "3" }, "domains": list })
}

pub fn handle_http(st: &mut CdpState, req: &crate::server::HttpRequest) -> crate::server::HttpReply {
    let path = req.path.trim_end_matches('/').to_string();
    if path == "/json/version" {
        return crate::server::json_reply(200, &version_json(st));
    }
    if path == "/json" || path == "/json/list" {
        ensure_default_target(st);
        let mut list: Vec<serde_json::Value> = Vec::new();
        for i in 0..st.targets.len() {
            list.push(list_entry(st, i));
        }
        return crate::server::json_reply(200, &serde_json::json!(list));
    }
    if path == "/json/protocol" {
        return crate::server::json_reply(200, &domains());
    }
    if path == "/json/new" {
        // PUT or POST only, so a page cannot open targets with a plain image or link request.
        if req.method == "GET" {
            return crate::server::error_reply(405, "use PUT");
        }
        let url = req.query.clone();
        let at = new_target(st, url.as_str(), "");
        return crate::server::json_reply(200, &list_entry(st, at));
    }
    if path.starts_with("/json/close/") {
        let id = path[12..].to_string();
        if close_target(st, id.as_str()) {
            return crate::server::HttpReply { status: 200, content_type: "text/plain".to_string(), body: "Target is closing".to_string() };
        }
        return crate::server::error_reply(404, "no such target");
    }
    crate::server::error_reply(404, "not found")
}

fn navigate(t: &mut Target, url: &str) -> Result<(), String> {
    let resp = t.browser.run(&serde_json::json!({ "url": url, "wait_until": "load" }))?;
    t.url = resp["url"].as_str().unwrap_or(url).to_string();
    t.title = resp["title"].as_str().unwrap_or("").to_string();
    t.loader += 1;
    for script in t.init_scripts.clone() {
        let _ = t.browser.eval(script.as_str());
    }
    Ok(())
}

// In-page object registry backing remote object ids, DOM node ids and WebDriver elements.
pub const REGISTRY_JS: &str = "var R=window.__ck||(window.__ck={n:0,o:{},ids:new Map()});var keep=function(v){var i=R.ids.get(v);if(!i){i=++R.n;R.o[i]=v;R.ids.set(v,i)}return i};";

const DESCRIBE_JS: &str = "var desc=function(v,byValue){if(v===undefined)return{type:'undefined'};if(v===null)return{type:'object',subtype:'null',value:null};var t=typeof v;if(t==='number'||t==='string'||t==='boolean')return{type:t,value:v,description:String(v)};if(byValue)return{type:t,value:JSON.parse(JSON.stringify(v))};var i=keep(v);var r={type:t,objectId:'ck-'+i,className:(v&&v.constructor&&v.constructor.name)||'Object'};if(Array.isArray(v)){r.subtype='array';r.description='Array('+v.length+')'}else if(typeof Node!=='undefined'&&v instanceof Node){r.subtype='node';r.description=v.nodeName.toLowerCase()}else if(t==='function'){r.description=String(v).slice(0,200)}else{r.description=r.className}return r};";

/// Script that runs `body` (which assigns `v`) and returns a CDP remote object.
/// The engine awaits the script's value, so an async wrapper is enough to await promises.
pub fn remote_script(body: &str, by_value: bool, await_promise: bool) -> String {
    let mut s = String::from(if await_promise { "(async function(){" } else { "(function(){" });
    s.push_str(REGISTRY_JS);
    s.push_str(DESCRIBE_JS);
    s.push_str(format!("try{{var v;{};", body).as_str());
    if await_promise {
        s.push_str("v=await v;");
    }
    s.push_str(format!("return{{result:desc(v,{})}}}}catch(e){{return{{result:{{type:'object',subtype:'error',description:String(e)}},exceptionDetails:{{text:String(e),exceptionId:1,lineNumber:0,columnNumber:0}}}}}}}})()", by_value).as_str());
    s
}

/// The expression placed directly in the script: a content security policy
/// that forbids `eval` does not apply to the script the engine is handed.
fn inline_body(expression: &str) -> String {
    let e = expression.trim().trim_end_matches(';');
    if e.is_empty() { "v=undefined".to_string() } else { format!("v=(\n{}\n)", e) }
}

/// Starts an async script and parks its outcome in the page under `key`. Polling with
/// plain scripts works where the engine cannot await a promise for us.
fn deferred_start(script: &str, key: &str) -> String {
    format!("(function(){{var S=window.__ckp||(window.__ckp={{}});S['{}']=null;{}.then(function(r){{S['{}']=r}},function(e){{S['{}']={{result:{{type:'object',subtype:'error',description:String(e)}},exceptionDetails:{{text:String(e),exceptionId:1,lineNumber:0,columnNumber:0}}}}}});return true}})()", key, script, key, key)
}

fn run_remote(t: &mut Target, body: &str, by_value: bool, await_promise: bool) -> Result<serde_json::Value, String> {
    let script = remote_script(body, by_value, await_promise);
    if !await_promise {
        return t.browser.eval(script.as_str());
    }
    let key = crate::mcp::random_id();
    t.browser.eval(deferred_start(script.as_str(), key.as_str()).as_str())?;
    let poll = format!("(function(){{var S=window.__ckp;if(!S||!('{}' in S))return false;var r=S['{}'];if(r)delete S['{}'];return r}})()", key, key, key);
    for _ in 0..3000 {
        let r = t.browser.eval(poll.as_str())?;
        if r.as_bool() == Some(false) {
            return Err("Execution context was destroyed.".to_string());
        }
        if !r.is_null() {
            return Ok(r);
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    Err("timed out waiting for the promise".to_string())
}

/// An expression runs inline. Statements do not parse that way, so they go through
/// `eval` for their completion value, or run inline without one where `eval` is forbidden.
fn evaluate(t: &mut Target, expression: &str, by_value: bool, await_promise: bool) -> Result<serde_json::Value, String> {
    match run_remote(t, inline_body(expression).as_str(), by_value, await_promise) {
        Ok(v) => return Ok(v),
        Err(e) => {
            if !e.contains("SyntaxError") {
                return Err(e);
            }
        }
    }
    let through_eval = format!("v=(0,eval)({})", js_string(expression));
    let out = run_remote(t, through_eval.as_str(), by_value, await_promise)?;
    if out["exceptionDetails"]["text"].as_str().unwrap_or("").contains("unsafe-eval") {
        return run_remote(t, format!("v=undefined;\n{}\n", expression).as_str(), by_value, await_promise);
    }
    Ok(out)
}

pub fn js_string(s: &str) -> String {
    serde_json::json!(s).to_string()
}

fn object_number(id: &str) -> i64 {
    if id.starts_with("ck-") { id[3..].parse::<i64>().unwrap_or(0) } else { 0 }
}

fn call_args(args: &serde_json::Value) -> String {
    let mut out: Vec<String> = Vec::new();
    if let Some(list) = args.as_array() {
        for a in list {
            if let Some(id) = a["objectId"].as_str() {
                out.push(format!("window.__ck.o[{}]", object_number(id)));
            } else if let Some(u) = a["unserializableValue"].as_str() {
                let known = u == "NaN" || u == "Infinity" || u == "-Infinity" || u == "-0";
                out.push(if known { u.to_string() } else { "undefined".to_string() });
            } else if a.get("value").is_some() {
                out.push(a["value"].to_string());
            } else {
                out.push("undefined".to_string());
            }
        }
    }
    out.join(",")
}

fn node_number_script(expr: &str) -> String {
    format!("(function(){{{}var e={};return e?keep(e):0}})()", REGISTRY_JS, expr)
}

fn dom_node(id: i64) -> serde_json::Value {
    serde_json::json!({ "nodeId": 1, "backendNodeId": id, "nodeType": 9, "nodeName": "#document", "localName": "", "nodeValue": "" })
}

fn context_event(t: &Target, id: i64, name: &str, is_default: bool, session: &str) -> String {
    event("Runtime.executionContextCreated", serde_json::json!({ "context": {
        "id": id, "origin": t.url.clone(), "name": name, "uniqueId": format!("{}-{}", t.id, id),
        "auxData": { "isDefault": is_default, "type": if is_default { "default" } else { "isolated" }, "frameId": t.id.clone() }
    } }), session)
}

pub fn event(method: &str, params: serde_json::Value, session: &str) -> String {
    let mut v = serde_json::json!({ "method": method, "params": params });
    if !session.is_empty() {
        v["sessionId"] = serde_json::json!(session);
    }
    v.to_string()
}

fn frame_json(t: &Target) -> serde_json::Value {
    serde_json::json!({
        "id": t.id.clone(), "loaderId": format!("L{}", t.loader), "url": t.url.clone(), "securityOrigin": t.url.clone(),
        "mimeType": "text/html", "domainAndRegistry": "", "secureContextType": "Secure",
        "crossOriginIsolatedContextType": "NotIsolated", "gatedAPIFeatures": []
    })
}

fn navigation_events(t: &mut Target, session: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let loader = format!("L{}", t.loader);
    let frame = t.id.clone();
    out.push(event("Page.frameStartedLoading", serde_json::json!({ "frameId": frame.clone() }), session));
    out.push(event("Runtime.executionContextsCleared", serde_json::json!({}), session));
    out.push(event("Page.frameNavigated", serde_json::json!({ "frame": frame_json(t), "type": "Navigation" }), session));
    t.context += 1;
    out.push(context_event(t, t.context, "", true, session));
    let worlds = t.worlds.clone();
    for w in worlds.iter() {
        t.context += 1;
        out.push(context_event(t, t.context, w.as_str(), false, session));
    }
    for name in ["init", "DOMContentLoaded", "load", "networkAlmostIdle", "networkIdle"] {
        out.push(event("Page.lifecycleEvent", serde_json::json!({ "frameId": frame.clone(), "loaderId": loader.clone(), "name": name, "timestamp": t.loader }), session));
    }
    out.push(event("Page.domContentEventFired", serde_json::json!({ "timestamp": t.loader }), session));
    out.push(event("Page.loadEventFired", serde_json::json!({ "timestamp": t.loader }), session));
    out.push(event("Page.frameStoppedLoading", serde_json::json!({ "frameId": frame }), session));
    out
}

fn cookie_to_cdp(c: &crate::cookies::Cookie) -> serde_json::Value {
    serde_json::json!({
        "name": c.name.clone(), "value": c.value.clone(), "domain": c.domain.clone(), "path": c.path.clone(),
        "expires": if c.expires > 0 { c.expires } else { -1 }, "size": c.name.len() + c.value.len(),
        "httpOnly": c.http_only, "secure": c.secure, "session": c.expires <= 0,
        "sameSite": if c.same_site.is_empty() { "Lax".to_string() } else { c.same_site.clone() }
    })
}

fn cookie_from_cdp(v: &serde_json::Value) -> Option<crate::cookies::Cookie> {
    let name = v["name"].as_str()?.to_string();
    let mut domain = v["domain"].as_str().unwrap_or("").to_string();
    if domain.is_empty() {
        let url = v["url"].as_str().unwrap_or("");
        let rest = match url.split_once("://") { Some((_, r)) => r.to_string(), None => String::new() };
        let host = match rest.split_once('/') { Some((h, _)) => h.to_string(), None => rest.clone() };
        domain = match host.split_once(':') { Some((h, _)) => h.to_string(), None => host.clone() };
    }
    if domain.is_empty() {
        return None;
    }
    Some(crate::cookies::Cookie {
        name: name,
        value: v["value"].as_str().unwrap_or("").to_string(),
        domain: domain,
        path: v["path"].as_str().unwrap_or("/").to_string(),
        expires: v["expires"].as_f64().unwrap_or(0.0).max(0.0) as i64,
        secure: v["secure"].as_bool().unwrap_or(false),
        http_only: v["httpOnly"].as_bool().unwrap_or(false),
        same_site: v["sameSite"].as_str().unwrap_or("").to_string(),
    })
}

fn input_script(method: &str, p: &serde_json::Value) -> String {
    if method == "Input.insertText" {
        return format!("(function(){{var e=document.activeElement;if(!e)return;var t={};if('value' in e){{var s=e.selectionStart,n=e.selectionEnd;if(s==null){{e.value+=t}}else{{e.setRangeText(t,s,n,'end')}}}}else if(e.isContentEditable){{document.execCommand('insertText',false,t)}}e.dispatchEvent(new Event('input',{{bubbles:true}}))}})()", js_string(p["text"].as_str().unwrap_or("")));
    }
    if method == "Input.dispatchKeyEvent" {
        let kind = p["type"].as_str().unwrap_or("");
        let name = if kind == "keyUp" { "keyup" } else { "keydown" };
        let text = if kind == "keyDown" || kind == "char" { p["text"].as_str().unwrap_or("") } else { "" };
        return format!("(function(){{var e=document.activeElement||document.body;var k={};var t={};if('{}'!=='char')e.dispatchEvent(new KeyboardEvent('{}',{{key:k,bubbles:true}}));if(t&&t!=='\\r'&&'value' in e){{e.setRangeText(t,e.selectionStart,e.selectionEnd,'end');e.dispatchEvent(new Event('input',{{bubbles:true}}))}}if(k==='Enter'&&'{}'!=='keyup'&&e.form)e.form.requestSubmit()}})()", js_string(p["key"].as_str().unwrap_or("")), js_string(text), kind, name, name);
    }
    let x = p["x"].as_f64().unwrap_or(0.0);
    let y = p["y"].as_f64().unwrap_or(0.0);
    let kind = p["type"].as_str().unwrap_or("");
    if kind == "mouseWheel" {
        return format!("window.scrollBy({},{})", p["deltaX"].as_f64().unwrap_or(0.0), p["deltaY"].as_f64().unwrap_or(0.0));
    }
    let name = if kind == "mousePressed" { "mousedown" } else if kind == "mouseReleased" { "mouseup" } else { "mousemove" };
    format!("(function(){{var e=document.elementFromPoint({},{});if(!e)return;var o={{bubbles:true,cancelable:true,clientX:{},clientY:{},view:window}};e.dispatchEvent(new MouseEvent('{}',o));if('{}'==='mousedown'&&e.focus)e.focus();if('{}'==='mouseup')e.click()}})()", x, y, x, y, name, name, name)
}

const NOOP_METHODS: &str = " Browser.setDownloadBehavior Browser.setWindowBounds Browser.grantPermissions Browser.resetPermissions Browser.close Target.setDiscoverTargets Target.activateTarget Page.bringToFront Page.setBypassCSP Page.setInterceptFileChooserDialog Page.setFontFamilies Page.stopLoading Page.handleJavaScriptDialog Runtime.disable Runtime.runIfWaitingForDebugger Runtime.addBinding Runtime.releaseObjectGroup DOM.enable DOM.disable DOM.scrollIntoViewIfNeeded Network.enable Network.disable Network.setCacheDisabled Network.setBypassServiceWorker Fetch.disable Log.enable Log.disable Performance.enable Inspector.enable Security.enable Security.setIgnoreCertificateErrors Emulation.setFocusEmulationEnabled Emulation.setEmulatedMedia Emulation.setTouchEmulationEnabled Emulation.clearDeviceMetricsOverride Emulation.setLocaleOverride Emulation.setTimezoneOverride Emulation.setDefaultBackgroundColorOverride ServiceWorker.enable Accessibility.enable CSS.enable ";

pub struct Outcome {
    pub result: serde_json::Value,
    pub before: Vec<String>,
    pub after: Vec<String>,
}

fn done(result: serde_json::Value) -> Outcome {
    Outcome { result: result, before: Vec::new(), after: Vec::new() }
}

fn attach(st: &mut CdpState, conn: usize, target_id: &str) -> String {
    let session_id = crate::mcp::random_id().to_uppercase();
    st.attachments.push(Attachment { session_id: session_id.clone(), target_id: target_id.to_string(), conn: conn });
    session_id
}

fn attached_event(st: &CdpState, at: usize, session: &str, parent: &str) -> String {
    event("Target.attachedToTarget", serde_json::json!({ "sessionId": session, "targetInfo": target_info(st, at), "waitingForDebugger": false }), parent)
}

fn browser_method(st: &mut CdpState, conn: usize, session: &str, method: &str, p: &serde_json::Value) -> Option<Result<Outcome, String>> {
    match method {
        "Browser.getVersion" => Some(Ok(done(serde_json::json!({
            "protocolVersion": "1.3", "product": format!("Clackium/{}", crate::update::VERSION), "revision": "0",
            "userAgent": format!("Clackium/{}", crate::update::VERSION), "jsVersion": "0"
        })))),
        "Browser.getWindowForTarget" => Some(Ok(done(serde_json::json!({ "windowId": 1, "bounds": { "left": 0, "top": 0, "width": 1280, "height": 720, "windowState": "normal" } })))),
        "Target.getTargets" => {
            ensure_default_target(st);
            let mut list: Vec<serde_json::Value> = Vec::new();
            for i in 0..st.targets.len() {
                list.push(target_info(st, i));
            }
            Some(Ok(done(serde_json::json!({ "targetInfos": list }))))
        }
        "Target.getTargetInfo" => {
            let id = p["targetId"].as_str().unwrap_or("").to_string();
            match find_target(st, id.as_str()) {
                Some(at) => Some(Ok(done(serde_json::json!({ "targetInfo": target_info(st, at) })))),
                None => Some(Ok(done(serde_json::json!({ "targetInfo": { "targetId": st.browser_id.clone(), "type": "browser", "title": "", "url": "", "attached": true, "canAccessOpener": false } })))),
            }
        }
        "Target.setAutoAttach" => {
            let mut out = done(serde_json::json!({}));
            // Only the browser session auto-attaches pages; page sessions have no child targets.
            if session.is_empty() && p["autoAttach"].as_bool() == Some(true) {
                ensure_default_target(st);
                for i in 0..st.targets.len() {
                    let id = st.targets[i].id.clone();
                    let sid = attach(st, conn, id.as_str());
                    out.before.push(attached_event(st, i, sid.as_str(), session));
                }
            }
            Some(Ok(out))
        }
        "Target.createTarget" => {
            let url = p["url"].as_str().unwrap_or("about:blank").to_string();
            let context = p["browserContextId"].as_str().unwrap_or("").to_string();
            let at = new_target(st, url.as_str(), context.as_str());
            let id = st.targets[at].id.clone();
            let sid = attach(st, conn, id.as_str());
            let mut out = done(serde_json::json!({ "targetId": id }));
            out.before.push(event("Target.targetCreated", serde_json::json!({ "targetInfo": target_info(st, at) }), ""));
            out.before.push(attached_event(st, at, sid.as_str(), ""));
            Some(Ok(out))
        }
        "Target.closeTarget" => {
            let id = p["targetId"].as_str().unwrap_or("").to_string();
            let mut events: Vec<String> = Vec::new();
            for a in &st.attachments {
                if a.target_id == id && a.conn == conn {
                    events.push(event("Target.detachedFromTarget", serde_json::json!({ "sessionId": a.session_id.clone(), "targetId": id.clone() }), ""));
                }
            }
            let ok = close_target(st, id.as_str());
            let mut out = done(serde_json::json!({ "success": ok }));
            out.after = events;
            Some(Ok(out))
        }
        "Target.attachToTarget" => {
            let id = p["targetId"].as_str().unwrap_or("").to_string();
            match find_target(st, id.as_str()) {
                Some(at) => {
                    let sid = attach(st, conn, id.as_str());
                    let mut out = done(serde_json::json!({ "sessionId": sid.clone() }));
                    out.before.push(attached_event(st, at, sid.as_str(), session));
                    Some(Ok(out))
                }
                None => Some(Err("no target with that id".to_string())),
            }
        }
        "Target.attachToBrowserTarget" => Some(Ok(done(serde_json::json!({ "sessionId": format!("B{}", st.browser_id) })))),
        "Target.detachFromTarget" => {
            let sid = p["sessionId"].as_str().unwrap_or("").to_string();
            let mut i = 0;
            while i < st.attachments.len() {
                if st.attachments[i].session_id == sid {
                    let _ = st.attachments.remove(i);
                } else {
                    i += 1;
                }
            }
            Some(Ok(done(serde_json::json!({}))))
        }
        "Target.createBrowserContext" => Some(Ok(done(serde_json::json!({ "browserContextId": crate::mcp::random_id() })))),
        "Target.getBrowserContexts" => Some(Ok(done(serde_json::json!({ "browserContextIds": [] })))),
        "Target.disposeBrowserContext" => {
            let context = p["browserContextId"].as_str().unwrap_or("").to_string();
            let mut ids: Vec<String> = Vec::new();
            for t in &st.targets {
                if !context.is_empty() && t.context_id == context {
                    ids.push(t.id.clone());
                }
            }
            for id in &ids {
                let _ = close_target(st, id.as_str());
            }
            Some(Ok(done(serde_json::json!({}))))
        }
        _ => None,
    }
}

fn page_method(t: &mut Target, session: &str, method: &str, p: &serde_json::Value) -> Result<Outcome, String> {
    match method {
        "Page.enable" | "Page.setLifecycleEventsEnabled" => Ok(done(serde_json::json!({}))),
        "Page.navigate" => {
            let url = p["url"].as_str().unwrap_or("").to_string();
            if !crate::mcp::url_allowed(url.as_str()) {
                return Ok(done(serde_json::json!({ "frameId": t.id.clone(), "errorText": "net::ERR_ACCESS_DENIED" })));
            }
            navigate(t, url.as_str())?;
            let mut out = done(serde_json::json!({ "frameId": t.id.clone(), "loaderId": format!("L{}", t.loader) }));
            out.after = navigation_events(t, session);
            Ok(out)
        }
        "Page.reload" | "Page.navigateToHistoryEntry" => {
            let url = t.url.clone();
            navigate(t, url.as_str())?;
            let mut out = done(serde_json::json!({}));
            out.after = navigation_events(t, session);
            Ok(out)
        }
        "Page.getNavigationHistory" => Ok(done(serde_json::json!({ "currentIndex": 0, "entries": [{ "id": 0, "url": t.url.clone(), "userTypedURL": t.url.clone(), "title": t.title.clone(), "transitionType": "typed" }] }))),
        "Page.getFrameTree" => Ok(done(serde_json::json!({ "frameTree": { "frame": frame_json(t) } }))),
        "Page.addScriptToEvaluateOnNewDocument" => {
            t.init_scripts.push(p["source"].as_str().unwrap_or("").to_string());
            Ok(done(serde_json::json!({ "identifier": format!("{}", t.init_scripts.len()) })))
        }
        "Page.createIsolatedWorld" => {
            let name = p["worldName"].as_str().unwrap_or("").to_string();
            if !t.worlds.contains(&name) {
                t.worlds.push(name.clone());
            }
            t.context += 1;
            let id = t.context;
            let mut out = done(serde_json::json!({ "executionContextId": id }));
            out.before.push(context_event(t, id, name.as_str(), false, session));
            Ok(out)
        }
        "Page.close" => Ok(done(serde_json::json!({}))),
        "Page.getLayoutMetrics" => {
            let view = serde_json::json!({ "pageX": 0, "pageY": 0, "clientWidth": t.browser.width, "clientHeight": t.browser.height });
            let size = serde_json::json!({ "x": 0, "y": 0, "width": t.browser.width, "height": t.browser.height });
            Ok(done(serde_json::json!({ "layoutViewport": view.clone(), "visualViewport": { "offsetX": 0, "offsetY": 0, "pageX": 0, "pageY": 0, "clientWidth": t.browser.width, "clientHeight": t.browser.height, "scale": 1 }, "contentSize": size.clone(), "cssLayoutViewport": view.clone(), "cssVisualViewport": { "offsetX": 0, "offsetY": 0, "pageX": 0, "pageY": 0, "clientWidth": t.browser.width, "clientHeight": t.browser.height, "scale": 1 }, "cssContentSize": size })))
        }
        "Page.captureScreenshot" => {
            let format = if p["format"].as_str() == Some("jpeg") { "jpeg" } else { "png" };
            let resp = t.browser.run(&serde_json::json!({ "screenshot_base64": true, "screenshot_format": format, "screenshot_quality": p["quality"].as_i64().unwrap_or(85), "full_page": p["captureBeyondViewport"].as_bool().unwrap_or(false) }))?;
            Ok(done(serde_json::json!({ "data": resp["screenshot_base64"].clone() })))
        }
        "Page.printToPDF" => {
            let resp = t.browser.run(&serde_json::json!({ "pdf_base64": true }))?;
            Ok(done(serde_json::json!({ "data": resp["pdf_base64"].clone() })))
        }
        "Runtime.enable" => {
            let mut out = done(serde_json::json!({}));
            out.before.push(context_event(t, t.context, "", true, session));
            Ok(out)
        }
        "Runtime.evaluate" => {
            let expression = p["expression"].as_str().unwrap_or("").to_string();
            let by_value = p["returnByValue"].as_bool().unwrap_or(false);
            Ok(done(evaluate(t, expression.as_str(), by_value, p["awaitPromise"].as_bool().unwrap_or(false))?))
        }
        "Runtime.callFunctionOn" => {
            let this_ref = match p["objectId"].as_str() { Some(id) => format!("window.__ck.o[{}]", object_number(id)), None => "globalThis".to_string() };
            let body = format!("v=({}).apply({},[{}])", p["functionDeclaration"].as_str().unwrap_or("function(){}"), this_ref, call_args(&p["arguments"]));
            let by_value = p["returnByValue"].as_bool().unwrap_or(false);
            Ok(done(run_remote(t, body.as_str(), by_value, p["awaitPromise"].as_bool().unwrap_or(false))?))
        }
        "Runtime.getProperties" => {
            let n = object_number(p["objectId"].as_str().unwrap_or(""));
            let script = format!("(function(){{{}{}var o=R.o[{}];if(o==null)return[];return Object.keys(o).map(function(k){{return{{name:k,value:desc(o[k],false),enumerable:true,configurable:true,writable:true,isOwn:true}}}})}})()", REGISTRY_JS, DESCRIBE_JS, n);
            Ok(done(serde_json::json!({ "result": t.browser.eval(script.as_str())? })))
        }
        "Runtime.releaseObject" => {
            let n = object_number(p["objectId"].as_str().unwrap_or(""));
            let _ = t.browser.eval(format!("(function(){{var R=window.__ck;if(R){{R.ids.delete(R.o[{}]);delete R.o[{}]}}}})()", n, n).as_str())?;
            Ok(done(serde_json::json!({})))
        }
        "DOM.getDocument" => {
            let id = t.browser.eval(node_number_script("document").as_str())?;
            Ok(done(serde_json::json!({ "root": dom_node(id.as_i64().unwrap_or(1)) })))
        }
        "DOM.querySelector" | "DOM.querySelectorAll" => {
            let n = p["nodeId"].as_i64().unwrap_or(1);
            let base = if n <= 1 { "document".to_string() } else { format!("window.__ck.o[{}]", n) };
            let sel = js_string(p["selector"].as_str().unwrap_or(""));
            if method == "DOM.querySelector" {
                let id = t.browser.eval(node_number_script(format!("{}.querySelector({})", base, sel).as_str()).as_str())?;
                Ok(done(serde_json::json!({ "nodeId": id.as_i64().unwrap_or(0) })))
            } else {
                let script = format!("(function(){{{}return Array.from({}.querySelectorAll({})).map(keep)}})()", REGISTRY_JS, base, sel);
                Ok(done(serde_json::json!({ "nodeIds": t.browser.eval(script.as_str())? })))
            }
        }
        "DOM.getOuterHTML" => {
            let n = match p["nodeId"].as_i64() { Some(x) => x, None => match p["backendNodeId"].as_i64() { Some(x) => x, None => object_number(p["objectId"].as_str().unwrap_or("")) } };
            let script = format!("(function(){{var e=window.__ck&&window.__ck.o[{}];if(!e||e.nodeType===9)e=document.documentElement;return e.outerHTML}})()", n);
            Ok(done(serde_json::json!({ "outerHTML": t.browser.eval(script.as_str())? })))
        }
        "Network.getCookies" | "Network.getAllCookies" | "Storage.getCookies" => {
            let mut list: Vec<serde_json::Value> = Vec::new();
            for c in &t.browser.jar.cookies {
                list.push(cookie_to_cdp(c));
            }
            Ok(done(serde_json::json!({ "cookies": list })))
        }
        "Network.setCookies" | "Network.setCookie" | "Storage.setCookies" => {
            let items: Vec<serde_json::Value> = match p["cookies"].as_array() { Some(a) => a.clone(), None => vec![p.clone()] };
            let mut fresh: Vec<crate::cookies::Cookie> = Vec::new();
            for item in &items {
                if let Some(c) = cookie_from_cdp(item) {
                    fresh.push(c);
                }
            }
            t.browser.store_cookies(&fresh);
            if t.browser.sid > 0 {
                t.browser.run(&serde_json::json!({ "cookies": serde_json::to_value(&fresh).unwrap_or(serde_json::json!([])) }))?;
            }
            Ok(done(serde_json::json!({ "success": true })))
        }
        "Network.clearBrowserCookies" | "Storage.clearCookies" => {
            let _ = t.browser.clear_cookies("");
            t.browser.close();
            Ok(done(serde_json::json!({})))
        }
        "Network.deleteCookies" => {
            let _ = t.browser.jar.remove(p["name"].as_str().unwrap_or(""), p["domain"].as_str().unwrap_or(""), p["path"].as_str().unwrap_or("/"));
            t.browser.save_jar();
            t.browser.close();
            Ok(done(serde_json::json!({})))
        }
        "Network.setExtraHTTPHeaders" => {
            t.browser.headers = p["headers"].clone();
            Ok(done(serde_json::json!({})))
        }
        "Network.setUserAgentOverride" | "Emulation.setUserAgentOverride" => {
            t.browser.user_agent = p["userAgent"].as_str().unwrap_or("").to_string();
            Ok(done(serde_json::json!({})))
        }
        "Emulation.setDeviceMetricsOverride" => {
            let w = p["width"].as_i64().unwrap_or(0);
            let h = p["height"].as_i64().unwrap_or(0);
            let d = p["deviceScaleFactor"].as_f64().unwrap_or(0.0);
            if w > 0 { t.browser.width = w.min(10000); }
            if h > 0 { t.browser.height = h.min(10000); }
            if d > 0.0 { t.browser.dpr = d.min(4.0); }
            Ok(done(serde_json::json!({})))
        }
        "Input.dispatchMouseEvent" | "Input.dispatchKeyEvent" | "Input.insertText" => {
            let _ = t.browser.eval(input_script(method, p).as_str())?;
            Ok(done(serde_json::json!({})))
        }
        "Accessibility.getFullAXTree" => {
            let resp = t.browser.run(&serde_json::json!({ "want_snapshot": true }))?;
            let mut nodes: Vec<serde_json::Value> = Vec::new();
            if let Some(list) = resp["snapshot"]["nodes"].as_array() {
                for (i, n) in list.iter().enumerate() {
                    nodes.push(serde_json::json!({ "nodeId": format!("{}", i + 1), "ignored": false, "role": { "type": "role", "value": n["role"].clone() }, "name": { "type": "computedString", "value": n["name"].clone() } }));
                }
            }
            Ok(done(serde_json::json!({ "nodes": nodes })))
        }
        _ => Err(format!("'{}' wasn't found", method)),
    }
}

/// Handles one WebSocket message and returns the frames to send back, in order.
pub fn handle_message(st: &mut CdpState, conn: usize, path: &str, text: &str) -> Vec<String> {
    let parsed: Result<serde_json::Value, serde_json::Error> = serde_json::from_str(text);
    let Ok(msg) = parsed else {
        return vec![serde_json::json!({ "error": { "code": -32700, "message": "parse error" } }).to_string()];
    };
    let id = msg["id"].clone();
    let session = msg["sessionId"].as_str().unwrap_or("").to_string();
    let method = msg["method"].as_str().unwrap_or("").to_string();
    let params = msg["params"].clone();

    let mut outcome: Result<Outcome, String> = Err(format!("'{}' wasn't found", method));
    let handled = browser_method(st, conn, session.as_str(), method.as_str(), &params);
    if let Some(r) = handled {
        outcome = r;
    } else if NOOP_METHODS.contains(format!(" {} ", method).as_str()) {
        outcome = Ok(done(serde_json::json!({})));
    } else {
        let mut target_id = String::new();
        if !session.is_empty() {
            for a in &st.attachments {
                if a.session_id == session {
                    target_id = a.target_id.clone();
                }
            }
        } else if path.starts_with("/devtools/page/") {
            target_id = path[15..].to_string();
        }
        if target_id.is_empty() && (method.starts_with("Storage.") || method.starts_with("Network.")) {
            ensure_default_target(st);
            target_id = st.targets[0].id.clone();
        }
        match find_target(st, target_id.as_str()) {
            Some(at) => {
                outcome = page_method(&mut st.targets[at], session.as_str(), method.as_str(), &params);
                if method == "Page.close" {
                    let _ = close_target(st, target_id.as_str());
                }
            }
            None => {
                if !session.is_empty() || path.starts_with("/devtools/page/") {
                    outcome = Err("no target for this session".to_string());
                }
            }
        }
    }

    let mut frames: Vec<String> = Vec::new();
    let mut reply = serde_json::json!({ "id": id });
    if !session.is_empty() {
        reply["sessionId"] = serde_json::json!(session);
    }
    match outcome {
        Ok(o) => {
            for f in &o.before {
                frames.push(f.clone());
            }
            reply["result"] = o.result.clone();
            frames.push(reply.to_string());
            for f in &o.after {
                frames.push(f.clone());
            }
        }
        Err(e) => {
            let code: i64 = if e.ends_with("wasn't found") { -32601 } else { -32000 };
            reply["error"] = serde_json::json!({ "code": code, "message": e });
            frames.push(reply.to_string());
        }
    }
    frames
}

fn test_state() -> CdpState {
    new_state("127.0.0.1:9222", "/nonexistent/clackium-test-jar.json")
}

#[test]
fn version_and_protocol_discovery() {
    let st = test_state();
    assert!(version_json(&st)["webSocketDebuggerUrl"].as_str().unwrap().starts_with("ws://127.0.0.1:9222/devtools/browser/"));
    assert!(domains()["domains"].as_array().unwrap().len() > 5);
}

#[test]
fn auto_attach_announces_pages_before_replying() {
    let mut st = test_state();
    let frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"flatten\":true}}");
    assert_eq!(frames.len(), 2);
    assert!(frames[0].contains("Target.attachedToTarget"));
    assert_eq!(st.attachments.len(), 1);
    connection_closed(&mut st, 1);
    assert_eq!(st.attachments.len(), 0);
}

#[test]
fn unknown_methods_and_cookie_shapes() {
    let mut st = test_state();
    let frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":2,\"method\":\"Nope.nothing\"}");
    assert!(frames[0].contains("-32601"));
    let c = cookie_from_cdp(&serde_json::json!({ "name": "a", "value": "b", "url": "https://example.com:8443/x" })).unwrap();
    assert_eq!(c.domain.as_str(), "example.com");
    assert_eq!(object_number("ck-7"), 7);
}

#[test]
fn expressions_are_inlined_without_eval() {
    let script = remote_script(inline_body("document.title;").as_str(), true, false);
    assert!(script.contains("v=(\ndocument.title\n)"));
    assert!(!script.contains("eval"));
    assert!(!deferred_start(remote_script(inline_body("fetch('/')").as_str(), true, true).as_str(), "k").contains("eval"));
}
