// RFC 6265 cookies and a persistent cookie jar.
//
// A domain that starts with "." matches the host and its subdomains; without
// the dot the cookie is host-only. `expires` is Unix seconds, 0 or less for a
// session cookie.

use serde::{Deserialize, Serialize};
use serde_json::Value;
#[cfg(not(target_os = "windows"))]
use std::os::unix::fs::PermissionsExt;
use std::time::{SystemTime, UNIX_EPOCH};

extern "C" {
    #[axiom]
    fn ck_http_write_private(path: String, content: String) -> i64;
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Cookie {
    pub name: String,
    pub value: String,
    pub domain: String,
    pub path: String,
    pub expires: i64,
    pub secure: bool,
    pub http_only: bool,
    pub same_site: String,
}

#[derive(Clone, Debug)]
pub struct CookieJar {
    pub cookies: Vec<Cookie>,
}

#[derive(Clone, Debug)]
pub struct UrlParts {
    pub scheme: String,
    pub host: String,
    pub port: u16,
    pub path: String,
    pub query: String,
}

fn now_secs() -> i64 {
    match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(d) => d.as_secs() as i64,
        Err(_) => 0,
    }
}

pub fn parse_url(url: &str) -> Option<UrlParts> {
    let (scheme, rest) = url.trim().split_once("://")?;
    let scheme = scheme.to_ascii_lowercase();
    let rest = match rest.split_once('#') {
        Some((a, _)) => a.to_string(),
        None => rest.to_string(),
    };
    let mut end = rest.len();
    for (i, c) in rest.char_indices() {
        if c == '/' || c == '?' || c == '\\' {
            end = i;
            break;
        }
    }
    let mut authority = rest[..end].to_string();
    let tail = rest[end..].to_string();
    if let Some((_, h)) = authority.rsplit_once('@') {
        authority = h.to_string();
    }
    let default_port: u16 = if scheme == "https" || scheme == "wss" { 443 } else { 80 };
    let mut host = authority.clone();
    let mut port = default_port;
    let is_v6 = authority.starts_with("[");
    let split = if is_v6 { authority.rsplit_once("]:") } else { authority.rsplit_once(':') };
    if let Some((h, p)) = split {
        host = if is_v6 { format!("{}]", h) } else { h.to_string() };
        if !p.is_empty() {
            port = match p.parse::<u16>() {
                Ok(n) => n,
                Err(_) => return None,
            };
        }
    }
    let host = host.to_ascii_lowercase().trim_end_matches('.').to_string();
    if host.is_empty() {
        return None;
    }
    let (path, query) = match tail.split_once('?') {
        Some((p, q)) => (p.to_string(), q.to_string()),
        None => (tail.clone(), String::new()),
    };
    let path = if path.starts_with("/") { path } else { "/".to_string() };
    Some(UrlParts { scheme, host, port, path, query })
}

fn is_ip(host: &str) -> bool {
    if host.starts_with("[") {
        return true;
    }
    let parts: Vec<&str> = host.split('.').collect();
    parts.len() == 4 && parts.iter().all(|p| p.parse::<u8>().is_ok())
}

fn is_loopback(host: &str) -> bool {
    host == "localhost" || host.ends_with(".localhost") || host == "[::1]" || (is_ip(host) && host.starts_with("127."))
}

// Not the full public suffix list: single labels and the usual two-level forms.
fn is_public_suffix(domain: &str) -> bool {
    match domain.split_once('.') {
        None => true,
        Some((second, top)) => {
            top.len() == 2
                && !top.contains(".")
                && ["co", "com", "net", "org", "gov", "edu", "ac"].contains(&second)
        }
    }
}

fn bare(domain: &str) -> String {
    domain.trim_start_matches('.').to_ascii_lowercase()
}

/// True when `host` is `domain` or a subdomain of it.
fn within(host: &str, domain: &str) -> bool {
    host == domain || (!is_ip(host) && host.ends_with(&format!(".{}", domain)))
}

/// The last two labels (three under a two-level suffix).
fn site_of(host: &str) -> String {
    if is_ip(host) {
        return host.to_string();
    }
    let labels: Vec<&str> = host.split('.').collect();
    let n = labels.len();
    if n <= 2 {
        return host.to_string();
    }
    let two = format!("{}.{}", labels[n - 2], labels[n - 1]);
    if is_public_suffix(&two) {
        format!("{}.{}", labels[n - 3], two)
    } else {
        two
    }
}

pub fn same_site_hosts(a: &str, b: &str) -> bool {
    site_of(a) == site_of(b)
}

fn domain_match(cookie_domain: &str, host: &str) -> bool {
    if cookie_domain.starts_with(".") {
        within(host, &bare(cookie_domain))
    } else {
        host == bare(cookie_domain)
    }
}

fn path_match(cookie_path: &str, path: &str) -> bool {
    if cookie_path.is_empty() || path == cookie_path {
        return true;
    }
    if !path.starts_with(cookie_path) {
        return false;
    }
    cookie_path.ends_with("/") || path[cookie_path.len()..].starts_with("/")
}

fn default_cookie_path(path: &str) -> String {
    match path.rfind('/') {
        Some(i) => {
            if i == 0 {
                "/".to_string()
            } else {
                path[..i].to_string()
            }
        }
        None => "/".to_string(),
    }
}

/// `domain_list` is a comma-separated list; empty matches nothing.
pub fn in_domains(cookie_domain: &str, domain_list: &str) -> bool {
    let host = bare(cookie_domain);
    for item in domain_list.split(',') {
        let d = bare(item.trim());
        if !d.is_empty() && within(&host, &d) {
            return true;
        }
    }
    false
}

fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

fn leading_number(s: &str, max_digits: usize) -> Option<i64> {
    let mut n: i64 = 0;
    let mut count: usize = 0;
    for c in s.chars() {
        if !c.is_ascii_digit() {
            break;
        }
        count += 1;
        if count > max_digits {
            return None;
        }
        n = n * 10 + ((c as i64) - ('0' as i64));
    }
    if count == 0 { None } else { Some(n) }
}

/// Cookie date, RFC 6265 section 5.1.1.
pub fn parse_cookie_date(text: &str) -> Option<i64> {
    let cleaned: String = text
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == ':' { c } else { ' ' })
        .collect();
    let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
    let mut time: Option<(i64, i64, i64)> = None;
    let mut day: i64 = 0;
    let mut month: i64 = 0;
    let mut year: i64 = -1;
    for token in cleaned.split_whitespace() {
        if time.is_none() && token.contains(":") {
            let f: Vec<&str> = token.split(':').collect();
            if f.len() == 3 {
                if let (Some(h), Some(m), Some(s)) = (leading_number(f[0], 2), leading_number(f[1], 2), leading_number(f[2], 2)) {
                    time = Some((h, m, s));
                    continue;
                }
            }
        }
        if day == 0 {
            if let Some(d) = leading_number(token, 2) {
                day = d;
                continue;
            }
        }
        if month == 0 && token.len() >= 3 {
            let head = token[..3].to_ascii_lowercase();
            let mut found = false;
            for (i, name) in months.iter().enumerate() {
                if head == *name {
                    month = i as i64 + 1;
                    found = true;
                }
            }
            if found {
                continue;
            }
        }
        if year < 0 {
            if let Some(y) = leading_number(token, 4) {
                year = y;
            }
        }
    }
    let (h, m, s) = time?;
    if (70..=99).contains(&year) {
        year += 1900;
    } else if (0..=69).contains(&year) {
        year += 2000;
    }
    if day < 1 || day > 31 || month == 0 || year < 1601 || h > 23 || m > 59 || s > 59 {
        return None;
    }
    Some(days_from_civil(year, month, day) * 86400 + h * 3600 + m * 60 + s)
}

/// Parse one Set-Cookie value received from `url`; `None` if it must be ignored.
pub fn parse_set_cookie(url: &str, header_val: &str) -> Option<Cookie> {
    let u = parse_url(url)?;
    let secure_origin = u.scheme == "https" || u.scheme == "wss" || is_loopback(&u.host);
    let mut parts = header_val.split(';');
    let pair = parts.next()?;
    let (name, value) = pair.split_once('=')?;
    let name = name.trim().to_string();
    let value = value.trim().to_string();
    if name.is_empty() && value.is_empty() {
        return None;
    }
    if name.len() + value.len() > 4096 || name.chars().any(|c| c.is_control()) || value.chars().any(|c| c.is_control()) {
        return None;
    }
    let mut domain = String::new();
    let mut path = String::new();
    let mut expires: i64 = 0;
    let mut max_age: Option<i64> = None;
    let mut secure = false;
    let mut http_only = false;
    let mut same_site = String::new();
    for attr in parts {
        let (k, v) = match attr.split_once('=') {
            Some((k, v)) => (k.trim().to_ascii_lowercase(), v.trim().to_string()),
            None => (attr.trim().to_ascii_lowercase(), String::new()),
        };
        if k == "domain" {
            domain = bare(&v);
        } else if k == "path" {
            path = if v.starts_with("/") { v } else { String::new() };
        } else if k == "expires" {
            if let Some(t) = parse_cookie_date(&v) {
                expires = if t <= 0 { 1 } else { t };
            }
        } else if k == "max-age" {
            if let Ok(n) = v.parse::<i64>() {
                max_age = Some(n);
            }
        } else if k == "secure" {
            secure = true;
        } else if k == "httponly" {
            http_only = true;
        } else if k == "samesite" {
            let l = v.to_ascii_lowercase();
            if l == "strict" {
                same_site = "Strict".to_string();
            } else if l == "lax" {
                same_site = "Lax".to_string();
            } else if l == "none" {
                same_site = "None".to_string();
            }
        }
    }
    if let Some(n) = max_age {
        // Capped at 400 days, as browsers do.
        expires = if n <= 0 { 1 } else { now_secs() + std::cmp::min(n, 34560000) };
    }
    let stored_domain = if domain.is_empty() {
        u.host.clone()
    } else if is_ip(&u.host) || is_public_suffix(&domain) {
        if domain != u.host {
            return None;
        }
        u.host.clone()
    } else {
        if !within(&u.host, &domain) {
            return None;
        }
        format!(".{}", domain)
    };
    if path.is_empty() {
        path = default_cookie_path(&u.path);
    }
    if secure && !secure_origin {
        return None;
    }
    let lower = name.to_ascii_lowercase();
    if lower.starts_with("__secure-") && !secure {
        return None;
    }
    if lower.starts_with("__host-") && (!secure || !domain.is_empty() || path != "/") {
        return None;
    }
    Some(Cookie { name, value, domain: stored_domain, path, expires, secure, http_only, same_site })
}

fn json_str(v: &Value, keys: &[&str]) -> String {
    for k in keys {
        if let Some(s) = v.get(*k).and_then(|x| x.as_str()) {
            return s.to_string();
        }
    }
    String::new()
}

fn json_bool(v: &Value, keys: &[&str]) -> bool {
    for k in keys {
        if let Some(b) = v.get(*k).and_then(|x| x.as_bool()) {
            return b;
        }
    }
    false
}

impl CookieJar {
    pub fn new() -> CookieJar {
        CookieJar { cookies: Vec::new() }
    }

    pub fn default_path() -> String {
        if let Ok(p) = std::env::var("CLACKIUM_COOKIE_JAR") {
            if !p.is_empty() {
                return p;
            }
        }
        let home = std::env::var("HOME").ok().filter(|v| !v.is_empty())
            .or_else(|| std::env::var("USERPROFILE").ok().filter(|v| !v.is_empty()));
        match home {
            Some(h) => if std::env::consts::OS == "windows" {
                if let Ok(la) = std::env::var("LOCALAPPDATA") {
                    if !la.is_empty() { return format!("{}\\Clackium\\cookies.json", la); }
                }
                format!("{}\\.local\\share\\clackium\\cookies.json", h)
            } else {
                format!("{}/.local/share/clackium/cookies.json", h)
            },
            None => ".clackium-cookies.json".to_string(),
        }
    }

    /// A missing file is an empty jar. An unreadable one is reported, and its
    /// text is kept next to it so that the next save does not destroy it.
    pub fn load(path: &str) -> CookieJar {
        let mut jar = CookieJar::new();
        if !std::path::Path::new(path).exists() {
            return jar;
        }
        match std::fs::read_to_string(path) {
            Ok(text) => match CookieJar::from_json(&text) {
                Ok(list) => {
                    for c in list {
                        jar.set(c);
                    }
                }
                Err(e) => {
                    let keep = format!("{}.corrupt", path);
                    let rc = unsafe { ck_http_write_private(keep.clone(), text.clone()) };
                    eprintln!("clackium: cookie jar {} is not valid ({}); copy at {} (status {})", path, e, keep, rc);
                }
            },
            Err(e) => eprintln!("clackium: cannot read cookie jar {}: {}", path, e),
        }
        jar
    }

    pub fn save(&self, path: &str) -> Result<(), String> {
        let rc = unsafe { ck_http_write_private(path.to_string(), self.to_json()) };
        if rc == 0 {
            Ok(())
        } else {
            Err(format!("cannot write cookie jar {} (os error {})", path, rc))
        }
    }

    /// Reload-merge-save: apply `updates` on top of what is on disk now, so a
    /// long-running process never overwrites newer cookies with stale copies.
    /// `self` becomes the merged jar.
    pub fn save_merged(&mut self, path: &str, updates: &[Cookie]) -> Result<(), String> {
        let none: Vec<Cookie> = Vec::new();
        self.save_merged_with_removals(path, updates, &none)
    }

    /// Like `save_merged`, first removing `removals` (an empty domain or path matches any).
    pub fn save_merged_with_removals(&mut self, path: &str, updates: &[Cookie], removals: &[Cookie]) -> Result<(), String> {
        let lock = lock_jar(path)?;
        let result = merge_on_disk(path, updates, removals);
        let _ = std::fs::remove_file(lock.as_str());
        self.cookies = result?.cookies;
        Ok(())
    }

    /// Insert or replace by (name, domain, path). An expired cookie removes.
    pub fn set(&mut self, c: Cookie) {
        let mut c = c;
        c.domain = c.domain.to_ascii_lowercase();
        if c.path.is_empty() {
            c.path = "/".to_string();
        }
        let expired = c.expires > 0 && c.expires <= now_secs();
        let mut found: Option<usize> = None;
        for (i, old) in self.cookies.iter().enumerate() {
            if old.name == c.name && old.domain == c.domain && old.path == c.path {
                found = Some(i);
                break;
            }
        }
        match found {
            Some(i) => {
                if expired {
                    self.cookies.remove(i);
                } else {
                    self.cookies[i] = c;
                }
            }
            None => {
                if !expired {
                    self.cookies.push(c);
                }
            }
        }
    }

    /// Set every cookie that passes the comma-separated domain lists.
    pub fn merge(&mut self, incoming: &[Cookie], domain_filter: &str, exclude_filter: &str) -> usize {
        let mut count: usize = 0;
        for c in incoming {
            if !domain_filter.trim().is_empty() && !in_domains(&c.domain, domain_filter) {
                continue;
            }
            if in_domains(&c.domain, exclude_filter) {
                continue;
            }
            self.set(c.clone());
            count += 1;
        }
        count
    }

    /// An empty `domain` or `path` matches any.
    pub fn remove(&mut self, name: &str, domain: &str, path: &str) -> bool {
        let before = self.cookies.len();
        let mut kept: Vec<Cookie> = Vec::new();
        for c in &self.cookies {
            let hit = c.name == name
                && (domain.is_empty() || bare(&c.domain) == bare(domain))
                && (path.is_empty() || c.path == path);
            if !hit {
                kept.push(c.clone());
            }
        }
        self.cookies = kept;
        self.cookies.len() != before
    }

    /// Remove cookies of the listed domains, or all when the filter is empty.
    pub fn clear(&mut self, domain_filter: &str) -> usize {
        let before = self.cookies.len();
        let mut kept: Vec<Cookie> = Vec::new();
        if !domain_filter.trim().is_empty() {
            for c in &self.cookies {
                if !in_domains(&c.domain, domain_filter) {
                    kept.push(c.clone());
                }
            }
        }
        self.cookies = kept;
        before - self.cookies.len()
    }

    /// Cookies for a request. `initiator` is the URL that caused it, empty for
    /// a direct navigation; a cross-site one withholds SameSite cookies.
    pub fn for_request(&self, url: &str, initiator: &str, method: &str) -> Vec<Cookie> {
        let mut out: Vec<Cookie> = Vec::new();
        let u = match parse_url(url) {
            Some(u) => u,
            None => return out,
        };
        let secure_origin = u.scheme == "https" || u.scheme == "wss" || is_loopback(&u.host);
        let cross_site = match parse_url(initiator) {
            Some(i) => !same_site_hosts(&i.host, &u.host),
            None => false,
        };
        let safe = method == "GET" || method == "HEAD";
        let now = now_secs();
        for c in &self.cookies {
            if c.expires > 0 && c.expires <= now {
                continue;
            }
            if c.secure && !secure_origin {
                continue;
            }
            if !domain_match(&c.domain, &u.host) || !path_match(&c.path, &u.path) {
                continue;
            }
            if cross_site {
                let policy = c.same_site.to_ascii_lowercase();
                if policy == "strict" || (policy != "none" && !safe) {
                    continue;
                }
            }
            out.push(c.clone());
        }
        // Longer paths first; the sort is stable, so older cookies stay ahead.
        out.sort_by(|a, b| b.path.len().cmp(&a.path.len()));
        out
    }

    pub fn for_url(&self, url: &str) -> Vec<Cookie> {
        self.for_request(url, "", "GET")
    }

    pub fn header_for_url(&self, url: &str) -> String {
        cookie_header(&self.for_url(url))
    }

    pub fn ingest_set_cookie(&mut self, url: &str, header_val: &str) {
        let c = match parse_set_cookie(url, header_val) {
            Some(c) => c,
            None => return,
        };
        // A plain-HTTP response may not replace a Secure cookie.
        if let Some(u) = parse_url(url) {
            if u.scheme == "http" && !is_loopback(&u.host) {
                for old in &self.cookies {
                    if old.secure && old.name == c.name && domain_match(&old.domain, &u.host) {
                        return;
                    }
                }
            }
        }
        self.set(c);
    }

    pub fn to_json(&self) -> String {
        match serde_json::to_string_pretty(&self.cookies) {
            Ok(s) => s,
            Err(_) => "[]".to_string(),
        }
    }

    /// Accepts an array or `{"cookies": [...]}`, with either snake_case or the
    /// camelCase names that browser protocols use.
    pub fn from_json(s: &str) -> Result<Vec<Cookie>, String> {
        let v: Value = serde_json::from_str(s).map_err(|e| format!("invalid cookie JSON: {}", e))?;
        let list = if v.is_array() {
            v.clone()
        } else {
            match v.get("cookies") {
                Some(c) => c.clone(),
                None => return Err("cookie JSON has no cookie array".to_string()),
            }
        };
        let items = match list.as_array() {
            Some(a) => a.clone(),
            None => return Err("cookie JSON has no cookie array".to_string()),
        };
        let mut out: Vec<Cookie> = Vec::new();
        for item in &items {
            let name = json_str(item, &["name"]);
            let domain = json_str(item, &["domain"]);
            if domain.is_empty() {
                return Err(format!("cookie '{}' has no domain", name));
            }
            let mut expires: i64 = 0;
            for k in ["expires", "expirationDate"] {
                if let Some(x) = item.get(k) {
                    if let Some(n) = x.as_i64() {
                        expires = n;
                        break;
                    }
                    if let Some(f) = x.as_f64() {
                        expires = f as i64;
                        break;
                    }
                }
            }
            out.push(Cookie {
                name,
                value: json_str(item, &["value"]),
                domain,
                path: json_str(item, &["path"]),
                expires: if expires < 0 { 0 } else { expires },
                secure: json_bool(item, &["secure"]),
                http_only: json_bool(item, &["http_only", "httpOnly"]),
                same_site: json_str(item, &["same_site", "sameSite"]),
            });
        }
        Ok(out)
    }

    pub fn to_netscape(&self) -> String {
        let mut out = String::from("# Netscape HTTP Cookie File\n");
        for c in &self.cookies {
            if c.name.contains("\t") || c.value.contains("\t") || c.value.contains("\n") {
                continue;
            }
            let prefix = if c.http_only { "#HttpOnly_" } else { "" };
            let subdomains = if c.domain.starts_with(".") { "TRUE" } else { "FALSE" };
            let secure = if c.secure { "TRUE" } else { "FALSE" };
            let expires = if c.expires > 0 { c.expires } else { 0 };
            out.push_str(&format!("{}{}\t{}\t{}\t{}\t{}\t{}\t{}\n", prefix, c.domain, subdomains, c.path, secure, expires, c.name, c.value));
        }
        out
    }

    pub fn from_import(s: &str) -> Result<Vec<Cookie>, String> {
        let start = s.trim_start();
        if start.starts_with('[') || start.starts_with('{') {
            return CookieJar::from_json(start);
        }
        for line in s.lines() {
            if line.trim().is_empty() || (line.starts_with("#") && !line.starts_with("#HttpOnly_")) {
                continue;
            }
            if line.split('\t').count() < 7 {
                return Err("expected cookie JSON or a Netscape cookie file".to_string());
            }
        }
        Ok(CookieJar::from_netscape(s))
    }

    pub fn from_netscape(s: &str) -> Vec<Cookie> {
        let mut out: Vec<Cookie> = Vec::new();
        for raw in s.lines() {
            let mut line = raw.trim_end_matches('\r').to_string();
            let mut http_only = false;
            if line.starts_with("#HttpOnly_") {
                http_only = true;
                line = line["#HttpOnly_".len()..].to_string();
            } else if line.starts_with("#") || line.trim().is_empty() {
                continue;
            }
            let f: Vec<&str> = line.split('\t').collect();
            if f.len() < 7 {
                continue;
            }
            let mut domain = f[0].to_string();
            if f[1].eq_ignore_ascii_case("TRUE") && !domain.starts_with(".") {
                domain = format!(".{}", domain);
            }
            let expires = match f[4].parse::<i64>() {
                Ok(n) => n,
                Err(_) => 0,
            };
            out.push(Cookie {
                name: f[5].to_string(),
                value: f[6].to_string(),
                domain,
                path: f[2].to_string(),
                expires,
                secure: f[3].eq_ignore_ascii_case("TRUE"),
                http_only,
                same_site: String::new(),
            });
        }
        out
    }
}

fn merge_on_disk(path: &str, updates: &[Cookie], removals: &[Cookie]) -> Result<CookieJar, String> {
    if std::path::Path::new(path).exists() {
        if let Err(e) = std::fs::read_to_string(path) {
            return Err(format!("cannot read cookie jar {}: {}", path, e));
        }
    }
    let mut jar = CookieJar::load(path);
    for c in removals {
        let _ = jar.remove(&c.name, &c.domain, &c.path);
    }
    for c in updates {
        jar.set(c.clone());
    }
    jar.save(path)?;
    Ok(jar)
}

/// Exclusive lock file next to the jar; one left behind by a dead process expires.
fn lock_jar(path: &str) -> Result<String, String> {
    let dir_opt = path.rfind('/').or_else(|| path.rfind('\\')).map(|i| &path[..i]);
    if let Some(dir) = dir_opt {
        if !dir.is_empty() && !std::path::Path::new(dir).exists() {
            if let Err(e) = std::fs::create_dir_all(dir) {
                return Err(format!("cannot create {}: {}", dir, e));
            }
            #[cfg(not(target_os = "windows"))]
            { let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700)); }
        }
    }
    let lock = format!("{}.lock", path);
    for _ in 0..1000 {
        match std::fs::OpenOptions::new().write(true).create_new(true).open(lock.as_str()) {
            Ok(_) => return Ok(lock),
            Err(e) => {
                if e.kind() != std::io::ErrorKind::AlreadyExists {
                    return Err(format!("cannot lock cookie jar {}: {}", path, e));
                }
            }
        }
        if let Ok(meta) = std::fs::metadata(lock.as_str()) {
            if let Ok(modified) = meta.modified() {
                if let Ok(age) = modified.elapsed() {
                    if age.as_secs() > 10 {
                        let _ = std::fs::remove_file(lock.as_str());
                    }
                }
            }
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    Err(format!("cookie jar {} is locked by another process", path))
}

fn same_key(a: &Cookie, b: &Cookie) -> bool {
    a.name == b.name && a.domain == b.domain && a.path == b.path
}

fn same_content(a: &Cookie, b: &Cookie) -> bool {
    let drift = a.expires - b.expires;
    a.value == b.value && drift >= -1 && drift <= 1
}

/// Cookies of `after` that are new or differ from `before`.
pub fn changed_cookies(before: &[Cookie], after: &[Cookie]) -> Vec<Cookie> {
    let mut old: std::collections::HashMap<(&str, &str, &str), &Cookie> = std::collections::HashMap::new();
    for c in before {
        old.insert((c.name.as_str(), c.domain.as_str(), c.path.as_str()), c);
    }
    let mut out: Vec<Cookie> = Vec::new();
    for c in after {
        let same = match old.get(&(c.name.as_str(), c.domain.as_str(), c.path.as_str())) {
            Some(b) => same_content(b, c),
            None => false,
        };
        if !same {
            out.push(c.clone());
        }
    }
    out
}

/// Cookies of `before` that `after` no longer holds.
pub fn gone_cookies(before: &[Cookie], after: &[Cookie]) -> Vec<Cookie> {
    let mut out: Vec<Cookie> = Vec::new();
    for c in before {
        if !after.iter().any(|a| same_key(a, c)) {
            out.push(c.clone());
        }
    }
    out
}

/// Writes `content` atomically to a mode 0600 file.
pub fn write_private_file(path: &str, content: &str) -> Result<(), String> {
    let rc = unsafe { ck_http_write_private(path.to_string(), content.to_string()) };
    if rc == 0 {
        Ok(())
    } else {
        Err(format!("cannot write {} (os error {})", path, rc))
    }
}

/// The value of a Cookie request header.
pub fn cookie_header(cookies: &[Cookie]) -> String {
    let mut parts: Vec<String> = Vec::new();
    for c in cookies {
        if c.name.is_empty() {
            parts.push(c.value.clone());
        } else {
            parts.push(format!("{}={}", c.name, c.value));
        }
    }
    parts.join("; ")
}

#[test]
fn url_parts() {
    let u = parse_url("https://u:p@Example.COM:8443/a/b?x=1#f").unwrap();
    assert_eq!(u.host, "example.com");
    assert_eq!(u.port, 8443);
    assert_eq!(u.path, "/a/b");
    assert_eq!(u.query, "x=1");
    let v = parse_url("http://[::1]:90").unwrap();
    assert_eq!(v.host, "[::1]");
    assert_eq!(v.port, 90);
    assert_eq!(v.path, "/");
}

#[test]
fn cookie_dates() {
    assert_eq!(parse_cookie_date("Sun, 06 Nov 1994 08:49:37 GMT"), Some(784111777));
    assert_eq!(parse_cookie_date("Sunday, 06-Nov-94 08:49:37 GMT"), Some(784111777));
    assert_eq!(parse_cookie_date("soon"), None);
}

#[test]
fn domain_and_path_scope() {
    let mut j = CookieJar::new();
    j.ingest_set_cookie("https://www.example.com/a/b", "h=1");
    j.ingest_set_cookie("https://www.example.com/", "d=2; Domain=example.com; Path=/");
    assert_eq!(j.header_for_url("https://www.example.com/a/x"), "h=1; d=2");
    assert_eq!(j.header_for_url("https://api.example.com/a/x"), "d=2");
    assert_eq!(j.header_for_url("https://www.example.com/ab"), "d=2");
    assert_eq!(j.header_for_url("https://badexample.com/"), "");
}

#[test]
fn rejected_cookies() {
    let url = "https://www.example.com/";
    assert!(parse_set_cookie(url, "a=1; Domain=com").is_none());
    assert!(parse_set_cookie("https://a.co.uk/", "a=1; Domain=co.uk").is_none());
    assert!(parse_set_cookie(url, "a=1; Domain=other.com").is_none());
    assert!(parse_set_cookie("http://example.com/", "a=1; Secure").is_none());
    assert!(parse_set_cookie(url, "__Host-a=1; Secure; Path=/; Domain=example.com").is_none());
    assert!(parse_set_cookie(url, "__Host-a=1; Secure; Path=/").is_some());
}

#[test]
fn expiry_secure_and_samesite() {
    let mut j = CookieJar::new();
    j.ingest_set_cookie("https://example.com/", "a=1; Secure; SameSite=Strict");
    j.ingest_set_cookie("https://example.com/", "b=2; SameSite=Lax; Max-Age=60");
    assert_eq!(j.header_for_url("http://example.com/"), "b=2");
    assert_eq!(j.for_request("https://example.com/", "https://other.org/", "GET").len(), 1);
    assert_eq!(j.for_request("https://example.com/", "https://other.org/", "POST").len(), 0);
    j.ingest_set_cookie("http://example.com/", "a=evil");
    assert_eq!(j.cookies[0].value, "1");
    j.ingest_set_cookie("https://example.com/", "b=; Max-Age=0");
    assert_eq!(j.cookies.len(), 1);
}

#[test]
fn merge_remove_clear() {
    let src = CookieJar::from_netscape(".a.com\tTRUE\t/\tFALSE\t0\tx\t1\n#HttpOnly_b.org\tFALSE\t/\tTRUE\t0\ty\t2\n");
    assert_eq!(src.len(), 2);
    assert!(src[1].http_only);
    let mut j = CookieJar::new();
    assert_eq!(j.merge(&src, "a.com,b.org", "b.org"), 1);
    assert_eq!(j.merge(&src, "", ""), 2);
    assert!(j.remove("x", "a.com", ""));
    assert!(!j.remove("x", "", ""));
    assert_eq!(j.clear("nothing.net"), 0);
    assert_eq!(j.clear(""), 1);
}

#[test]
fn json_netscape_and_file_round_trip() {
    let mut j = CookieJar::new();
    let list = CookieJar::from_json("{\"cookies\":[{\"name\":\"s\",\"value\":\"v\",\"domain\":\".a.com\",\"path\":\"/\",\"expires\":-1,\"httpOnly\":true,\"sameSite\":\"Lax\"}]}").unwrap();
    assert_eq!(list[0].expires, 0);
    j.merge(&list, "", "");
    assert_eq!(CookieJar::from_netscape(&j.to_netscape())[0].domain, ".a.com");
    let dir = format!("{}/clackium-jar-{}", std::env::temp_dir().display(), std::process::id());
    let path = format!("{}/cookies.json", dir);
    j.save(&path).unwrap();
    let back = CookieJar::load(&path);
    assert_eq!(back.cookies.len(), 1);
    assert!(back.cookies[0].http_only);
    #[cfg(not(target_os = "windows"))]
    {
        #[cfg(not(target_os = "windows"))]
        {
            let mode = std::process::Command::new("ls").arg("-l").arg(&path).output().unwrap();
            assert!(String::from_utf8_lossy(&mode.stdout).starts_with("-rw-------"));
        }
    }
    std::fs::remove_dir_all(&dir).unwrap();
}

#[cfg(test)]
mod merge_tests {
    use super::*;

    fn test_cookie(name: &str, value: &str) -> Cookie {
        Cookie { name: name.to_string(), value: value.to_string(), domain: "a.com".to_string(), path: "/".to_string(),
            expires: 0, secure: false, http_only: false, same_site: "Lax".to_string() }
    }

    #[test]
    fn save_merged_keeps_newer_disk_cookies() {
        let dir = format!("{}/clackium-merge-{}", std::env::temp_dir().display(), crate::mcp::random_id());
        let path = format!("{}/cookies.json", dir);
        let mut stale = CookieJar::new();
        stale.set(test_cookie("a", "old"));
        stale.set(test_cookie("gone", "1"));
        stale.save(&path).unwrap();
        let mut other = CookieJar::load(&path);
        other.set(test_cookie("a", "new"));
        other.set(test_cookie("b", "2"));
        other.save(&path).unwrap();
        let updates = vec![test_cookie("c", "3")];
        let removals = vec![test_cookie("gone", "1")];
        stale.save_merged_with_removals(&path, &updates, &removals).unwrap();
        let back = CookieJar::load(&path);
        assert_eq!(cookie_header(&back.cookies), "a=new; b=2; c=3");
        assert_eq!(stale.cookies.len(), 3);
        assert!(!std::path::Path::new(format!("{}.lock", path).as_str()).exists());
        let mode = std::process::Command::new("ls").arg("-l").arg(&path).output().unwrap();
        assert!(String::from_utf8_lossy(&mode.stdout).starts_with("-rw-------"));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}

#[test]
fn imports_cookie_arrays_wrappers_and_netscape_rows() {
    let rows = "[{\"domain\":\"example.test\",\"name\":\"a\",\"value\":\"1\"}]";
    assert_eq!(CookieJar::from_import(rows).unwrap().len(), 1);
    assert_eq!(CookieJar::from_import(&format!("  {{\"cookies\":{}}}", rows)).unwrap().len(), 1);
    assert_eq!(CookieJar::from_import("example.test\tFALSE\t/\tFALSE\t0\ta\t1").unwrap().len(), 1);
    assert!(CookieJar::from_import("{}").is_err());
    assert!(CookieJar::from_import("not a cookie file").is_err());
}
