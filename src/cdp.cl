// Chrome DevTools Protocol: HTTP discovery and WebSocket JSON-RPC over render sessions.

pub struct Target {
    pub id: String,
    pub context_id: String,
    pub browser: crate::mcp::Browser,
    pub url: String,
    pub title: String,
    pub loader: i64,
    // Default execution context; isolated worlds occupy consecutive IDs after it.
    pub context: i64,
    pub worlds: Vec<String>,
    pub emulated_media: String,
    pub emulated_features: Vec<(String, String)>,
    pub media_script_id: String,
    pub screencast_active: bool,
    pub screencast_format: String,
    pub screencast_quality: i64,
    pub screencast_seq: i64,
    pub context_synced: Vec<crate::cookies::Cookie>,
}

pub struct Attachment {
    pub session_id: String,
    pub target_id: String,
    pub conn: usize,
}

pub struct BrowserContext {
    pub id: String,
    pub jar: crate::cookies::CookieJar,
    pub storage_origins: Vec<crate::storage_state::OriginStorage>,
}

pub struct CdpState {
    pub address: String,
    pub jar_path: String,
    pub browser_id: String,
    pub targets: Vec<Target>,
    pub attachments: Vec<Attachment>,
    pub contexts: Vec<BrowserContext>,
}

fn is_isolated_context(context_id: &str) -> bool {
    !context_id.is_empty() && context_id != "default"
}

fn find_context(st: &CdpState, id: &str) -> Option<usize> {
    st.contexts.iter().position(|c| c.id == id)
}

fn ensure_default_context_target(st: &mut CdpState) -> usize {
    for (i, t) in st.targets.iter().enumerate() {
        if !is_isolated_context(t.context_id.as_str()) {
            return i;
        }
    }
    new_target(st, "about:blank", "")
}

/// Applies one target's cookie delta (additions, value updates, and deletions relative to its
/// own `context_synced` baseline) to its isolated BrowserContext jar and sibling targets.
fn sync_isolated_context_from_target(st: &mut CdpState, source_idx: usize, pull_engine: bool) {
    let cid = st.targets[source_idx].context_id.clone();
    if !is_isolated_context(cid.as_str()) { return; }
    let Some(cidx) = find_context(st, cid.as_str()) else { return; };
    if pull_engine && st.targets[source_idx].browser.sid > 0 {
        let _ = st.targets[source_idx].browser.run(&serde_json::json!({}));
    }
    let current = st.targets[source_idx].browser.jar.cookies.clone();
    let added = crate::cookies::changed_cookies(&st.targets[source_idx].context_synced, &current);
    let removed = crate::cookies::gone_cookies(&st.targets[source_idx].context_synced, &current);
    st.targets[source_idx].context_synced = current;
    if added.is_empty() && removed.is_empty() { return; }
    for c in &removed {
        st.contexts[cidx].jar.remove(&c.name, &c.domain, &c.path);
    }
    for c in &added {
        st.contexts[cidx].jar.set(c.clone());
    }
    for i in 0..st.targets.len() {
        if i == source_idx || st.targets[i].context_id != cid { continue; }
        if !removed.is_empty() {
            let _ = st.targets[i].browser.delete_cookies(&removed);
        }
        if !added.is_empty() {
            st.targets[i].browser.store_cookies(&added);
            if st.targets[i].browser.sid > 0 {
                let cval = serde_json::to_value(&added).unwrap_or(serde_json::json!([]));
                let _ = st.targets[i].browser.run(&serde_json::json!({ "cookies": cval }));
            }
        }
        apply_cookie_delta(&mut st.targets[i].context_synced, &added, &removed);
    }
}

fn apply_cookie_delta(baseline: &mut Vec<crate::cookies::Cookie>, added: &[crate::cookies::Cookie], removed: &[crate::cookies::Cookie]) {
    let mut jar = crate::cookies::CookieJar { cookies: baseline.clone() };
    for c in removed {
        jar.remove(&c.name, &c.domain, &c.path);
    }
    for c in added {
        jar.set(c.clone());
    }
    *baseline = jar.cookies;
}

/// Refreshes an isolated context's jar by applying each live target's delta against its own baseline
/// so deletions and recent updates are preserved and stale sibling copies never overwrite them.
fn refresh_isolated_context_jar(st: &mut CdpState, cidx: usize) {
    let cid = st.contexts[cidx].id.clone();
    let mut idxs: Vec<usize> = Vec::new();
    for (i, t) in st.targets.iter().enumerate() {
        if t.context_id == cid {
            idxs.push(i);
        }
    }
    for idx in idxs {
        sync_isolated_context_from_target(st, idx, true);
    }
}

pub fn new_state(address: &str, jar_path: &str) -> CdpState {
    CdpState {
        address: address.to_string(),
        jar_path: jar_path.to_string(),
        browser_id: crate::mcp::random_id(),
        targets: Vec::new(),
        attachments: Vec::new(),
        contexts: Vec::new(),
    }
}

fn new_target(st: &mut CdpState, url: &str, context_id: &str) -> usize {
    let id = crate::mcp::random_id().to_uppercase();
    let isolated = is_isolated_context(context_id);
    if isolated {
        if let Some(cidx) = find_context(st, context_id) {
            refresh_isolated_context_jar(st, cidx);
        }
    }
    let mut b = if isolated {
        let mut iso = crate::mcp::new_isolated_browser();
        if let Some(cidx) = find_context(st, context_id) {
            iso.jar = st.contexts[cidx].jar.clone();
            iso.synced = iso.jar.cookies.clone();
            iso.storage_origins = st.contexts[cidx].storage_origins.clone();
        }
        iso
    } else {
        crate::mcp::new_browser(st.jar_path.as_str())
    };
    // Protocol clients test the page as served, ads included.
    b.adblock = false;
    let init_synced = b.jar.cookies.clone();
    st.targets.push(Target {
        id: id, context_id: context_id.to_string(), browser: b, url: "about:blank".to_string(), title: String::new(),
        loader: 1, context: 1, worlds: Vec::new(),
        emulated_media: String::new(),
        emulated_features: Vec::new(),
        media_script_id: String::new(),
        screencast_active: false,
        screencast_format: "jpeg".to_string(),
        screencast_quality: 80,
        screencast_seq: 0,
        context_synced: init_synced,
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
    sync_isolated_context_from_target(st, at, true);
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
        "webSocketDebuggerUrl": format!("ws://{}/devtools/page/{}", st.address, t.id),
        "devtoolsFrontendUrl": format!("devtools://devtools/bundled/inspector.html?ws={}/devtools/page/{}", st.address, t.id)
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
    for d in ["Browser", "Target", "Page", "Runtime", "DOM", "DOMStorage", "Network", "Storage", "Emulation", "Input", "Accessibility", "Log", "WebMCP"] {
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

fn navigate(t: &mut Target, url: &str) -> Result<bool, String> {
    let resp = t.browser.run(&serde_json::json!({ "url": url, "wait_until": "load" }))?;
    t.url = resp["url"].as_str().unwrap_or(url).to_string();
    t.title = resp["title"].as_str().unwrap_or("").to_string();
    let same = resp["same_document"].as_bool() == Some(true);
    if !same { t.loader += 1; }
    Ok(same)
}

// In-page object registry backing remote object ids, DOM node ids and WebDriver elements.
// Pack the document generation into safe integer node IDs for CDP. The
// generation comes from the committed navigation, including BFCache restores.
pub const REGISTRY_JS: &str = "var R=window.__ck;
var gen=typeof __ckGeneration==='number'?__ckGeneration:(R?R.g:Math.floor(Math.random()*4294967296));
if(!R||R.g!==gen)R=window.__ck={g:gen,n:0,o:{},ids:new Map()};
var keep=function(v){var i=R.ids.get(v);if(!i){if(++R.n>=2097152)throw Error('node limit');i=R.g*2097152+R.n;R.o[i]=v;R.ids.set(v,i)}return i};
var lookup=function(i){if(!(i in R.o))throw Error('unknown or stale object');return R.o[i]};";

const DESCRIBE_JS: &str = "var desc=function(v,byValue){if(v===undefined)return{type:'undefined'};if(v===null)return{type:'object',subtype:'null',value:null};var t=typeof v;if(t==='number'||t==='string'||t==='boolean')return{type:t,value:v,description:String(v)};if(byValue)return{type:t,value:JSON.parse(JSON.stringify(v))};var i=keep(v);var r={type:t,objectId:'ck-'+prefix+i,className:(v&&v.constructor&&v.constructor.name)||'Object'};if(Array.isArray(v)){r.subtype='array';r.description='Array('+v.length+')'}else if(typeof Node!=='undefined'&&v instanceof Node){r.subtype='node';r.description=v.nodeName.toLowerCase()}else if(t==='function'){r.description=String(v).slice(0,200)}else{r.description=r.className}return r};";

/// Script that runs `body` (which assigns `v`) and returns a CDP remote object.
/// The engine awaits the script's value, so an async wrapper is enough to await promises.
fn remote_script(body: &str, by_value: bool, await_promise: bool, context: i64) -> String {
    let mut s = String::from(if await_promise { "(async function(){" } else { "(function(){" });
    s.push_str(REGISTRY_JS);
    s.push_str(describe_script(context).as_str());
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

fn describe_script(context: i64) -> String {
    let prefix = if context == 0 { String::new() } else { format!("{}:", context) };
    format!("var prefix='{}';{}", prefix, DESCRIBE_JS)
}

fn world_name(t: &Target, context: i64) -> Result<String, String> {
    if context == 0 || context == t.context { return Ok(String::new()); }
    if context > t.context {
        if let Some(name) = t.worlds.get((context - t.context - 1) as usize) { return Ok(name.clone()); }
    }
    Err("Unknown or stale execution context".to_string())
}

fn eval_context(t: &mut Target, context: i64, script: &str) -> Result<serde_json::Value, String> {
    let world = world_name(t, context)?;
    if world.is_empty() { return t.browser.eval(script); }
    let resp = t.browser.run(&serde_json::json!({ "eval": script, "eval_world": world }))?;
    Ok(resp["eval_result"].clone())
}

fn run_remote(t: &mut Target, context: i64, body: &str, by_value: bool, await_promise: bool) -> Result<serde_json::Value, String> {
    let script = remote_script(body, by_value, await_promise, context);
    if !await_promise {
        return eval_context(t, context, script.as_str());
    }
    let key = crate::mcp::random_id();
    eval_context(t, context, deferred_start(script.as_str(), key.as_str()).as_str())?;
    let poll = format!("(function(){{var S=window.__ckp;if(!S||!('{}' in S))return false;var r=S['{}'];if(r)delete S['{}'];return r}})()", key, key, key);
    for _ in 0..3000 {
        let r = eval_context(t, context, poll.as_str())?;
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
fn evaluate(t: &mut Target, context: i64, expression: &str, by_value: bool, await_promise: bool) -> Result<serde_json::Value, String> {
    match run_remote(t, context, inline_body(expression).as_str(), by_value, await_promise) {
        Ok(v) => return Ok(v),
        Err(e) => {
            if !e.contains("SyntaxError") {
                return Err(e);
            }
        }
    }
    let through_eval = format!("v=(0,eval)({})", js_string(expression));
    let out = run_remote(t, context, through_eval.as_str(), by_value, await_promise)?;
    if out["exceptionDetails"]["text"].as_str().unwrap_or("").contains("unsafe-eval") {
        return run_remote(t, context, format!("v=undefined;\n{}\n", expression).as_str(), by_value, await_promise);
    }
    Ok(out)
}

pub fn js_string(s: &str) -> String {
    serde_json::json!(s).to_string()
}

fn object_number(id: &str) -> i64 {
    if !id.starts_with("ck-") { return 0; }
    id[3..].split(':').last().unwrap_or("").parse::<i64>().unwrap_or(0)
}

fn object_context(id: &str) -> i64 {
    if let Some((prefix, _)) = id.split_once(':') { return object_number(prefix); }
    0
}

fn runtime_context(t: &Target, p: &serde_json::Value, key: &str) -> Result<i64, String> {
    if p.get("uniqueContextId").is_some() { return Err("uniqueContextId unsupported".to_string()); }
    let context = if let Some(value) = p.get(key) {
        let id = value.as_i64().unwrap_or(0);
        if id <= 0 { return Err("Invalid execution context".to_string()); }
        id
    } else { object_context(p["objectId"].as_str().unwrap_or("")) };
    world_name(t, context)?;
    Ok(if context == t.context { 0 } else { context })
}

fn call_args(args: &serde_json::Value, context: i64) -> Result<String, String> {
    let mut out: Vec<String> = Vec::new();
    if let Some(list) = args.as_array() {
        for a in list {
            if let Some(id) = a["objectId"].as_str() {
                if object_context(id) != context { return Err("Argument belongs to a different execution context".to_string()); }
                out.push(format!("lookup({})", object_number(id)));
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
    Ok(out.join(","))
}

fn node_number_script(expr: &str) -> String {
    format!("(function(){{{}var e={};return e?keep(e):0}})()", REGISTRY_JS, expr)
}

fn dom_node(id: i64) -> serde_json::Value {
    serde_json::json!({ "nodeId": id, "backendNodeId": id, "nodeType": 9, "nodeName": "#document", "localName": "", "nodeValue": "" })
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

fn context_events(t: &Target, session: &str) -> Vec<String> {
    let mut out = vec![context_event(t, t.context, "", true, session)];
    for (i, w) in t.worlds.iter().enumerate() {
        out.push(context_event(t, t.context + 1 + i as i64, w.as_str(), false, session));
    }
    out
}

fn navigation_events(t: &mut Target, session: &str, same: bool) -> Vec<String> {
    if same {
        return vec![event("Page.navigatedWithinDocument", serde_json::json!({ "frameId": t.id.clone(), "url": t.url.clone() }), session)];
    }
    let mut out: Vec<String> = Vec::new();
    let loader = format!("L{}", t.loader);
    let frame = t.id.clone();
    out.push(event("Page.frameStartedLoading", serde_json::json!({ "frameId": frame.clone() }), session));
    out.push(event("Runtime.executionContextsCleared", serde_json::json!({}), session));
    out.push(event("Page.frameNavigated", serde_json::json!({ "frame": frame_json(t), "type": "Navigation" }), session));
    t.context += 1 + t.worlds.len() as i64;
    out.extend(context_events(t, session));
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

const NOOP_METHODS: &str = " Browser.setDownloadBehavior Browser.setWindowBounds Browser.grantPermissions Browser.resetPermissions Browser.close Target.setDiscoverTargets Target.activateTarget Page.bringToFront Page.setBypassCSP Page.setInterceptFileChooserDialog Page.setFontFamilies Page.stopLoading Page.handleJavaScriptDialog Runtime.disable Runtime.runIfWaitingForDebugger Runtime.addBinding Runtime.releaseObjectGroup DOM.enable DOM.disable Network.enable Network.disable Network.setCacheDisabled Network.setBypassServiceWorker Fetch.disable Log.enable Log.disable Performance.enable Inspector.enable Security.enable Security.setIgnoreCertificateErrors Emulation.setFocusEmulationEnabled Emulation.setTouchEmulationEnabled Emulation.clearDeviceMetricsOverride Emulation.setLocaleOverride Emulation.setTimezoneOverride Emulation.setDefaultBackgroundColorOverride ServiceWorker.enable Accessibility.enable CSS.enable ";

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
            if is_isolated_context(context.as_str()) && find_context(st, context.as_str()).is_none() {
                return Some(Err(format!("Failed to find browser context for id {}", context)));
            }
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
            if ok {
                events.push(event("Target.targetDestroyed", serde_json::json!({ "targetId": id.clone() }), ""));
            }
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
        "Target.createBrowserContext" => {
            let cid = crate::mcp::random_id();
            st.contexts.push(BrowserContext {
                id: cid.clone(),
                jar: crate::cookies::CookieJar::new(),
                storage_origins: Vec::new(),
            });
            Some(Ok(done(serde_json::json!({ "browserContextId": cid }))))
        }
        "Target.getBrowserContexts" => {
            let ids: Vec<String> = st.contexts.iter().map(|c| c.id.clone()).collect();
            Some(Ok(done(serde_json::json!({ "browserContextIds": ids }))))
        }
        "Target.disposeBrowserContext" => {
            let context = p["browserContextId"].as_str().unwrap_or("").to_string();
            if !is_isolated_context(context.as_str()) || find_context(st, context.as_str()).is_none() {
                return Some(Err(format!("Failed to find browser context for id {}", context)));
            }
            let mut ids: Vec<String> = Vec::new();
            for t in &st.targets {
                if t.context_id == context {
                    ids.push(t.id.clone());
                }
            }
            let mut events: Vec<String> = Vec::new();
            for id in &ids {
                for a in &st.attachments {
                    if a.target_id == *id && a.conn == conn {
                        events.push(event("Target.detachedFromTarget", serde_json::json!({ "sessionId": a.session_id.clone(), "targetId": id.clone() }), ""));
                    }
                }
                if close_target(st, id.as_str()) {
                    events.push(event("Target.targetDestroyed", serde_json::json!({ "targetId": id.clone() }), ""));
                }
            }
            st.contexts.retain(|c| c.id != context);
            let mut out = done(serde_json::json!({}));
            out.after = events;
            Some(Ok(out))
        }
        _ => None,
    }
}


fn node_lookup_expr(p: &serde_json::Value) -> Result<String, String> {
    if let Some(id) = p["nodeId"].as_i64() {
        if id > 0 { return Ok(format!("lookup({})", id)); }
    }
    if let Some(id) = p["backendNodeId"].as_i64() {
        if id > 0 { return Ok(format!("lookup({})", id)); }
    }
    if let Some(oid) = p["objectId"].as_str() {
        let n = object_number(oid);
        if n > 0 { return Ok(format!("lookup({})", n)); }
    }
    Err("Either nodeId, backendNodeId, or objectId must be specified".to_string())
}

fn parse_dom_storage_id(p: &serde_json::Value) -> Result<(String, bool), String> {
    let sid = &p["storageId"];
    if !sid.is_object() {
        return Err("Invalid storageId format".to_string());
    }
    let key = sid["storageKey"].as_str().filter(|s| !s.is_empty())
        .or_else(|| sid["securityOrigin"].as_str().filter(|s| !s.is_empty()))
        .ok_or_else(|| "Invalid storageId format".to_string())?;
    let Some(is_local) = sid["isLocalStorage"].as_bool() else {
        return Err("Invalid storageId format".to_string());
    };
    if key.contains('^') {
        return Err("Partitioned storage keys are not supported".to_string());
    }
    let origin = crate::storage_state::normalize_origin(key)
        .ok_or_else(|| "Frame not found for the given storage id".to_string())?;
    Ok((origin, is_local))
}

fn emulated_media_script(media: &str, features: &[(String, String)]) -> String {
    let media_json = serde_json::to_string(media).unwrap_or_else(|_| "\"\"".to_string());
    let mut fobj = serde_json::Map::new();
    for (k, v) in features {
        fobj.insert(k.to_ascii_lowercase(), serde_json::json!(v.to_ascii_lowercase()));
    }
    let feat_json = serde_json::to_string(&serde_json::Value::Object(fobj)).unwrap_or_else(|_| "{}".to_string());
    format!(
        r#"(() => {{
  const media = {media};
  const features = {features};
  window.__ckEmulatedMedia = {{ media, features }};
  if (!window.__ckOrigMatchMedia && typeof window.matchMedia === 'function') {{
    window.__ckOrigMatchMedia = window.matchMedia.bind(window);
  }}
  if (typeof window.__ckOrigMatchMedia === 'function') {{
    window.matchMedia = function(query) {{
      const orig = window.__ckOrigMatchMedia(query);
      const q = String(query || '').trim().toLowerCase();
      const state = window.__ckEmulatedMedia || {{ media: '', features: {{}} }};
      const evalList = (listStr) => {{
        const parts = listStr.split(',').map((s) => s.trim()).filter(Boolean);
        if (parts.length === 0) return null;
        let anyOverridden = false;
        let anyTrue = false;
        for (const raw of parts) {{
          let clause = raw;
          let negated = false;
          if (/^not\s+/.test(clause)) {{ negated = true; clause = clause.replace(/^not\s+/, ''); }}
          else if (/^only\s+/.test(clause)) {{ clause = clause.replace(/^only\s+/, ''); }}
          const atoms = clause.split(/\s+and\s+/).map((a) => a.trim()).filter(Boolean);
          let clauseOverridden = false;
          let clauseMatches = true;
          for (const atom of atoms) {{
            if (atom === 'print' || atom === 'screen' || atom === 'all') {{
              if (state.media) {{
                clauseOverridden = true;
                if (atom !== 'all' && atom !== state.media) clauseMatches = false;
              }} else if (!window.__ckOrigMatchMedia(atom).matches) {{
                clauseMatches = false;
              }}
              continue;
            }}
            const kv = atom.match(/^\(\s*([a-z0-9-]+)\s*(?::\s*([^\)\s]+)\s*)?\)$/);
            if (kv && Object.prototype.hasOwnProperty.call(state.features || {{}}, kv[1])) {{
              clauseOverridden = true;
              const expected = state.features[kv[1]];
              if (kv[2] !== undefined) {{
                if (kv[2] !== expected) clauseMatches = false;
              }} else {{
                if (!expected || expected === 'none' || expected === 'no-preference' || expected === '0') {{
                  clauseMatches = false;
                }}
              }}
              continue;
            }}
            if (!window.__ckOrigMatchMedia(atom).matches) {{
              clauseMatches = false;
            }}
          }}
          if (clauseOverridden) anyOverridden = true;
          const finalClause = negated ? !clauseMatches : clauseMatches;
          if (finalClause) anyTrue = true;
        }}
        return anyOverridden ? anyTrue : null;
      }};
      const overridden = evalList(q);
      if (overridden === null) return orig;
      return {{
        matches: overridden,
        media: orig.media,
        onchange: orig.onchange,
        addListener: orig.addListener ? orig.addListener.bind(orig) : function(){{}},
        removeListener: orig.removeListener ? orig.removeListener.bind(orig) : function(){{}},
        addEventListener: orig.addEventListener ? orig.addEventListener.bind(orig) : function(){{}},
        removeEventListener: orig.removeEventListener ? orig.removeEventListener.bind(orig) : function(){{}},
        dispatchEvent: orig.dispatchEvent ? orig.dispatchEvent.bind(orig) : function(){{ return false; }},
      }};
    }};
  }}
  if (document.documentElement) {{
    const scheme = features['prefers-color-scheme'];
    if (scheme === 'dark' || scheme === 'light') {{
      document.documentElement.style.colorScheme = scheme;
    }} else {{
      document.documentElement.style.removeProperty('color-scheme');
    }}
  }}
}})();"#,
        media = media_json,
        features = feat_json
    )
}

fn capture_screencast_event(t: &mut Target, session: &str) -> Result<String, String> {
    let format = if t.screencast_format == "png" { "png" } else { "jpeg" };
    let resp = t.browser.run(&serde_json::json!({
        "screenshot_base64": true,
        "screenshot_format": format,
        "screenshot_quality": t.screencast_quality,
        "full_page": false
    }))?;
    t.screencast_seq += 1;
    let scroll = t.browser.eval("({x: window.scrollX || 0, y: window.scrollY || 0})").unwrap_or_else(|_| serde_json::json!({"x": 0, "y": 0}));
    let ts = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0);
    Ok(event("Page.screencastFrame", serde_json::json!({
        "data": resp["screenshot_base64"].clone(),
        "metadata": {
            "offsetTop": 0,
            "pageScaleFactor": 1,
            "deviceWidth": t.browser.width,
            "deviceHeight": t.browser.height,
            "scrollOffsetX": scroll["x"].as_f64().unwrap_or(0.0),
            "scrollOffsetY": scroll["y"].as_f64().unwrap_or(0.0),
            "timestamp": ts
        },
        "sessionId": t.screencast_seq
    }), session))
}

fn page_method(t: &mut Target, session: &str, method: &str, p: &serde_json::Value) -> Result<Outcome, String> {
    match method {
        "Page.enable" | "Page.setLifecycleEventsEnabled" => Ok(done(serde_json::json!({}))),
        "Page.navigate" => {
            let url = p["url"].as_str().unwrap_or("").to_string();
            if !crate::mcp::url_allowed(url.as_str()) {
                return Ok(done(serde_json::json!({ "frameId": t.id.clone(), "errorText": "net::ERR_ACCESS_DENIED" })));
            }
            let same = navigate(t, url.as_str())?;
            let mut out = done(serde_json::json!({ "frameId": t.id.clone(), "isDownload": false }));
            if !same { out.result["loaderId"] = serde_json::json!(format!("L{}", t.loader)); }
            out.after = navigation_events(t, session, same);
            Ok(out)
        }
        "Page.setDocumentContent" => {
            let html = p["html"].as_str().unwrap_or("").to_string();
            if t.browser.sid > 0 {
                if let Ok(cur) = t.browser.run(&serde_json::json!({})) {
                    if let Some(live_url) = cur["url"].as_str() {
                        if !live_url.is_empty() {
                            t.url = live_url.to_string();
                        }
                    }
                }
            }
            let mut req = serde_json::json!({ "html": html });
            if !t.url.is_empty() && t.url != "about:blank" {
                req["url"] = serde_json::json!(t.url.clone());
            }
            let resp = t.browser.run(&req)?;
            t.url = resp["url"].as_str().unwrap_or("about:blank").to_string();
            t.title = resp["title"].as_str().unwrap_or("").to_string();
            t.loader += 1;
            let mut out = done(serde_json::json!({}));
            out.after = navigation_events(t, session, false);
            Ok(out)
        }
        "Page.getResourceTree" => Ok(done(serde_json::json!({
            "frameTree": { "frame": frame_json(t), "resources": [] }
        }))),
        "Page.reload" | "Page.navigateToHistoryEntry" => {
            let op = if method == "Page.reload" { "refresh" } else { "entry" };
            let resp = t.browser.run(&serde_json::json!({ "navigation": op, "entry_id": p["entryId"].clone() }))?;
            if resp["navigation_handled"].as_bool() != Some(true) { return Err("navigation operation unsupported".to_string()); }
            t.url = resp["url"].as_str().unwrap_or("").to_string();
            t.title = resp["title"].as_str().unwrap_or("").to_string();
            let same = resp["same_document"].as_bool() == Some(true);
            if !same { t.loader += 1; }
            let mut out = done(serde_json::json!({}));
            out.after = navigation_events(t, session, same);
            Ok(out)
        }
        "Page.getNavigationHistory" => {
            let resp = t.browser.run(&serde_json::json!({ "want_history": true }))?;
            if !resp["history"].is_object() { return Err("navigation history unsupported".to_string()); }
            Ok(done(resp["history"].clone()))
        }
        "Page.getFrameTree" => Ok(done(serde_json::json!({ "frameTree": { "frame": frame_json(t) } }))),
        "Page.addScriptToEvaluateOnNewDocument" | "Page.removeScriptToEvaluateOnNewDocument" => {
            let add = method == "Page.addScriptToEvaluateOnNewDocument";
            if add && p["runImmediately"].as_bool() == Some(true) { return Err("runImmediately unsupported".to_string()); }
            let resp = t.browser.run(&serde_json::json!({ "document_script": p.clone(), "install_script": add }))?;
            if !resp["script_result"].is_object() { return Err("document-start scripts unsupported".to_string()); }
            Ok(done(resp["script_result"].clone()))
        }
        "Page.createIsolatedWorld" => {
            if !cfg!(target_os = "macos") { return Err("isolated worlds unsupported".to_string()); }
            let name = p["worldName"].as_str().unwrap_or("").to_string();
            let world = if name.is_empty() { crate::mcp::random_id() } else { name.clone() };
            if let Some(i) = t.worlds.iter().position(|w| w == &world) {
                return Ok(done(serde_json::json!({ "executionContextId": t.context + 1 + i as i64 })));
            }
            t.worlds.push(world);
            let id = t.context + t.worlds.len() as i64;
            let mut out = done(serde_json::json!({ "executionContextId": id }));
            out.before.push(context_event(t, id, name.as_str(), false, session));
            Ok(out)
        }
        "Page.close" => Ok(done(serde_json::json!({}))),
        "Page.getLayoutMetrics" => {
            let metrics = t.browser.eval("(() => {
              const d = document.documentElement, b = document.body || d, v = visualViewport;
              const viewport = document.compatMode === 'BackCompat' ? b : d;
              const layout = {pageX: scrollX, pageY: scrollY, clientWidth: viewport.clientWidth, clientHeight: viewport.clientHeight};
              const visual = {offsetX: v.offsetLeft, offsetY: v.offsetTop, pageX: v.pageLeft, pageY: v.pageTop, clientWidth: v.width, clientHeight: v.height, scale: v.scale};
              const size = {x: 0, y: 0, width: Math.max(d.scrollWidth, b.scrollWidth), height: Math.max(d.scrollHeight, b.scrollHeight)};
              return {layoutViewport: layout, visualViewport: visual, contentSize: size, cssLayoutViewport: layout, cssVisualViewport: visual, cssContentSize: size};
            })()")?;
            Ok(done(metrics))
        }
        "Page.captureScreenshot" => {
            let format = if p["format"].as_str() == Some("jpeg") { "jpeg" } else { "png" };
            let mut req = serde_json::json!({
                "screenshot_base64": true,
                "screenshot_format": format,
                "screenshot_quality": p["quality"].as_i64().unwrap_or(85),
                "full_page": p["captureBeyondViewport"].as_bool().unwrap_or(false)
            });
            if p["clip"].is_object() {
                if !cfg!(target_os = "macos") {
                    return Err("screenshot clip is unsupported on this platform".to_string());
                }
                req["screenshot_clip"] = serde_json::json!({
                    "x": p["clip"]["x"].as_f64().unwrap_or(0.0),
                    "y": p["clip"]["y"].as_f64().unwrap_or(0.0),
                    "width": p["clip"]["width"].as_f64().unwrap_or(0.0),
                    "height": p["clip"]["height"].as_f64().unwrap_or(0.0),
                    "scale": p["clip"]["scale"].as_f64().unwrap_or(1.0)
                });
            }
            let resp = t.browser.run(&req)?;
            Ok(done(serde_json::json!({ "data": resp["screenshot_base64"].clone() })))
        }
        "Page.printToPDF" => {
            let mut req = serde_json::json!({
                "pdf_base64": true,
                "landscape": p["landscape"].as_bool().unwrap_or(false)
            });
            if p.get("paperWidth").is_some() || p.get("paperHeight").is_some() {
                if !cfg!(target_os = "macos") {
                    return Err("custom PDF paperWidth/paperHeight are unsupported on this platform".to_string());
                }
            }
            if let Some(w) = p["paperWidth"].as_f64() { req["paper_width"] = serde_json::json!(w); }
            if let Some(h) = p["paperHeight"].as_f64() { req["paper_height"] = serde_json::json!(h); }
            let resp = t.browser.run(&req)?;
            Ok(done(serde_json::json!({ "data": resp["pdf_base64"].clone() })))
        }
        "Page.startScreencast" => {
            t.screencast_active = true;
            t.screencast_format = if p["format"].as_str() == Some("png") { "png".to_string() } else { "jpeg".to_string() };
            t.screencast_quality = p["quality"].as_i64().unwrap_or(80).clamp(1, 100);
            let mut out = done(serde_json::json!({}));
            if let Ok(frame_ev) = capture_screencast_event(t, session) {
                out.after.push(frame_ev);
            }
            Ok(out)
        }
        "Page.stopScreencast" => {
            t.screencast_active = false;
            Ok(done(serde_json::json!({})))
        }
        "Page.screencastFrameAck" => {
            let mut out = done(serde_json::json!({}));
            if t.screencast_active {
                if let Ok(frame_ev) = capture_screencast_event(t, session) {
                    out.after.push(frame_ev);
                }
            }
            Ok(out)
        }
        "Runtime.enable" => {
            let mut out = done(serde_json::json!({}));
            out.before = context_events(t, session);
            Ok(out)
        }
        "Runtime.evaluate" => {
            let expression = p["expression"].as_str().unwrap_or("").to_string();
            let by_value = p["returnByValue"].as_bool().unwrap_or(false);
            let context = runtime_context(t, p, "contextId")?;
            Ok(done(evaluate(t, context, expression.as_str(), by_value, p["awaitPromise"].as_bool().unwrap_or(false))?))
        }
        "Runtime.callFunctionOn" => {
            if p.get("executionContextId").is_some() && p.get("objectId").is_some() { return Err("Specify either executionContextId or objectId".to_string()); }
            let context = runtime_context(t, p, "executionContextId")?;
            let this_ref = match p["objectId"].as_str() { Some(id) => format!("lookup({})", object_number(id)), None => "globalThis".to_string() };
            let body = format!("v=({}).apply({},[{}])", p["functionDeclaration"].as_str().unwrap_or("function(){}"), this_ref, call_args(&p["arguments"], context)?);
            let by_value = p["returnByValue"].as_bool().unwrap_or(false);
            Ok(done(run_remote(t, context, body.as_str(), by_value, p["awaitPromise"].as_bool().unwrap_or(false))?))
        }
        "Runtime.getProperties" => {
            let context = object_context(p["objectId"].as_str().unwrap_or(""));
            let n = object_number(p["objectId"].as_str().unwrap_or(""));
            let script = format!("(function(){{{}{}var o=lookup({});return Object.keys(o).map(function(k){{return{{name:k,value:desc(o[k],false),enumerable:true,configurable:true,writable:true,isOwn:true}}}})}})()", REGISTRY_JS, describe_script(context), n);
            Ok(done(serde_json::json!({ "result": eval_context(t, context, script.as_str())? })))
        }
        "Runtime.releaseObject" => {
            let n = object_number(p["objectId"].as_str().unwrap_or(""));
            let context = object_context(p["objectId"].as_str().unwrap_or(""));
            let _ = eval_context(t, context, format!("(function(){{var R=window.__ck;if(R){{R.ids.delete(R.o[{}]);delete R.o[{}]}}}})()", n, n).as_str())?;
            Ok(done(serde_json::json!({})))
        }
        "DOM.getDocument" => {
            let id = t.browser.eval(node_number_script("document").as_str())?;
            Ok(done(serde_json::json!({ "root": dom_node(id.as_i64().unwrap_or(1)) })))
        }
        "DOM.querySelector" | "DOM.querySelectorAll" => {
            let base = match p["nodeId"].as_i64() { Some(n) => format!("lookup({})", n), None => "document".to_string() };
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
            let context = object_context(p["objectId"].as_str().unwrap_or(""));
            let n = match p["nodeId"].as_i64() { Some(x) => x, None => match p["backendNodeId"].as_i64() { Some(x) => x, None => object_number(p["objectId"].as_str().unwrap_or("")) } };
            let script = format!("(function(){{{}var e=lookup({});if(e.nodeType===9)e=document.documentElement;return e.outerHTML}})()", REGISTRY_JS, n);
            Ok(done(serde_json::json!({ "outerHTML": eval_context(t, context, script.as_str())? })))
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
            t.browser.clear_cookies("")?;
            Ok(done(serde_json::json!({})))
        }
        "Network.deleteCookies" => {
            t.browser.run(&serde_json::json!({}))?;
            let url = p["url"].as_str().unwrap_or("");
            let mut kept = t.browser.jar.clone();
            let name = p["name"].as_str().unwrap_or("");
            let path = p["path"].as_str().unwrap_or("");
            if url.is_empty() {
                kept.remove(name, p["domain"].as_str().unwrap_or(""), path);
            } else {
                for c in t.browser.jar.for_url(url) {
                    if c.name == name && (path.is_empty() || c.path == path) { kept.remove(name, &c.domain, &c.path); }
                }
            }
            let removed = crate::cookies::gone_cookies(&t.browser.jar.cookies, &kept.cookies);
            t.browser.delete_cookies(&removed)?;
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
        "DOM.describeNode" => {
            let expr = node_lookup_expr(p)?;
            let script = format!(
                "(function(){{{}var e={};if(!e)return null;var id=keep(e);var attrs=[];if(e.attributes){{for(var i=0;i<e.attributes.length;i++){{attrs.push(e.attributes[i].name,e.attributes[i].value)}}}}return{{nodeId:id,backendNodeId:id,nodeType:e.nodeType||1,nodeName:e.nodeName||'',localName:e.localName||'',nodeValue:e.nodeValue||'',childNodeCount:e.childNodes?e.childNodes.length:0,attributes:attrs}}}})()",
                REGISTRY_JS, expr
            );
            let node = t.browser.eval(script.as_str())?;
            if node.is_null() { return Err("Could not find node with given id".to_string()); }
            Ok(done(serde_json::json!({ "node": node })))
        }
        "DOM.resolveNode" => {
            let expr = node_lookup_expr(p)?;
            let script = format!(
                "(function(){{{}{}var e={};if(!e)return null;return desc(e,false)}})()",
                REGISTRY_JS, describe_script(0), expr
            );
            let obj = t.browser.eval(script.as_str())?;
            if obj.is_null() { return Err("No node with given id found".to_string()); }
            Ok(done(serde_json::json!({ "object": obj })))
        }
        "DOM.requestNode" => {
            let oid = p["objectId"].as_str().unwrap_or("");
            let n = object_number(oid);
            if n <= 0 { return Err("Invalid objectId".to_string()); }
            Ok(done(serde_json::json!({ "nodeId": n })))
        }
        "DOM.getAttributes" => {
            let expr = node_lookup_expr(p)?;
            let script = format!(
                "(function(){{{}var e={};if(!e||!e.attributes)return null;var a=[];for(var i=0;i<e.attributes.length;i++){{a.push(e.attributes[i].name,e.attributes[i].value)}}return a}})()",
                REGISTRY_JS, expr
            );
            let attrs = t.browser.eval(script.as_str())?;
            if attrs.is_null() { return Err("Node is not an Element".to_string()); }
            Ok(done(serde_json::json!({ "attributes": attrs })))
        }
        "DOM.getBoxModel" => {
            let expr = node_lookup_expr(p)?;
            let script = format!(
                "(function(){{{}var e={};if(!e||typeof e.getBoundingClientRect!=='function')return null;var r=e.getBoundingClientRect();var cs=getComputedStyle(e);var px=function(v){{return parseFloat(v)||0}};var q=function(x,y,w,h){{return[x,y,x+w,y,x+w,y+h,x,y+h]}};var bl=px(cs.borderLeftWidth),br=px(cs.borderRightWidth),bt=px(cs.borderTopWidth),bb=px(cs.borderBottomWidth);var pl=px(cs.paddingLeft),pr=px(cs.paddingRight),pt=px(cs.paddingTop),pb=px(cs.paddingBottom);var ml=px(cs.marginLeft),mr=px(cs.marginRight),mt=px(cs.marginTop),mb=px(cs.marginBottom);var bx=r.left,by=r.top,bw=r.width,bh=r.height;var px0=bx+bl,py0=by+bt,pw=Math.max(0,bw-bl-br),ph=Math.max(0,bh-bt-bb);var cx0=px0+pl,cy0=py0+pt,cw=Math.max(0,pw-pl-pr),ch=Math.max(0,ph-pt-pb);return{{content:q(cx0,cy0,cw,ch),padding:q(px0,py0,pw,ph),border:q(bx,by,bw,bh),margin:q(bx-ml,by-mt,bw+ml+mr,bh+mt+mb),width:Math.round(bw),height:Math.round(bh)}}}})()",
                REGISTRY_JS, expr
            );
            let model = t.browser.eval(script.as_str())?;
            if model.is_null() { return Err("Could not compute box model".to_string()); }
            Ok(done(serde_json::json!({ "model": model })))
        }
        "DOM.getContentQuads" => {
            let expr = node_lookup_expr(p)?;
            let script = format!(
                "(function(){{{}var e={};if(!e||typeof e.getClientRects!=='function')return null;var rs=e.getClientRects();var quads=[];for(var i=0;i<rs.length;i++){{var r=rs[i];if(r.width===0&&r.height===0)continue;quads.push([r.left,r.top,r.right,r.top,r.right,r.bottom,r.left,r.bottom])}}return quads}})()",
                REGISTRY_JS, expr
            );
            let quads = t.browser.eval(script.as_str())?;
            if quads.is_null() { return Err("Could not compute content quads".to_string()); }
            Ok(done(serde_json::json!({ "quads": quads })))
        }
        "DOM.getNodeForLocation" => {
            let x = p["x"].as_f64().unwrap_or(0.0);
            let y = p["y"].as_f64().unwrap_or(0.0);
            let id = t.browser.eval(node_number_script(format!("document.elementFromPoint({},{})", x, y).as_str()).as_str())?;
            let nid = id.as_i64().unwrap_or(0);
            if nid <= 0 { return Err("No node found at given location".to_string()); }
            Ok(done(serde_json::json!({ "backendNodeId": nid, "frameId": t.id.clone(), "nodeId": nid })))
        }
        "DOM.focus" => {
            let expr = node_lookup_expr(p)?;
            let script = format!("(function(){{{}var e={};if(!e||typeof e.focus!=='function')return false;e.focus();return true}})()", REGISTRY_JS, expr);
            let ok = t.browser.eval(script.as_str())?;
            if ok.as_bool() != Some(true) { return Err("Element is not focusable".to_string()); }
            Ok(done(serde_json::json!({})))
        }
        "DOM.scrollIntoViewIfNeeded" => {
            let expr = node_lookup_expr(p)?;
            let script = format!("(function(){{{}var e={};if(!e||typeof e.scrollIntoView!=='function')return false;e.scrollIntoView({{block:'center',inline:'center',behavior:'instant'}});return true}})()", REGISTRY_JS, expr);
            let _ = t.browser.eval(script.as_str())?;
            Ok(done(serde_json::json!({})))
        }
        "DOMStorage.enable" | "DOMStorage.disable" => Ok(done(serde_json::json!({}))),
        "DOMStorage.getDOMStorageItems" => {
            let (origin, is_local) = parse_dom_storage_id(p)?;
            let store = if is_local { "localStorage" } else { "sessionStorage" };
            let script = format!(
                "(() => {{ if (!window.location || window.location.origin !== {}) return null; const s = window.{}; const out = []; for (let i = 0; i < s.length; i++) {{ const k = s.key(i); if (k !== null) out.push([k, String(s.getItem(k) ?? '')]); }} return out; }})()",
                js_string(&origin), store
            );
            let entries = t.browser.eval(script.as_str())?;
            if entries.is_null() { return Err("Frame not found for the given storage id".to_string()); }
            Ok(done(serde_json::json!({ "entries": entries })))
        }
        "DOMStorage.setDOMStorageItem" => {
            let (origin, is_local) = parse_dom_storage_id(p)?;
            let key = p["key"].as_str().ok_or_else(|| "Invalid parameters: key must be a string".to_string())?;
            let val = p["value"].as_str().ok_or_else(|| "Invalid parameters: value must be a string".to_string())?;
            let store = if is_local { "localStorage" } else { "sessionStorage" };
            let script = format!(
                "(() => {{ if (!window.location || window.location.origin !== {}) return false; window.{}.setItem({}, {}); return true; }})()",
                js_string(&origin), store, js_string(key), js_string(val)
            );
            let ok = t.browser.eval(script.as_str())?;
            if ok.as_bool() != Some(true) { return Err("Frame not found for the given storage id".to_string()); }
            Ok(done(serde_json::json!({})))
        }
        "DOMStorage.removeDOMStorageItem" => {
            let (origin, is_local) = parse_dom_storage_id(p)?;
            let key = p["key"].as_str().ok_or_else(|| "Invalid parameters: key must be a string".to_string())?;
            let store = if is_local { "localStorage" } else { "sessionStorage" };
            let script = format!(
                "(() => {{ if (!window.location || window.location.origin !== {}) return false; window.{}.removeItem({}); return true; }})()",
                js_string(&origin), store, js_string(key)
            );
            let ok = t.browser.eval(script.as_str())?;
            if ok.as_bool() != Some(true) { return Err("Frame not found for the given storage id".to_string()); }
            Ok(done(serde_json::json!({})))
        }
        "DOMStorage.clear" => {
            let (origin, is_local) = parse_dom_storage_id(p)?;
            let store = if is_local { "localStorage" } else { "sessionStorage" };
            let script = format!(
                "(() => {{ if (!window.location || window.location.origin !== {}) return false; window.{}.clear(); return true; }})()",
                js_string(&origin), store
            );
            let ok = t.browser.eval(script.as_str())?;
            if ok.as_bool() != Some(true) { return Err("Frame not found for the given storage id".to_string()); }
            Ok(done(serde_json::json!({})))
        }
        "Storage.getStorageState" => {
            let state = t.browser.get_storage_state()?;
            Ok(done(state))
        }
        "Storage.setStorageState" => {
            let state_val = if p["storageState"].is_object() { &p["storageState"] } else { p };
            let (nc, no) = t.browser.set_storage_state(state_val)?;
            Ok(done(serde_json::json!({ "cookies": nc, "origins": no })))
        }
        "Emulation.setEmulatedMedia" => {
            // Preserve existing media type when only features are updated (Puppeteer emulateMediaFeatures).
            if let Some(m) = p.get("media").and_then(|v| v.as_str()) {
                t.emulated_media = m.to_ascii_lowercase();
            }
            if let Some(feats) = p.get("features").and_then(|v| v.as_array()) {
                if feats.is_empty() {
                    t.emulated_features.clear();
                } else {
                    t.emulated_features.clear();
                    for f in feats {
                        if let (Some(name), Some(val)) = (f["name"].as_str(), f["value"].as_str()) {
                            let lname = name.trim().to_ascii_lowercase();
                            let lval = val.trim().to_ascii_lowercase();
                            if !lname.is_empty() && !lval.is_empty() {
                                t.emulated_features.push((lname, lval));
                            }
                        }
                    }
                }
            }
            let color_scheme = t.emulated_features.iter()
                .find(|(k, _)| k == "prefers-color-scheme")
                .map(|(_, v)| v.clone())
                .unwrap_or_default();
            let js = emulated_media_script(t.emulated_media.as_str(), &t.emulated_features);
            if cfg!(target_os = "macos") {
                if !t.media_script_id.is_empty() {
                    let _ = t.browser.run(&serde_json::json!({
                        "document_script": { "identifier": t.media_script_id.clone() },
                        "install_script": false
                    }));
                    t.media_script_id.clear();
                }
                let mut native_req = serde_json::json!({
                    "emulated_media": t.emulated_media.clone(),
                    "emulated_color_scheme": color_scheme,
                    "document_script": { "source": js.clone() },
                    "install_script": true
                });
                if let Ok(r) = t.browser.run(&native_req) {
                    if let Some(id) = r["script_result"]["identifier"].as_str() {
                        t.media_script_id = id.to_string();
                    }
                }
            }
            let _ = t.browser.eval(js.as_str());
            Ok(done(serde_json::json!({})))
        }
        "WebMCP.enable" | "WebMCP.disable" => {
            if method == "WebMCP.enable" { t.browser.ensure_webmcp(); }
            Ok(done(serde_json::json!({})))
        }
        "WebMCP.listTools" => {
            t.browser.ensure_webmcp();
            let v = t.browser.eval(crate::webmcp::DISCOVER_JS)?;
            Ok(done(v))
        }
        "WebMCP.invokeTool" => {
            let tool_name = p["name"].as_str().ok_or_else(|| "missing required parameter 'name'".to_string())?;
            let tool_args = if p["arguments"].is_object() { p["arguments"].clone() } else { serde_json::json!({}) };
            t.browser.ensure_webmcp();
            let js = crate::webmcp::invoke_js(tool_name, &tool_args);
            let v = t.browser.eval(js.as_str())?;
            Ok(done(v))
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

fn context_cookie_method(st: &mut CdpState, cid: &str, method: &str, p: &serde_json::Value) -> Result<Outcome, String> {
    let Some(cidx) = find_context(st, cid) else {
        return Err(format!("Failed to find browser context for id {}", cid));
    };
    match method {
        "Storage.getCookies" | "Network.getCookies" | "Network.getAllCookies" => {
            refresh_isolated_context_jar(st, cidx);
            let mut list: Vec<serde_json::Value> = Vec::new();
            for c in &st.contexts[cidx].jar.cookies {
                list.push(cookie_to_cdp(c));
            }
            Ok(done(serde_json::json!({ "cookies": list })))
        }
        "Storage.setCookies" | "Network.setCookies" | "Network.setCookie" => {
            refresh_isolated_context_jar(st, cidx);
            let items: Vec<serde_json::Value> = match p["cookies"].as_array() {
                Some(a) => a.clone(),
                None => vec![p.clone()],
            };
            let mut fresh: Vec<crate::cookies::Cookie> = Vec::new();
            for item in &items {
                if let Some(c) = cookie_from_cdp(item) {
                    st.contexts[cidx].jar.set(c.clone());
                    fresh.push(c);
                }
            }
            for t in &mut st.targets {
                if t.context_id != cid { continue; }
                t.browser.store_cookies(&fresh);
                if t.browser.sid > 0 {
                    let cval = serde_json::to_value(&fresh).unwrap_or(serde_json::json!([]));
                    t.browser.run(&serde_json::json!({ "cookies": cval }))?;
                }
                apply_cookie_delta(&mut t.context_synced, &fresh, &[]);
            }
            Ok(done(serde_json::json!({ "success": true })))
        }
        "Storage.clearCookies" | "Network.clearBrowserCookies" => {
            st.contexts[cidx].jar.cookies.clear();
            for t in &mut st.targets {
                if t.context_id != cid { continue; }
                t.browser.clear_cookies("")?;
                t.context_synced = t.browser.jar.cookies.clone();
            }
            Ok(done(serde_json::json!({})))
        }
        "Storage.getStorageState" => {
            refresh_isolated_context_jar(st, cidx);
            let mut origins = st.contexts[cidx].storage_origins.clone();
            for t in &mut st.targets {
                if t.context_id != cid || t.browser.sid <= 0 { continue; }
                if let Ok(state) = t.browser.get_storage_state() {
                    if let Some(arr) = state["origins"].as_array() {
                        for item in arr {
                            if let Ok(o) = serde_json::from_value::<crate::storage_state::OriginStorage>(item.clone()) {
                                if let Some(ex) = origins.iter_mut().find(|x| x.origin == o.origin) {
                                    ex.local_storage = o.local_storage;
                                } else {
                                    origins.push(o);
                                }
                            }
                        }
                    }
                }
            }
            Ok(done(crate::storage_state::build_playwright_state(&st.contexts[cidx].jar.cookies, &origins)))
        }
        "Storage.setStorageState" => {
            refresh_isolated_context_jar(st, cidx);
            let state_val = if p["storageState"].is_object() { &p["storageState"] } else { p };
            let (cookies, origins) = crate::storage_state::parse_and_validate(state_val)?;
            for c in &cookies {
                st.contexts[cidx].jar.set(c.clone());
            }
            st.contexts[cidx].storage_origins = origins.clone();
            for t in &mut st.targets {
                if t.context_id != cid { continue; }
                let _ = t.browser.set_storage_state(state_val)?;
                apply_cookie_delta(&mut t.context_synced, &cookies, &[]);
            }
            Ok(done(serde_json::json!({ "cookies": cookies.len(), "origins": origins.len() })))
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
        let explicit_ctx = params["browserContextId"].as_str().unwrap_or("").to_string();
        let is_context_cookie_op = matches!(
            method.as_str(),
            "Storage.getCookies" | "Storage.setCookies" | "Storage.clearCookies" |
            "Storage.getStorageState" | "Storage.setStorageState" |
            "Network.getCookies" | "Network.getAllCookies" | "Network.setCookies" |
            "Network.setCookie" | "Network.clearBrowserCookies"
        );
        if is_context_cookie_op && is_isolated_context(explicit_ctx.as_str()) {
            outcome = context_cookie_method(st, explicit_ctx.as_str(), method.as_str(), &params);
        } else {
            if target_id.is_empty() && (method.starts_with("Storage.") || method.starts_with("Network.")) {
                let def_idx = ensure_default_context_target(st);
                target_id = st.targets[def_idx].id.clone();
            }
            match find_target(st, target_id.as_str()) {
                Some(at) => {
                    let is_cookie_read = matches!(
                        method.as_str(),
                        "Network.getCookies" | "Network.getAllCookies" | "Storage.getCookies" | "Storage.getStorageState"
                    );
                    if is_cookie_read {
                        let cid = st.targets[at].context_id.clone();
                        if is_isolated_context(cid.as_str()) {
                            if let Some(cidx) = find_context(st, cid.as_str()) {
                                refresh_isolated_context_jar(st, cidx);
                            }
                        }
                    }
                    outcome = page_method(&mut st.targets[at], session.as_str(), method.as_str(), &params);
                    if outcome.is_ok() {
                        let may_mutate = matches!(
                            method.as_str(),
                            "Page.navigate" | "Page.reload" | "Page.setDocumentContent" |
                            "Network.setCookies" | "Network.setCookie" | "Storage.setCookies" |
                            "Network.clearBrowserCookies" | "Storage.clearCookies" | "Network.deleteCookies" |
                            "Storage.setStorageState" | "Runtime.evaluate" | "Runtime.callFunctionOn" |
                            "Input.dispatchMouseEvent" | "Input.dispatchKeyEvent" | "Input.insertText"
                        );
                        if may_mutate {
                            sync_isolated_context_from_target(st, at, false);
                        }
                    }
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
    let script = remote_script(inline_body("document.title;").as_str(), true, false, 0);
    assert!(script.contains("v=(\ndocument.title\n)"));
    assert!(!script.contains("eval"));
    assert!(!deferred_start(remote_script(inline_body("fetch('/')").as_str(), true, true, 0).as_str(), "k").contains("eval"));
}

#[test]
fn execution_contexts_survive_only_same_document_moves() {
    let mut st = test_state();
    ensure_default_target(&mut st);
    let t = &mut st.targets[0];
    t.worlds.push("probe".to_string());
    let id = t.context + 1;
    assert_eq!(world_name(t, id).unwrap(), "probe");
    assert_eq!(object_context("ck-2:7"), id);
    assert_eq!(object_number("ck-2:7"), 7);
    let _ = navigation_events(t, "", true);
    assert_eq!(world_name(t, id).unwrap(), "probe");
    let _ = navigation_events(t, "", false);
    assert!(world_name(t, id).is_err());
    assert_eq!(world_name(t, t.context + 1).unwrap(), "probe");
}


#[test]
fn browser_contexts_are_isolated_and_tracked() {
    let mut st = test_state();
    let create_frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.createBrowserContext\",\"params\":{}}");
    let created: serde_json::Value = serde_json::from_str(&create_frames[0]).unwrap();
    let cid = created["result"]["browserContextId"].as_str().unwrap().to_string();
    assert!(!cid.is_empty());

    let list_frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":2,\"method\":\"Target.getBrowserContexts\",\"params\":{}}");
    let listed: serde_json::Value = serde_json::from_str(&list_frames[0]).unwrap();
    assert_eq!(listed["result"]["browserContextIds"].as_array().unwrap().len(), 1);

    let t_frames = handle_message(&mut st, 1, "/devtools/browser/x", &format!("{{\"id\":3,\"method\":\"Target.createTarget\",\"params\":{{\"url\":\"about:blank\",\"browserContextId\":\"{}\"}}}}", cid));
    let t_res: serde_json::Value = serde_json::from_str(t_frames.last().unwrap()).unwrap();
    let tid = t_res["result"]["targetId"].as_str().unwrap().to_string();
    let idx = find_target(&st, &tid).unwrap();
    // Isolated context targets must have an empty disk jar path so they never leak to/from disk.
    assert!(st.targets[idx].browser.jar_path.is_empty());

    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &format!("{{\"id\":4,\"method\":\"Target.disposeBrowserContext\",\"params\":{{\"browserContextId\":\"{}\"}}}}", cid));
    assert!(find_target(&st, &tid).is_none());
    assert!(st.contexts.is_empty());
}

#[test]
fn close_target_emits_detached_before_destroyed_and_advertises_new_domains() {
    let mut st = test_state();
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"flatten\":true}}");
    let tid = st.targets[0].id.clone();
    let entry = list_entry(&st, 0);
    assert!(entry["devtoolsFrontendUrl"].as_str().unwrap().contains("devtools://devtools/bundled/inspector.html"));

    let frames = handle_message(&mut st, 1, "/devtools/browser/x", &format!("{{\"id\":2,\"method\":\"Target.closeTarget\",\"params\":{{\"targetId\":\"{}\"}}}}", tid));
    assert_eq!(frames.len(), 3);
    assert!(frames[1].contains("Target.detachedFromTarget"));
    assert!(frames[2].contains("Target.targetDestroyed"));

    let doms = domains();
    let names: Vec<&str> = doms["domains"].as_array().unwrap().iter().filter_map(|d| d["domain"].as_str()).collect();
    assert!(names.contains(&"DOMStorage"));
    assert!(names.contains(&"WebMCP"));
}


#[test]
fn live_cdp_dom_emulation_screencast_and_webmcp() {
    if !crate::render::is_available() { return; }
    let mut st = test_state();
    let attach_frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"flatten\":true}}");
    let attached: serde_json::Value = serde_json::from_str(&attach_frames[0]).unwrap();
    let sid = attached["params"]["sessionId"].as_str().unwrap().to_string();

    let html = r#"<!doctype html><html><head><title>KitesurfWins</title><style>#box{position:absolute;left:10px;top:20px;width:120px;height:60px;padding:4px;border:2px solid #000;}</style><script>
      if (navigator.modelContext) {
        navigator.modelContext.registerTool({
          name: 'add_nums',
          description: 'Adds a and b',
          inputSchema: { type: 'object', properties: { a: { type: 'number' }, b: { type: 'number' } }, required: ['a', 'b'] },
          execute: async ({ a, b }) => ({ sum: a + b })
        });
      }
    </script></head><body><div id="box" data-k="v1" tabindex="0">hello</div><form toolname="search_items" tooldescription="Search catalog"><input name="q" type="text" required /><select name="cat"><option value="all">All</option><option value="books">Books</option></select></form></body></html>"#;

    let set_doc = serde_json::json!({ "id": 2, "sessionId": sid, "method": "Page.setDocumentContent", "params": { "html": html } }).to_string();
    let doc_frames = handle_message(&mut st, 1, "/devtools/browser/x", &set_doc);
    assert!(doc_frames.iter().any(|f| f.contains("Page.loadEventFired")));

    let res_tree = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 3, "sessionId": sid, "method": "Page.getResourceTree", "params": {} }).to_string());
    assert!(res_tree[0].contains("frameTree"));

    let q_frames = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 4, "sessionId": sid, "method": "DOM.querySelector", "params": { "selector": "#box" } }).to_string());
    let q_res: serde_json::Value = serde_json::from_str(&q_frames[0]).unwrap();
    let nid = q_res["result"]["nodeId"].as_i64().unwrap();
    assert!(nid > 0);

    let desc_frames = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 5, "sessionId": sid, "method": "DOM.describeNode", "params": { "nodeId": nid } }).to_string());
    let desc_v: serde_json::Value = serde_json::from_str(&desc_frames[0]).unwrap();
    assert_eq!(desc_v["result"]["node"]["localName"].as_str(), Some("div"));

    let box_frames = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 6, "sessionId": sid, "method": "DOM.getBoxModel", "params": { "nodeId": nid } }).to_string());
    let box_v: serde_json::Value = serde_json::from_str(&box_frames[0]).unwrap();
    assert!(box_v["result"]["model"]["width"].as_i64().unwrap() >= 120);

    let quad_frames = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 7, "sessionId": sid, "method": "DOM.getContentQuads", "params": { "nodeId": nid } }).to_string());
    let quad_v: serde_json::Value = serde_json::from_str(&quad_frames[0]).unwrap();
    assert!(!quad_v["result"]["quads"].as_array().unwrap().is_empty());

    let res_node = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 8, "sessionId": sid, "method": "DOM.resolveNode", "params": { "nodeId": nid } }).to_string());
    let res_v: serde_json::Value = serde_json::from_str(&res_node[0]).unwrap();
    let oid = res_v["result"]["object"]["objectId"].as_str().unwrap().to_string();
    let req_node = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 9, "sessionId": sid, "method": "DOM.requestNode", "params": { "objectId": oid } }).to_string());
    let req_v: serde_json::Value = serde_json::from_str(&req_node[0]).unwrap();
    assert_eq!(req_v["result"]["nodeId"].as_i64(), Some(nid));

    // Emulation.setEmulatedMedia preserves media when only features are updated
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 10, "sessionId": sid, "method": "Emulation.setEmulatedMedia", "params": { "media": "print" } }).to_string());
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 11, "sessionId": sid, "method": "Emulation.setEmulatedMedia", "params": { "features": [{ "name": "prefers-color-scheme", "value": "dark" }] } }).to_string());
    let mm = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 12, "sessionId": sid, "method": "Runtime.evaluate", "params": { "expression": "({ print: matchMedia('print').matches, dark: matchMedia('(prefers-color-scheme: dark)').matches })", "returnByValue": true } }).to_string());
    let mm_v: serde_json::Value = serde_json::from_str(&mm[0]).unwrap();
    assert_eq!(mm_v["result"]["result"]["value"]["print"].as_bool(), Some(true));
    assert_eq!(mm_v["result"]["result"]["value"]["dark"].as_bool(), Some(true));

    // Clipped screenshot + landscape PDF + Screencast
    let clip_ss = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 13, "sessionId": sid, "method": "Page.captureScreenshot", "params": { "format": "png", "clip": { "x": 10, "y": 20, "width": 120, "height": 60 } } }).to_string());
    let clip_v: serde_json::Value = serde_json::from_str(&clip_ss[0]).unwrap();
    assert!(clip_v["result"]["data"].as_str().unwrap().len() > 50);

    let pdf_r = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 14, "sessionId": sid, "method": "Page.printToPDF", "params": { "landscape": true, "paperWidth": 8.5, "paperHeight": 11.0 } }).to_string());
    let pdf_v: serde_json::Value = serde_json::from_str(&pdf_r[0]).unwrap();
    assert!(pdf_v["result"]["data"].as_str().unwrap().len() > 100);

    let sc = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 15, "sessionId": sid, "method": "Page.startScreencast", "params": { "format": "jpeg", "quality": 70 } }).to_string());
    assert!(sc.iter().any(|f| f.contains("Page.screencastFrame")));
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 16, "sessionId": sid, "method": "Page.stopScreencast", "params": {} }).to_string());

    // WebMCP discovery (imperative + declarative) and invocation
    let tools_r = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 17, "sessionId": sid, "method": "WebMCP.listTools", "params": {} }).to_string());
    let tools_v: serde_json::Value = serde_json::from_str(&tools_r[0]).unwrap();
    let tools = tools_v["result"]["tools"].as_array().unwrap();
    assert!(tools.iter().any(|t| t["name"].as_str() == Some("search_items") && t["kind"].as_str() == Some("declarative")));
    if cfg!(target_os = "macos") {
        assert!(tools.iter().any(|t| t["name"].as_str() == Some("add_nums") && t["kind"].as_str() == Some("imperative")));
        let inv = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 18, "sessionId": sid, "method": "WebMCP.invokeTool", "params": { "name": "add_nums", "arguments": { "a": 7, "b": 35 } } }).to_string());
        let inv_v: serde_json::Value = serde_json::from_str(&inv[0]).unwrap();
        assert_eq!(inv_v["result"]["result"]["sum"].as_i64(), Some(42));
    }
    let dec = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 19, "sessionId": sid, "method": "WebMCP.invokeTool", "params": { "name": "search_items", "arguments": { "q": "clackium", "cat": "books" } } }).to_string());
    let dec_v: serde_json::Value = serde_json::from_str(&dec[0]).unwrap();
    assert_eq!(dec_v["result"]["ok"].as_bool(), Some(true));

    for t in &mut st.targets { t.browser.close(); }
}


#[test]
fn live_cdp_dom_storage_crud_and_partition_rejection() {
    if !crate::render::is_available() { return; }
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let origin = format!("http://127.0.0.1:{}", port);
    let url = format!("{}/", origin);
    let handle = std::thread::spawn(move || {
        use std::io::{Read, Write};
        if let Ok((mut s, _)) = listener.accept() {
            let mut buf = [0u8; 2048];
            let _ = s.read(&mut buf);
            let html = "<!doctype html><html><head><title>DS</title></head><body>ok</body></html>";
            let resp = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", html.len(), html);
            let _ = s.write_all(resp.as_bytes());
        }
    });

    let mut st = test_state();
    let attach_frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"flatten\":true}}");
    let attached: serde_json::Value = serde_json::from_str(&attach_frames[0]).unwrap();
    let sid = attached["params"]["sessionId"].as_str().unwrap().to_string();

    let nav_frames = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 2, "sessionId": sid, "method": "Page.navigate", "params": { "url": url } }).to_string());
    let nav_v: serde_json::Value = serde_json::from_str(&nav_frames[0]).unwrap();
    assert_eq!(nav_v["result"]["isDownload"].as_bool(), Some(false));

    let storage_id = serde_json::json!({ "securityOrigin": origin.clone(), "isLocalStorage": true });
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 3, "sessionId": sid, "method": "DOMStorage.setDOMStorageItem", "params": { "storageId": storage_id, "key": "k1", "value": "v1" } }).to_string());
    let got = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 4, "sessionId": sid, "method": "DOMStorage.getDOMStorageItems", "params": { "storageId": storage_id } }).to_string());
    let got_v: serde_json::Value = serde_json::from_str(&got[0]).unwrap();
    assert_eq!(got_v["result"]["entries"], serde_json::json!([["k1", "v1"]]));

    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 5, "sessionId": sid, "method": "DOMStorage.removeDOMStorageItem", "params": { "storageId": storage_id, "key": "k1" } }).to_string());
    let after_rm = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 6, "sessionId": sid, "method": "DOMStorage.getDOMStorageItems", "params": { "storageId": storage_id } }).to_string());
    let after_v: serde_json::Value = serde_json::from_str(&after_rm[0]).unwrap();
    assert_eq!(after_v["result"]["entries"], serde_json::json!([]));

    // Partitioned storage keys must be rejected cleanly.
    let part = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({ "id": 7, "sessionId": sid, "method": "DOMStorage.getDOMStorageItems", "params": { "storageId": { "storageKey": format!("{}^0https://other.test", origin), "isLocalStorage": true } } }).to_string());
    assert!(part[0].contains("Partitioned storage keys are not supported"));

    for t in &mut st.targets { t.browser.close(); }
    let _ = handle.join();
}


#[test]
fn browser_context_cookie_isolation_sibling_sharing_and_dispose_events() {
    let dir = format!("{}/clackium-cdp-iso-{}", std::env::temp_dir().display(), crate::mcp::random_id());
    let jar_path = format!("{}/cookies.json", dir);
    let mut disk_jar = crate::cookies::CookieJar::new();
    let seed = crate::cookies::CookieJar::from_json(r#"[{"name":"disk_auth","value":"secret","domain":"example.test","path":"/"}]"#).unwrap();
    disk_jar.set(seed[0].clone());
    disk_jar.save(jar_path.as_str()).unwrap();

    let mut st = new_state("127.0.0.1:9222", jar_path.as_str());
    // Default target exists with disk cookie.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"flatten\":true}}");

    // Create isolated context + two sibling pages inside it.
    let c_frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":2,\"method\":\"Target.createBrowserContext\",\"params\":{}}");
    let cid = serde_json::from_str::<serde_json::Value>(&c_frames[0]).unwrap()["result"]["browserContextId"].as_str().unwrap().to_string();

    let t1_f = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":3,"method":"Target.createTarget","params":{"url":"about:blank","browserContextId":cid}}).to_string());
    let sid1 = serde_json::from_str::<serde_json::Value>(&t1_f[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();
    let t2_f = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":4,"method":"Target.createTarget","params":{"url":"about:blank","browserContextId":cid}}).to_string());
    let sid2 = serde_json::from_str::<serde_json::Value>(&t2_f[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();

    // Isolated context must NOT see disk_auth.
    let got0 = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":5,"method":"Storage.getCookies","params":{"browserContextId":cid}}).to_string());
    let got0_v: serde_json::Value = serde_json::from_str(&got0[0]).unwrap();
    assert_eq!(got0_v["result"]["cookies"].as_array().unwrap().len(), 0);

    // Setting cookies on the isolated context reaches both sibling pages and never writes to disk.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 6, "method": "Storage.setCookies",
        "params": { "browserContextId": cid, "cookies": [{ "name": "iso_tok", "value": "v1", "domain": "example.test", "path": "/" }] }
    }).to_string());
    let got_t1 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":7,"sessionId":sid1,"method":"Network.getCookies","params":{}}).to_string())[0]).unwrap();
    let got_t2 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":8,"sessionId":sid2,"method":"Network.getCookies","params":{}}).to_string())[0]).unwrap();
    assert_eq!(got_t1["result"]["cookies"][0]["name"].as_str(), Some("iso_tok"));
    assert_eq!(got_t2["result"]["cookies"][0]["name"].as_str(), Some("iso_tok"));

    // Setting a cookie via page 1 syncs to page 2 in the same context.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 9, "sessionId": sid1, "method": "Network.setCookie",
        "params": { "name": "from_p1", "value": "ok", "domain": "example.test", "path": "/" }
    }).to_string());
    let got_t2b = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":10,"sessionId":sid2,"method":"Network.getCookies","params":{}}).to_string())[0]).unwrap();
    assert!(got_t2b["result"]["cookies"].as_array().unwrap().iter().any(|c| c["name"].as_str() == Some("from_p1")));

    // Clearing the isolated context clears both siblings and leaves disk jar untouched.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":11,"method":"Storage.clearCookies","params":{"browserContextId":cid}}).to_string());
    let after_disk = crate::cookies::CookieJar::load(jar_path.as_str());
    assert_eq!(after_disk.cookies.len(), 1);
    assert_eq!(after_disk.cookies[0].name, "disk_auth");

    // Unknown browserContextId returns an error.
    let bad_ctx = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":12,\"method\":\"Storage.getCookies\",\"params\":{\"browserContextId\":\"nonexistent\"}}");
    assert!(bad_ctx[0].contains("Failed to find browser context"));

    // Disposing the context emits detachedFromTarget before targetDestroyed for its targets.
    let disp = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":13,"method":"Target.disposeBrowserContext","params":{"browserContextId":cid}}).to_string());
    let det_pos = disp.iter().position(|f| f.contains("Target.detachedFromTarget")).unwrap();
    let dst_pos = disp.iter().position(|f| f.contains("Target.targetDestroyed")).unwrap();
    assert!(det_pos < dst_pos);

    for t in &mut st.targets { t.browser.close(); }
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn live_scrolled_clip_pdf_media_and_set_content() {
    if !crate::render::is_available() || !cfg!(target_os = "macos") { return; }
    let mut st = test_state();
    let attach_frames = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.setAutoAttach\",\"params\":{\"autoAttach\":true,\"flatten\":true}}");
    let sid = serde_json::from_str::<serde_json::Value>(&attach_frames[0]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();

    let html = r#"<!doctype html><html><head><style>
      body { margin: 0; height: 2400px; background: #fff; }
      #top { position: absolute; top: 0; left: 0; width: 200px; height: 200px; background: rgb(255,0,0); }
      #deep { position: absolute; top: 1100px; left: 0; width: 200px; height: 200px; background: rgb(0,0,255); }
      #printed { color: rgb(10, 20, 30); }
      @media print { #printed { color: rgb(200, 10, 10); } }
    </style></head><body><div id="top">top</div><div id="deep">deep</div><div id="printed">p</div></body></html>"#;
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":2,"sessionId":sid,"method":"Page.setDocumentContent","params":{"html":html}}).to_string());

    // Scroll to y=1100 and capture clips at both y=0 and y=1100 (document coordinates); scroll must be restored.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":3,"sessionId":sid,"method":"Runtime.evaluate","params":{"expression":"window.scrollTo(0, 1100)","returnByValue":true}}).to_string());
    let c0 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":4,"sessionId":sid,"method":"Page.captureScreenshot","params":{"format":"png","clip":{"x":0,"y":0,"width":100,"height":100,"scale":1}}}).to_string())[0]).unwrap();
    assert!(c0["result"]["data"].as_str().unwrap().len() > 50);
    let c1 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":5,"sessionId":sid,"method":"Page.captureScreenshot","params":{"format":"png","clip":{"x":0,"y":1100,"width":100,"height":100,"scale":2}}}).to_string())[0]).unwrap();
    assert!(c1["result"]["data"].as_str().unwrap().len() > 50);
    let sy = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":6,"sessionId":sid,"method":"Runtime.evaluate","params":{"expression":"window.scrollY","returnByValue":true}}).to_string())[0]).unwrap();
    assert_eq!(sy["result"]["result"]["value"].as_f64(), Some(1100.0));

    // Emulation.setEmulatedMedia: AND logic, native @media print, valueless feature, and empty-value clear.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":7,"sessionId":sid,"method":"Emulation.setEmulatedMedia","params":{"media":"print","features":[{"name":"prefers-color-scheme","value":"dark"},{"name":"prefers-reduced-motion","value":"reduce"}]}}).to_string());
    let em_v = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":8,"sessionId":sid,"method":"Runtime.evaluate","params":{"expression":"({ p: matchMedia('print').matches, screenAndDark: matchMedia('screen and (prefers-color-scheme: dark)').matches, printAndDark: matchMedia('print and (prefers-color-scheme: dark)').matches, rmBool: matchMedia('(prefers-reduced-motion)').matches, cssPrint: getComputedStyle(document.getElementById('printed')).color })","returnByValue":true}}).to_string())[0]).unwrap();
    let ev = &em_v["result"]["result"]["value"];
    assert_eq!(ev["p"].as_bool(), Some(true));
    assert_eq!(ev["screenAndDark"].as_bool(), Some(false));
    assert_eq!(ev["printAndDark"].as_bool(), Some(true));
    assert_eq!(ev["rmBool"].as_bool(), Some(true));
    assert_eq!(ev["cssPrint"].as_str(), Some("rgb(200, 10, 10)"));

    // Empty feature value clears override.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":9,"sessionId":sid,"method":"Emulation.setEmulatedMedia","params":{"features":[{"name":"prefers-color-scheme","value":""}]}}).to_string());
    let clr_v = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":10,"sessionId":sid,"method":"Runtime.evaluate","params":{"expression":"matchMedia('(prefers-color-scheme: dark)').matches || matchMedia('(prefers-color-scheme: light)').matches","returnByValue":true}}).to_string())[0]).unwrap();
    assert_eq!(clr_v["result"]["result"]["value"].as_bool(), Some(true));

    for t in &mut st.targets { t.browser.close(); }
}


#[test]
fn live_isolated_context_page_deletion_timer_update_tall_clip_and_live_url_set_content() {
    if !crate::render::is_available() || !cfg!(target_os = "macos") { return; }
    use std::io::{Read, Write};

    // Two distinct loopback origins (different ports) to verify live URL in Page.setDocumentContent + sibling cookie sync.
    let spawn_srv = |body: &'static str| -> (u16, std::sync::Arc<std::sync::atomic::AtomicBool>, std::thread::JoinHandle<()>) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let stop_c = stop.clone();
        let h = std::thread::spawn(move || {
            while !stop_c.load(std::sync::atomic::Ordering::SeqCst) {
                if let Ok((mut s, _)) = listener.accept() {
                    if stop_c.load(std::sync::atomic::Ordering::SeqCst) { break; }
                    std::thread::spawn(move || {
                        let _ = s.set_read_timeout(Some(std::time::Duration::from_secs(2)));
                        let mut buf = [0u8; 1024];
                        let _ = s.read(&mut buf);
                        let resp = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
                        let _ = s.write_all(resp.as_bytes());
                    });
                }
            }
        });
        (port, stop, h)
    };

    let (port1, stop1, h1) = spawn_srv("<!doctype html><html><body style='margin:0;height:5000px;background:#eef'>origin1</body></html>");
    let (port2, stop2, h2) = spawn_srv("<!doctype html><html><body>origin2</body></html>");
    let url1 = format!("http://127.0.0.1:{}/a", port1);
    let url2 = format!("http://127.0.0.1:{}/b", port2);

    let mut st = test_state();
    let c_f = handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.createBrowserContext\",\"params\":{}}");
    let cid = serde_json::from_str::<serde_json::Value>(&c_f[0]).unwrap()["result"]["browserContextId"].as_str().unwrap().to_string();

    let t1_f = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":2,"method":"Target.createTarget","params":{"url":url1,"browserContextId":cid}}).to_string());
    let sid1 = serde_json::from_str::<serde_json::Value>(&t1_f[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();
    let t2_f = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":3,"method":"Target.createTarget","params":{"url":url1,"browserContextId":cid}}).to_string());
    let sid2 = serde_json::from_str::<serde_json::Value>(&t2_f[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();

    // Seed auth=1 and v=old in context via Storage.setCookies.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 4, "method": "Storage.setCookies",
        "params": {
            "browserContextId": cid,
            "cookies": [
                { "name": "auth", "value": "1", "domain": "127.0.0.1", "path": "/" },
                { "name": "v", "value": "old", "domain": "127.0.0.1", "path": "/" }
            ]
        }
    }).to_string());

    // Page 1 deletes auth via document.cookie and updates v=new asynchronously via setTimeout.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 5, "sessionId": sid1, "method": "Runtime.evaluate",
        "params": { "expression": "document.cookie='auth=;max-age=0;path=/'; setTimeout(() => { document.cookie='v=new;path=/'; }, 20);", "returnByValue": true }
    }).to_string());
    std::thread::sleep(std::time::Duration::from_millis(80));

    // Context Storage.getCookies must reflect BOTH deletion of auth and update v=new (not stale v=old from page 2).
    let ctx_cookies = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":6,"method":"Storage.getCookies","params":{"browserContextId":cid}}).to_string())[0]).unwrap();
    let arr = ctx_cookies["result"]["cookies"].as_array().unwrap();
    assert!(!arr.iter().any(|c| c["name"].as_str() == Some("auth")), "deleted cookie resurfaced: {:?}", arr);
    assert!(arr.iter().any(|c| c["name"].as_str() == Some("v") && c["value"].as_str() == Some("new")), "stale cookie won: {:?}", arr);

    // Sibling page 2 must also see the updated state (auth gone, v=new).
    let p2_cookies = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":7,"sessionId":sid2,"method":"Network.getCookies","params":{}}).to_string())[0]).unwrap();
    let arr2 = p2_cookies["result"]["cookies"].as_array().unwrap();
    assert!(!arr2.iter().any(|c| c["name"].as_str() == Some("auth")), "deleted cookie remained on sibling: {:?}", arr2);
    assert!(arr2.iter().any(|c| c["name"].as_str() == Some("v") && c["value"].as_str() == Some("new")), "updated cookie missing on sibling: {:?}", arr2);

    // Tall clip (1280x3000 on 5000px page) must succeed via tiled capture.
    let tall = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 8, "sessionId": sid1, "method": "Page.captureScreenshot",
        "params": { "format": "png", "clip": { "x": 0, "y": 0, "width": 1280, "height": 3000, "scale": 1 } }
    }).to_string())[0]).unwrap();
    assert!(tall["result"]["data"].as_str().map_or(false, |d| d.len() > 200), "tall clip failed: {:?}", tall);

    // Page-initiated location.href move to port2, then Page.setDocumentContent must preserve port2 origin!
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 9, "sessionId": sid1, "method": "Runtime.evaluate",
        "params": { "expression": format!("location.href = '{}'", url2), "returnByValue": true }
    }).to_string());
    std::thread::sleep(std::time::Duration::from_millis(250));
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 10, "sessionId": sid1, "method": "Page.setDocumentContent",
        "params": { "html": "<!doctype html><html><body>replaced</body></html>" }
    }).to_string());
    let orig_after = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 11, "sessionId": sid1, "method": "Runtime.evaluate",
        "params": { "expression": "location.origin", "returnByValue": true }
    }).to_string())[0]).unwrap();
    assert_eq!(orig_after["result"]["result"]["value"].as_str(), Some(format!("http://127.0.0.1:{}", port2).as_str()));

    for t in &mut st.targets { t.browser.close(); }
    stop1.store(true, std::sync::atomic::Ordering::SeqCst);
    stop2.store(true, std::sync::atomic::Ordering::SeqCst);
    let _ = std::net::TcpStream::connect(format!("127.0.0.1:{}", port1));
    let _ = std::net::TcpStream::connect(format!("127.0.0.1:{}", port2));
    let _ = h1.join();
    let _ = h2.join();
}


#[test]
fn live_dual_tab_concurrent_cookie_updates_and_deletions_preserve_both() {
    if !crate::render::is_available() || !cfg!(target_os = "macos") { return; }
    use std::io::{Read, Write};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let stop_c = stop.clone();
    let h = std::thread::spawn(move || {
        while !stop_c.load(std::sync::atomic::Ordering::SeqCst) {
            if let Ok((mut s, _)) = listener.accept() {
                if stop_c.load(std::sync::atomic::Ordering::SeqCst) { break; }
                std::thread::spawn(move || {
                    let _ = s.set_read_timeout(Some(std::time::Duration::from_secs(2)));
                    let mut buf = [0u8; 1024];
                    let _ = s.read(&mut buf);
                    let body = "<!doctype html><body>dual</body>";
                    let resp = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
                    let _ = s.write_all(resp.as_bytes());
                });
            }
        }
    });
    let url = format!("http://127.0.0.1:{}/", port);
    let mut st = test_state();
    let cid = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.createBrowserContext\",\"params\":{}}")[0]).unwrap()["result"]["browserContextId"].as_str().unwrap().to_string();
    let sid1 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":2,"method":"Target.createTarget","params":{"url":url,"browserContextId":cid}}).to_string())[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();
    let sid2 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":3,"method":"Target.createTarget","params":{"url":url,"browserContextId":cid}}).to_string())[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();

    // Start with gone=1 in the context.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 4, "method": "Storage.setCookies",
        "params": { "browserContextId": cid, "cookies": [{ "name": "gone", "value": "1", "domain": "127.0.0.1", "path": "/" }] }
    }).to_string());

    // Tab 1 schedules a=1 on a timer; Tab 2 schedules b=1 and deletes gone on a timer.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 5, "sessionId": sid1, "method": "Runtime.evaluate",
        "params": { "expression": "setTimeout(() => { document.cookie='a=1;path=/'; }, 20);", "returnByValue": true }
    }).to_string());
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 6, "sessionId": sid2, "method": "Runtime.evaluate",
        "params": { "expression": "setTimeout(() => { document.cookie='b=1;path=/'; document.cookie='gone=;max-age=0;path=/'; }, 20);", "returnByValue": true }
    }).to_string());
    std::thread::sleep(std::time::Duration::from_millis(90));

    // Context + both tabs must converge to {a=1, b=1} with gone deleted.
    let ctx_v = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":7,"method":"Storage.getCookies","params":{"browserContextId":cid}}).to_string())[0]).unwrap();
    let arr = ctx_v["result"]["cookies"].as_array().unwrap();
    assert!(arr.iter().any(|c| c["name"].as_str() == Some("a") && c["value"].as_str() == Some("1")), "missing a: {:?}", arr);
    assert!(arr.iter().any(|c| c["name"].as_str() == Some("b") && c["value"].as_str() == Some("1")), "missing b: {:?}", arr);
    assert!(!arr.iter().any(|c| c["name"].as_str() == Some("gone")), "gone survived: {:?}", arr);

    // Pending page cookie p=1 must survive a context-level Storage.setCookies call.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 8, "sessionId": sid1, "method": "Runtime.evaluate",
        "params": { "expression": "setTimeout(() => { document.cookie='p=1;path=/'; }, 15);", "returnByValue": true }
    }).to_string());
    std::thread::sleep(std::time::Duration::from_millis(70));
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({
        "id": 9, "method": "Storage.setCookies",
        "params": { "browserContextId": cid, "cookies": [{ "name": "extra", "value": "2", "domain": "127.0.0.1", "path": "/" }] }
    }).to_string());
    let ctx_v2 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":10,"method":"Storage.getCookies","params":{"browserContextId":cid}}).to_string())[0]).unwrap();
    let arr2 = ctx_v2["result"]["cookies"].as_array().unwrap();
    assert!(arr2.iter().any(|c| c["name"].as_str() == Some("p") && c["value"].as_str() == Some("1")), "pending p lost: {:?}", arr2);
    assert!(arr2.iter().any(|c| c["name"].as_str() == Some("extra") && c["value"].as_str() == Some("2")), "extra missing: {:?}", arr2);

    for t in &mut st.targets { t.browser.close(); }
    stop.store(true, std::sync::atomic::Ordering::SeqCst);
    let _ = std::net::TcpStream::connect(format!("127.0.0.1:{}", port));
    let _ = h.join();
}


#[test]
fn live_click_set_cookie_survives_tab_open_and_tab_close_in_isolated_context() {
    if !crate::render::is_available() || !cfg!(target_os = "macos") { return; }
    use std::io::{Read, Write};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let stop_c = stop.clone();
    let h = std::thread::spawn(move || {
        while !stop_c.load(std::sync::atomic::Ordering::SeqCst) {
            if let Ok((mut s, _)) = listener.accept() {
                if stop_c.load(std::sync::atomic::Ordering::SeqCst) { break; }
                std::thread::spawn(move || {
                    let _ = s.set_read_timeout(Some(std::time::Duration::from_secs(2)));
                    let mut buf = [0u8; 2048];
                    let n = s.read(&mut buf).unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    let body = if req.contains("/echo") {
                        let cookie_hdr = req.lines().find(|l| l.to_ascii_lowercase().starts_with("cookie:")).unwrap_or("");
                        format!("<!doctype html><body><pre id='c'>{}</pre></body>", cookie_hdr)
                    } else {
                        "<!doctype html><body style='margin:0'><button id='b1' style='position:absolute;left:0;top:0;width:100px;height:40px' onclick=\"document.cookie='login=1;path=/'\">L1</button><button id='b2' style='position:absolute;left:0;top:50px;width:100px;height:40px' onclick=\"document.cookie='login2=2;path=/'\">L2</button></body>".to_string()
                    };
                    let resp = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
                    let _ = s.write_all(resp.as_bytes());
                });
            }
        }
    });
    let base = format!("http://127.0.0.1:{}/", port);
    let echo = format!("http://127.0.0.1:{}/echo", port);
    let mut st = test_state();
    let cid = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", "{\"id\":1,\"method\":\"Target.createBrowserContext\",\"params\":{}}")[0]).unwrap()["result"]["browserContextId"].as_str().unwrap().to_string();
    let t1_f = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":2,"method":"Target.createTarget","params":{"url":base,"browserContextId":cid}}).to_string());
    let sid1 = serde_json::from_str::<serde_json::Value>(&t1_f[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();
    let tid1 = serde_json::from_str::<serde_json::Value>(t1_f.last().unwrap()).unwrap()["result"]["targetId"].as_str().unwrap().to_string();

    // Flow 1: click button 1 to set login=1, then open tab 2 directly to /echo and check it sent login=1.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":3,"sessionId":sid1,"method":"Input.dispatchMouseEvent","params":{"type":"mousePressed","x":20,"y":20,"button":"left"}}).to_string());
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":4,"sessionId":sid1,"method":"Input.dispatchMouseEvent","params":{"type":"mouseReleased","x":20,"y":20,"button":"left"}}).to_string());
    let t2_f = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":5,"method":"Target.createTarget","params":{"url":echo,"browserContextId":cid}}).to_string());
    let sid2 = serde_json::from_str::<serde_json::Value>(&t2_f[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();
    let c2 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":6,"sessionId":sid2,"method":"Runtime.evaluate","params":{"expression":"document.getElementById('c').textContent","returnByValue":true}}).to_string())[0]).unwrap();
    assert!(c2["result"]["result"]["value"].as_str().unwrap_or("").contains("login=1"), "tab 2 missed login=1: {:?}", c2);

    // Flow 2: click button 2 on tab 1 to set login2=2, close tab 1 immediately, then open tab 3 to /echo and check it sent login2=2.
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":7,"sessionId":sid1,"method":"Input.dispatchMouseEvent","params":{"type":"mousePressed","x":20,"y":70,"button":"left"}}).to_string());
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":8,"sessionId":sid1,"method":"Input.dispatchMouseEvent","params":{"type":"mouseReleased","x":20,"y":70,"button":"left"}}).to_string());
    let _ = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":9,"method":"Target.closeTarget","params":{"targetId":tid1}}).to_string());
    let t3_f = handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":10,"method":"Target.createTarget","params":{"url":echo,"browserContextId":cid}}).to_string());
    let sid3 = serde_json::from_str::<serde_json::Value>(&t3_f[1]).unwrap()["params"]["sessionId"].as_str().unwrap().to_string();
    let c3 = serde_json::from_str::<serde_json::Value>(&handle_message(&mut st, 1, "/devtools/browser/x", &serde_json::json!({"id":11,"sessionId":sid3,"method":"Runtime.evaluate","params":{"expression":"document.getElementById('c').textContent","returnByValue":true}}).to_string())[0]).unwrap();
    assert!(c3["result"]["result"]["value"].as_str().unwrap_or("").contains("login2=2"), "tab 3 missed login2=2 after close: {:?}", c3);

    for t in &mut st.targets { t.browser.close(); }
    stop.store(true, std::sync::atomic::Ordering::SeqCst);
    let _ = std::net::TcpStream::connect(format!("127.0.0.1:{}", port));
    let _ = h.join();
}
