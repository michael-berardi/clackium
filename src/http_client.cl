// HTTP(S) fetching with cookie jar integration, and a concurrent crawler.

use serde::Serialize;
use serde_json::{json, Value};

extern "C" {
    #[axiom]
    fn ck_http_request_json(req_json: String) -> String;
}

pub const DEFAULT_USER_AGENT: &str = "Mozilla/5.0 (compatible; Clackium/0.1)";

#[derive(Clone, Debug)]
pub struct FetchOptions {
    pub method: String,
    pub headers: Vec<(String, String)>,
    pub body: String,
    pub user_agent: String,
    pub timeout_ms: i64,
    pub follow_redirects: bool,
    pub max_redirects: i64,
}

impl FetchOptions {
    pub fn get() -> FetchOptions {
        FetchOptions {
            method: "GET".to_string(),
            headers: Vec::new(),
            body: String::new(),
            user_agent: DEFAULT_USER_AGENT.to_string(),
            timeout_ms: 30000,
            follow_redirects: true,
            max_redirects: 10,
        }
    }
}

#[derive(Clone, Debug)]
pub struct FetchResponse {
    pub ok: bool,
    pub status: i64,
    pub final_url: String,
    pub content_type: String,
    pub headers: Vec<(String, String)>,
    pub set_cookies: Vec<String>,
    pub body: String,
    pub elapsed_ms: i64,
    pub error: String,
}

fn failure(url: &str, error: &str) -> FetchResponse {
    FetchResponse {
        ok: false,
        status: 0,
        final_url: url.to_string(),
        content_type: String::new(),
        headers: Vec::new(),
        set_cookies: Vec::new(),
        body: String::new(),
        elapsed_ms: 0,
        error: error.to_string(),
    }
}

fn text(v: &Value, key: &str) -> String {
    match v.get(key).and_then(|x| x.as_str()) {
        Some(s) => s.to_string(),
        None => String::new(),
    }
}


/// Network address space for Private Network Access / SSRF protection.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum AddressSpace {
    Loopback = 0,
    Private = 1,
    Public = 2,
}

impl AddressSpace {
    pub fn as_str(&self) -> &'static str {
        match self {
            AddressSpace::Loopback => "loopback",
            AddressSpace::Private => "private",
            AddressSpace::Public => "public",
        }
    }
}

fn parse_ipv4_part(part: &str) -> Option<u64> {
    if part.is_empty() { return None; }
    if let Some(hex) = part.strip_prefix("0x").or_else(|| part.strip_prefix("0X")) {
        if hex.is_empty() { return None; }
        return u64::from_str_radix(hex, 16).ok();
    }
    if part.len() > 1 && part.starts_with('0') {
        if part.bytes().all(|b| (b'0'..=b'7').contains(&b)) {
            return u64::from_str_radix(&part[1..], 8).ok();
        }
        return None;
    }
    if !part.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    part.parse::<u64>().ok()
}

/// Parses standard and legacy WHATWG IPv4 forms (1-4 parts, decimal/octal/hex).
fn parse_ipv4_u32(host: &str) -> Option<u32> {
    let parts: Vec<&str> = host.split('.').collect();
    if parts.is_empty() || parts.len() > 4 { return None; }
    let mut nums: Vec<u64> = Vec::with_capacity(parts.len());
    for part in &parts {
        nums.push(parse_ipv4_part(part)?);
    }
    for i in 0..nums.len() - 1 {
        if nums[i] > 255 { return None; }
    }
    let last_max: u64 = 1u64 << (8 * (5 - nums.len()));
    if *nums.last().unwrap() >= last_max { return None; }
    let mut ip: u64 = *nums.last().unwrap();
    for i in 0..nums.len() - 1 {
        ip |= nums[i] << (8 * (3 - i));
    }
    Some(ip as u32)
}

fn classify_ipv4_u32(ip: u32) -> AddressSpace {
    let a = ((ip >> 24) & 0xff) as u8;
    let b = ((ip >> 16) & 0xff) as u8;
    if a == 127 || a == 0 {
        return AddressSpace::Loopback;
    }
    if a == 10
        || (a == 172 && b >= 16 && b <= 31)
        || (a == 192 && b == 168)
        || (a == 169 && b == 254)
        || (a == 100 && b >= 64 && b <= 127)
        || a >= 224
    {
        return AddressSpace::Private;
    }
    AddressSpace::Public
}

fn parse_ipv6_groups(raw: &str) -> Option<[u16; 8]> {
    let trimmed = raw.trim_start_matches('[').trim_end_matches(']');
    let no_zone = match trimmed.split_once('%') {
        Some((h, _)) => h,
        None => trimmed,
    };
    let (head_str, tail_str, has_double) = match no_zone.split_once("::") {
        Some((h, t)) => {
            if t.contains("::") { return None; }
            (h, t, true)
        }
        None => (no_zone, "", false),
    };
    let parse_side = |side: &str| -> Option<Vec<u16>> {
        let mut out: Vec<u16> = Vec::new();
        if side.is_empty() { return Some(out); }
        let parts: Vec<&str> = side.split(':').collect();
        for (idx, p) in parts.iter().enumerate() {
            if p.contains('.') {
                if idx + 1 != parts.len() { return None; }
                let ip4 = parse_ipv4_u32(p)?;
                out.push(((ip4 >> 16) & 0xffff) as u16);
                out.push((ip4 & 0xffff) as u16);
            } else {
                if p.is_empty() || p.len() > 4 { return None; }
                out.push(u16::from_str_radix(p, 16).ok()?);
            }
        }
        Some(out)
    };
    let head = parse_side(head_str)?;
    let tail = parse_side(tail_str)?;
    if has_double {
        if head.len() + tail.len() >= 8 { return None; }
    } else if head.len() != 8 {
        return None;
    }
    let mut groups = [0u16; 8];
    for (i, v) in head.iter().enumerate() {
        groups[i] = *v;
    }
    let tail_start = 8 - tail.len();
    for (i, v) in tail.iter().enumerate() {
        groups[tail_start + i] = *v;
    }
    Some(groups)
}

fn classify_ipv6(raw: &str) -> AddressSpace {
    let Some(g) = parse_ipv6_groups(raw) else {
        // Fail closed for malformed bracketed/IPv6 literals.
        return AddressSpace::Private;
    };
    let first7_zero = g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0 && g[6] == 0;
    if first7_zero && (g[7] == 0 || g[7] == 1) {
        return AddressSpace::Loopback;
    }
    // IPv4-mapped IPv6 (::ffff:0:0/96)
    if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0xffff {
        let ip4 = ((g[6] as u32) << 16) | (g[7] as u32);
        return classify_ipv4_u32(ip4);
    }
    // ULA fc00::/7, link-local fe80::/10, multicast ff00::/8
    if (g[0] & 0xfe00) == 0xfc00 || (g[0] & 0xffc0) == 0xfe80 || (g[0] & 0xff00) == 0xff00 {
        return AddressSpace::Private;
    }
    AddressSpace::Public
}

fn percent_decode_ascii_host(raw: &str) -> Option<String> {
    let bytes = raw.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() { return None; }
            let hi = (bytes[i + 1] as char).to_digit(16)?;
            let lo = (bytes[i + 2] as char).to_digit(16)?;
            let val = ((hi << 4) | lo) as u8;
            if val == 0 || !val.is_ascii() { return None; }
            out.push(val);
            i += 3;
        } else {
            if !bytes[i].is_ascii() { return None; }
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

pub fn address_space_of_host(raw_host: &str) -> AddressSpace {
    // Percent-decode and require pure ASCII so %31 / %6cocalhost / Unicode homoglyphs (e.g. ⓛocalhost)
    // cannot bypass classification via downstream IDNA/NFKC normalization.
    let Some(decoded) = percent_decode_ascii_host(raw_host.trim()) else {
        return AddressSpace::Private;
    };
    let host = decoded.to_ascii_lowercase();
    let host = host.trim_end_matches('.');
    if host.is_empty() {
        return AddressSpace::Private;
    }
    if host.starts_with('[') || host.contains(':') {
        return classify_ipv6(host);
    }
    if host == "localhost" || host.ends_with(".localhost") {
        return AddressSpace::Loopback;
    }
    if let Some(ip4) = parse_ipv4_u32(host) {
        return classify_ipv4_u32(ip4);
    }
    AddressSpace::Public
}

pub fn address_space_of_url(url: &str) -> AddressSpace {
    match crate::cookies::parse_url(url) {
        Some(u) => address_space_of_host(&u.host),
        None => AddressSpace::Private,
    }
}

pub fn private_network_allowed() -> bool {
    match std::env::var("CLACKIUM_ALLOW_PRIVATE_NETWORK") {
        Ok(v) => {
            let low = v.trim().to_ascii_lowercase();
            low == "1" || low == "true" || low == "yes"
        }
        Err(_) => false,
    }
}

/// Returns an error message when `initiator_url` may not reach a more private `target_url`.
pub fn private_network_refusal(target_url: &str, initiator_url: &str) -> Option<String> {
    if private_network_allowed() {
        return None;
    }
    let Some(target) = crate::cookies::parse_url(target_url) else {
        return Some("private network access blocked: unparseable target URL".to_string());
    };
    if target.scheme != "http" && target.scheme != "https" {
        return None;
    }
    let target_space = address_space_of_host(&target.host);
    if target_space == AddressSpace::Public {
        return None;
    }
    let initiator_space = if initiator_url.is_empty() {
        AddressSpace::Public
    } else {
        address_space_of_url(initiator_url)
    };
    if target_space >= initiator_space {
        return None;
    }
    Some(format!(
        "private network access blocked: {} document may not reach {} address {} (set CLACKIUM_ALLOW_PRIVATE_NETWORK=1 to allow)",
        initiator_space.as_str(),
        target_space.as_str(),
        target.host
    ))
}

fn origin_of(url: &str) -> String {
    match crate::cookies::parse_url(url) {
        Some(u) => format!("{}://{}:{}", u.scheme, u.host, u.port),
        None => String::new(),
    }
}

/// Request headers for one hop. Credentials given by the caller stay on the
/// origin they were meant for.
fn hop_headers(given: &[(String, String)], cross_origin: bool, keep_body: bool, jar_cookies: &str) -> Vec<Vec<String>> {
    let mut out: Vec<Vec<String>> = Vec::new();
    let mut cookie = jar_cookies.to_string();
    for (k, v) in given {
        let name = k.to_ascii_lowercase();
        if name == "cookie" {
            if !cross_origin {
                cookie = if cookie.is_empty() { v.clone() } else { format!("{}; {}", v, cookie) };
            }
            continue;
        }
        if cross_origin && (name == "authorization" || name == "host" || name == "proxy-authorization" || name == "x-api-key" || name == "api-key" || name == "x-auth-token" || name == "x-access-token") {
            continue;
        }
        if !keep_body && (name == "content-type" || name == "content-length") {
            continue;
        }
        out.push(vec![k.clone(), v.clone()]);
    }
    if !cookie.is_empty() {
        out.push(vec!["Cookie".to_string(), cookie]);
    }
    out
}

/// One request and, when asked, its redirects. Redirects are followed here so
/// that each hop gets its own cookies. `ok` means a status below 400.
pub fn fetch(url: &str, opts: &FetchOptions, jar: Option<&mut crate::cookies::CookieJar>) -> FetchResponse {
    let lower = url.to_ascii_lowercase();
    if !lower.starts_with("http://") && !lower.starts_with("https://") {
        return failure(url, "native fetch requires HTTP(S); use --js for about: or data: URLs");
    }
    let mut no_jar = crate::cookies::CookieJar::new();
    let use_jar = jar.is_some();
    let store: &mut crate::cookies::CookieJar = match jar {
        Some(j) => j,
        None => &mut no_jar,
    };
    let start_origin = origin_of(url);
    let mut current = crate::html::resolve_url("", url);
    let mut initiator = String::new();
    let mut method = if opts.method.is_empty() { "GET".to_string() } else { opts.method.to_ascii_uppercase() };
    let mut body = opts.body.clone();
    let mut set_cookies: Vec<String> = Vec::new();
    let mut elapsed: i64 = 0;
    let mut hops: i64 = 0;
    loop {
        let jar_cookies = if use_jar {
            crate::cookies::cookie_header(&store.for_request(&current, &initiator, &method))
        } else {
            String::new()
        };
        let cross = hops > 0 && origin_of(&current) != start_origin;
        let keep_body = !body.is_empty() || opts.body.is_empty();
        let left = if opts.timeout_ms > 0 { opts.timeout_ms - elapsed } else { 30000 - elapsed };
        if left <= 0 {
            return failure(&current, "timeout");
        }
        let req = json!({
            "url": current.clone(),
            "method": method.clone(),
            "headers": hop_headers(&opts.headers, cross, keep_body, &jar_cookies),
            "body": body.clone(),
            "user_agent": opts.user_agent.clone(),
            "timeout_ms": left,
            "follow_redirects": false
        });
        let raw = unsafe { ck_http_request_json(req.to_string()) };
        let v: Value = match serde_json::from_str(&raw) {
            Ok(v) => v,
            Err(e) => return failure(&current, &format!("invalid transport response: {}", e)),
        };
        elapsed += v.get("elapsed_ms").and_then(|x| x.as_i64()).unwrap_or(0);
        let status = v.get("status").and_then(|x| x.as_i64()).unwrap_or(0);
        let mut hop_cookies: Vec<String> = Vec::new();
        if let Some(list) = v.get("set_cookies").and_then(|x| x.as_array()) {
            for item in list {
                if let Some(s) = item.as_str() {
                    hop_cookies.push(s.to_string());
                }
            }
        }
        for c in &hop_cookies {
            if use_jar {
                store.ingest_set_cookie(&current, c);
            }
            set_cookies.push(c.clone());
        }
        let next = text(&v, "redirect_url");
        let redirect = [301, 302, 303, 307, 308].contains(&status) && !next.is_empty();
        if redirect && opts.follow_redirects {
            if hops >= opts.max_redirects {
                let mut r = failure(&current, "too many redirects");
                r.status = status;
                r.set_cookies = set_cookies;
                r.elapsed_ms = elapsed;
                return r;
            }
            hops += 1;
            if (status == 303 && method != "HEAD") || ((status == 301 || status == 302) && method == "POST") {
                method = "GET".to_string();
                body = String::new();
            }
            let resolved_next = crate::html::resolve_url(&current, &next);
            if let Some(reason) = private_network_refusal(&resolved_next, &current) {
                let mut r = failure(&resolved_next, &reason);
                r.status = status;
                r.set_cookies = set_cookies;
                r.elapsed_ms = elapsed;
                return r;
            }
            initiator = current.clone();
            current = resolved_next;
            continue;
        }
        let mut headers: Vec<(String, String)> = Vec::new();
        if let Some(list) = v.get("headers").and_then(|x| x.as_array()) {
            for pair in list {
                let k = pair[0].as_str().unwrap_or("").to_string();
                let val = pair[1].as_str().unwrap_or("").to_string();
                headers.push((k, val));
            }
        }
        let error = text(&v, "error");
        let final_url = text(&v, "final_url");
        return FetchResponse {
            ok: error.is_empty() && status > 0 && status < 400,
            status,
            final_url: if final_url.is_empty() { current.clone() } else { final_url },
            content_type: text(&v, "content_type"),
            headers,
            set_cookies,
            body: text(&v, "body"),
            elapsed_ms: elapsed,
            error,
        };
    }
}

#[derive(Clone, Debug)]
pub struct CrawlOptions {
    pub max_pages: usize,
    pub max_depth: usize,
    pub concurrency: usize,
    pub same_origin: bool,
    pub timeout_ms: i64,
    /// "links" (default), "markdown", "text" or "html".
    pub format: String,
}

#[derive(Clone, Debug, Serialize)]
struct Page {
    url: String,
    final_url: String,
    depth: usize,
    status: i64,
    ok: bool,
    title: String,
    content_type: String,
    content: String,
    links: Vec<String>,
    elapsed_ms: i64,
    error: String,
}

fn without_fragment(url: &str) -> String {
    match url.split_once('#') {
        Some((a, _)) => a.to_string(),
        None => url.to_string(),
    }
}

fn base_url_of(doc: &crate::dom::Document, fallback: &str) -> String {
    for i in 0..doc.nodes.len() {
        if doc.nodes[i].tag.eq_ignore_ascii_case("base") {
            if let Some(href) = doc.get_attr(doc.nodes[i].id, "href") {
                return crate::html::resolve_url(fallback, href.trim());
            }
        }
    }
    fallback.to_string()
}

fn crawl_one(url: String, depth: usize, timeout_ms: i64, format: String, mut jar: crate::cookies::CookieJar) -> Page {
    let mut opts = FetchOptions::get();
    if timeout_ms > 0 {
        opts.timeout_ms = timeout_ms;
    }
    let res = fetch(&url, &opts, Some(&mut jar));
    let mut page = Page {
        url,
        final_url: res.final_url.clone(),
        depth,
        status: res.status,
        ok: res.ok,
        title: String::new(),
        content_type: res.content_type.clone(),
        content: String::new(),
        links: Vec::new(),
        elapsed_ms: res.elapsed_ms,
        error: if !res.ok && res.error.is_empty() { format!("HTTP status {}", res.status) } else { res.error.clone() },
    };
    let kind = res.content_type.to_ascii_lowercase();
    if !(kind.is_empty() || kind.contains("html")) {
        if format != "links" && (kind.starts_with("text/") || kind.contains("json") || kind.contains("xml")) {
            page.content = res.body.clone();
        }
        return page;
    }
    let doc = crate::html::parse_html(&res.body);
    page.title = doc.title();
    let link_base = base_url_of(&doc, &res.final_url);
    let mut found: std::collections::HashSet<String> = std::collections::HashSet::new();
    for i in 0..doc.nodes.len() {
        if !doc.nodes[i].tag.eq_ignore_ascii_case("a") {
            continue;
        }
        if let Some(href) = doc.get_attr(doc.nodes[i].id, "href") {
            let link = without_fragment(&crate::html::resolve_url(&link_base, href.trim()));
            if (link.starts_with("http://") || link.starts_with("https://")) && found.insert(link.clone()) {
                page.links.push(link);
            }
        }
    }
    page.content = if format == "links" {
        String::new()
    } else if format == "html" {
        res.body.clone()
    } else if format == "text" {
        crate::extract::to_text(&doc, false)
    } else {
        let eo = crate::extract::ExtractOptions {
            base_url: res.final_url.clone(),
            main_only: false,
            include_links: true,
            include_images: true,
        };
        crate::extract::to_markdown(&doc, &eo)
    };
    page
}

/// Breadth-first crawl. Returns a JSON summary with a `pages` array. Every
/// request starts from a copy of `jar`; the caller's jar is not changed.
pub fn crawl(start_url: &str, opts: &CrawlOptions, jar: Option<&crate::cookies::CookieJar>) -> String {
    let base_jar = match jar {
        Some(j) => j.clone(),
        None => crate::cookies::CookieJar::new(),
    };
    let start = without_fragment(start_url);
    let width = std::cmp::min(std::cmp::max(opts.concurrency, 1), 32);
    let mut origin = origin_of(&start);
    let base_jar = std::sync::Arc::new(base_jar);
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    seen.insert(start.clone());
    let mut frontier: Vec<String> = vec![start.clone()];
    let mut pages: Vec<Page> = Vec::new();
    let mut depth: usize = 0;
    while !frontier.is_empty() && pages.len() < opts.max_pages {
        let mut next: Vec<String> = Vec::new();
        let mut at: usize = 0;
        while at < frontier.len() && pages.len() < opts.max_pages {
            // At most `width` workers take the next URL as soon as they are free.
            let take = std::cmp::min(frontier.len() - at, opts.max_pages - pages.len());
            let queue: std::sync::Arc<Vec<String>> = std::sync::Arc::new(frontier[at..at + take].to_vec());
            let cursor = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
            let mut handles = Vec::new();
            for _ in 0..std::cmp::min(width, take) {
                let urls = queue.clone();
                let next_url = cursor.clone();
                let format = opts.format.clone();
                let timeout = opts.timeout_ms;
                let cookies = base_jar.clone();
                let d = depth;
                handles.push(std::thread::spawn(move || {
                    let mut done: Vec<(usize, Page)> = Vec::new();
                    loop {
                        let i = next_url.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                        if i >= urls.len() {
                            break;
                        }
                        let jar: crate::cookies::CookieJar = (*cookies).clone();
                        done.push((i, crawl_one(urls[i].clone(), d, timeout, format.clone(), jar)));
                    }
                    done
                }));
            }
            at += take;
            let mut batch: Vec<(usize, Page)> = Vec::new();
            for h in handles {
                match h.join() {
                    Ok(done) => batch.extend(done),
                    Err(_) => eprintln!("clackium: crawl worker failed at depth {}", depth),
                }
            }
            // Results are read in frontier order, whatever order they arrived in.
            batch.sort_by_key(|p| p.0);
            for (_, page) in batch {
                // The start page may redirect to its canonical origin.
                if depth == 0 && page.ok {
                    origin = origin_of(&page.final_url);
                }
                let landed = without_fragment(&page.final_url);
                seen.insert(landed);
                if depth < opts.max_depth {
                    for link in &page.links {
                        if opts.same_origin && origin_of(link) != origin {
                            continue;
                        }
                        if private_network_refusal(link, &page.final_url).is_some() {
                            continue;
                        }
                        if !seen.contains(link) {
                            seen.insert(link.clone());
                            next.push(link.clone());
                        }
                    }
                }
                pages.push(page);
            }
        }
        frontier = next;
        depth += 1;
    }
    let errors = pages.iter().filter(|p| !p.ok).count();
    let out = json!({
        "ok": errors < pages.len(),
        "start_url": start_url,
        "pages_crawled": pages.len(),
        "errors": errors,
        "pages": serde_json::to_value(&pages).unwrap_or(json!([]))
    });
    out.to_string()
}

#[test]
fn credentials_stay_on_origin() {
    let given = vec![("Authorization".to_string(), "x".to_string()), ("Cookie".to_string(), "a=1".to_string())];
    assert_eq!(hop_headers(&given, true, true, "").len(), 0);
    let same = hop_headers(&given, false, true, "b=2");
    assert_eq!(same.len(), 2);
    assert_eq!(same[1][1], "a=1; b=2");
}

#[test]
fn bad_urls_fail_with_a_reason() {
    let r = fetch("file:///etc/hosts", &FetchOptions::get(), None);
    assert!(!r.ok);
    assert!(!r.error.is_empty());
}

fn serve(listener: std::net::TcpListener, count: usize) {
    use std::io::{Read, Write};
    for _ in 0..count {
        let (mut s, _) = listener.accept().unwrap();
        let mut buf = [0u8; 4096];
        let n = s.read(&mut buf).unwrap();
        let req = String::from_utf8_lossy(&buf[..n]).to_string();
        let reply = if req.starts_with("POST /login") {
            "HTTP/1.1 302 Found\r\nLocation: /home\r\nSet-Cookie: sid=abc; Path=/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_string()
        } else {
            let body = if req.starts_with("GET /home") && req.contains("Cookie: sid=abc") { "welcome \"é\"" } else { "denied" };
            format!("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body)
        };
        s.write_all(reply.as_bytes()).unwrap();
    }
}

#[test]
fn redirect_carries_new_cookies() {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let server = std::thread::spawn(move || serve(listener, 2));
    let mut jar = crate::cookies::CookieJar::new();
    let mut opts = FetchOptions::get();
    opts.method = "POST".to_string();
    opts.body = "u=1".to_string();
    let r = fetch(&format!("http://127.0.0.1:{}/login", port), &opts, Some(&mut jar));
    server.join().unwrap();
    assert_eq!(r.error, "");
    assert_eq!(r.status, 200);
    assert_eq!(r.body, "welcome \"é\"");
    assert_eq!(r.set_cookies.len(), 1);
    assert_eq!(jar.cookies.len(), 1);
    assert!(r.final_url.ends_with("/home"));
}

#[test]
fn crawl_respects_base_href() {
    use std::io::{Read, Write};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let server = std::thread::spawn(move || {
        for _ in 0..2 {
            let (mut s, _) = listener.accept().unwrap();
            let mut buf = [0u8; 4096];
            let n = s.read(&mut buf).unwrap();
            let req = String::from_utf8_lossy(&buf[..n]).to_string();
            let body = if req.starts_with("GET /docs/guide.html") {
                "<html><head><title>Guide</title></head><body>ok</body></html>"
            } else {
                "<html><head><base href=\"/docs/\"><title>Index</title></head><body><a href=\"guide.html\">Guide</a></body></html>"
            };
            let reply = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
            s.write_all(reply.as_bytes()).unwrap();
        }
    });
    let opts = CrawlOptions {
        max_pages: 4,
        max_depth: 1,
        concurrency: 1,
        same_origin: true,
        timeout_ms: 5000,
        format: "markdown".to_string(),
    };
    let start = format!("http://127.0.0.1:{}/", port);
    let out = crawl(&start, &opts, None);
    server.join().unwrap();
    let v: serde_json::Value = serde_json::from_str(&out).unwrap();
    let expected = format!("http://127.0.0.1:{}/docs/guide.html", port);
    assert_eq!(v["pages_crawled"].as_u64(), Some(2));
    assert_eq!(v["pages"][0]["links"][0].as_str(), Some(expected.as_str()));
    assert_eq!(v["pages"][1]["final_url"].as_str(), Some(expected.as_str()));
}


#[test]
fn private_network_address_spaces_and_redirects() {
    assert_eq!(address_space_of_url("http://127.0.0.1:8080/a"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://localhost./a"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://app.localhost/a"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://[::1]:9000/"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://[::ffff:127.0.0.1]/"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://[::ffff:7f00:1]/"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://0x7f000001/"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://2130706433/"), AddressSpace::Loopback);
    assert_eq!(address_space_of_url("http://0177.0.0.1/"), AddressSpace::Loopback);

    assert_eq!(address_space_of_url("http://169.254.169.254/latest/meta-data/"), AddressSpace::Private);
    assert_eq!(address_space_of_url("http://10.0.0.5/"), AddressSpace::Private);
    assert_eq!(address_space_of_url("http://172.16.0.1/"), AddressSpace::Private);
    assert_eq!(address_space_of_url("http://192.168.1.1/"), AddressSpace::Private);
    assert_eq!(address_space_of_url("http://100.64.0.1/"), AddressSpace::Private);
    assert_eq!(address_space_of_url("http://[fe80::1]/"), AddressSpace::Private);
    assert_eq!(address_space_of_url("http://[fd00::1]/"), AddressSpace::Private);
    assert_eq!(address_space_of_url("http://[::ffff:169.254.169.254]/"), AddressSpace::Private);

    assert_eq!(address_space_of_url("https://example.com/"), AddressSpace::Public);
    assert_eq!(address_space_of_url("https://1.1.1.1/"), AddressSpace::Public);

    // Public -> loopback / private is blocked; loopback -> loopback / public is allowed.
    assert!(private_network_refusal("http://127.0.0.1:8787/", "https://example.com/").is_some());
    assert!(private_network_refusal("http://169.254.169.254/latest/meta-data/", "https://example.com/").is_some());
    assert!(private_network_refusal("http://127.0.0.1:8787/", "http://127.0.0.1:3000/").is_none());
    assert!(private_network_refusal("https://example.com/", "http://127.0.0.1:3000/").is_none());
    assert!(private_network_refusal("http://192.168.1.1/", "http://127.0.0.1:3000/").is_none());
    assert!(private_network_refusal("http://127.0.0.1/", "http://192.168.1.1/").is_some());

    // Percent-encoded, Unicode homoglyph, and unparseable targets must fail closed.
    assert!(private_network_refusal("http://127.0.0.%31:8080/", "https://example.com/").is_some());
    assert!(private_network_refusal("http://%6cocalhost:8080/", "https://example.com/").is_some());
    assert!(private_network_refusal("http://\u{24db}ocalhost:8080/", "https://example.com/").is_some());
    assert!(private_network_refusal("not-a-valid-url", "https://example.com/").is_some());
}
