//! Standalone Clackium Web Apps (PWA / App Mode) CLI & macOS .app bundle builder.
//! Builds native macOS .app bundles powered by Clackium's Bezel engine (zero Chromium).

use serde_json::{json, Value};
use crate::cookies;
use crate::http_client;
use crate::html;

pub fn slugify(name: &str) -> String {
    let mut out = String::new();
    let mut last_dash = false;
    for ch in name.to_lowercase().chars() {
        if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') {
            out.push(ch);
            last_dash = false;
        } else if !last_dash && !out.is_empty() {
            out.push('-');
            last_dash = true;
        }
    }
    while out.ends_with('-') {
        out.pop();
    }
    if out.is_empty() {
        "webapp".to_string()
    } else if out.len() > 48 {
        out[..48].to_string()
    } else {
        out
    }
}

pub fn safe_app_name(raw: &str) -> String {
    let mut out = String::new();
    for ch in raw.trim().chars() {
        if "/\\:*?\"<>|\n\r\t".contains(ch) {
            out.push(' ');
        } else {
            out.push(ch);
        }
    }
    let trimmed = out.trim().to_string();
    if trimmed.is_empty() {
        "Web App".to_string()
    } else if trimmed.len() > 64 {
        trimmed[..64].to_string()
    } else {
        trimmed
    }
}

fn home_dir() -> String {
    std::env::var("HOME").ok().filter(|v| !v.is_empty())
        .or_else(|| std::env::var("USERPROFILE").ok().filter(|v| !v.is_empty()))
        .unwrap_or_else(|| std::env::temp_dir().display().to_string())
}

fn data_dir() -> String {
    if let Ok(d) = std::env::var("CLACKIUM_DATA_DIR") {
        if !d.is_empty() { return d; }
    }
    if std::env::consts::OS == "windows" {
        if let Ok(la) = std::env::var("LOCALAPPDATA") {
            if !la.is_empty() { return format!("{}\\Clackium", la); }
        }
    }
    format!("{}/.local/share/clackium", home_dir())
}

fn registry_path() -> String {
    format!("{}/webapps.json", data_dir())
}

pub fn install_dir() -> String {
    if std::env::consts::OS == "windows" {
        if let Ok(la) = std::env::var("LOCALAPPDATA") {
            if !la.is_empty() { return format!("{}\\Clackium\\WebApps", la); }
        }
        return format!("{}\\Clackium WebApps", home_dir());
    }
    format!("{}/Applications/Clackium Apps", home_dir())
}

pub fn find_desktop_binary() -> Option<String> {
    let win = std::env::consts::OS == "windows";
    if let Some(exe) = std::env::args().next() {
        if let Some(idx) = exe.rfind('/').or_else(|| exe.rfind('\\')) {
            let names: &[&str] = if win { &["clackium-desktop.exe", "Clackium.exe"] } else { &["clackium-desktop"] };
            for name in names {
                let sib = format!("{}/{}", &exe[..idx], name);
                if std::fs::metadata(&sib).is_ok() {
                    return Some(sib);
                }
            }
        }
    }
    if win {
        if let Ok(la) = std::env::var("LOCALAPPDATA") {
            if !la.is_empty() {
                for sub in ["Clackium\\Clackium.exe", "Clackium\\clackium-desktop.exe"] {
                    let p = format!("{}\\{}", la, sub);
                    if std::fs::metadata(&p).is_ok() { return Some(p); }
                }
            }
        }
        return None;
    }
    let std_path = "/Applications/Clackium.app/Contents/MacOS/clackium-desktop".to_string();
    if std::fs::metadata(&std_path).is_ok() {
        return Some(std_path);
    }
    None
}

fn entry_path(a: &Value) -> Option<&str> {
    a.get("appPath")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .or_else(|| a.get("path").and_then(|v| v.as_str()).filter(|s| !s.is_empty()))
}

fn entry_icon(a: &Value) -> Option<&str> {
    a.get("iconUrl")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .or_else(|| a.get("iconDataUrl").and_then(|v| v.as_str()).filter(|s| !s.is_empty()))
}

/// Synchronizes CLI (`appPath`/`iconUrl`) and Windows Desktop (`path`/`iconDataUrl`)
/// aliases while preserving every field on the entry losslessly.
fn normalize_registry_entry(mut v: Value) -> Value {
    if let Some(obj) = v.as_object_mut() {
        let app_path = obj.get("appPath").and_then(|x| x.as_str()).unwrap_or("").to_string();
        let path = obj.get("path").and_then(|x| x.as_str()).unwrap_or("").to_string();
        let canonical_path = if !app_path.is_empty() { app_path.clone() } else { path.clone() };
        if !canonical_path.is_empty() {
            if app_path.is_empty() {
                obj.insert("appPath".to_string(), Value::String(canonical_path.clone()));
            }
            if path.is_empty() {
                obj.insert("path".to_string(), Value::String(canonical_path));
            }
        }

        let icon_url = obj.get("iconUrl").and_then(|x| x.as_str()).unwrap_or("").to_string();
        let icon_data = obj.get("iconDataUrl").and_then(|x| x.as_str()).unwrap_or("").to_string();
        if icon_url.is_empty() && !icon_data.is_empty() {
            obj.insert("iconUrl".to_string(), Value::String(icon_data.clone()));
        }
        if icon_data.is_empty() && !icon_url.is_empty() {
            obj.insert("iconDataUrl".to_string(), Value::String(icon_url));
        }
    }
    v
}

fn load_registry() -> Vec<Value> {
    let raw = std::fs::read_to_string(&registry_path()).unwrap_or_default();
    if raw.is_empty() {
        return Vec::new();
    }
    match serde_json::from_str::<Value>(&raw) {
        Ok(Value::Array(arr)) => arr.into_iter().map(normalize_registry_entry).collect(),
        _ => Vec::new(),
    }
}

fn save_registry(apps: &[Value]) -> Result<(), String> {
    let _ = std::fs::create_dir_all(&data_dir());
    let normalized: Vec<Value> = apps.iter().cloned().map(normalize_registry_entry).collect();
    let text = serde_json::to_string_pretty(&Value::Array(normalized))
        .map_err(|e| format!("encode webapps.json: {}", e))?;
    std::fs::write(&registry_path(), text).map_err(|e| format!("write webapps.json: {}", e))
}

fn parse_icon_size(s: &str) -> i64 {
    let low = s.to_lowercase();
    if low == "any" { return 512; }
    let mut best: i64 = 0;
    for tok in low.split_whitespace() {
        let parts: Vec<&str> = tok.split('x').collect();
        if parts.len() == 2 {
            if let (Ok(w), Ok(h)) = (parts[0].parse::<i64>(), parts[1].parse::<i64>()) {
                let m = if w < h { w } else { h };
                if m > best { best = m; }
            }
        }
    }
    best
}

fn resolve_rel_url(base: &str, rel: &str) -> String {
    let r = rel.trim();
    if r.is_empty() { return String::new(); }
    if r.starts_with("http://") || r.starts_with("https://") { return r.to_string(); }
    if let Some(u) = cookies::parse_url(base) {
        if r.starts_with("//") {
            return format!("{}:{}", u.scheme, r);
        }
        let origin = if (u.scheme == "https" && u.port == 443) || (u.scheme == "http" && u.port == 80) {
            format!("{}://{}", u.scheme, u.host)
        } else {
            format!("{}://{}:{}", u.scheme, u.host, u.port)
        };
        if r.starts_with('/') {
            return format!("{}{}", origin, r);
        }
        let dir = match u.path.rfind('/') {
            Some(i) => &u.path[..=i],
            None => "/",
        };
        return format!("{}{}{}", origin, dir, r);
    }
    r.to_string()
}

pub fn xml_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c if c < ' ' && c != '\t' && c != '\n' && c != '\r' => {},
            c => out.push(c),
        }
    }
    out
}

pub fn same_origin_http_url(base_url: &str, candidate: &str) -> bool {
    let Some(b) = cookies::parse_url(base_url) else { return false; };
    let Some(c) = cookies::parse_url(candidate) else { return false; };
    (c.scheme == "http" || c.scheme == "https") && c.scheme == b.scheme && c.host.eq_ignore_ascii_case(&b.host) && c.port == b.port
}

pub struct DiscoveredWebApp {
    pub name: String,
    pub url: String,
    pub scope: String,
    pub host: String,
    pub theme_color: String,
    pub icon_urls: Vec<String>,
}

pub fn discover_webapp(url: &str) -> DiscoveredWebApp {
    let parts = cookies::parse_url(url);
    let host = parts.as_ref().map(|p| p.host.clone()).unwrap_or_else(|| "webapp".to_string());
    let scheme = parts.as_ref().map(|p| p.scheme.clone()).unwrap_or_else(|| "https".to_string());
    let origin = format!("{}://{}", scheme, host);
    let mut name = host.trim_start_matches("www.").to_string();
    let mut start_url = url.to_string();
    let mut scope = format!("{}/", origin);
    let mut theme_color = String::new();
    let mut scored_icons: Vec<(i64, String)> = Vec::new();

    let mut opts = http_client::FetchOptions::get();
    opts.timeout_ms = 10000;
    let resp = http_client::fetch(url, &opts, None);
    if resp.error.is_empty() && !resp.body.is_empty() {
        let final_url = if resp.final_url.is_empty() { url.to_string() } else { resp.final_url.clone() };
        let doc = html::parse_html(&resp.body);
        let mut manifest_href = String::new();

        let mut i: usize = 0;
        while i < doc.nodes.len() {
            let tag = doc.nodes[i].tag.clone();
            if tag == "title" && name == host.trim_start_matches("www.") {
                let t = doc.text_content(i).trim().to_string();
                if !t.is_empty() { name = t; }
            } else if tag == "meta" {
                let mname = doc.get_attr(i, "name").unwrap_or_default().to_lowercase();
                let mprop = doc.get_attr(i, "property").unwrap_or_default().to_lowercase();
                let content = doc.get_attr(i, "content").unwrap_or_default().trim().to_string();
                if !content.is_empty() {
                    if mname == "application-name" || mname == "apple-mobile-web-app-title" || mprop == "og:site_name" {
                        name = content;
                    } else if mname == "theme-color" && theme_color.is_empty() {
                        theme_color = content;
                    }
                }
            } else if tag == "link" {
                let rel = doc.get_attr(i, "rel").unwrap_or_default().to_lowercase();
                let href = doc.get_attr(i, "href").unwrap_or_default();
                if !href.is_empty() {
                    let abs = resolve_rel_url(&final_url, &href);
                    if rel.contains("manifest") && manifest_href.is_empty() {
                        manifest_href = abs;
                    } else if rel.contains("apple-touch-icon") {
                        let sizes = doc.get_attr(i, "sizes").unwrap_or_default();
                        let sz = parse_icon_size(&sizes);
                        scored_icons.push((if sz > 0 { sz + 55 } else { 235 }, abs));
                    } else if rel.contains("icon") {
                        let sizes = doc.get_attr(i, "sizes").unwrap_or_default();
                        let sz = parse_icon_size(&sizes);
                        let mut sc = if sz > 0 { sz } else { 32 };
                        if abs.to_lowercase().contains(".png") { sc += 50; }
                        if abs.to_lowercase().ends_with(".ico") { sc -= 30; }
                        scored_icons.push((sc, abs));
                    }
                }
            }
            i += 1;
        }

        if !manifest_href.is_empty() {
            let mresp = http_client::fetch(&manifest_href, &opts, None);
            if mresp.error.is_empty() && !mresp.body.is_empty() {
                if let Ok(m) = serde_json::from_str::<Value>(&mresp.body) {
                    if let Some(sn) = m.get("short_name").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()) {
                        name = sn.trim().to_string();
                    } else if let Some(mn) = m.get("name").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()) {
                        name = mn.trim().to_string();
                    }
                    if let Some(su) = m.get("start_url").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()) {
                        let r = resolve_rel_url(&manifest_href, su);
                        if !r.is_empty() && same_origin_http_url(&final_url, &r) { start_url = r; }
                    }
                    if let Some(sc) = m.get("scope").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()) {
                        let r = resolve_rel_url(&manifest_href, sc);
                        if !r.is_empty() && same_origin_http_url(&final_url, &r) { scope = r; }
                    }
                    if let Some(tc) = m.get("theme_color").and_then(|v| v.as_str()).filter(|s| !s.trim().is_empty()) {
                        theme_color = tc.trim().to_string();
                    }
                    if let Some(icons) = m.get("icons").and_then(|v| v.as_array()) {
                        for ic in icons {
                            if let Some(src) = ic.get("src").and_then(|v| v.as_str()) {
                                let abs = resolve_rel_url(&manifest_href, src);
                                if abs.is_empty() { continue; }
                                let sz = parse_icon_size(ic.get("sizes").and_then(|v| v.as_str()).unwrap_or(""));
                                let ty = ic.get("type").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                                let purp = ic.get("purpose").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                                let mut sc = sz + 80;
                                if ty.contains("png") || abs.to_lowercase().contains(".png") { sc += 60; }
                                else if ty.contains("webp") { sc += 40; }
                                if purp.contains("monochrome") { sc -= 140; }
                                scored_icons.push((sc, abs));
                            }
                        }
                    }
                }
            }
        }
    }

    scored_icons.sort_by(|a, b| b.0.cmp(&a.0));
    let mut icon_urls: Vec<String> = Vec::new();
    for (_, u) in scored_icons {
        if !icon_urls.contains(&u) {
            icon_urls.push(u);
        }
    }
    icon_urls.push(format!("{}/apple-touch-icon.png", origin));
    icon_urls.push(format!("{}/favicon.ico", origin));

    DiscoveredWebApp {
        name: safe_app_name(&name),
        url: start_url,
        scope,
        host,
        theme_color,
        icon_urls,
    }
}

fn run_python(script: &str, args: &[String]) -> Result<String, String> {
    let mut argv: Vec<String> = Vec::new();
    argv.push("-c".to_string());
    argv.push(script.to_string());
    for a in args {
        argv.push(a.clone());
    }
    let out = std::process::Command::new("/usr/bin/python3")
        .args(&argv)
        .output()
        .map_err(|e| format!("failed to run python3: {}", e))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
    } else {
        let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
        Err(if err.is_empty() { "helper script failed".to_string() } else { err })
    }
}

fn build_icon_icns(app_name: &str, theme_color: &str, icon_urls: &[String], out_icns: &str) -> Result<(), String> {
    let script = r#"
import os, sys, json, tempfile, subprocess, urllib.request

app_name, theme_hex, out_icns = sys.argv[1], sys.argv[2], sys.argv[3]
urls = json.loads(sys.argv[4])

swift = r'''
import Cocoa
let args = CommandLine.arguments
let name = args[1]
let themeHex = args[2]
let outPng = args[3]
let imgPath = args.count > 4 ? args[4] : ""

var srcImg: NSImage? = nil
if !imgPath.isEmpty { srcImg = NSImage(contentsOfFile: imgPath) }

let N = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: N, pixelsHigh: N,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
ctx.imageInterpolation = .high
NSGraphicsContext.current = ctx
let cg = ctx.cgContext
cg.clear(CGRect(x: 0, y: 0, width: N, height: N))

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

cg.saveGState()
let sh = NSShadow()
sh.shadowColor = NSColor.black.withAlphaComponent(0.28)
sh.shadowOffset = NSSize(width: 0, height: -14)
sh.shadowBlurRadius = 26
sh.set()
NSColor.white.setFill()
squircle.fill()
cg.restoreGState()

cg.saveGState()
squircle.addClip()

var drawBg = true
if let im = srcImg {
    let probe = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: probe)
    im.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
    NSGraphicsContext.restoreGraphicsState()
    let a0 = probe.colorAt(x: 1, y: 1)?.alphaComponent ?? 0
    let a1 = probe.colorAt(x: 30, y: 30)?.alphaComponent ?? 0
    if a0 > 0.92 && a1 > 0.92 { drawBg = false }
}

if drawBg {
    if srcImg == nil {
        let grad = NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.20, blue: 0.38, alpha: 1),
                              ending: NSColor(srgbRed: 0.07, green: 0.08, blue: 0.16, alpha: 1))
        grad?.draw(in: tile, angle: -90)
    } else {
        let grad = NSGradient(starting: NSColor(srgbRed: 0.99, green: 0.99, blue: 0.995, alpha: 1),
                              ending: NSColor(srgbRed: 0.93, green: 0.94, blue: 0.955, alpha: 1))
        grad?.draw(in: tile, angle: -90)
    }
}

if let im = srcImg {
    let inset: CGFloat = drawBg ? 118 : 0
    var dst = tile.insetBy(dx: inset, dy: inset)
    let isz = im.size
    if isz.width > 0 && isz.height > 0 {
        let sc = min(dst.width / isz.width, dst.height / isz.height)
        let dw = isz.width * sc, dh = isz.height * sc
        dst = CGRect(x: dst.midX - dw/2, y: dst.midY - dh/2, width: dw, height: dh)
    }
    im.draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1.0)
} else {
    let ch = String(name.prefix(1)).uppercased()
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 420, weight: .bold),
        .foregroundColor: NSColor.white
    ]
    let ts = (ch as NSString).size(withAttributes: attrs)
    (ch as NSString).draw(at: NSPoint(x: tile.midX - ts.width/2, y: tile.midY - ts.height*0.52), withAttributes: attrs)
}

NSColor.white.withAlphaComponent(0.22).setStroke()
squircle.lineWidth = 6
squircle.stroke()
cg.restoreGState()
NSGraphicsContext.restoreGraphicsState()

let png = rep.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: outPng))
'''

tmp = tempfile.mkdtemp(prefix="ck-webapp-icon-")
try:
    img_path = ""
    ua = {"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"}
    for u in urls:
        if not u: continue
        if os.path.isfile(u):
            img_path = u
            break
        if u.startswith("http://") or u.startswith("https://"):
            try:
                req = urllib.request.Request(u, headers=ua)
                with urllib.request.urlopen(req, timeout=8) as r:
                    data = r.read(2 * 1024 * 1024 + 1)
                if 100 < len(data) <= 2 * 1024 * 1024:
                    p = os.path.join(tmp, "dl_icon")
                    with open(p, "wb") as f: f.write(data)
                    img_path = p
                    break
            except Exception:
                continue

    png_path = os.path.join(tmp, "icon_1024.png")
    swift_file = os.path.join(tmp, "render.swift")
    with open(swift_file, "w") as f: f.write(swift)
    subprocess.check_call(["swift", swift_file, app_name, theme_hex, png_path, img_path])

    iconset = os.path.join(tmp, "AppIcon.iconset")
    os.makedirs(iconset, exist_ok=True)
    for s in [16, 32, 128, 256, 512]:
        subprocess.check_call(["sips", "-z", str(s), str(s), png_path, "--out", os.path.join(iconset, f"icon_{s}x{s}.png")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.check_call(["sips", "-z", str(s*2), str(s*2), png_path, "--out", os.path.join(iconset, f"icon_{s*2}x{s*2}@2x.png")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # Fix @2x filenames expected by iconutil
    for s in [16, 32, 128, 256, 512]:
        os.rename(os.path.join(iconset, f"icon_{s*2}x{s*2}@2x.png"), os.path.join(iconset, f"icon_{s}x{s}@2x.png"))
    subprocess.check_call(["iconutil", "-c", "icns", iconset, "-o", out_icns])
finally:
    import shutil
    shutil.rmtree(tmp, ignore_errors=True)
"#;
    let urls_json = serde_json::to_string(&icon_urls).unwrap_or_else(|_| "[]".to_string());
    let args = vec![
        app_name.to_string(),
        theme_color.to_string(),
        out_icns.to_string(),
        urls_json,
    ];
    run_python(script, &args).map(|_| ())
}

fn pin_to_dock(app_path: &str, replace_label: &str) -> Result<(), String> {
    let script = r#"
import plistlib, subprocess, sys, urllib.parse, os
app_path = os.path.abspath(sys.argv[1])
replace_lbl = sys.argv[2].strip().lower()
label = os.path.splitext(os.path.basename(app_path))[0]
url_str = 'file://' + urllib.parse.quote(app_path) + '/'
raw = subprocess.check_output(['defaults', 'export', 'com.apple.dock', '-'])
d = plistlib.loads(raw)
apps = d.get('persistent-apps', [])
entry = {
    'tile-data': {
        'file-data': {'_CFURLString': url_str, '_CFURLStringType': 15},
        'file-label': label,
        'file-type': 41,
    },
    'tile-type': 'file-tile',
}
replaced = False
for i, item in enumerate(apps):
    td = item.get('tile-data', {})
    u = urllib.parse.unquote(td.get('file-data', {}).get('_CFURLString', '')).rstrip('/')
    lbl = td.get('file-label', '').strip().lower()
    if u == 'file://' + app_path or (replace_lbl and lbl == replace_lbl):
        apps[i] = entry
        replaced = True
        break
if not replaced:
    apps.append(entry)
d['persistent-apps'] = apps
p = subprocess.Popen(['defaults', 'import', 'com.apple.dock', '-'], stdin=subprocess.PIPE)
p.communicate(plistlib.dumps(d, fmt=plistlib.FMT_BINARY))
subprocess.call(['killall', 'Dock'])
"#;
    run_python(script, &[app_path.to_string(), replace_label.to_string()]).map(|_| ())
}

fn flag_val(args: &[String], long_name: &str, short_name: &str) -> Option<String> {
    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        if a == long_name || (!short_name.is_empty() && a == short_name) {
            if i + 1 < args.len() { return Some(args[i + 1].clone()); }
        }
        i += 1;
    }
    None
}

fn has_flag(args: &[String], name: &str) -> bool {
    args.iter().any(|a| a == name)
}

pub fn run_webapp_cli(args: &[String]) -> i32 {
    if args.is_empty() || args[0] == "-h" || args[0] == "--help" {
        println!("Clackium Standalone Web Apps (Bezel-powered, zero Chromium):");
        println!("  clackium webapp install <URL> [--name <Name>] [--icon <URL|PATH>] [--dock] [--replace-dock <Label>] [--open]");
        println!("  clackium webapp list [--json]");
        println!("  clackium webapp open <NAME|ID>");
        println!("  clackium webapp remove <NAME|ID>");
        println!("  clackium webapp refresh");
        return 0;
    }

    let sub = args[0].as_str();
    let rest = &args[1..];

    match sub {
        "list" => {
            let apps = load_registry();
            let mut active: Vec<Value> = Vec::new();
            for a in apps {
                if let Some(p) = entry_path(&a) {
                    if std::fs::metadata(p).is_ok() {
                        active.push(a);
                    }
                } else if std::env::consts::OS == "windows" && !a.get("url").and_then(|v| v.as_str()).unwrap_or("").is_empty() {
                    active.push(a);
                }
            }
            if has_flag(rest, "--json") {
                println!("{}", serde_json::to_string_pretty(&Value::Array(active)).unwrap_or_else(|_| "[]".to_string()));
            } else if active.is_empty() {
                println!("No Clackium web apps installed yet.");
            } else {
                for a in &active {
                    let name = a.get("name").and_then(|v| v.as_str()).unwrap_or("");
                    let url = a.get("url").and_then(|v| v.as_str()).unwrap_or("");
                    let path = entry_path(a).unwrap_or("");
                    println!("{} — {} ({})", name, url, path);
                }
            }
            0
        }
        "install" => {
            let raw_url = rest.iter().find(|a| !a.starts_with('-')).cloned().unwrap_or_default();
            if raw_url.is_empty() {
                eprintln!("error: `clackium webapp install` requires a URL");
                return 2;
            }
            let url = if raw_url.starts_with("http://") || raw_url.starts_with("https://") {
                raw_url
            } else {
                format!("https://{}", raw_url)
            };
            let desktop_bin = match find_desktop_binary() {
                Some(b) => b,
                None => {
                    eprintln!("error: Clackium Bezel desktop binary not found at /Applications/Clackium.app/Contents/MacOS/clackium-desktop");
                    return 1;
                }
            };

            let mut info = discover_webapp(&url);
            if let Some(custom_name) = flag_val(rest, "--name", "-n") {
                info.name = safe_app_name(&custom_name);
            }
            if let Some(custom_icon) = flag_val(rest, "--icon", "-i") {
                info.icon_urls.insert(0, custom_icon);
            }
            // Keep explicit user URL if it carries a specific account/path like /u/1/
            if url.contains("/u/") || url.contains("?pwa_mode") {
                info.url = url.clone();
            }

            let mut slug = slugify(&info.name);
            let dir = install_dir();
            let _ = std::fs::create_dir_all(&dir);
            if std::env::consts::OS == "windows" {
                let app_dir = format!("{}\\{}", dir, slug);
                if let Err(e) = std::fs::create_dir_all(&app_dir) {
                    eprintln!("error: cannot create web app folder: {}", e);
                    return 1;
                }
                let launcher = format!("{}\\{}.cmd", app_dir, info.name);
                let cfg_path = format!("{}\\webapp.json", app_dir);
                let mut list = load_registry();
                let existing_icon_data = list.iter()
                    .find(|e| e.get("id").and_then(|v| v.as_str()) == Some(slug.as_str()))
                    .and_then(|e| e.get("iconDataUrl").and_then(|v| v.as_str()))
                    .unwrap_or("")
                    .to_string();
                let icon_url = info.icon_urls.first().cloned().unwrap_or_default();
                let icon_data_url = if !existing_icon_data.is_empty() && existing_icon_data.starts_with("data:") {
                    existing_icon_data
                } else {
                    icon_url.clone()
                };
                let cfg = json!({
                    "id": slug,
                    "name": info.name,
                    "url": info.url,
                    "scope": info.scope,
                    "host": info.host,
                    "iconUrl": if !icon_url.is_empty() { icon_url } else { icon_data_url.clone() },
                    "iconDataUrl": icon_data_url,
                    "themeColor": info.theme_color,
                    "clackiumVersion": crate::VERSION,
                    "engine": "bezel",
                    "appPath": app_dir,
                    "path": app_dir
                });
                let _ = std::fs::write(&cfg_path, serde_json::to_string_pretty(&cfg).unwrap_or_default());
                let _ = std::fs::write(&launcher, format!("@echo off\r\nstart \"\" \"{}\" \"{}\"\r\n", desktop_bin, info.url));
                list.retain(|e| {
                    e.get("id").and_then(|v| v.as_str()) != Some(slug.as_str()) &&
                    entry_path(e) != Some(app_dir.as_str())
                });
                list.push(cfg.clone());
                let _ = save_registry(&list);
                if has_flag(rest, "--open") {
                    let _ = std::process::Command::new("cmd.exe").args(["/C", &launcher]).status();
                }
                println!("{}", serde_json::to_string_pretty(&cfg).unwrap_or_default());
                return 0;
            }
            let mut app_path = format!("{}/{}.app", dir, info.name);
            if let Ok(old_raw) = std::fs::read_to_string(format!("{}/Contents/Resources/webapp.json", app_path)) {
                if let Ok(old_v) = serde_json::from_str::<Value>(&old_raw) {
                    let old_host = old_v.get("host").and_then(|v| v.as_str()).unwrap_or("");
                    if !old_host.is_empty() && !old_host.eq_ignore_ascii_case(&info.host) {
                        let hs = slugify(&info.host);
                        slug = format!("{}-{}", slug, hs);
                        app_path = format!("{}/{} ({}).app", dir, info.name, safe_app_name(&info.host));
                    }
                }
            }
            let stage_path = format!("{}/.{}.staging-{}.app", dir, slug, std::process::id());
            let _ = std::fs::remove_dir_all(&stage_path);
            let macos_dir = format!("{}/Contents/MacOS", stage_path);
            let res_dir = format!("{}/Contents/Resources", stage_path);
            if let Err(e) = std::fs::create_dir_all(&macos_dir) {
                eprintln!("error: cannot create app bundle: {}", e);
                return 1;
            }
            let _ = std::fs::create_dir_all(&res_dir);

            let exec_name = format!("clackium-webapp-{}", slug);
            let dst_bin = format!("{}/{}", macos_dir, exec_name);
            let cp_ok = std::process::Command::new("/bin/cp")
                .args(["-c", &desktop_bin, &dst_bin])
                .status()
                .map(|s| s.success())
                .unwrap_or(false);
            if !cp_ok {
                if let Err(e) = std::fs::copy(&desktop_bin, &dst_bin) {
                    eprintln!("error: cannot copy Bezel desktop engine: {}", e);
                    return 1;
                }
            }
            let _ = std::process::Command::new("/bin/chmod").args(["755", &dst_bin]).status();

            let icns_path = format!("{}/AppIcon.icns", res_dir);
            if let Err(e) = build_icon_icns(&info.name, &info.theme_color, &info.icon_urls, &icns_path) {
                eprintln!("warning: icon generation issue: {}", e);
            }

            let cfg = json!({
                "id": slug,
                "name": info.name,
                "url": info.url,
                "scope": info.scope,
                "host": info.host,
                "iconUrl": info.icon_urls.first().cloned().unwrap_or_default(),
                "themeColor": info.theme_color,
                "clackiumVersion": crate::VERSION,
                "engine": "bezel",
                "appPath": app_path
            });
            let _ = std::fs::write(
                format!("{}/webapp.json", res_dir),
                serde_json::to_string_pretty(&cfg).unwrap_or_default(),
            );

            let plist = format!(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
                 <!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n\
                 <plist version=\"1.0\"><dict>\n\
                   <key>CFBundleIdentifier</key><string>dev.clackium.webapp.{}</string>\n\
                   <key>CFBundleName</key><string>{}</string>\n\
                   <key>CFBundleDisplayName</key><string>{}</string>\n\
                   <key>CFBundleExecutable</key><string>{}</string>\n\
                   <key>CFBundleIconFile</key><string>AppIcon</string>\n\
                   <key>CFBundlePackageType</key><string>APPL</string>\n\
                   <key>CFBundleShortVersionString</key><string>{}</string>\n\
                   <key>CFBundleVersion</key><string>{}</string>\n\
                   <key>LSMinimumSystemVersion</key><string>14.0</string>\n\
                   <key>NSHighResolutionCapable</key><true/>\n\
                   <key>NSPrincipalClass</key><string>NSApplication</string>\n\
                   <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>\n\
                   <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>\n\
                   <key>CKWebAppURL</key><string>{}</string>\n\
                   <key>CKWebAppId</key><string>{}</string>\n\
                 </dict></plist>\n",
                xml_escape(&slug), xml_escape(&info.name), xml_escape(&info.name), xml_escape(&exec_name), xml_escape(crate::VERSION), xml_escape(crate::VERSION), xml_escape(&info.url), xml_escape(&slug)
            );
            let _ = std::fs::write(format!("{}/Contents/Info.plist", stage_path), plist);
            let _ = std::process::Command::new("/usr/bin/codesign")
                .args(["--force", "--deep", "--sign", "-", &stage_path])
                .status();
            let backup_path = format!("{}/.{}.prev-{}.app", dir, slug, std::process::id());
            let had_old = std::fs::metadata(&app_path).is_ok();
            if had_old {
                let _ = std::fs::remove_dir_all(&backup_path);
                let _ = std::fs::rename(&app_path, &backup_path);
            }
            if let Err(e) = std::fs::rename(&stage_path, &app_path) {
                if had_old { let _ = std::fs::rename(&backup_path, &app_path); }
                let _ = std::fs::remove_dir_all(&stage_path);
                eprintln!("error: cannot finalize app bundle: {}", e);
                return 1;
            }
            if had_old { let _ = std::fs::remove_dir_all(&backup_path); }

            let mut list = load_registry();
            list.retain(|e| {
                e.get("id").and_then(|v| v.as_str()) != Some(slug.as_str()) &&
                entry_path(e) != Some(app_path.as_str())
            });
            list.push(cfg.clone());
            let _ = save_registry(&list);

            let replace_dock = flag_val(rest, "--replace-dock", "").unwrap_or_default();
            if has_flag(rest, "--dock") || !replace_dock.is_empty() {
                if let Err(e) = pin_to_dock(&app_path, &replace_dock) {
                    eprintln!("warning: could not update Dock: {}", e);
                }
            }
            if has_flag(rest, "--open") {
                let _ = std::process::Command::new("/usr/bin/open").args(["-a", &app_path]).status();
            }
            println!("{}", serde_json::to_string_pretty(&cfg).unwrap_or_default());
            0
        }
        "open" => {
            let target = rest.first().cloned().unwrap_or_default().to_lowercase();
            if target.is_empty() {
                eprintln!("error: `clackium webapp open` requires an app name or id");
                return 2;
            }
            for a in load_registry() {
                let id = a.get("id").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                let name = a.get("name").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                if id == target || name == target {
                    if std::env::consts::OS == "windows" {
                        let url = a.get("url").and_then(|v| v.as_str()).unwrap_or("");
                        let ok = if !url.is_empty() {
                            if let Some(bin) = find_desktop_binary() {
                                std::process::Command::new(&bin).arg(url).spawn().is_ok()
                            } else {
                                false
                            }
                        } else if let Some(p) = entry_path(&a) {
                            std::process::Command::new("cmd.exe").args(["/C", "start", "", p]).spawn().is_ok()
                        } else {
                            false
                        };
                        return if ok { 0 } else { 1 };
                    } else if let Some(p) = entry_path(&a) {
                        let ok = std::process::Command::new("/usr/bin/open")
                            .args(["-a", p])
                            .status()
                            .map(|s| s.success())
                            .unwrap_or(false);
                        return if ok { 0 } else { 1 };
                    }
                }
            }
            eprintln!("error: web app `{}` not found", target);
            1
        }
        "remove" | "uninstall" => {
            let target = rest.first().cloned().unwrap_or_default().to_lowercase();
            if target.is_empty() {
                eprintln!("error: `clackium webapp remove` requires an app name or id");
                return 2;
            }
            let mut list = load_registry();
            let mut match_idx: Option<usize> = list.iter().position(|a| {
                let id = a.get("id").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                let path = entry_path(a).unwrap_or("").to_lowercase();
                id == target || path == target
            });
            if match_idx.is_none() {
                let hits: Vec<usize> = list.iter().enumerate().filter_map(|(i, a)| {
                    let name = a.get("name").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                    if name == target { Some(i) } else { None }
                }).collect();
                if hits.len() > 1 {
                    eprintln!("error: multiple web apps match `{}`; specify the exact id from `clackium webapp list`", target);
                    return 2;
                }
                match_idx = hits.first().copied();
            }
            let mut removed = false;
            if let Some(idx) = match_idx {
                let a = list.remove(idx);
                if let Some(p) = entry_path(&a) {
                    if let Ok(meta) = std::fs::metadata(p) {
                        if meta.is_dir() {
                            let _ = std::fs::remove_dir_all(p);
                        } else {
                            let _ = std::fs::remove_file(p);
                        }
                    }
                }
                removed = true;
            }
            let _ = save_registry(&list);
            if removed {
                println!("removed {}", target);
                0
            } else {
                eprintln!("error: web app `{}` not found", target);
                1
            }
        }
        "refresh" => {
            let desktop_bin = match find_desktop_binary() {
                Some(b) => b,
                None => {
                    eprintln!("error: Clackium Bezel desktop binary not found");
                    return 1;
                }
            };
            let mut count = 0;
            for a in load_registry() {
                let id = a.get("id").and_then(|v| v.as_str()).unwrap_or("app");
                let ap = entry_path(&a).unwrap_or("");
                if ap.is_empty() || std::fs::metadata(ap).is_err() { continue; }
                let dst = format!("{}/Contents/MacOS/clackium-webapp-{}", ap, id);
                let _ = std::fs::remove_file(&dst);
                let ok = std::process::Command::new("/bin/cp")
                    .args(["-c", &desktop_bin, &dst])
                    .status()
                    .map(|s| s.success())
                    .unwrap_or(false);
                if !ok { let _ = std::fs::copy(&desktop_bin, &dst); }
                let _ = std::process::Command::new("/bin/chmod").args(["755", &dst]).status();
                let plist_path = format!("{}/Contents/Info.plist", ap);
                let _ = std::process::Command::new("/usr/libexec/PlistBuddy")
                    .args(["-c", &format!("Set :CFBundleShortVersionString {}", crate::update::VERSION), "-c", &format!("Set :CFBundleVersion {}", crate::update::VERSION), &plist_path])
                    .status();
                let _ = std::process::Command::new("/usr/bin/codesign")
                    .args(["--force", "--deep", "--sign", "-", ap])
                    .status();
                count += 1;
            }
            println!("refreshed {} web app(s)", count);
            0
        }
        _ => {
            eprintln!("error: unknown webapp command `{}`", sub);
            2
        }
    }
}

#[test]
fn webapp_slug_and_name_sanitize() {
    assert_eq!(slugify("YouTube"), "youtube".to_string());
    assert_eq!(slugify("Google Voice!"), "google-voice".to_string());
    assert_eq!(safe_app_name("  My/App:Test  "), "My App Test".to_string());
    assert_eq!(parse_icon_size("192x192 512x512"), 512);
    assert_eq!(resolve_rel_url("https://www.youtube.com/watch?v=1", "/manifest.webmanifest"), "https://www.youtube.com/manifest.webmanifest".to_string());
}

#[test]
fn webapp_xml_escape_and_same_origin_block_injection() {
    let evil = "https://evil.test/</string><key>LSEnvironment</key><dict><key>X</key><string>1";
    let esc = xml_escape(evil);
    assert!(!esc.contains('<'));
    assert!(!esc.contains('>'));
    assert!(esc.contains("&lt;/string&gt;"));
    assert!(same_origin_http_url("https://app.example.com/home", "https://app.example.com/start"));
    assert!(!same_origin_http_url("https://app.example.com/home", "https://other.example.com/start"));
    assert!(!same_origin_http_url("https://app.example.com/home", "file:///etc/passwd"));
    assert!(!same_origin_http_url("https://app.example.com/home", "javascript:alert(1)"));
}

#[test]
fn webapp_registry_normalizes_cli_and_desktop_aliases() {
    let desktop_entry = json!({
        "id": "docs",
        "name": "Docs",
        "url": "https://docs.example.com",
        "path": "C:\\Users\\demo\\Desktop\\Docs.lnk",
        "iconDataUrl": "data:image/png;base64,AAAA",
        "customField": true
    });
    let norm_d = normalize_registry_entry(desktop_entry);
    assert_eq!(entry_path(&norm_d), Some("C:\\Users\\demo\\Desktop\\Docs.lnk"));
    assert_eq!(norm_d["appPath"].as_str(), Some("C:\\Users\\demo\\Desktop\\Docs.lnk"));
    assert_eq!(norm_d["path"].as_str(), Some("C:\\Users\\demo\\Desktop\\Docs.lnk"));
    assert_eq!(entry_icon(&norm_d), Some("data:image/png;base64,AAAA"));
    assert_eq!(norm_d["iconUrl"].as_str(), Some("data:image/png;base64,AAAA"));
    assert_eq!(norm_d["iconDataUrl"].as_str(), Some("data:image/png;base64,AAAA"));
    assert_eq!(norm_d["customField"].as_bool(), Some(true));

    let cli_entry = json!({
        "id": "mail",
        "name": "Mail",
        "url": "https://mail.example.com",
        "appPath": "C:\\Users\\demo\\Clackium Apps\\mail",
        "iconUrl": "https://mail.example.com/icon.png"
    });
    let norm_c = normalize_registry_entry(cli_entry);
    assert_eq!(entry_path(&norm_c), Some("C:\\Users\\demo\\Clackium Apps\\mail"));
    assert_eq!(norm_c["path"].as_str(), Some("C:\\Users\\demo\\Clackium Apps\\mail"));
    assert_eq!(norm_c["iconDataUrl"].as_str(), Some("https://mail.example.com/icon.png"));
    assert_eq!(entry_icon(&norm_c), Some("https://mail.example.com/icon.png"));
}
