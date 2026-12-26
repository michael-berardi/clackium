# Changelog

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
