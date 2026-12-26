# Changelog

## 0.2.1 — 2026-12-26

### Fixed
- **Native macOS Traffic-Light Placement & Spacing:** Switched to native `NSToolbar` (`NSWindowToolbarStyleUnified`, `NSTitlebarSeparatorStyleNone`) so Close / Minimize / Fullscreen buttons sit at exact macOS Sequoia/Tahoe inset (`19, 19`, `23px` spacing) with aligned sidebar navigation controls and zero button squishing.
- **Zero Gray Window Frames (Main & Compact Modes):** Removed the 10px outer gray frame around the main browser canvas and the 38px gray top bar in Compact Mode (`Cmd+\`). Content now runs flush edge-to-edge with native edge-hover sidebar peek tracking.
- **Truly Seamless Full-Bleed Standalone Web Apps:** Fixed `bezel_set_window_options` preserving `titleBar: "overlay"` (eliminating the native gray titlebar and 34px bottom offset bar) and replaced the fixed 38px Web App header with an auto-hiding floating Liquid Glass hover pill revealed only when hovering the top edge.
- **Zero-White-Flash Smart Dark Mode:** Added dark `WKWebView` backing store (`underPageBackgroundColor` + transparent `drawsBackground` over `#121317` container) plus a synchronous `DocumentStart` pre-paint veil released only once Smart Dark Mode applies; eliminated live-page white-flash flicker by processing `MutationObserver` additions synchronously before paint, skipping non-color style churn, and stopping destructive `restoreAll()` resets during re-classification.
- **Wildcard & Subdomain `darkDisabledHosts` Matching:** Per-site Dark Mode exclusions now cleanly match subdomains and `*.domain` patterns.

## 0.2.0 (2026-12-26)

- **Bezel-Powered Liquid Glass Desktop Browser:** Rebuilt `Clackium.app` on [Bezel](https://github.com/michael-berardi/bezel) (`bezel/bezel.toml`, `bezel/web/`, `bezel/native/`), producing a 699 KB macOS desktop shell with real `NSVisualEffectView` vibrancy, crisp Liquid Glass panels, silky left-fade-scale compact sidebar peek microanimations, centered Spotlight Command Palette, native Bezel `--mirror` visual QA, and bundled headless CLI engine (`Contents/MacOS/clackium`).
- **Smart Standalone Web Apps (Zero Chromium):**
  - Automatic Web App manifest, `apple-touch-icon`, and high-res favicon detection on every page, surfacing a one-click **Install Web App** button right inside the omnibar.
  - Installs native macOS `.app` bundles under `~/Applications/Clackium Apps/` with crisp 1024px macOS squircle `.icns` icons, APFS copy-on-write cloning of the Bezel engine (zero extra disk blocks), optional Dock pinning, and clean **Standalone Web App Mode** (zero sidebar, sleek 38px Liquid Glass top bar, shared Chrome Bridge cookies, native Ad & Tracker Shield, and Smart Dark Mode).
  - Added full CLI management: `clackium webapp install|list|open|remove|refresh`.
- **Native Ad & Tracker Shield + Smart Contextual Dark Mode + Chrome Bridge:** All carried cleanly into the Bezel host with live appearance KVO, live Chrome Bridge cookie-jar sync, and embedded Headless QA Runner.
- **Fresh Benchmarks:** Re-ran stock benchmarks against Headless Chrome on Clackium 0.2.0 (`288 ms` cold screenshot vs `565 ms` stock Chrome; `559 ms` JS HTML vs `962 ms` stock Chrome).

## 0.1.3 (2026-12-26)

- **Chrome Bridge Reliability Fixes:**
  - Fixed `clackium bridge install-host --browser all` failing when uninstalled or macOS-TCC-protected browsers (Brave/Edge) returned `EPERM`; now installs cleanly for every accessible Chromium browser and reports skipped targets.
  - Fixed MV3 service-worker restart and multi-profile socket race in `clackium bridge host`: standby hosts automatically reclaim `bridge.sock` when a previous host exits, and exiting hosts verify token ownership so they never delete a newer host's socket or token.
  - Auto-detected the most recently active Chrome profile (`Default`, `Profile 1`..`Profile 20`) for on-disk profile reads instead of hardcoding `Default`, and reported macOS App Data denials explicitly.
  - Preserved `SameSite=None` and `__Host-` / `__Secure-` cookie semantics in both directions (Chrome extension ↔ Clackium WebKit cookie store), enabled live sync by default in the Chrome extension with an automatic initial snapshot on connect, and imported Chrome cookies with overwrite + live auto-sync on Clackium startup.
  - Added an interactive **Connect Chrome Bridge** setup sheet in `Clackium.app` with live status polling, one-click extension folder reveal, and automatic sync upon connection.
- **macOS 14+ Compatibility:** Built macOS Apple silicon release binaries with `MACOSX_DEPLOYMENT_TARGET=14.0` and `LSMinimumSystemVersion` `14.0`.
- **Fresh Benchmarks:** Re-ran stock benchmarks against Headless Chrome on Clackium 0.1.3.

## 0.1.2 (2026-12-26)

- **macOS Liquid Glass UI & Microanimations:** Native `NSGlassEffectView` floating surfaces on macOS 26+, unified translucent sidebar with inset rounded webpage canvas, contained omnibar + centered Spotlight command palette in compact mode, custom-drawn borderless SF Symbol controls, and tactile spring microanimations.
- **Built-in Ad & Tracker Shield:** Ultra-lightweight native WebKit compiled DFA content blocker (`WKContentRuleListStore`, 110+ ad/tracker/first-party proxy rules), cosmetic empty-slot collapse, URL tracking-parameter stripping, and per-site toggle.
- **Built-in Smart Contextual Automatic Dark Mode:** Active automatically when macOS Dark Mode is on; detects natively dark sites to avoid double-inversion; perceptual contrast, CSS-variable, masked-icon, and monochrome SVG wordmark remapping that preserves photos, media, and brand colors; live appearance switching and per-site toggle (`⇧⌘D`).
- **One-Step Chrome Login & Cookie Bridge:** Deterministic extension ID baked into `chrome-bridge/manifest.json` (bundled inside `Clackium.app`), zero-argument `clackium bridge install-host`, Settings bridge panel with live status dot, delta-only sync (5,000-cookie sync in ~60 ms), parallel extension cookie writes, and live cookie-jar sync.

## 0.1.1 (2026-12-25)

- Developer ID hardened-runtime signing, Apple notarization, and stapling for macOS Apple silicon releases (`Clackium.app` and `clackium-headless`).
- Strict Developer ID team continuity verification in the in-app updater.

## 0.1.0 (unreleased)

- Headless browsing, extraction and screenshots on the native web engine.
- DevTools Protocol and WebDriver subsets, MCP server with 26 tools, HTTP API and persistent CLI sessions.
- Chrome cookie bridge and desktop browser app.
- Update notice and verified `clackium update` with rollback.
