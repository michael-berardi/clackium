// SPDX-License-Identifier: Apache-2.0
// Clackium YouTube Ad-Shield & SponsorBlock engine in pure Clack.
//
// Owns:
//   1. SponsorBlock k-anonymity client (SHA-256 4-hex prefix only — full video ID never leaves device),
//      segment validation, category action mapping, overlap merging, bounded disk LRU cache, and stats.
//   2. uBlock Origin YouTube parity rule engine + daily anonymous declarative refresh from uAssets
//      (quick-fixes.txt + filters.txt), strictly validated to safe JSON key / custom-element tokens.
//
// Compiled natively into both macOS and Windows desktop builds via Bezel `clack_sources`.

use serde::{Deserialize, Serialize};
use serde_json::Value;

const SB_CACHE_TTL_SECS: i64 = 86400;       // 24h for found buckets
const SB_EMPTY_TTL_SECS: i64 = 21600;       // 6h for 404/empty buckets
const SB_MAX_CACHE_FILES: usize = 256;
const RULES_REFRESH_TTL_SECS: i64 = 86400;  // 24h uAssets refresh

const SB_API_BASE: &str = "https://sponsor.ajay.app/api/skipSegments/";
const SB_QUERY_SUFFIX: &str = "?categories=%5B%22sponsor%22%2C%22selfpromo%22%2C%22interaction%22%2C%22intro%22%2C%22outro%22%2C%22preview%22%2C%22music_offtopic%22%2C%22filler%22%2C%22exclusive_access%22%2C%22poi_highlight%22%5D&actionTypes=%5B%22skip%22%2C%22mute%22%2C%22full%22%2C%22poi%22%5D";

const UASSETS_QUICK_FIXES_URL: &str = "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt";
const UASSETS_FILTERS_URL: &str = "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt";

#[derive(Serialize, Deserialize, Clone)]
pub struct SbCategories {
    #[serde(default = "default_skip")]
    pub sponsor: String,
    #[serde(default = "default_skip")]
    pub selfpromo: String,
    #[serde(default = "default_skip")]
    pub interaction: String,
    #[serde(default = "default_skip")]
    pub intro: String,
    #[serde(default = "default_skip")]
    pub outro: String,
    #[serde(default = "default_off")]
    pub preview: String,
    #[serde(default = "default_skip")]
    pub music_offtopic: String,
    #[serde(default = "default_off")]
    pub filler: String,
    #[serde(default = "default_show")]
    pub exclusive_access: String,
    #[serde(default = "default_show")]
    pub poi_highlight: String,
}

fn default_skip() -> String { "skip".to_string() }
fn default_off() -> String { "off".to_string() }
fn default_show() -> String { "show".to_string() }
fn default_true() -> bool { true }

impl SbCategories {
    pub fn defaults() -> SbCategories {
        SbCategories {
            sponsor: "skip".to_string(),
            selfpromo: "skip".to_string(),
            interaction: "skip".to_string(),
            intro: "skip".to_string(),
            outro: "skip".to_string(),
            preview: "off".to_string(),
            music_offtopic: "skip".to_string(),
            filler: "off".to_string(),
            exclusive_access: "show".to_string(),
            poi_highlight: "show".to_string(),
        }
    }

    pub fn mode_for(&self, cat: &str) -> String {
        if cat == "sponsor" { return self.sponsor.clone(); }
        if cat == "selfpromo" { return self.selfpromo.clone(); }
        if cat == "interaction" { return self.interaction.clone(); }
        if cat == "intro" { return self.intro.clone(); }
        if cat == "outro" { return self.outro.clone(); }
        if cat == "preview" { return self.preview.clone(); }
        if cat == "music_offtopic" { return self.music_offtopic.clone(); }
        if cat == "filler" { return self.filler.clone(); }
        if cat == "exclusive_access" { return self.exclusive_access.clone(); }
        if cat == "poi_highlight" { return self.poi_highlight.clone(); }
        "off".to_string()
    }

    pub fn set_mode(&mut self, cat: &str, mode: &str) -> bool {
        let valid = if cat == "poi_highlight" || cat == "exclusive_access" {
            mode == "show" || mode == "off"
        } else {
            mode == "skip" || mode == "mute" || mode == "manual" || mode == "off"
        };
        if !valid { return false; }
        let m = mode.to_string();
        if cat == "sponsor" { self.sponsor = m; return true; }
        if cat == "selfpromo" { self.selfpromo = m; return true; }
        if cat == "interaction" { self.interaction = m; return true; }
        if cat == "intro" { self.intro = m; return true; }
        if cat == "outro" { self.outro = m; return true; }
        if cat == "preview" { self.preview = m; return true; }
        if cat == "music_offtopic" { self.music_offtopic = m; return true; }
        if cat == "filler" { self.filler = m; return true; }
        if cat == "exclusive_access" { self.exclusive_access = m; return true; }
        if cat == "poi_highlight" { self.poi_highlight = m; return true; }
        false
    }

    pub fn any_active(&self) -> bool {
        self.sponsor != "off" || self.selfpromo != "off" || self.interaction != "off" ||
        self.intro != "off" || self.outro != "off" || self.preview != "off" ||
        self.music_offtopic != "off" || self.filler != "off" ||
        self.exclusive_access != "off" || self.poi_highlight != "off"
    }
}

#[derive(Serialize, Deserialize, Clone)]
pub struct SbConfig {
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default = "default_true", rename = "showNotice")]
    pub show_notice: bool,
    #[serde(default = "default_true", rename = "autoRefreshRules")]
    pub auto_refresh_rules: bool,
    #[serde(default = "SbCategories::defaults")]
    pub categories: SbCategories,
    #[serde(default, rename = "segmentsSkipped")]
    pub segments_skipped: i64,
    #[serde(default, rename = "timeSavedSec")]
    pub time_saved_sec: f64,
}

impl SbConfig {
    pub fn defaults() -> SbConfig {
        SbConfig {
            enabled: true,
            show_notice: true,
            auto_refresh_rules: true,
            categories: SbCategories::defaults(),
            segments_skipped: 0,
            time_saved_sec: 0.0,
        }
    }
}

#[derive(Serialize, Deserialize, Clone)]
pub struct SbSegment {
    pub uuid: String,
    pub category: String,
    pub label: String,
    pub color: String,
    pub action: String,
    pub start: f64,
    pub end: f64,
    pub votes: i64,
    pub locked: i64,
}

#[derive(Serialize, Deserialize, Clone)]
struct SbBucketCache {
    #[serde(rename = "fetchedAt")]
    fetched_at: i64,
    empty: bool,
    body: String,
}

#[derive(Serialize, Deserialize, Clone)]
pub struct YoutubeRules {
    pub version: i64,
    #[serde(rename = "updatedAt")]
    pub updated_at: i64,
    pub source: String,
    #[serde(rename = "adKeys")]
    pub ad_keys: Vec<String>,
    #[serde(rename = "replaceKeys")]
    pub replace_keys: Vec<String>,
    #[serde(rename = "adRenderers")]
    pub ad_renderers: Vec<String>,
    #[serde(rename = "adElements")]
    pub ad_elements: Vec<String>,
    #[serde(rename = "neverHide")]
    pub never_hide: Vec<String>,
}

fn path_join(a: &str, b: &str) -> String {
    if a.is_empty() { return b.to_string(); }
    let sep = if std::env::os() == "windows" { "\\" } else { "/" };
    if a.ends_with("/") || a.ends_with("\\") {
        format!("{}{}", a, b)
    } else {
        format!("{}{}{}", a, sep, b)
    }
}

fn config_dir() -> String {
    let os = std::env::os();
    if os == "macos" {
        let home = std::env::var("HOME").unwrap_or("".to_string());
        if !home.is_empty() {
            return path_join(&home, "Library/Application Support/Clackium");
        }
    } else if os == "windows" {
        let appdata = std::env::var("APPDATA").unwrap_or("".to_string());
        if !appdata.is_empty() {
            return path_join(&appdata, "Clackium");
        }
        let local = std::env::var("LOCALAPPDATA").unwrap_or("".to_string());
        if !local.is_empty() {
            return path_join(&local, "Clackium");
        }
    } else {
        let xdg = std::env::var("XDG_CONFIG_HOME").unwrap_or("".to_string());
        if !xdg.is_empty() {
            return path_join(&xdg, "clackium");
        }
        let home = std::env::var("HOME").unwrap_or("".to_string());
        if !home.is_empty() {
            return path_join(&home, ".config/clackium");
        }
    }
    "".to_string()
}

fn cache_dir() -> String {
    let os = std::env::os();
    if os == "macos" {
        let home = std::env::var("HOME").unwrap_or("".to_string());
        if !home.is_empty() {
            return path_join(&home, "Library/Caches/Clackium");
        }
    } else if os == "windows" {
        let local = std::env::var("LOCALAPPDATA").unwrap_or("".to_string());
        if !local.is_empty() {
            return path_join(&local, "Clackium\\cache");
        }
    } else {
        let xdg = std::env::var("XDG_CACHE_HOME").unwrap_or("".to_string());
        if !xdg.is_empty() {
            return path_join(&xdg, "clackium");
        }
        let home = std::env::var("HOME").unwrap_or("".to_string());
        if !home.is_empty() {
            return path_join(&home, ".cache/clackium");
        }
    }
    "".to_string()
}

fn atomic_write_text(path: &str, content: &str) -> bool {
    if path.is_empty() { return false; }
    let parent = std::path::parent(path.to_string());
    if !parent.is_empty() {
        let _ = std::fs::create_dir_all(parent);
    }
    let tmp = format!("{}.tmp.{}", path, std::time::unix_ms());
    if std::fs::write(tmp.clone(), content.to_string()).is_err() {
        return false;
    }
    if std::fs::rename(tmp.clone(), path.to_string()).is_err() {
        let _ = std::fs::remove_file(tmp);
        return std::fs::write(path.to_string(), content.to_string()).is_ok();
    }
    true
}

pub fn load_sb_config() -> SbConfig {
    let dir = config_dir();
    if dir.is_empty() { return SbConfig::defaults(); }
    let path = path_join(&dir, "sponsorblock.json");
    match std::fs::read_to_string(path) {
        Ok(raw) => match serde_json::from_str::<SbConfig>(&raw) {
            Ok(cfg) => cfg,
            Err(_) => SbConfig::defaults(),
        },
        Err(_) => SbConfig::defaults(),
    }
}

pub fn save_sb_config(cfg: &SbConfig) -> bool {
    let dir = config_dir();
    if dir.is_empty() { return false; }
    let path = path_join(&dir, "sponsorblock.json");
    match serde_json::to_string_pretty(cfg) {
        Ok(s) => atomic_write_text(&path, &s),
        Err(_) => false,
    }
}

pub fn is_valid_video_id(id: &str) -> bool {
    let bytes = id.as_bytes();
    if bytes.len() != 11 { return false; }
    let mut i: usize = 0;
    while i < bytes.len() {
        let c = bytes[i];
        let ok = (c >= b'a' && c <= b'z') || (c >= b'A' && c <= b'Z') ||
                 (c >= b'0' && c <= b'9') || c == b'_' || c == b'-';
        if !ok { return false; }
        i = i + 1;
    }
    true
}

pub fn sb_hash_prefix(video_id: &str) -> String {
    let full = std::crypto::sha256::hex(video_id.to_string());
    if full.len() >= 4 { full.slice(0, 4) } else { full }
}

fn category_label(cat: &str) -> String {
    if cat == "sponsor" { return "Sponsor".to_string(); }
    if cat == "selfpromo" { return "Self Promotion".to_string(); }
    if cat == "interaction" { return "Interaction Reminder".to_string(); }
    if cat == "intro" { return "Intermission / Intro".to_string(); }
    if cat == "outro" { return "Endcards / Credits".to_string(); }
    if cat == "preview" { return "Preview / Recap".to_string(); }
    if cat == "music_offtopic" { return "Non-Music Section".to_string(); }
    if cat == "filler" { return "Filler Tangent".to_string(); }
    if cat == "exclusive_access" { return "Exclusive Access".to_string(); }
    if cat == "poi_highlight" { return "Highlight".to_string(); }
    cat.to_string()
}

fn category_color(cat: &str) -> String {
    if cat == "sponsor" { return "#00d400".to_string(); }
    if cat == "selfpromo" { return "#ffff00".to_string(); }
    if cat == "interaction" { return "#cc00ff".to_string(); }
    if cat == "intro" { return "#00ffff".to_string(); }
    if cat == "outro" { return "#0202ed".to_string(); }
    if cat == "preview" { return "#008fd6".to_string(); }
    if cat == "music_offtopic" { return "#ff9900".to_string(); }
    if cat == "filler" { return "#7300ff".to_string(); }
    if cat == "exclusive_access" { return "#008a5c".to_string(); }
    if cat == "poi_highlight" { return "#ff1684".to_string(); }
    "#00d400".to_string()
}

fn prune_sb_cache(dir: &str) {
    let entries = match std::fs::read_dir(dir.to_string()) {
        Ok(e) => e,
        Err(_) => return,
    };
    if entries.len() <= SB_MAX_CACHE_FILES { return; }
    let now = std::time::unix_secs();
    let mut removed: usize = 0;
    let target = entries.len() / 2;
    let mut i: usize = 0;
    while i < entries.len() && removed < target {
        let name = entries[i].clone();
        if name.ends_with(".json") {
            let p = path_join(dir, &name);
            let mut expired = false;
            if let Ok(raw) = std::fs::read_to_string(p.clone()) {
                if let Ok(c) = serde_json::from_str::<SbBucketCache>(&raw) {
                    let ttl = if c.empty { SB_EMPTY_TTL_SECS } else { SB_CACHE_TTL_SECS };
                    if now - c.fetched_at >= ttl { expired = true; }
                } else {
                    expired = true;
                }
            }
            if expired || (i % 2 == 0) {
                let _ = std::fs::remove_file(p);
                removed = removed + 1;
            }
        }
        i = i + 1;
    }
}

fn fetch_sb_bucket(prefix: &str, force_refresh: bool) -> (String, bool) {
    let cdir = cache_dir();
    let sb_dir = if cdir.is_empty() { "".to_string() } else { path_join(&cdir, "sponsorblock") };
    let cpath = if sb_dir.is_empty() { "".to_string() } else { path_join(&sb_dir, &format!("{}.json", prefix)) };
    let now = std::time::unix_secs();

    if !force_refresh && !cpath.is_empty() {
        if let Ok(raw) = std::fs::read_to_string(cpath.clone()) {
            if let Ok(cached) = serde_json::from_str::<SbBucketCache>(&raw) {
                let ttl = if cached.empty { SB_EMPTY_TTL_SECS } else { SB_CACHE_TTL_SECS };
                if now - cached.fetched_at < ttl {
                    return (cached.body, false);
                }
            }
        }
    }

    let url = format!("{}{}{}", SB_API_BASE, prefix, SB_QUERY_SUFFIX);
    let resp = std::http::get(url);
    if resp.status == 200 && !resp.body.is_empty() {
        if !cpath.is_empty() {
            let entry = SbBucketCache { fetched_at: now, empty: false, body: resp.body.clone() };
            if let Ok(s) = serde_json::to_string(&entry) {
                let _ = atomic_write_text(&cpath, &s);
                prune_sb_cache(&sb_dir);
            }
        }
        return (resp.body, false);
    }
    if resp.status == 404 {
        if !cpath.is_empty() {
            let entry = SbBucketCache { fetched_at: now, empty: true, body: "[]".to_string() };
            if let Ok(s) = serde_json::to_string(&entry) {
                let _ = atomic_write_text(&cpath, &s);
            }
        }
        return ("[]".to_string(), false);
    }

    // Offline or transient error: fall back to stale cache if present
    if !cpath.is_empty() {
        if let Ok(raw) = std::fs::read_to_string(cpath) {
            if let Ok(cached) = serde_json::from_str::<SbBucketCache>(&raw) {
                return (cached.body, true);
            }
        }
    }
    ("[]".to_string(), true)
}

pub fn parse_and_filter_segments(bucket_json: &str, video_id: &str, cfg: &SbConfig) -> Vec<SbSegment> {
    let mut out: Vec<SbSegment> = Vec::new();
    let parsed: Value = match serde_json::from_str(bucket_json) {
        Ok(v) => v,
        Err(_) => return out,
    };
    let arr = match parsed.as_array() {
        Some(a) => a,
        None => return out,
    };

    let mut ei: usize = 0;
    while ei < arr.len() {
        let entry = &arr[ei];
        let vid = entry.get("videoID").and_then(|v| v.as_str()).unwrap_or("");
        if vid == video_id {
            if let Some(segs) = entry.get("segments").and_then(|v| v.as_array()) {
                let mut si: usize = 0;
                while si < segs.len() {
                    let seg = &segs[si];
                    let cat = seg.get("category").and_then(|v| v.as_str()).unwrap_or("");
                    let raw_action = seg.get("actionType").and_then(|v| v.as_str()).unwrap_or("skip");
                    let votes = seg.get("votes").and_then(|v| v.as_i64()).unwrap_or(0);
                    let locked = seg.get("locked").and_then(|v| v.as_i64()).unwrap_or(0);
                    let uuid = seg.get("UUID").and_then(|v| v.as_str()).unwrap_or("");
                    let user_mode = cfg.categories.mode_for(cat);

                    if user_mode != "off" && (locked == 1 || votes >= -1) {
                        let mut start: f64 = 0.0;
                        let mut end: f64 = 0.0;
                        let mut valid_range = false;
                        if let Some(pair) = seg.get("segment").and_then(|v| v.as_array()) {
                            if pair.len() >= 2 {
                                start = pair[0].as_f64().unwrap_or(-1.0);
                                end = pair[1].as_f64().unwrap_or(-1.0);
                                if start >= 0.0 && end >= start {
                                    valid_range = true;
                                }
                            }
                        }

                        if valid_range {
                            let effective_action = if raw_action == "full" {
                                "full".to_string()
                            } else if raw_action == "poi" {
                                "poi".to_string()
                            } else if raw_action == "mute" {
                                if user_mode == "manual" { "manual".to_string() } else { "mute".to_string() }
                            } else {
                                if user_mode == "show" { "manual".to_string() } else { user_mode.clone() }
                            };

                            let keep = if effective_action == "full" || effective_action == "poi" {
                                true
                            } else {
                                (end - start) >= 0.25
                            };

                            if keep {
                                out.push(SbSegment {
                                    uuid: uuid.to_string(),
                                    category: cat.to_string(),
                                    label: category_label(cat),
                                    color: category_color(cat),
                                    action: effective_action,
                                    start: start,
                                    end: end,
                                    votes: votes,
                                    locked: locked,
                                });
                            }
                        }
                    }
                    si = si + 1;
                }
            }
            break;
        }
        ei = ei + 1;
    }

    // Sort by start ascending, then locked/votes descending, then span descending
    let n = out.len();
    let mut i: usize = 1;
    while i < n {
        let mut j = i;
        while j > 0 {
            let a = &out[j - 1];
            let b = &out[j];
            let swap = if b.start < a.start {
                true
            } else if b.start == a.start {
                if b.locked != a.locked {
                    b.locked > a.locked
                } else if b.votes != a.votes {
                    b.votes > a.votes
                } else {
                    (b.end - b.start) > (a.end - a.start)
                }
            } else {
                false
            };
            if swap {
                let tmp = out[j - 1].clone();
                out[j - 1] = out[j].clone();
                out[j] = tmp;
                j = j - 1;
            } else {
                break;
            }
        }
        i = i + 1;
    }

    // Deduplicate/merge overlapping segments of the same auto-skip/mute action
    let mut merged: Vec<SbSegment> = Vec::new();
    let mut k: usize = 0;
    while k < out.len() {
        let cur = out[k].clone();
        if cur.action == "skip" || cur.action == "mute" {
            let mut merged_into = false;
            let mut m: usize = 0;
            while m < merged.len() {
                if merged[m].action == cur.action && merged[m].category == cur.category && cur.start <= merged[m].end + 0.15 {
                    if cur.end > merged[m].end {
                        merged[m].end = cur.end;
                    }
                    merged_into = true;
                    break;
                }
                m = m + 1;
            }
            if !merged_into {
                merged.push(cur);
            }
        } else {
            // Avoid duplicate identical full/poi entries
            let mut dup = false;
            let mut m: usize = 0;
            while m < merged.len() {
                if merged[m].action == cur.action && merged[m].category == cur.category &&
                   (merged[m].start - cur.start).abs() < 0.5 {
                    dup = true;
                    break;
                }
                m = m + 1;
            }
            if !dup {
                merged.push(cur);
            }
        }
        k = k + 1;
    }

    merged
}

pub fn lookup_video_segments_json(video_id: &str, force_refresh: bool) -> String {
    if !is_valid_video_id(video_id) {
        return "{\"ok\":false,\"error\":\"invalid_video_id\",\"segments\":[]}".to_string();
    }
    let cfg = load_sb_config();
    if !cfg.enabled || !cfg.categories.any_active() {
        return format!(
            "{{\"ok\":true,\"enabled\":false,\"videoId\":{},\"showNotice\":{},\"segments\":[]}}",
            serde_json::to_string(&video_id.to_string()).unwrap_or("\"\"".to_string()),
            if cfg.show_notice { "true" } else { "false" }
        );
    }

    let prefix = sb_hash_prefix(video_id);
    let (bucket, offline) = fetch_sb_bucket(&prefix, force_refresh);
    let segments = parse_and_filter_segments(&bucket, video_id, &cfg);
    let segs_json = serde_json::to_string(&segments).unwrap_or("[]".to_string());
    format!(
        "{{\"ok\":true,\"enabled\":true,\"videoId\":{},\"prefix\":{},\"offline\":{},\"showNotice\":{},\"segments\":{}}}",
        serde_json::to_string(&video_id.to_string()).unwrap_or("\"\"".to_string()),
        serde_json::to_string(&prefix).unwrap_or("\"\"".to_string()),
        if offline { "true" } else { "false" },
        if cfg.show_notice { "true" } else { "false" },
        segs_json
    )
}

// ============================================================================
// YouTube uBlock-Parity Rules Engine & Live Declarative uAssets Parser
// ============================================================================

fn push_unique(list: &mut Vec<String>, item: String) {
    let mut i: usize = 0;
    while i < list.len() {
        if list[i] == item { return; }
        i = i + 1;
    }
    list.push(item);
}

fn contains_str(list: &Vec<String>, item: &str) -> bool {
    let mut i: usize = 0;
    while i < list.len() {
        if list[i] == item { return true; }
        i = i + 1;
    }
    false
}

pub fn baseline_youtube_rules() -> YoutubeRules {
    let mut ad_keys: Vec<String> = Vec::new();
    for k in [
        "adPlacements", "playerAds", "adSlots", "adBreakHeartbeatParams",
        "adBreaks", "adParams", "adSafetyReason", "adThrottling", "legacyImportant"
    ] {
        ad_keys.push(k.to_string());
    }

    let mut replace_keys: Vec<String> = Vec::new();
    for k in ["adPlacements", "adSlots", "playerAds"] {
        replace_keys.push(k.to_string());
    }

    let mut ad_renderers: Vec<String> = Vec::new();
    for r in [
        "adSlotRenderer", "promotedSparklesWebRenderer", "promotedSparklesTextSearchRenderer",
        "promotedVideoRenderer", "displayAdRenderer", "inFeedAdLayoutRenderer",
        "brandVideoShelfRenderer", "brandVideoSingletonRenderer", "bannerPromoRenderer",
        "statementBannerRenderer", "mealbarPromoRenderer", "primetimePromoRenderer",
        "compactPromotedItemRenderer", "compactPromotedVideoRenderer", "searchPyvRenderer",
        "videoDisplayFullButtonedRenderer"
    ] {
        ad_renderers.push(r.to_string());
    }

    let mut ad_elements: Vec<String> = Vec::new();
    for e in [
        "ytd-ad-slot-renderer", "ytd-in-feed-ad-layout-renderer", "ytd-display-ad-renderer",
        "ytd-promoted-sparkles-web-renderer", "ytd-promoted-sparkles-text-search-renderer",
        "ytd-promoted-video-renderer", "ytd-banner-promo-renderer", "ytd-statement-banner-renderer",
        "ytd-brand-video-shelf-renderer", "ytd-brand-video-singleton-renderer",
        "ytd-companion-slot-renderer", "ytd-action-companion-ad-renderer",
        "ytd-primetime-promo-renderer", "ytd-enforcement-message-view-model",
        "ytm-ad-slot-renderer", "ytm-promoted-sparkles-web-renderer",
        "ytm-promoted-video-renderer", "ytm-companion-ad-renderer"
    ] {
        ad_elements.push(e.to_string());
    }

    let mut never_hide: Vec<String> = Vec::new();
    never_hide.push("#player-ads".to_string());

    YoutubeRules {
        version: 1,
        updated_at: 0,
        source: "baseline".to_string(),
        ad_keys: ad_keys,
        replace_keys: replace_keys,
        ad_renderers: ad_renderers,
        ad_elements: ad_elements,
        never_hide: never_hide,
    }
}

fn is_safe_js_ident(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.len() < 3 || bytes.len() > 64 { return false; }
    let first = bytes[0];
    let first_ok = (first >= b'a' && first <= b'z') || (first >= b'A' && first <= b'Z') || first == b'_';
    if !first_ok { return false; }
    let mut i: usize = 1;
    while i < bytes.len() {
        let c = bytes[i];
        let ok = (c >= b'a' && c <= b'z') || (c >= b'A' && c <= b'Z') ||
                 (c >= b'0' && c <= b'9') || c == b'_';
        if !ok { return false; }
        i = i + 1;
    }
    true
}

fn is_safe_yt_ad_key(k: &str) -> bool {
    if !is_safe_js_ident(k) { return false; }
    // Never prune structural playback/feed keys
    let lower = k.to_lowercase();
    if lower == "playerresponse" || lower == "contents" || lower == "entries" ||
       lower == "command" || lower == "items" || lower == "responsecontext" ||
       lower == "videodetails" || lower == "streamingdata" || lower == "playabilitystatus" ||
       lower == "captions" || lower == "storyboards" || lower == "microformat" ||
       lower == "engagementpanels" || lower == "overlay" || lower == "topbar" ||
       lower == "results" || lower == "tabs" {
        return false;
    }
    lower.contains("ad") || lower.contains("promo") || lower.contains("sponsor") ||
    lower.contains("enforcement") || k == "legacyImportant"
}

fn is_safe_yt_custom_element(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.len() < 8 || bytes.len() > 72 { return false; }
    if !s.starts_with("ytd-") && !s.starts_with("ytm-") { return false; }
    let mut i: usize = 0;
    while i < bytes.len() {
        let c = bytes[i];
        let ok = (c >= b'a' && c <= b'z') || (c >= b'0' && c <= b'9') || c == b'-';
        if !ok { return false; }
        i = i + 1;
    }
    s.contains("-ad-") || s.contains("promoted-") || s.contains("enforcement-") ||
    s.contains("banner-promo") || s.contains("companion-slot") || s.contains("brand-video")
}

fn is_safe_exception_sel(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.len() < 2 || bytes.len() > 64 { return false; }
    let mut i: usize = 0;
    while i < bytes.len() {
        let c = bytes[i];
        let ok = (c >= b'a' && c <= b'z') || (c >= b'A' && c <= b'Z') ||
                 (c >= b'0' && c <= b'9') || c == b'#' || c == b'.' || c == b'-' || c == b'_';
        if !ok { return false; }
        i = i + 1;
    }
    true
}

// Parse uAssets filter text (quick-fixes.txt or filters.txt) strictly for safe declarative YouTube tokens.
pub fn merge_uassets_text(rules: &mut YoutubeRules, text: &str) -> i64 {
    let mut added: i64 = 0;
    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with("!") || line.starts_with("[") { continue; }
        if !line.contains("youtube.com") { continue; }

        // 1. Cosmetic exceptions: youtube.com#@##player-ads
        if let Some(pos) = line.find("#@#") {
            let domain = line.slice(0, pos);
            if domain == "youtube.com" || domain == "www.youtube.com" || domain == "m.youtube.com" {
                let sel = line.slice(pos + 3, line.len()).trim();
                if is_safe_exception_sel(sel) {
                    if !contains_str(&rules.never_hide, sel) {
                        rules.never_hide.push(sel.to_string());
                        added = added + 1;
                    }
                }
            }
            continue;
        }

        // 2. json-prune scriptlets: youtube.com##+js(json-prune, key1 key2 ...)
        if let Some(pos) = line.find("##+js(json-prune,") {
            let domain = line.slice(0, pos);
            if domain == "youtube.com" || domain == "www.youtube.com" || domain == "m.youtube.com" {
                let rest = line.slice(pos + 17, line.len());
                let arg = match rest.find(",") {
                    Some(c) => rest.slice(0, c),
                    None => match rest.find(")") {
                        Some(p) => rest.slice(0, p),
                        None => "",
                    },
                };
                for tok in arg.split(" ") {
                    let t = tok.trim();
                    if t.is_empty() { continue; }
                    // Support dotted paths like playerResponse.adPlacements -> take leaf if safe
                    let candidate = if t.contains(".") {
                        let mut last = "";
                        for seg in t.split(".") { last = seg; }
                        if t.starts_with("playerResponse.") { last } else { "" }
                    } else {
                        t
                    };
                    if is_safe_yt_ad_key(candidate) && !contains_str(&rules.ad_keys, candidate) {
                        rules.ad_keys.push(candidate.to_string());
                        added = added + 1;
                    }
                }
            }
            continue;
        }

        // 3. replace=/"<key>"/"no_ads"/ or trusted-rpfr, '"<key>"', '"no_ads"'
        if line.contains("\"no_ads\"") {
            if let Some(rpos) = line.find("replace=/\"") {
                let after = line.slice(rpos + 10, line.len());
                if let Some(q) = after.find("\"") {
                    let key = after.slice(0, q);
                    if is_safe_yt_ad_key(key) {
                        if !contains_str(&rules.replace_keys, key) {
                            rules.replace_keys.push(key.to_string());
                            added = added + 1;
                        }
                        if !contains_str(&rules.ad_keys, key) {
                            rules.ad_keys.push(key.to_string());
                            added = added + 1;
                        }
                    }
                }
            } else if let Some(tpos) = line.find("trusted-rpfr, '\"") {
                let after = line.slice(tpos + 16, line.len());
                if let Some(q) = after.find("\"") {
                    let key = after.slice(0, q);
                    if is_safe_yt_ad_key(key) {
                        if !contains_str(&rules.replace_keys, key) {
                            rules.replace_keys.push(key.to_string());
                            added = added + 1;
                        }
                        if !contains_str(&rules.ad_keys, key) {
                            rules.ad_keys.push(key.to_string());
                            added = added + 1;
                        }
                    }
                }
            }
            continue;
        }

        // 4. Simple cosmetic custom-element ad renderers: youtube.com##ytd-ad-slot-renderer
        if let Some(pos) = line.find("##") {
            let domain = line.slice(0, pos);
            if domain == "youtube.com" || domain == "www.youtube.com" || domain == "m.youtube.com" {
                let sel = line.slice(pos + 2, line.len()).trim();
                if !sel.starts_with("+js") && !sel.starts_with("^") && is_safe_yt_custom_element(sel) {
                    if !contains_str(&rules.never_hide, sel) && !contains_str(&rules.ad_elements, sel) {
                        rules.ad_elements.push(sel.to_string());
                        added = added + 1;
                    }
                }
            }
        }
    }
    added
}

pub fn load_youtube_rules() -> YoutubeRules {
    let base = baseline_youtube_rules();
    let cdir = cache_dir();
    if cdir.is_empty() { return base; }
    let path = path_join(&cdir, "youtube-rules.json");
    match std::fs::read_to_string(path) {
        Ok(raw) => match serde_json::from_str::<YoutubeRules>(&raw) {
            Ok(mut cached) => {
                // Always ensure compiled-in baseline tokens remain present
                for k in base.ad_keys { push_unique(&mut cached.ad_keys, k); }
                for k in base.replace_keys { push_unique(&mut cached.replace_keys, k); }
                for r in base.ad_renderers { push_unique(&mut cached.ad_renderers, r); }
                for e in base.ad_elements { push_unique(&mut cached.ad_elements, e); }
                for n in base.never_hide { push_unique(&mut cached.never_hide, n); }
                cached
            }
            Err(_) => base,
        },
        Err(_) => base,
    }
}

pub fn refresh_youtube_rules(force: bool) -> YoutubeRules {
    let current = load_youtube_rules();
    let now = std::time::unix_secs();
    if !force && current.updated_at > 0 && (now - current.updated_at) < RULES_REFRESH_TTL_SECS {
        return current;
    }

    let mut rules = baseline_youtube_rules();
    let mut fetched_any = false;

    let r1 = std::http::get(UASSETS_QUICK_FIXES_URL.to_string());
    if r1.status == 200 && !r1.body.is_empty() {
        let _ = merge_uassets_text(&mut rules, &r1.body);
        fetched_any = true;
    }
    let r2 = std::http::get(UASSETS_FILTERS_URL.to_string());
    if r2.status == 200 && !r2.body.is_empty() {
        let _ = merge_uassets_text(&mut rules, &r2.body);
        fetched_any = true;
    }

    if fetched_any {
        rules.updated_at = now;
        rules.source = "uAssets".to_string();
        let cdir = cache_dir();
        if !cdir.is_empty() {
            let path = path_join(&cdir, "youtube-rules.json");
            if let Ok(s) = serde_json::to_string_pretty(&rules) {
                let _ = atomic_write_text(&path, &s);
            }
        }
        return rules;
    }
    current
}

fn state_json_from(cfg: &SbConfig, rules: &YoutubeRules) -> String {
    let cfg_s = serde_json::to_string(cfg).unwrap_or("{}".to_string());
    format!(
        "{{\"config\":{},\"rules\":{{\"source\":{},\"updatedAt\":{},\"adKeys\":{},\"adRenderers\":{},\"adElements\":{}}}}}",
        cfg_s,
        serde_json::to_string(&rules.source).unwrap_or("\"baseline\"".to_string()),
        rules.updated_at,
        rules.ad_keys.len(),
        rules.ad_renderers.len(),
        rules.ad_elements.len()
    )
}

pub fn get_bundle_json() -> String {
    let cfg = load_sb_config();
    let rules = load_youtube_rules();
    let rules_s = serde_json::to_string(&rules).unwrap_or("{}".to_string());
    let cfg_s = serde_json::to_string(&cfg).unwrap_or("{}".to_string());
    format!("{{\"rules\":{},\"sponsorblock\":{}}}", rules_s, cfg_s)
}

pub fn handle_sb_update(payload: &str) -> String {
    let v: Value = match serde_json::from_str(payload) {
        Ok(x) => x,
        Err(_) => return state_json_from(&load_sb_config(), &load_youtube_rules()),
    };
    let op = v.get("op").and_then(|x| x.as_str()).unwrap_or("");
    let mut cfg = load_sb_config();
    let mut rules = load_youtube_rules();

    if op == "toggleSponsorBlock" || op == "toggleEnabled" {
        cfg.enabled = !cfg.enabled;
        let _ = save_sb_config(&cfg);
    } else if op == "setSponsorBlockEnabled" || op == "setEnabled" {
        if let Some(b) = v.get("enabled").and_then(|x| x.as_bool()) {
            cfg.enabled = b;
            let _ = save_sb_config(&cfg);
        }
    } else if op == "setSponsorCategory" || op == "setCategory" {
        let cat = v.get("category").and_then(|x| x.as_str()).unwrap_or("");
        let mode = v.get("mode").and_then(|x| x.as_str()).unwrap_or("");
        if cfg.categories.set_mode(cat, mode) {
            let _ = save_sb_config(&cfg);
        }
    } else if op == "setSponsorNotice" || op == "setShowNotice" {
        if let Some(b) = v.get("showNotice").and_then(|x| x.as_bool()) {
            cfg.show_notice = b;
            let _ = save_sb_config(&cfg);
        }
    } else if op == "setAutoRefreshRules" {
        if let Some(b) = v.get("enabled").and_then(|x| x.as_bool()) {
            cfg.auto_refresh_rules = b;
            let _ = save_sb_config(&cfg);
        }
    } else if op == "recordSkip" {
        let secs = v.get("seconds").and_then(|x| x.as_f64()).unwrap_or(0.0);
        if secs >= 0.0 && secs < 86400.0 {
            cfg.segments_skipped = cfg.segments_skipped + 1;
            cfg.time_saved_sec = cfg.time_saved_sec + secs;
            let _ = save_sb_config(&cfg);
        }
    } else if op == "refreshYoutubeRules" || op == "refreshRules" {
        rules = refresh_youtube_rules(true);
    } else if op == "clearSponsorCache" || op == "clearCache" {
        let cdir = cache_dir();
        if !cdir.is_empty() {
            let sb_dir = path_join(&cdir, "sponsorblock");
            if let Ok(entries) = std::fs::read_dir(sb_dir.clone()) {
                for name in entries {
                    if name.ends_with(".json") {
                        let _ = std::fs::remove_file(path_join(&sb_dir, &name));
                    }
                }
            }
        }
    }
    state_json_from(&cfg, &rules)
}

// ============================================================================
// C-ABI Exports for macOS ObjC & Windows C native hosts + Bezel startup hook
// ============================================================================

#[no_mangle]
pub extern "C" fn ck_yt_get_bundle_json() -> String {
    get_bundle_json()
}

#[no_mangle]
pub extern "C" fn ck_sb_lookup_video(video_id: String) -> String {
    lookup_video_segments_json(&video_id, false)
}

#[no_mangle]
pub extern "C" fn ck_sb_get_state_json() -> String {
    let cfg = load_sb_config();
    let rules = load_youtube_rules();
    state_json_from(&cfg, &rules)
}

#[no_mangle]
pub extern "C" fn ck_sb_update_json(payload: String) -> String {
    handle_sb_update(&payload)
}

#[no_mangle]
pub extern "C" fn ck_yt_refresh_rules_bg() {
    let cfg = load_sb_config();
    if !cfg.auto_refresh_rules { return; }
    let _ = std::thread::spawn(move || {
        let _ = refresh_youtube_rules(false);
    });
}

