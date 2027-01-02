// SPDX-License-Identifier: Apache-2.0
// Clackium — fast native web browser in Clack: minimalist desktop app and
// headless engine for QA testing, scraping, and agentic web automation.

mod dom;
mod html;
mod css;
mod extract;
mod cookies;
mod storage_state;
mod webmcp;
mod http_client;
mod ws;
mod render;
mod chrome_bridge;
mod cdp;
mod webdriver;
mod mcp;
mod server;
mod update;
mod gui;
mod webapp;
#[path = "../desktop/native/clackium_youtube.cl"]
mod clackium_youtube;

use serde_json::{json, Value};

const VERSION: &str = "0.8.3";

fn print_help() {
    println!("Clackium {} — fast native browser in Clack (desktop + headless QA/agent engine)", VERSION);
    println!("");
    println!("USAGE:");
    println!("  clackium <COMMAND> [OPTIONS]");
    println!("");
    println!("DESKTOP BROWSER:");
    println!("  app [URL]                  Launch the minimalist desktop browser (Clackium.app)");
    println!("  gui [URL]                  Alias for `app`");
    println!("  gui-mirror <URL> -o <PNG>  Capture offscreen Bezel desktop UI screenshot for visual QA");
    println!("  webapp install|list|open|remove|refresh  Manage standalone Bezel Web Apps (.app, zero Chromium)");
    println!("");
    println!("EXTRACTION & CRAWLING (fast native engine by default; --js for full WebKit):");
    println!("  html <URL>                 Get HTML (add --js for post-JS DOM)");
    println!("  markdown <URL>             Get clean Markdown (--main-only, --no-links, --no-images)");
    println!("  text <URL>                 Get visible text (--main-only)");
    println!("  links <URL>                List resolved links as JSON");
    println!("  meta <URL>                 Extract page metadata, OpenGraph, Twitter, JSON-LD");
    println!("  tables <URL>               Extract data tables (--csv or JSON)");
    println!("  extract <URL> --spec JSON  Structured selector JSON extraction");
    println!("  crawl <URL>                Concurrent multi-page crawl (--max-pages, --depth, --concurrency; default format: links)");
    println!("");
    println!("HEADLESS RENDER, QA & INTERACTION (offscreen WebKit, zero visible windows):");
    println!("  screenshot <URL> -o <OUT>  Take PNG/JPEG screenshot (--full-page, --width, --height, --selector)");
    println!("  pdf <URL> -o <OUT>         Export vector PDF (--landscape)");
    println!("  eval <URL> --script <JS>   Evaluate JavaScript on page (--jsc for lightweight JSC-only)");
    println!("  snapshot <URL>             Live accessibility tree with @e1..@eN refs (--js)");
    println!("  audit <URL>                QA + WCAG 2.1 AA accessibility & responsive audit (--mobile, --wide)");
    println!("  tools <URL>                Discover WebMCP tools (navigator.modelContext & <form toolname>) on a page");
    println!("  run <URL> --actions JSON   Run an array of click/fill/type/select/check/hover/press/scroll/wait steps; -o saves a final screenshot");
    println!("  hover                      Simulates JS pointer/mouse events; does not activate CSS :hover");
    if cfg!(target_os = "macos") {
        println!("  macOS screenshot step:     {{\"op\":\"screenshot\",\"path\":\"step.png\"}} (optional target selector)");
    }
    println!("");
    println!("AD BLOCKING:");
    if cfg!(target_os = "macos") {
        println!("  Rendered pages load without ads, trackers and the gaps they leave. Extraction drops ad blocks too.");
    } else {
        println!("  Extraction drops ad blocks and ad labels. Rendered pages are left as served on this system.");
    }
    println!("  --no-adblock turns this off; CLACKIUM_ADBLOCK=0 turns it off everywhere.");
    println!("  `audit`, CDP and WebDriver always see the page as served.");
    println!("");
    println!("PERSISTENT SESSIONS & PROTOCOLS:");
    println!("  session start|open|snapshot|click|fill|type|select|press|scroll|eval|screenshot|pdf|audit|stop");
    println!("  session audio              Record what the page plays: --seconds 3, or start ... stop (-o out.wav)");
    println!("                             Headless pages are silent on the speakers; --sound turns them on");
    println!("  serve                      Start HTTP API server (--cdp, --webdriver, --host, --port)");
    println!("  mcp                        Start MCP server over stdio (--http HOST:PORT for Streamable HTTP)");
    println!("");
    println!("COOKIES & CHROME LOGIN BRIDGE:");
    println!("  cookies list|get|set|clear|import|export|sync-desktop");
    println!("  bridge status|install-host|extension-path|host|pull|push|sync   Bi-directional Chrome login/cookie bridge");
    println!("");
    println!("MAINTENANCE:");
    println!("  doctor                     Check engines, TLS, Chrome bridge, and paths");
    println!("  update [--check|--skip|--auto on|off|status|--rollback]");
    println!("  --version, --help");
}

fn normalize_url(raw: &str) -> String {
    let s = raw.trim();
    if s.is_empty() {
        return String::new();
    }
    if s.split_once("://").map_or(false, |(scheme, _)| scheme.chars().all(|c| c.is_ascii_alphabetic())) || s.starts_with("about:") || s.starts_with("data:") {
        return s.to_string();
    }
    if s.starts_with("localhost") || s.starts_with("127.0.0.1") || s.starts_with("[::1]") {
        return format!("http://{}", s);
    }
    format!("https://{}", s)
}

fn get_flag_val(args: &[String], long: &str, short: &str) -> Option<String> {
    let mut i: usize = 0;
    while i < args.len() {
        let a = &args[i];
        if a == "--" { break; }
        if a == long || (!short.is_empty() && a == short) {
            if i + 1 < args.len() {
                return Some(args[i + 1].clone());
            }
        }
        let eq_prefix = format!("{}=", long);
        if a.starts_with(&eq_prefix) {
            return Some(a[eq_prefix.len()..].to_string());
        }
        i += if takes_value(a) { 2 } else { 1 };
    }
    None
}

fn has_flag(args: &[String], long: &str, short: &str) -> bool {
    let mut skip = false;
    for a in args {
        if skip { skip = false; continue; }
        if a == "--" { break; }
        skip = takes_value(a);
        if a == long || (!short.is_empty() && a == short) {
            return true;
        }
    }
    false
}

fn takes_value(a: &str) -> bool {
    let value_flags = [
        "-o", "-e", "-s", "-n", "-d", "-c", "-v", "-p", "-f", "-b", "-a",
        "--output", "--spec", "--script", "--width", "--height", "--dpr",
        "--selector", "--format", "--quality", "--wait-until", "--wait-ms",
        "--wait-selector", "--timeout", "--user-agent", "--cookies", "--jar",
        "--host", "--port", "--token", "--session", "--via", "--cdp-url",
        "--profile", "--domain", "--exclude", "--extension-id", "--browser",
        "--max-pages", "--depth", "--concurrency", "--actions", "--http",
        "--name", "--value", "--path", "--file", "--input", "--seconds", "--args",
    ];
    value_flags.contains(&a)
}

fn positionals(args: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    let mut i = 0;
    let mut options = true;
    while i < args.len() {
        let a = &args[i];
        if options && a == "--" {
            options = false;
        } else if options && takes_value(a) {
            i += 1;
        } else if !options || !a.starts_with('-') {
            out.push(a.clone());
        }
        i += 1;
    }
    out
}

/// `--adblock` and `--no-adblock` win over CLACKIUM_ADBLOCK=0|1, which wins over the command's own default.
fn wants_adblock(args: &[String], default: bool) -> bool {
    if has_flag(args, "--no-adblock", "") { return false; }
    if has_flag(args, "--adblock", "") { return true; }
    match std::env::var("CLACKIUM_ADBLOCK").unwrap_or_default().as_str() {
        "0" | "off" => false,
        "1" | "on" => true,
        _ => default,
    }
}

fn first_positional(args: &[String]) -> Option<String> {
    positionals(args).into_iter().next()
}

fn jar_path_from_args(args: &[String]) -> String {
    if let Some(p) = get_flag_val(args, "--jar", "") {
        return p;
    }
    if let Some(p) = get_flag_val(args, "--cookies", "") {
        return p;
    }
    cookies::CookieJar::default_path()
}

fn load_page_html(url: &str, use_js: bool, composed: bool, args: &[String], jar: &mut cookies::CookieJar) -> Result<(String, String), String> {
    let timeout_ms: i64 = get_flag_val(args, "--timeout", "")
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(15000);
    if !use_js {
        let mut opts = http_client::FetchOptions::get();
        opts.timeout_ms = timeout_ms;
        if let Some(ua) = get_flag_val(args, "--user-agent", "") {
            opts.user_agent = ua;
        }
        let resp = http_client::fetch(url, &opts, Some(jar));
        if !resp.ok {
            return Err(if resp.error.is_empty() {
                format!("HTTP fetch failed with status {}", resp.status)
            } else {
                resp.error
            });
        }
        let kind = resp.content_type.split(';').next().unwrap_or("").trim().to_ascii_lowercase();
        if (!kind.is_empty() && !kind.starts_with("text/") && !kind.ends_with("json") && !kind.ends_with("xml") && kind != "application/javascript") || resp.body.starts_with("%PDF-") {
            return Err(format!("unsupported binary content type for extraction: {}", kind));
        }
        let final_u = if resp.final_url.is_empty() { url.to_string() } else { resp.final_url };
        return Ok((final_u, resp.body));
    }
    let width: i64 = get_flag_val(args, "--width", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(1280);
    let height: i64 = get_flag_val(args, "--height", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(720);
    let wait_until = get_flag_val(args, "--wait-until", "").unwrap_or_else(|| "load".to_string());
    let wait_ms: i64 = get_flag_val(args, "--wait-ms", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(0);
    let wait_selector = get_flag_val(args, "--wait-selector", "").unwrap_or_default();
    let url_cookies = jar.for_url(url);
    let req = json!({
        "url": url,
        "width": width,
        "height": height,
        "wait_until": wait_until,
        "wait_ms": wait_ms,
        "wait_selector": wait_selector,
        "timeout_ms": timeout_ms,
        "cookies": url_cookies,
        "user_agent": get_flag_val(args, "--user-agent", "").unwrap_or_default(),
        "composed_html": composed,
        "adblock": wants_adblock(args, true),
        "want_html": true,
        "want_cookies": true
    });
    let resp = render::navigate_and_run(&req)?;
    if let Some(cval) = resp.get("cookies") {
        if let Ok(incoming) = serde_json::from_value::<Vec<cookies::Cookie>>(cval.clone()) {
            if !incoming.is_empty() {
                jar.merge(&incoming, "", "");
            }
        }
    }
    warn_partial(&resp);
    let status = resp["status"].as_i64().unwrap_or(0);
    if status >= 400 { return Err(format!("HTTP fetch failed with status {}", status)); }
    let html_str = match resp.get("html").and_then(|v| v.as_str()) {
        Some(text) if !text.is_empty() => text.to_string(),
        _ => return Err("render: missing HTML output".to_string()),
    };
    let final_u = resp.get("url").and_then(|v| v.as_str()).unwrap_or(url).to_string();
    Ok((final_u, html_str))
}

/// Saves only what differs from `before`, on top of the jar as it is on disk now.
fn save_changes(jar: &mut cookies::CookieJar, path: &str, before: &[cookies::Cookie]) -> Result<(), String> {
    let updates = cookies::changed_cookies(before, &jar.cookies);
    let removals = cookies::gone_cookies(before, &jar.cookies);
    if updates.is_empty() && removals.is_empty() {
        return Ok(());
    }
    jar.save_merged_with_removals(path, &updates, &removals)
}

fn cmd_extract_family(cmd: &str, args: &[String]) -> i32 {
    let raw_url = match first_positional(args) {
        Some(u) => u,
        None => {
            eprintln!("error: missing URL for `{}`", cmd);
            return 2;
        }
    };
    let url = normalize_url(&raw_url);
    let use_js = has_flag(args, "--js", "") || has_flag(args, "--render", "");
    let jpath = jar_path_from_args(args);
    let mut jar = cookies::CookieJar::load(&jpath);
    let before = jar.cookies.clone();

    if has_flag(args, "--from-chrome", "") {
        let _ = chrome_bridge::pull_cookies("auto", "", "Default", "", "", &mut jar);
    }

    let (final_url, body) = match load_page_html(&url, use_js, matches!(cmd, "text" | "markdown"), args, &mut jar) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("error: {}", e);
            return 1;
        }
    };
    let _ = save_changes(&mut jar, &jpath, &before);

    if cmd == "html" || cmd == "fetch" {
        println!("{}", body);
        return 0;
    }

    let mut doc = html::parse_html(&body);
    if wants_adblock(args, true) { extract::strip_ads(&mut doc); }
    match cmd {
        "markdown" => {
            let opts = extract::ExtractOptions {
                base_url: final_url,
                main_only: has_flag(args, "--main-only", ""),
                include_links: !has_flag(args, "--no-links", ""),
                include_images: !has_flag(args, "--no-images", ""),
            };
            let md = extract::to_markdown(&doc, &opts); if !md.is_empty() && !md.ends_with("\n") { println!("{}", md); } else { print!("{}", md); }
        }
        "text" => {
            println!("{}", extract::to_text(&doc, has_flag(args, "--main-only", "")));
        }
        "links" => {
            println!("{}", extract::extract_links_json(&doc, &final_url));
        }
        "meta" => {
            println!("{}", extract::extract_meta_json(&doc, &final_url));
        }
        "tables" => {
            if has_flag(args, "--csv", "") {
                print!("{}", extract::extract_tables_csv(&doc));
            } else {
                println!("{}", extract::extract_tables_json(&doc));
            }
        }
        "extract" => {
            let spec = match get_flag_val(args, "--spec", "-s") {
                Some(s) => s,
                None => {
                    eprintln!("error: `extract` requires --spec '<json>'");
                    return 2;
                }
            };
            match extract::extract_spec_json(&doc, &spec, &final_url) {
                Ok(out) => println!("{}", out),
                Err(e) => {
                    eprintln!("error: {}", e);
                    return 1;
                }
            }
        }
        _ => {}
    }
    0
}

fn parse_actions(text: &str) -> Result<Value, String> {
    let actions: Value = serde_json::from_str(text).map_err(|e| format!("invalid --actions JSON: {}", e))?;
    let steps = match actions.as_array() {
        Some(a) => a,
        None => return Err("--actions must be a JSON array".to_string()),
    };
    for (index, step) in steps.iter().enumerate() {
        match step.get("op").and_then(|v| v.as_str()) {
            Some("click" | "fill" | "type" | "select" | "check" | "hover" | "press" | "scroll" | "wait") => {}
            Some("screenshot") => {
                if !cfg!(target_os = "macos") {
                    return Err("screenshot steps require macOS; use -o for a final screenshot".to_string());
                }
                if step["path"].as_str().unwrap_or("").is_empty() {
                    return Err(format!("--actions[{}]: screenshot requires a path", index));
                }
            }
            Some(op) => return Err(format!("--actions[{}]: unknown action '{}'", index, op)),
            None => return Err(format!("--actions[{}] must be an object with a string op", index)),
        }
    }
    Ok(actions)
}

fn warn_partial(resp: &Value) {
    if resp["timed_out"].as_bool() == Some(true) {
        eprintln!("warning: navigation timed out before load finished; result is partial");
    }
}

fn cmd_render_family(cmd: &str, args: &[String]) -> i32 {
    if cmd == "eval" && has_flag(args, "--jsc", "") {
        let script = match get_flag_val(args, "--script", "-e").or_else(|| first_positional(args)) {
            Some(s) => s,
            None => {
                eprintln!("error: `eval --jsc` requires --script '<js>'");
                return 2;
            }
        };
        match render::jsc_eval(&script) {
            Ok(out) => {
                println!("{}", out);
                return 0;
            }
            Err(e) => {
                eprintln!("error: {}", e);
                return 1;
            }
        }
    }

    let raw_url = match first_positional(args) {
        Some(u) => u,
        None => {
            eprintln!("error: missing URL for `{}`", cmd);
            return 2;
        }
    };
    let url = normalize_url(&raw_url);
    let jpath = jar_path_from_args(args);
    let mut jar = cookies::CookieJar::load(&jpath);
    if has_flag(args, "--from-chrome", "") {
        let _ = chrome_bridge::pull_cookies("auto", "", "Default", "", "", &mut jar);
    }

    if cmd == "snapshot" && !has_flag(args, "--js", "") && has_flag(args, "--fast", "") {
        let (final_url, body) = match load_page_html(&url, false, false, args, &mut jar) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("error: {}", e);
                return 1;
            }
        };
        let doc = html::parse_html(&body);
        println!("{}", extract::static_snapshot_json(&doc, &final_url));
        return 0;
    }

    let mut width: i64 = get_flag_val(args, "--width", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(1280);
    let mut height: i64 = get_flag_val(args, "--height", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(720);
    if has_flag(args, "--mobile", "") {
        width = 375;
        height = 812;
    } else if has_flag(args, "--wide", "") {
        width = 1920;
        height = 1080;
    }
    let dpr: f64 = get_flag_val(args, "--dpr", "").and_then(|s| s.parse::<f64>().ok()).unwrap_or(2.0);
    let timeout_ms: i64 = get_flag_val(args, "--timeout", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(15000);
    let wait_until = get_flag_val(args, "--wait-until", "").unwrap_or_else(|| "load".to_string());
    let wait_ms: i64 = get_flag_val(args, "--wait-ms", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(0);
    let wait_selector = get_flag_val(args, "--wait-selector", "").unwrap_or_default();
    let user_agent = get_flag_val(args, "--user-agent", "").unwrap_or_default();
    let url_cookies = jar.for_url(&url);

    let mut req = json!({
        "url": url,
        "width": width,
        "height": height,
        "dpr": dpr,
        "user_agent": user_agent,
        "wait_until": wait_until,
        "wait_ms": wait_ms,
        "wait_selector": wait_selector,
        "timeout_ms": timeout_ms,
        "cookies": url_cookies,
        "adblock": wants_adblock(args, cmd != "audit"),
        "want_cookies": true
    });

    if cmd == "screenshot" {
        let out_path = get_flag_val(args, "--output", "-o").unwrap_or_else(|| "screenshot.png".to_string());
        let fmt = match mcp::screenshot_format(&out_path, &get_flag_val(args, "--format", "").unwrap_or_default()) {
            Ok(fmt) => fmt,
            Err(e) => { eprintln!("error: {}", e); return 2; }
        };
        let quality: i64 = get_flag_val(args, "--quality", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(85);
        req["screenshot"] = json!(out_path);
        req["full_page"] = json!(has_flag(args, "--full-page", "") || has_flag(args, "--full", ""));
        req["screenshot_selector"] = json!(get_flag_val(args, "--selector", "").unwrap_or_default());
        if req["full_page"].as_bool() == Some(true) && !req["screenshot_selector"].as_str().unwrap_or("").is_empty() {
            eprintln!("error: --full-page and --selector are mutually exclusive");
            return 2;
        }
        req["screenshot_format"] = json!(fmt);
        req["screenshot_quality"] = json!(quality);
        req["want_html"] = json!(false);
    } else if cmd == "pdf" {
        let out_path = get_flag_val(args, "--output", "-o").unwrap_or_else(|| "page.pdf".to_string());
        req["pdf"] = json!(out_path);
        req["landscape"] = json!(has_flag(args, "--landscape", ""));
        req["want_html"] = json!(false);
    } else if cmd == "eval" {
        let script = match get_flag_val(args, "--script", "-e") {
            Some(s) => s,
            None => {
                eprintln!("error: `eval` requires --script '<js>'");
                return 2;
            }
        };
        req["eval"] = json!(script);
        req["want_html"] = json!(false);
    } else if cmd == "snapshot" {
        req["want_snapshot"] = json!(true);
        req["want_html"] = json!(false);
    } else if cmd == "audit" {
        req["want_audit"] = json!(true);
        req["want_console"] = json!(true);
        req["want_network"] = json!(true);
        req["want_html"] = json!(false);
    } else if cmd == "run" {
        if let Some(act_str) = get_flag_val(args, "--actions", "") {
            match parse_actions(&act_str) {
                Ok(v) => { req["actions"] = v; }
                Err(e) => {
                    eprintln!("error: {}", e);
                    return 2;
                }
            }
        } else {
            eprintln!("error: `run` requires --actions '<json array>'");
            return 2;
        }
        if let Some(out_path) = get_flag_val(args, "--output", "-o") {
            req["screenshot"] = json!(out_path);
        }
        req["want_snapshot"] = json!(true);
        req["want_console"] = json!(true);
    }

    let mut resp = match render::navigate_and_run(&req) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("error: {}", e);
            return 1;
        }
    };

    if (cmd == "audit" && !resp["audit"]["violations"].is_array()) ||
       ((cmd == "snapshot" || cmd == "run") && !resp["snapshot"]["nodes"].is_array()) {
        eprintln!("error: render returned missing or invalid {} output", cmd);
        return 1;
    }
    if let Some(cval) = resp.get("cookies") {
        if let Ok(incoming) = serde_json::from_value::<Vec<cookies::Cookie>>(cval.clone()) {
            if !incoming.is_empty() {
                let before = jar.cookies.clone();
                jar.merge(&incoming, "", "");
                if let Err(e) = save_changes(&mut jar, &jpath, &before) {
                    eprintln!("error: {}", e);
                }
            }
        }
    }

    // The cookie snapshot is private jar transport, never CLI output.
    if let Some(fields) = resp.as_object_mut() {
        fields.remove("cookies");
        fields.remove("cookies_complete");
    }
    warn_partial(&resp);
    if cmd == "screenshot" {
        if has_flag(args, "--json", "") {
            println!("{}", serde_json::to_string(&resp).unwrap_or_default());
        } else {
            let p = resp.get("screenshot_path").and_then(|v| v.as_str()).unwrap_or("");
            let ms = resp.get("elapsed_ms").and_then(|v| v.as_i64()).unwrap_or(0);
            let trunc = resp.get("truncated").and_then(|v| v.as_bool()).unwrap_or(false);
            let partial = resp.get("timed_out").and_then(|v| v.as_bool()).unwrap_or(false);
            if trunc || partial {
                let ch = resp.get("captured_height").and_then(|v| v.as_i64()).unwrap_or(0);
                let fh = resp.get("full_height").and_then(|v| v.as_i64()).unwrap_or(0);
                println!("saved {} ({} ms{}{})", p, ms, if trunc { format!(", truncated {}/{}pt", ch, fh) } else { String::new() }, if partial { ", partial (timed out)" } else { "" });
            } else {
                println!("saved {} ({} ms)", p, ms);
            }
        }
    } else if cmd == "pdf" {
        if has_flag(args, "--json", "") {
            println!("{}", serde_json::to_string(&resp).unwrap_or_default());
        } else {
            let p = resp.get("pdf_path").and_then(|v| v.as_str()).unwrap_or("");
            let ms = resp.get("elapsed_ms").and_then(|v| v.as_i64()).unwrap_or(0);
            println!("saved {} ({} ms)", p, ms);
        }
    } else if cmd == "eval" {
        if let Some(val) = resp.get("eval_result") {
            if let Some(s) = val.as_str() {
                println!("{}", s);
            } else {
                println!("{}", serde_json::to_string(val).unwrap_or_default());
            }
        }
    } else if cmd == "snapshot" {
        let mut out = resp["snapshot"].clone();
        out["status"] = resp["status"].clone();
        if resp["timed_out"].as_bool() == Some(true) { out["timed_out"] = json!(true); }
        println!("{}", serde_json::to_string_pretty(&out).unwrap_or_default());
    } else {
        println!("{}", serde_json::to_string_pretty(&resp).unwrap_or_default());
    }
    0
}

fn cmd_crawl(args: &[String]) -> i32 {
    let raw_url = match first_positional(args) {
        Some(u) => u,
        None => {
            eprintln!("error: missing start URL for `crawl`");
            return 2;
        }
    };
    let url = normalize_url(&raw_url);
    let max_pages = get_flag_val(args, "--max-pages", "-n").and_then(|s| s.parse::<usize>().ok()).unwrap_or(25);
    let max_depth = get_flag_val(args, "--depth", "-d").and_then(|s| s.parse::<usize>().ok()).unwrap_or(2);
    let concurrency = get_flag_val(args, "--concurrency", "-c").and_then(|s| s.parse::<usize>().ok()).unwrap_or(8);
    let timeout_ms = get_flag_val(args, "--timeout", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(10000);
    let format = get_flag_val(args, "--format", "").unwrap_or_else(|| "links".to_string());
    let jpath = jar_path_from_args(args);
    let jar = cookies::CookieJar::load(&jpath);
    let opts = http_client::CrawlOptions {
        max_pages,
        max_depth,
        concurrency,
        same_origin: !has_flag(args, "--cross-origin", ""),
        timeout_ms,
        format,
    };
    let out = http_client::crawl(&url, &opts, Some(&jar));
    println!("{}", out);
    reply_code(&out)
}

fn cmd_cookies(args: &[String]) -> i32 {
    let sub = args.get(0).map(|s| s.as_str()).unwrap_or("list");
    let rest: &[String] = if args.len() > 1 { &args[1..] } else { &[] };
    let jpath = jar_path_from_args(rest);
    let mut jar = cookies::CookieJar::load(&jpath);

    match sub {
        "list" | "get" => {
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            if domain.trim().is_empty() {
                println!("{}", jar.to_json());
            } else {
                let filtered: Vec<cookies::Cookie> = jar.cookies.iter()
                    .filter(|c| cookies::in_domains(&c.domain, &domain))
                    .cloned()
                    .collect();
                println!("{}", serde_json::to_string_pretty(&filtered).unwrap_or_else(|_| "[]".to_string()));
            }
            0
        }
        "set" => {
            let name = get_flag_val(rest, "--name", "-n").unwrap_or_default();
            let value = get_flag_val(rest, "--value", "-v").unwrap_or_default();
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            let path = get_flag_val(rest, "--path", "-p").unwrap_or_else(|| "/".to_string());
            if name.is_empty() || domain.is_empty() {
                eprintln!("error: `cookies set` requires --name, --value, and --domain");
                return 2;
            }
            let before = jar.cookies.clone();
            jar.set(cookies::Cookie {
                name,
                value,
                domain,
                path,
                expires: 0,
                secure: has_flag(rest, "--secure", ""),
                http_only: has_flag(rest, "--http-only", ""),
                same_site: "Lax".to_string(),
            });
            if let Err(e) = save_changes(&mut jar, &jpath, &before) {
                eprintln!("error: {}", e);
                return 1;
            }
            println!("{{\"ok\":true,\"count\":{}}}", jar.cookies.len());
            0
        }
        "clear" => {
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            let before = jar.cookies.clone();
            let removed = jar.clear(&domain);
            if let Err(e) = save_changes(&mut jar, &jpath, &before) {
                eprintln!("error: {}", e);
                return 1;
            }
            println!("{{\"ok\":true,\"removed\":{},\"remaining\":{}}}", removed, jar.cookies.len());
            0
        }
        "export" => {
            let fmt = get_flag_val(rest, "--format", "-f").unwrap_or_else(|| "json".to_string());
            let data = if fmt == "netscape" { jar.to_netscape() } else { jar.to_json() };
            if let Some(out) = get_flag_val(rest, "--output", "-o") {
                if let Err(e) = cookies::write_private_file(&out, &data) {
                    eprintln!("error: {}", e);
                    return 1;
                }
                println!("exported {} cookies to {}", jar.cookies.len(), out);
            } else {
                println!("{}", data);
            }
            0
        }
        "import" => {
            let file = match get_flag_val(rest, "--file", "-f").or_else(|| first_positional(rest)) {
                Some(f) => f,
                None => {
                    eprintln!("error: `cookies import` requires a file path");
                    return 2;
                }
            };
            let content = match std::fs::read_to_string(&file) {
                Ok(s) => s,
                Err(e) => {
                    eprintln!("error reading {}: {}", file, e);
                    return 1;
                }
            };
            let incoming = match cookies::CookieJar::from_import(&content) {
                Ok(v) => v,
                Err(e) => {
                    eprintln!("error parsing cookies: {}", e);
                    return 1;
                }
            };
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            let exclude = get_flag_val(rest, "--exclude", "").unwrap_or_default();
            let before = jar.cookies.clone();
            let merged = jar.merge(&incoming, &domain, &exclude);
            if let Err(e) = save_changes(&mut jar, &jpath, &before) {
                eprintln!("error: {}", e);
                return 1;
            }
            println!("{{\"ok\":true,\"imported\":{},\"total\":{}}}", merged, jar.cookies.len());
            0
        }
        "sync-desktop" => {
            let file = match get_flag_val(rest, "--file", "-f") {
                Some(f) => f,
                None => match cookies::default_desktop_binary_cookies_path() {
                    Some(p) => p,
                    None => {
                        eprintln!("error: Clackium Desktop binarycookies path is only available on macOS (pass --file PATH)");
                        return 1;
                    }
                },
            };
            let incoming = match cookies::read_desktop_binary_cookies(&file) {
                Ok(v) => v,
                Err(e) => {
                    eprintln!("error: {}", e);
                    return 1;
                }
            };
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            let exclude = get_flag_val(rest, "--exclude", "").unwrap_or_default();
            let mut filtered: Vec<cookies::Cookie> = Vec::new();
            for c in &incoming {
                if !domain.trim().is_empty() && !cookies::in_domains(&c.domain, &domain) {
                    continue;
                }
                if cookies::in_domains(&c.domain, &exclude) {
                    continue;
                }
                filtered.push(c.clone());
            }
            let fetched = incoming.len();
            let merged = filtered.len();
            if !filtered.is_empty() {
                if let Err(e) = jar.save_merged(&jpath, &filtered) {
                    eprintln!("error: {}", e);
                    return 1;
                }
            }
            println!("{{\"ok\":true,\"source\":\"desktop\",\"fetched\":{},\"merged\":{}}}", fetched, merged);
            0
        }
        _ => {
            eprintln!("error: unknown cookies subcommand `{}` (expected list|get|set|clear|import|export|sync-desktop)", sub);
            2
        }
    }
}

fn cmd_bridge(args: &[String]) -> i32 {
    let sub = args.get(0).map(|s| s.as_str()).unwrap_or("status");
    let rest: &[String] = if args.len() > 1 { &args[1..] } else { &[] };
    let jpath = jar_path_from_args(rest);

    match sub {
        "status" => {
            println!("{}", chrome_bridge::status_json());
            0
        }
        "host" => chrome_bridge::run_native_host(),
        "extension-path" => match chrome_bridge::extension_path() {
            Ok(path) => {
                println!("{}", path);
                0
            }
            Err(e) => {
                eprintln!("error: {}", e);
                1
            }
        },
        "install-host" => {
            // `-b <browser>` must not be taken for a positional extension ID.
            let mut plain: Vec<String> = Vec::new();
            let mut skip = false;
            for a in rest {
                if skip {
                    skip = false;
                } else if a == "-b" {
                    skip = true;
                } else {
                    plain.push(a.clone());
                }
            }
            let ext_id = get_flag_val(rest, "--extension-id", "-e")
                .or_else(|| first_positional(&plain))
                .unwrap_or_else(|| chrome_bridge::DEFAULT_EXTENSION_ID.to_string());
            let browser = get_flag_val(rest, "--browser", "-b").unwrap_or_else(|| "chrome".to_string());
            let bin = std::env::current_exe()
                .map(|p| p.display().to_string())
                .unwrap_or_else(|_| "clackium".to_string());
            match chrome_bridge::install_host(&ext_id, &browser, &bin) {
                Ok(msg) => {
                    println!("{}", msg);
                    0
                }
                Err(e) => {
                    eprintln!("error: {}", e);
                    1
                }
            }
        }
        "pull" => {
            let via = get_flag_val(rest, "--via", "").unwrap_or_else(|| "auto".to_string());
            let cdp_url = get_flag_val(rest, "--cdp-url", "").or_else(|| get_flag_val(rest, "--cdp", "")).unwrap_or_default();
            let profile = get_flag_val(rest, "--profile", "").unwrap_or_default();
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            let exclude = get_flag_val(rest, "--exclude", "").unwrap_or_default();
            let mut jar = cookies::CookieJar::load(&jpath);
            let before = jar.cookies.clone();
            match chrome_bridge::pull_cookies(&via, &cdp_url, &profile, &domain, &exclude, &mut jar) {
                Ok(out) => {
                    if let Err(e) = save_changes(&mut jar, &jpath, &before) {
                        eprintln!("error: {}", e);
                        return 1;
                    }
                    println!("{}", out);
                    0
                }
                Err(e) => {
                    eprintln!("error: {}", e);
                    1
                }
            }
        }
        "push" => {
            let via = get_flag_val(rest, "--via", "").unwrap_or_else(|| "auto".to_string());
            let cdp_url = get_flag_val(rest, "--cdp-url", "").or_else(|| get_flag_val(rest, "--cdp", "")).unwrap_or_default();
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            let jar = cookies::CookieJar::load(&jpath);
            match chrome_bridge::push_cookies(&via, &cdp_url, &domain, &jar) {
                Ok(out) => {
                    println!("{}", out);
                    0
                }
                Err(e) => {
                    eprintln!("error: {}", e);
                    1
                }
            }
        }
        "sync" => {
            let via = get_flag_val(rest, "--via", "").unwrap_or_else(|| "auto".to_string());
            let cdp_url = get_flag_val(rest, "--cdp-url", "").or_else(|| get_flag_val(rest, "--cdp", "")).unwrap_or_default();
            let profile = get_flag_val(rest, "--profile", "").unwrap_or_default();
            let domain = get_flag_val(rest, "--domain", "-d").unwrap_or_default();
            let exclude = get_flag_val(rest, "--exclude", "").unwrap_or_default();
            let mut jar = cookies::CookieJar::load(&jpath);
            let before = jar.cookies.clone();
            match chrome_bridge::sync_cookies(&via, &cdp_url, &profile, &domain, &exclude, &mut jar) {
                Ok(out) => {
                    if let Err(e) = save_changes(&mut jar, &jpath, &before) {
                        eprintln!("error: {}", e);
                        return 1;
                    }
                    println!("{}", out);
                    0
                }
                Err(e) => {
                    eprintln!("error: {}", e);
                    1
                }
            }
        }
        _ => {
            eprintln!("error: unknown bridge subcommand `{}` (expected status|install-host|extension-path|host|pull|push|sync)", sub);
            2
        }
    }
}

fn cmd_session(args: &[String]) -> i32 {
    let sub = args.get(0).map(|s| s.as_str()).unwrap_or("status");
    let rest: &[String] = if args.len() > 1 { &args[1..] } else { &[] };
    let session_name = get_flag_val(rest, "--session", "-s").unwrap_or_else(|| "default".to_string());
    let jpath = jar_path_from_args(rest);

    if sub == "daemon" {
        return server::run_session_daemon(&session_name, &jpath);
    }
    if sub == "start" {
        // Spawn background session daemon detached so CLI returns immediately
        let exe = std::env::current_exe()
            .map(|p| p.display().to_string())
            .unwrap_or_else(|_| "clackium".to_string());
        let mut cmd = std::process::Command::new(&exe);
        cmd.arg("session")
            .arg("daemon")
            .arg("--session")
            .arg(&session_name)
            .arg("--jar")
            .arg(&jpath)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .process_group(0);
        match cmd.spawn() {
            Ok(mut child) => {
                // Wait briefly for socket readiness
                for _ in 0..100 {
                    std::thread::sleep(std::time::Duration::from_millis(50));
                    if let Ok(resp) = server::send_session_cmd(&session_name, "{\"op\":\"ping\"}") {
                        println!("{}", resp);
                        return reply_code(&resp);
                    }
                }
                let pid = child.id();
                let _ = child.kill();
                let _ = child.wait();
                eprintln!("error: session `{}` daemon (pid {}) never opened its socket", session_name, pid);
                return 1;
            }
            Err(e) => {
                eprintln!("error starting session daemon: {}", e);
                return 1;
            }
        }
    }

    let payload = match sub {
        "open" | "navigate" => {
            let u = first_positional(rest).map(|s| normalize_url(&s)).unwrap_or_default();
            let mut cmd = json!({
                "op": "navigate",
                "url": u,
                "width": get_flag_val(rest, "--width", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(1280),
                "height": get_flag_val(rest, "--height", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(720)
            });
            if has_flag(rest, "--no-adblock", "") || has_flag(rest, "--adblock", "") {
                cmd["adblock"] = json!(wants_adblock(rest, true));
            }
            if let Some(w) = get_flag_val(rest, "--wait-until", "") {
                cmd["wait_until"] = json!(w);
            }
            if let Some(t) = get_flag_val(rest, "--timeout", "").and_then(|s| s.parse::<i64>().ok()) {
                cmd["timeout_ms"] = json!(t);
            }
            if let Some(sel) = get_flag_val(rest, "--wait-selector", "") {
                cmd["wait_selector"] = json!(sel);
            }
            if let Some(ms) = get_flag_val(rest, "--wait-ms", "").and_then(|s| s.parse::<i64>().ok()) {
                cmd["wait_ms"] = json!(ms);
            }
            cmd
        }
        "snapshot" => json!({"op": "snapshot"}),
        "click" => json!({"op": "click", "target": first_positional(rest).unwrap_or_default()}),
        "hover" => json!({"op": "hover", "target": first_positional(rest).unwrap_or_default()}),
        "check" => json!({"op": "check", "target": first_positional(rest).unwrap_or_default()}),
        "fill" | "type" | "select" => {
            let mut pos = positionals(rest).into_iter();
            let pos1 = pos.next().unwrap_or_default();
            let val = get_flag_val(rest, "--value", "-v").or_else(|| pos.next()).unwrap_or_default();
            json!({"op": sub, "target": pos1, "value": val})
        }
        "press" => json!({"op": "press", "value": first_positional(rest).unwrap_or_default()}),
        "scroll" => json!({"op": "scroll", "value": first_positional(rest).unwrap_or_else(|| "0,500".to_string())}),
        "eval" => json!({"op": "eval", "script": get_flag_val(rest, "--script", "-e").or_else(|| first_positional(rest)).unwrap_or_default()}),
        "screenshot" => json!({
            "op": "screenshot",
            "path": get_flag_val(rest, "--output", "-o").or_else(|| first_positional(rest)).unwrap_or_else(|| "session.png".to_string()),
            "format": get_flag_val(rest, "--format", "").unwrap_or_default(),
            "full_page": has_flag(rest, "--full-page", "")
        }),
        "pdf" => json!({
            "op": "pdf",
            "path": get_flag_val(rest, "--output", "-o").or_else(|| first_positional(rest)).unwrap_or_else(|| "session.pdf".to_string()),
            "landscape": has_flag(rest, "--landscape", "")
        }),
        "audit" => json!({"op": "audit"}),
        "console" => json!({"op": "console"}),
        "audio" => {
            let mut cmd = json!({"op": "audio", "action": first_positional(rest).unwrap_or_default()});
            if let Some(s) = get_flag_val(rest, "--seconds", "") { cmd["seconds"] = json!(s.parse::<f64>().unwrap_or(0.0)); }
            if let Some(p) = get_flag_val(rest, "--output", "-o") { cmd["path"] = json!(p); }
            cmd
        }
        "state-save" => json!({
            "op": "storage_state_get",
            "path": get_flag_val(rest, "--output", "-o").or_else(|| first_positional(rest)).unwrap_or_default()
        }),
        "state-load" => json!({
            "op": "storage_state_set",
            "path": first_positional(rest).unwrap_or_default()
        }),
        "tools" => json!({"op": "page_tools"}),
        "call-tool" => {
            let name = first_positional(rest).unwrap_or_default();
            let raw_args = get_flag_val(rest, "--args", "-a").unwrap_or_else(|| "{}".to_string());
            let parsed_args: Value = match serde_json::from_str(&raw_args) {
                Ok(v) if v.is_object() => v,
                Ok(_) => {
                    eprintln!("error: --args must be a JSON object");
                    return 2;
                }
                Err(e) => {
                    eprintln!("error: invalid --args JSON: {}", e);
                    return 2;
                }
            };
            json!({"op": "page_tool_call", "name": name, "arguments": parsed_args})
        }
        "stop" | "close" => json!({"op": "stop"}),
        _ => json!({"op": sub}),
    };

    match server::send_session_cmd(&session_name, &payload.to_string()) {
        Ok(resp) => {
            println!("{}", resp);
            reply_code(&resp)
        }
        Err(e) => {
            eprintln!("error: {}", e);
            1
        }
    }
}

/// Exit status for a session reply: non-zero when it says `"ok":false`.
fn reply_code(resp: &str) -> i32 {
    match serde_json::from_str::<serde_json::Value>(resp) {
        Ok(v) => if v["ok"].as_bool() == Some(false) { 1 } else { 0 },
        Err(_) => 1,
    }
}

fn cmd_serve(args: &[String]) -> i32 {
    let host = get_flag_val(args, "--host", "").unwrap_or_else(|| "127.0.0.1".to_string());
    let default_port: u16 = if has_flag(args, "--cdp", "") { 9222 } else if has_flag(args, "--webdriver", "") { 4444 } else { 9222 };
    let port: u16 = get_flag_val(args, "--port", "-p")
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(default_port);
    let cfg = server::ServerConfig {
        host,
        port,
        cdp: has_flag(args, "--cdp", "") || (!has_flag(args, "--webdriver", "") && !has_flag(args, "--api-only", "")),
        webdriver: has_flag(args, "--webdriver", "") || (!has_flag(args, "--cdp-only", "")),
        token: get_flag_val(args, "--token", "").or_else(|| std::env::var("CLACKIUM_TOKEN").ok()).unwrap_or_default(),
        cookie_jar_path: jar_path_from_args(args),
    };
    server::run_server(&cfg)
}

fn cmd_mcp(args: &[String]) -> i32 {
    let jpath = jar_path_from_args(args);
    if let Some(addr) = get_flag_val(args, "--http", "") {
        let mut host = "127.0.0.1".to_string();
        let mut port: u16 = 9333;
        if let Some(idx) = addr.rfind(':') {
            host = addr[..idx].to_string();
            port = addr[idx + 1..].parse::<u16>().unwrap_or(9333);
        }
        return mcp::run_mcp_http(&host, port, &jpath);
    }
    mcp::run_mcp_stdio(&jpath)
}

fn cmd_tools(args: &[String]) -> i32 {
    let Some(raw_url) = first_positional(args) else {
        eprintln!("usage: clackium tools <URL>");
        return 2;
    };
    let url = normalize_url(&raw_url);
    if !mcp::url_allowed(&url) {
        eprintln!("error: unsupported URL scheme: {}", url);
        return 1;
    }
    let jpath = jar_path_from_args(args);
    let mut b = mcp::new_browser(&jpath);
    b.adblock = wants_adblock(args, true);
    let nav_args = json!({
        "url": url,
        "wait_until": get_flag_val(args, "--wait-until", "").unwrap_or_default(),
        "wait_ms": get_flag_val(args, "--wait-ms", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(0)
    });
    if let Err(e) = mcp::call_tool(&mut b, "navigate", &nav_args) {
        b.close();
        eprintln!("error: {}", e);
        return 1;
    }
    let res = mcp::call_tool(&mut b, "page_tools", &json!({}));
    b.close();
    match res {
        Ok(out) => {
            if let Ok(v) = serde_json::from_str::<Value>(&out.text) {
                println!("{}", serde_json::to_string_pretty(&v).unwrap_or(out.text));
            } else {
                println!("{}", out.text);
            }
            0
        }
        Err(e) => {
            eprintln!("error: {}", e);
            1
        }
    }
}

fn cmd_doctor() -> i32 {
    let jpath = cookies::CookieJar::default_path();
    let jar = cookies::CookieJar::load(&jpath);
    let out = json!({
        "version": VERSION,
        "os": std::env::consts::OS,
        "arch": std::env::consts::ARCH,
        "fast_engine": "clack-native-html5-css4",
        "render_engine_available": render::is_available(),
        "cookie_jar_path": jpath,
        "cookies_stored": jar.cookies.len(),
        "chrome_bridge": serde_json::from_str::<Value>(&chrome_bridge::status_json()).unwrap_or_else(|_| json!({}))
    });
    println!("{}", serde_json::to_string_pretty(&out).unwrap_or_default());
    0
}

fn launched_as_app_bundle() -> bool {
    if let Ok(exe) = std::env::current_exe() {
        let s = exe.display().to_string();
        return s.contains(".app/Contents/MacOS/");
    }
    false
}

fn main() {
    let raw_args: Vec<String> = std::env::args().collect();
    // Filter out macOS Finder's -psn_* launch argument
    let mut args: Vec<String> = Vec::new();
    for (i, a) in raw_args.iter().enumerate() {
        if i == 0 { continue; }
        if a.starts_with("-psn_") { continue; }
        args.push(a.clone());
    }

    if args.is_empty() {
        if launched_as_app_bundle() {
            let jpath = cookies::CookieJar::default_path();
            let code = gui::run_desktop_browser("", &jpath);
            std::process::exit(code);
        }
        print_help();
        update::maybe_print_notice();
        return;
    }

    // Do not consume a literal --sound after -- or as an option value.
    let mut options = true;
    let mut skip = false;
    args.retain(|a| {
        if skip { skip = false; return true; }
        if a == "--" { options = false; }
        if options && a == "--sound" {
            std::env::set_var("CLACKIUM_SOUND", "1");
            return false;
        }
        if options && a == "--allow-private-network" {
            std::env::set_var("CLACKIUM_ALLOW_PRIVATE_NETWORK", "1");
            return false;
        }
        skip = options && takes_value(a);
        true
    });
    if args.is_empty() {
        print_help();
        return;
    }
    let cmd = args[0].as_str();
    let rest: &[String] = if args.len() > 1 { &args[1..] } else { &[] };

    let code = match cmd {
        "-h" | "--help" | "help" => {
            print_help();
            0
        }
        "-V" | "--version" | "version" => {
            println!("clackium {}", VERSION);
            0
        }
        "app" | "gui" | "open" => {
            let url = first_positional(rest).map(|s| normalize_url(&s)).unwrap_or_default();
            let jpath = jar_path_from_args(rest);
            gui::run_desktop_browser(&url, &jpath)
        }
        "gui-mirror" => {
            let url = first_positional(rest).map(|s| normalize_url(&s)).unwrap_or_else(|| "about:blank".to_string());
            let out = get_flag_val(rest, "--output", "-o").unwrap_or_else(|| format!("{}/screenshots/clackium-gui-mirror.png", std::env::temp_dir().display()));
            let w: i64 = get_flag_val(rest, "--width", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(1440);
            let h: i64 = get_flag_val(rest, "--height", "").and_then(|s| s.parse::<i64>().ok()).unwrap_or(900);
            match gui::mirror_screenshot(&url, &out, w, h) {
                Ok(_) => {
                    println!("saved {}", out);
                    0
                }
                Err(e) => {
                    eprintln!("error: {}", e);
                    1
                }
            }
        }
        "fetch" | "html" | "markdown" | "text" | "links" | "meta" | "tables" | "extract" => cmd_extract_family(cmd, rest),
        "screenshot" | "pdf" | "eval" | "snapshot" | "audit" | "run" => cmd_render_family(cmd, rest),
        "crawl" => cmd_crawl(rest),
        "tools" => cmd_tools(rest),
        "cookies" => cmd_cookies(rest),
        "bridge" => cmd_bridge(rest),
        "webapp" | "webapps" => webapp::run_webapp_cli(rest),
        "session" => cmd_session(rest),
        "serve" => cmd_serve(rest),
        "mcp" => cmd_mcp(rest),
        "doctor" | "status" => cmd_doctor(),
        "update" => update::run_update_cli(rest),
        _ => {
            if cmd.starts_with("http://") || cmd.starts_with("https://") {
                if launched_as_app_bundle() {
                    let jpath = cookies::CookieJar::default_path();
                    gui::run_desktop_browser(cmd, &jpath)
                } else {
                    cmd_extract_family("markdown", &args)
                }
            } else {
                eprintln!("error: unknown command `{}`. Run `clackium --help`.", cmd);
                2
            }
        }
    };

    if cmd != "mcp" && cmd != "serve" && cmd != "bridge" && cmd != "app" && cmd != "gui" && cmd != "session" {
        update::maybe_print_notice();
    }
    if code != 0 {
        std::process::exit(code);
    }
}

#[test]
fn action_batches_require_an_array_of_known_steps() {
    assert!(parse_actions("{}").is_err());
    assert!(parse_actions("[1]").is_err());
    assert!(parse_actions("[{\"op\":\"unknown\"}]").is_err());
    assert!(parse_actions("[{\"op\":\"screenshot\"}]").is_err());
    assert!(parse_actions("[{\"op\":\"wait\",\"value\":1}]").is_ok());
}

#[test]
fn failed_session_replies_exit_non_zero() {
    assert_eq!(reply_code("{\"ok\":true}"), 0);
    assert_eq!(reply_code("{\"ok\":false,\"error\":\"x\"}"), 1);
    assert_eq!(reply_code("junk"), 1);
}

#[test]
fn unwritable_jar_is_an_error() {
    if std::env::consts::OS == "windows" { return; }
    let mut jar = cookies::CookieJar::new();
    assert!(save_changes(&mut jar, "/dev/null/cookies.json", &[]).is_ok());
    jar.cookies = cookies::CookieJar::from_netscape("a.test\tFALSE\t/\tFALSE\t0\tk\tv");
    assert!(save_changes(&mut jar, "/dev/null/cookies.json", &[]).is_err());
}

#[test]
fn short_value_flags_before_url_parse_positionally() {
    let a: Vec<String> = vec!["-e", "document.title", "https://example.com"].into_iter().map(|s| s.to_string()).collect();
    assert_eq!(first_positional(&a), Some("https://example.com".to_string()));
    let b: Vec<String> = vec!["-o", "out.png", "-v", "val", "-s", "qa", "https://example.org"].into_iter().map(|s| s.to_string()).collect();
    assert_eq!(first_positional(&b), Some("https://example.org".to_string()));
}

#[test]
fn session_positionals_ignore_option_values() {
    for args in [["--session", "foo", "#q", "Hello"], ["#q", "--session", "foo", "Hello"], ["#q", "Hello", "-s", "foo"]] {
        let a: Vec<String> = args.iter().map(|x| x.to_string()).collect();
        assert_eq!(positionals(&a), vec!["#q".to_string(), "Hello".to_string()]);
    }
    let a = vec!["--value=".to_string(), "--".to_string(), "--value".to_string(), "text".to_string()];
    assert_eq!(get_flag_val(&a, "--value", "-v"), Some(String::new()));
    assert_eq!(first_positional(&a), Some("--value".to_string()));
}
