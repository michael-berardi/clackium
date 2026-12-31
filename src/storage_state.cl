// Playwright-compatible storageState (cookies + per-origin localStorage) validation,
// serialization, and pre-navigation hydration.

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

pub const MAX_STORAGE_STATE_COOKIES: usize = 10_000;
pub const MAX_STORAGE_STATE_ORIGINS: usize = 1_000;
pub const MAX_STORAGE_STATE_ENTRIES_PER_ORIGIN: usize = 5_000;
// Playwright's largest expires timestamp: 9999-12-31T23:59:59Z in Unix seconds.
const MAX_EXPIRES_SECONDS: i64 = 253_402_300_799;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct LocalStorageEntry {
    pub name: String,
    pub value: String,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct OriginStorage {
    pub origin: String,
    #[serde(rename = "localStorage")]
    pub local_storage: Vec<LocalStorageEntry>,
}

fn has_control_chars(s: &str) -> bool {
    for b in s.bytes() {
        if b <= 0x08 || (b >= 0x0a && b <= 0x1f) || b == 0x7f {
            return true;
        }
    }
    false
}

/// Normalizes an HTTP(S) origin string to `scheme://host` or `scheme://host:port`.
pub fn normalize_origin(raw: &str) -> Option<String> {
    let u = crate::cookies::parse_url(raw)?;
    if u.scheme != "http" && u.scheme != "https" {
        return None;
    }
    if u.host.is_empty() {
        return None;
    }
    let default_port: u16 = if u.scheme == "https" { 443 } else { 80 };
    let host = if u.host.contains(':') && !u.host.starts_with('[') {
        format!("[{}]", u.host)
    } else {
        u.host
    };
    if u.port == default_port {
        Some(format!("{}://{}", u.scheme, host))
    } else {
        Some(format!("{}://{}:{}", u.scheme, host, u.port))
    }
}

fn normalize_same_site(raw: &str) -> String {
    match raw.to_ascii_lowercase().as_str() {
        "strict" => "Strict".to_string(),
        "none" => "None".to_string(),
        _ => "Lax".to_string(),
    }
}

/// Parses and validates a Playwright-format `storageState` JSON value.
/// Keeps `cookies` and `origins[].localStorage` and ignores unsupported browser fields
/// such as `indexedDB`, `opfs`, or cookie `partitionKey` so files from Chromium/Playwright load cleanly.
pub fn parse_and_validate(val: &Value) -> Result<(Vec<crate::cookies::Cookie>, Vec<OriginStorage>), String> {
    if !val.is_object() {
        return Err("storageState must be a JSON object".to_string());
    }

    let mut cookies: Vec<crate::cookies::Cookie> = Vec::new();
    if let Some(arr) = val.get("cookies") {
        let Some(list) = arr.as_array() else {
            return Err("storageState.cookies must be an array".to_string());
        };
        if list.len() > MAX_STORAGE_STATE_COOKIES {
            return Err(format!("storageState.cookies exceeds maximum of {}", MAX_STORAGE_STATE_COOKIES));
        }
        for (idx, item) in list.iter().enumerate() {
            if !item.is_object() {
                return Err(format!("storageState.cookies[{}] must be an object", idx));
            }
            let name = item["name"].as_str().unwrap_or("").to_string();
            let value = item["value"].as_str().unwrap_or("").to_string();
            if name.is_empty() {
                return Err(format!("storageState.cookies[{}] has empty name", idx));
            }
            if has_control_chars(&name) || name.contains(';') || name.contains('=') {
                return Err(format!("storageState.cookies[{}] has invalid cookie name", idx));
            }
            if has_control_chars(&value) || value.contains(';') {
                return Err(format!("storageState.cookies[{}] has invalid cookie value", idx));
            }
            let mut domain = item["domain"].as_str().unwrap_or("").trim().to_ascii_lowercase();
            let mut path = item["path"].as_str().unwrap_or("/").to_string();
            if domain.is_empty() {
                if let Some(u) = item["url"].as_str().and_then(crate::cookies::parse_url) {
                    domain = u.host;
                    if path.is_empty() {
                        path = u.path;
                    }
                }
            }
            if domain.is_empty() || has_control_chars(&domain) || domain.contains(';') {
                return Err(format!("storageState.cookies[{}] has invalid domain", idx));
            }
            if path.is_empty() {
                path = "/".to_string();
            }
            if has_control_chars(&path) || path.contains(';') {
                return Err(format!("storageState.cookies[{}] has invalid path", idx));
            }
            let raw_exp = item["expires"].as_f64().unwrap_or(0.0);
            let expires: i64 = if !raw_exp.is_finite() || raw_exp <= 0.0 {
                0
            } else if raw_exp > MAX_EXPIRES_SECONDS as f64 {
                MAX_EXPIRES_SECONDS
            } else {
                raw_exp as i64
            };
            let secure = item["secure"].as_bool().unwrap_or(false);
            let http_only = item["httpOnly"].as_bool()
                .or_else(|| item["http_only"].as_bool())
                .unwrap_or(false);
            let same_site = normalize_same_site(
                item["sameSite"].as_str()
                    .or_else(|| item["same_site"].as_str())
                    .unwrap_or("Lax"),
            );
            cookies.push(crate::cookies::Cookie {
                name,
                value,
                domain,
                path,
                expires,
                secure,
                http_only,
                same_site,
            });
        }
    }

    let mut origins: Vec<OriginStorage> = Vec::new();
    if let Some(arr) = val.get("origins") {
        let Some(list) = arr.as_array() else {
            return Err("storageState.origins must be an array".to_string());
        };
        if list.len() > MAX_STORAGE_STATE_ORIGINS {
            return Err(format!("storageState.origins exceeds maximum of {}", MAX_STORAGE_STATE_ORIGINS));
        }
        for (idx, item) in list.iter().enumerate() {
            if !item.is_object() {
                return Err(format!("storageState.origins[{}] must be an object", idx));
            }
            let raw_origin = item["origin"].as_str().unwrap_or("");
            let Some(origin) = normalize_origin(raw_origin) else {
                return Err(format!("storageState.origins[{}] has invalid origin '{}'", idx, raw_origin));
            };
            let mut entries: Vec<LocalStorageEntry> = Vec::new();
            if let Some(ls_val) = item.get("localStorage") {
                let Some(ls_arr) = ls_val.as_array() else {
                    return Err(format!("storageState.origins[{}].localStorage must be an array", idx));
                };
                if ls_arr.len() > MAX_STORAGE_STATE_ENTRIES_PER_ORIGIN {
                    return Err(format!(
                        "storageState.origins[{}].localStorage exceeds maximum of {}",
                        idx, MAX_STORAGE_STATE_ENTRIES_PER_ORIGIN
                    ));
                }
                for (eidx, entry) in ls_arr.iter().enumerate() {
                    let Some(name) = entry["name"].as_str() else {
                        return Err(format!("storageState.origins[{}].localStorage[{}] missing string 'name'", idx, eidx));
                    };
                    let Some(value) = entry["value"].as_str() else {
                        return Err(format!("storageState.origins[{}].localStorage[{}] missing string 'value'", idx, eidx));
                    };
                    // Last value wins on repeated keys, preserving first-seen key order.
                    if let Some(existing) = entries.iter_mut().find(|e| e.name == name) {
                        existing.value = value.to_string();
                    } else {
                        entries.push(LocalStorageEntry {
                            name: name.to_string(),
                            value: value.to_string(),
                        });
                    }
                }
            }
            if let Some(existing_origin) = origins.iter_mut().find(|o| o.origin == origin) {
                for e in entries {
                    if let Some(ex) = existing_origin.local_storage.iter_mut().find(|x| x.name == e.name) {
                        ex.value = e.value;
                    } else {
                        existing_origin.local_storage.push(e);
                    }
                }
            } else {
                origins.push(OriginStorage { origin, local_storage: entries });
            }
        }
    }

    Ok((cookies, origins))
}

/// Formats cookies and per-origin localStorage into Playwright's exact `storageState` JSON shape.
pub fn build_playwright_state(cookies: &[crate::cookies::Cookie], origins: &[OriginStorage]) -> Value {
    let mut pw_cookies: Vec<Value> = Vec::new();
    for c in cookies {
        let expires: i64 = if c.expires > 0 { c.expires } else { -1 };
        pw_cookies.push(json!({
            "name": c.name,
            "value": c.value,
            "domain": c.domain,
            "path": c.path,
            "expires": expires,
            "httpOnly": c.http_only,
            "secure": c.secure,
            "sameSite": normalize_same_site(&c.same_site),
        }));
    }
    json!({
        "cookies": pw_cookies,
        "origins": origins,
    })
}

/// JS snippet that reads `{ origin, localStorage: [{name, value}] }` from the active page.
pub fn read_origin_storage_js() -> &'static str {
    "(() => { \
      try { \
        const o = window.location && window.location.origin; \
        if (!o || o === 'null' || (!o.startsWith('http://') && !o.startsWith('https://'))) return null; \
        const items = []; \
        for (let i = 0; i < window.localStorage.length; i++) { \
          const k = window.localStorage.key(i); \
          if (k !== null) items.push({ name: k, value: String(window.localStorage.getItem(k) ?? '') }); \
        } \
        return { origin: o, localStorage: items }; \
      } catch (e) { return null; } \
    })()"
}

/// JS snippet that immediately applies localStorage items if the active page matches `origin`.
pub fn apply_origin_storage_js(origin: &str, entries: &[LocalStorageEntry]) -> String {
    let origin_json = serde_json::to_string(origin).unwrap_or_else(|_| "\"\"".to_string());
    let entries_json = serde_json::to_string(entries).unwrap_or_else(|_| "[]".to_string());
    format!(
        "(() => {{ \
          try {{ \
            if (!window.location || window.location.origin !== {}) return false; \
            window.localStorage.clear(); \
            const items = {}; \
            for (const it of items) window.localStorage.setItem(it.name, it.value); \
            return true; \
          }} catch (e) {{ return false; }} \
        }})()",
        origin_json, entries_json
    )
}

/// Document-start JS script that hydrates `localStorage` for each origin in `origins` once per
/// hydration token, before page scripts execute.
pub fn hydration_script(origins: &[OriginStorage], token: &str) -> String {
    let mut map = serde_json::Map::new();
    for o in origins {
        map.insert(o.origin.clone(), serde_json::to_value(&o.local_storage).unwrap_or_else(|_| json!([])));
    }
    let map_json = serde_json::to_string(&Value::Object(map)).unwrap_or_else(|_| "{}".to_string());
    let tok_json = serde_json::to_string(token).unwrap_or_else(|_| "\"\"".to_string());
    format!(
        "(() => {{ \
          try {{ \
            const o = window.location && window.location.origin; \
            if (!o || o === 'null') return; \
            const data = {}; \
            if (!Object.prototype.hasOwnProperty.call(data, o)) return; \
            const key = '__ck_storage_state_tok'; \
            const tok = {}; \
            if (window.sessionStorage && window.sessionStorage.getItem(key) === tok) return; \
            window.localStorage.clear(); \
            for (const it of data[o]) window.localStorage.setItem(it.name, it.value); \
            if (window.sessionStorage) window.sessionStorage.setItem(key, tok); \
          }} catch (e) {{}} \
        }})();",
        map_json, tok_json
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn playwright_round_trip_and_unknown_fields_tolerated() {
        let input = json!({
            "cookies": [
                {
                    "name": "sid",
                    "value": "abc123",
                    "domain": ".example.com",
                    "path": "/",
                    "expires": 1900000000,
                    "httpOnly": true,
                    "secure": true,
                    "sameSite": "Strict",
                    "partitionKey": "https://example.com"
                },
                {
                    "name": "sess",
                    "value": "xyz",
                    "domain": "example.com",
                    "path": "/",
                    "expires": -1,
                    "httpOnly": false,
                    "secure": false,
                    "sameSite": "Lax"
                }
            ],
            "origins": [
                {
                    "origin": "https://example.com:443",
                    "localStorage": [
                        { "name": "theme", "value": "light" },
                        { "name": "token", "value": "t1" },
                        { "name": "theme", "value": "dark" }
                    ],
                    "indexedDB": [{ "name": "ignored" }]
                }
            ]
        });
        let (cookies, origins) = parse_and_validate(&input).unwrap();
        assert_eq!(cookies.len(), 2);
        assert_eq!(cookies[0].expires, 1900000000);
        assert!(cookies[0].http_only);
        assert_eq!(cookies[1].expires, 0);
        assert_eq!(origins.len(), 1);
        assert_eq!(origins[0].origin, "https://example.com");
        assert_eq!(origins[0].local_storage.len(), 2);
        assert_eq!(origins[0].local_storage[0].name, "theme");
        assert_eq!(origins[0].local_storage[0].value, "dark");

        let out = build_playwright_state(&cookies, &origins);
        assert_eq!(out["cookies"][0]["httpOnly"], json!(true));
        assert_eq!(out["cookies"][1]["expires"], json!(-1));
        assert_eq!(out["origins"][0]["origin"], json!("https://example.com"));
    }

    #[test]
    fn rejects_invalid_cookie_names_and_control_chars() {
        let bad_semi = json!({ "cookies": [{ "name": "a;b", "value": "1", "domain": "example.com" }] });
        assert!(parse_and_validate(&bad_semi).is_err());

        let bad_eq = json!({ "cookies": [{ "name": "a=b", "value": "1", "domain": "example.com" }] });
        assert!(parse_and_validate(&bad_eq).is_err());

        let bad_ctrl = json!({ "cookies": [{ "name": "a", "value": "bad\nval", "domain": "example.com" }] });
        assert!(parse_and_validate(&bad_ctrl).is_err());

        let bad_val_semi = json!({ "cookies": [{ "name": "a", "value": "1; injected=2", "domain": "example.com" }] });
        assert!(parse_and_validate(&bad_val_semi).is_err());

        let bad_origin = json!({ "origins": [{ "origin": "javascript:alert(1)", "localStorage": [] }] });
        assert!(parse_and_validate(&bad_origin).is_err());
    }

    #[test]
    fn hydration_script_contains_normalized_origin_and_token() {
        let origins = vec![OriginStorage {
            origin: "https://app.example.com".to_string(),
            local_storage: vec![LocalStorageEntry { name: "jwt".to_string(), value: "v1".to_string() }],
        }];
        let js = hydration_script(&origins, "tok-42");
        assert!(js.contains("https://app.example.com"));
        assert!(js.contains("tok-42"));
        assert!(js.contains("localStorage.setItem"));
    }
}
