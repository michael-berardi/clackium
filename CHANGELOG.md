# Changelog

## 0.8.3 — 2027-01-02

### Changed
- Rebuilt the macOS and Windows desktop and headless releases with Clack 0.12.0 and Bezel 0.7.14.

## 0.8.2 — 2027-01-02

### Changed
- Rebuilt the macOS and Windows desktop and headless releases with Clack 0.11.0 and Bezel 0.7.13.

## 0.8.1 — 2027-01-01

### Changed
- Rebuilt the macOS and Windows desktop and headless releases with Clack 0.10.13 (fixing borrowed-view use-after-free in `splitn`/`rsplitn` and view-returning calls) and Bezel 0.7.13.

## 0.8.0 — 2026-12-31

### Added
- **Private Network Access (SSRF) navigation & redirect guard**: HTTP(S) redirect hops and crawl links (all platforms) plus macOS headless WebKit main-frame and iframe navigations cannot cross from a public address space into a more private literal IP or hostname (`127/8`, `0/8`, `10/8`, `172.16/12`, `192.168/16`, `169.254/16`, `100.64/10`, `224+`, `::1`, `::`, `fc00::/7`, `fe80::/10`, `ff00::/8`, IPv4-mapped IPv6, legacy octal/hex/integer IPv4, percent-encoded/non-ASCII hosts, and `localhost` / `*.localhost`) unless `CLACKIUM_ALLOW_PRIVATE_NETWORK=1` or `--allow-private-network` is set. Direct local QA on loopback/private hosts and operator history traversal remain unaffected. (DNS-resolved private IPs behind public hostnames and subresource fetches are not intercepted.)
- **Playwright-compatible `storageState` & CDP `DOMStorage`**: Full cookies + per-origin `localStorage` save/restore with pre-navigation document-start hydration across MCP (`storage_state_get`, `storage_state_set`), CLI sessions (`clackium session state-save` / `state-load`), and CDP (`DOMStorage.*`, `Storage.getStorageState`, `Storage.setStorageState`), with strict control-character validation, cookie/origin caps, and `0600` private file writes.
- **WebMCP (`navigator.modelContext` & declarative `<form toolname>`)**: Automatic document-start `navigator.modelContext` support plus declarative `<form toolname="..." tooldescription="...">` JSON Schema discovery and bounded tool invocation via CLI (`clackium tools <URL>`, `clackium session tools`, `clackium session call-tool`), MCP (`page_tools`, `page_tool_call`), and CDP (`WebMCP.enable`, `WebMCP.disable`, `WebMCP.listTools`, `WebMCP.invokeTool`).
- **Playwright & Puppeteer CDP upgrades**:
  - Isolated per-`BrowserContext` in-memory cookie jars shared across sibling targets within the same context (routed by `browserContextId` for `Storage.*`/`Network.*` calls without touching the disk cookie jar) and tracked `Target.getBrowserContexts` / `Target.disposeBrowserContext` (emitting `detachedFromTarget` before `targetDestroyed`).
  - Real `Page.setDocumentContent`, `Page.getResourceTree`, `Page.captureScreenshot` `clip`, `Page.printToPDF` (`landscape`, `paperWidth`, `paperHeight`), and `Page.startScreencast` / `stopScreencast` / `screencastFrameAck`.
  - Real `DOM.describeNode`, `DOM.resolveNode`, `DOM.requestNode`, `DOM.getAttributes`, `DOM.getBoxModel`, `DOM.getContentQuads`, `DOM.getNodeForLocation`, `DOM.focus`, and `DOM.scrollIntoViewIfNeeded`.
  - `Emulation.setEmulatedMedia` with native macOS `WKWebView.mediaType` (`@media print`/`screen`) and `NSAppearance` (`prefers-color-scheme`), plus compound-query `matchMedia` emulation for `prefers-reduced-motion`, `forced-colors`, and `prefers-contrast` (preserving media when updating features alone).
  - Protocol compatibility improvements: `Page.navigate` returns `isDownload: false`, `Target.closeTarget` emits `Target.detachedFromTarget` before `Target.targetDestroyed`, `/json/list` includes `devtoolsFrontendUrl`, and CDP WebSocket upgrades accept `devtools://devtools` for `chrome://inspect`.

## 0.7.10 — 2026-12-30

### Fixed
- **Clackium Desktop -> headless cookie sync (macOS)**: Added `clackium cookies sync-desktop [--domain D]` to import cookies from Clackium.app's WebKit `binarycookies` store into the shared cookie jar, added Clackium Desktop as a read-only automatic fallback in `clackium bridge pull`/`sync` when Chrome is unavailable, and registered a debounced `WKHTTPCookieStoreObserver` in `Clackium.app` so logins completed in the desktop browser merge back into `cookies.json` without re-import loops.

## 0.7.9 — 2026-12-29

### Changed
- Rebuilt the macOS and Windows desktop and headless releases with Clack 0.10.12 and Bezel 0.7.13.

## 0.7.8 — 2026-12-29

### Changed
- Rebuilt the macOS and Windows desktop and headless releases with Clack 0.10.12 and Bezel 0.7.12.

## 0.7.7 — 2026-12-29

### Changed
- Rebuilt the macOS and Windows desktop and headless releases with Clack 0.10.11 and Bezel 0.7.12.

## 0.7.6 — 2026-12-29

### Fixed
- macOS headless pages now advance CSS animations, transitions and native animation frames in real time, including between session commands. Screenshots and audits no longer see entrances and menus frozen at their initial opacity.
- `clackium audit` now recognizes translated and non-English skip-to-content links (e.g. `Saltar al contenido principal` targeting `#main-content`, as well as any early skip link pointing to `<main>` / `[role="main"]`), while continuing to flag pages that only have section anchors or back-to-top links.

## 0.7.5 — 2026-12-29

### Changed
- Rebuilt the macOS and Windows desktop and headless releases with Clack 0.10.11 and Bezel 0.7.9.

## 0.7.4 — 2026-12-29

### Fixed
- **Smart Contextual Dark Mode engine audit & remediation (macOS & Windows):** eliminated false `native-dark` classification on light SPAs and wide-viewport pages (including LinkedIn Following/Followers and narrow centered content columns `<55%` viewport width) via a 12-point viewport coverage grid + `<main>`/`<article>` check, non-self-contaminating batched ancestor style restoration with scoped transition freezing (`flushLayoutCommit` for transitioned nodes so dark backgrounds commit instantaneously without white flashes), and zero-size background-tab deferral.
- **SPA hydration, same-origin iframes & closed Shadow DOM (macOS & Windows):** un-stuck `native-dark` classification across asynchronous SPA route swaps and DOM replacements (with trailing-throttled subtree observation plus deduplicated History/Navigation API post-hydration verification), added eligible same-origin application `<iframe>` theming with recursive toggle/refresh propagation (while keeping cross-origin payment, captcha, map, media, and tiny frames untouched), captured both open and closed shadow roots (`attachShadow` hooked only while Dark Mode is enabled and restored cleanly when disabled) with composed-tree `assignedSlot` background resolution, guaranteed dark root backing on transparent `html`/`body` canvases, repaired wiped owned stylesheets, and ignored non-color CSS custom property churn.
- **Boot, print & lifecycle reliability (macOS & Windows):** fixed slow-streaming HTML and broken stylesheet links stalling in `pending`, isolated classification errors into a recoverable state instead of permanent teardown, cleared `printPaused` unconditionally on `afterprint`, added `@media screen` print/PDF protection on Windows, hardened `nativeDarkHosts` confirmation, fixed provisional-navigation `documentToken` and `navGen` recovery, verified dirty background-tab and popup synchronization on macOS & Windows (including WebView2 `DefaultBackgroundColor`, `PreferredColorScheme`, and script-registration race fixes), synchronized non-private dark mode settings across windows/WebApps after disk commit, and added `removeSite` exact exception removal plus platform-aware labels and accessibility polish in Desktop UI (`desktop/web/app.js`, `desktop/web/index.html`).

## 0.7.3 — 2026-12-29

### Fixed
- **LinkedIn ad & promoted post scrubbing (macOS & Windows):** strip sponsored updates and promoted job cards from LinkedIn Voyager API JSON responses while preserving organic posts, normalized `included` entities, and pagination; fix Ember `.update-components-actor__sub-description` matching inside actor `<a>` links and duplicated `aria-hidden` + `.visually-hidden` spans; support LinkedIn's React/SDUI `mainFeed` / `MAIN_FEED_*` / `data-display-contents` promoted posts, Thought Leader Ads (`Promoted by …`), follower-count combos, zero-width obfuscation, promoted jobs, Sponsored InMail, right-rail spotlight ads, and cross-origin/blocked ad iframes (`/tscp-serving/`, `/ad/start`, `iframe[title="Advertisement"]`, `iframe[componentkey$="_ad"]`).
- **X (`x.com` / `twitter.com`) ad & promoted post scrubbing (macOS & Windows):** strip promoted tweets, reply ads inside `TweetDetail` conversation modules, promoted trends, promoted accounts, and video `preroll` payloads from X GraphQL/v2/v1.1 JSON responses (`JSON.parse`, `Response.json`/`text`, and `XMLHttpRequest.responseText`/`response`) while keeping pagination cursors intact; detect modern X plain `Ad` header labels, decoy hidden spans, `-impression-pixel` markers, promoted SVG icons, `twclid` / `promoted_trend_click` links, promoted trends with `role="link"`, promoted `UserCell` entries, standalone `Promoted Post` headings, and sidebar/inline Premium upsells; collapse single-item `cellInnerDiv` wrappers cleanly and restore them on virtualization reuse or node replacement; block first-party X/Twitter ad endpoints (`/videoads/`, `/i/api/1.1/promoted_content/`, `ads-api.x.com`, `ads.x.com`).
- **Headless & MCP extraction (`src/extract.cl`):** strip nodes marked by the feed/cell/slot/wall shield (`data-ck-shield-feed`, `data-ck-shield-cell`, `data-ck-shield-slot`, `data-ck-shield-wall`) during HTML/Markdown/text extraction.

## 0.7.2 — 2026-12-28

### Fixed
- **SponsorBlock green timeline highlight & hover tooltip (macOS & Windows):** select the visible active YouTube player and visible progress bar (`.ytp-progress-bar` plus YouTube's newer `.ytChapteredProgressBarHost`/`.ytProgressBarLineHost`/`.YtProgressBarLineHost` hosts) so hidden `0×0` Home/inline/miniplayer bars never swallow the overlay; align `.ck-sb-previewbar` (`z-index: 42`) with `ytp-delhi-modern` (`scaleY(0.667)`), fullscreen `ytp-big-mode`, and full-height hover expansion; preserve vivid `#00d400` Sponsor bars across overlapping categories; and show the category label on timeline hover.
- **YouTube SPA navigation & playback stability (macOS & Windows):** stop blocking `/youtubei/v1/att/log` playback attestation, remove `#player-ads` from static Content Blocker CSS so YouTube's anti-adblock bait stays intact, tighten `/get_watch` and `/player` key-position replacement to unique keys (`"no_$1":`), and reset only per-video state on `yt-navigate-start` instead of tearing down observers and media listeners.

## 0.7.1 — 2026-12-28

### Fixed
- **Native SponsorBlock progress bar & SPA reliability (macOS & Windows):** render timeline markers inside a dedicated `.ck-sb-previewbar` overlay (`z-index: 41`, below YouTube's scrubber handle) with native `scaleY(0.6)` to `scaleY(1)` hover expansion so green Sponsor segments and other categories align cleanly with YouTube's play bar.
- **SponsorBlock navigation & lookup reliability:** fix the `DocumentStart` lookup race when navigating from another site or start page, reset state on `yt-navigate-start`, watch `yt-page-data-updated` and `history.pushState`/`replaceState` for Shorts and playlist switches, guard markers during ad states, and self-heal markers if YouTube rebuilds `.ytp-progress-bar`.
- **Automatic WebApp engine refresh (macOS):** automatically refresh installed standalone Clackium WebApps (such as `YouTube.app`) in the background when `Clackium.app` or a WebApp detects a newer Clackium version, and keep `webapps.json` `clackiumVersion` in sync.

## 0.7.0 — 2026-12-28

### Added
- **Built-in SponsorBlock in pure Clack (`desktop/native/clackium_youtube.cl`):** integrated directly into Clackium's Ad & Tracker Shield on both macOS and Windows with strict 4-hex SHA-256 k-anonymity lookups (`sponsor.ajay.app`), bounded 256-file local LRU cache, all 10 categories (`Sponsor`, `Self-Promo`, `Interaction`, `Intro`, `Outro`, `Preview`, `Non-Music`, `Filler`, `Highlight`, `Exclusive`), per-category modes (`Skip`, `Mute`, `Ask`, `Show`, `Off`), progress-bar segment markers, highlight jump pins, full-video badges, `Unskip` undo toast, and persisted skip/time-saved stats.
- **uBlock Origin-parity YouTube ad blocking with live accuracy:** document-start `ytInitialPlayerResponse` and `ytInitialData` traps, `JSON.parse` + `Response.prototype.json`/`text` + `XMLHttpRequest` pruning across `/youtubei/v1/(player|get_watch|browse|next|search|reel/reel_watch_sequence)`, Shorts ad pruning (`adClientParams.isAd`), anti-adblock enforcement bypass (`bkaEnforcementMessageViewModel`, `onAbnormalityDetected`, `#player-ads` bait preservation), server-stitched ad (`SSAP, AD`) skip, and daily anonymous declarative rule refresh from `uBlockOrigin/uAssets` parsed natively in Clack.
- **Shield popover SponsorBlock & rule sync controls:** master SponsorBlock toggle, skipped/time-saved counter, expandable 10-category mode pills, and YouTube rule freshness indicator with manual `Sync` button.
- **Tests:** added Clack unit test suite (`tests/youtube_sponsorblock_test.cl`) and offscreen WebKit regression suite (`tests/youtube_shield_webkit_test.m`).

## 0.6.0 — 2026-12-28

### Ad blocking
- Headless commands and MCP now block ads and trackers by default on macOS, with the same shield as `Clackium.app`. Use `--no-adblock` or `CLACKIUM_ADBLOCK=0` to turn it off. `audit`, CDP and WebDriver still see pages as served.
- New page cleaner removes empty ad slots and the wrappers that reserve their space, ad labels, sponsored cards, recommendation widgets, sticky ad bars and ad-block walls. Anything it hid comes back if real content arrives.
- `markdown`, `text`, `links`, `extract` and the MCP tools drop ad blocks and ad labels, with or without JavaScript.
- About 1,700 more ad and tracker hosts, plus rules that recognise bidding, cookie-sync, pixel and analytics requests by their shape, on any host. On 17 sites it was never tuned on, Clackium now blocks 67.1% of requests. uBlock Origin blocks 65.7%, Brave 65.4%, Ghostery 65.3% and AdGuard 61.1%.
- The page cleaner also closes gaps held open by reserved heights and emptied ad columns, and removes leftover AdChoices icons, paid stories in article lists and Google's automatic sign-in prompt. A site's own sign-in button stays.
- Stand-ins for common ad scripts now answer unknown calls, so a missing method no longer breaks a page.
- Disarmed ad scripts whose error handler erases the page when they are blocked.
- See [Ad blocking](docs/ADBLOCK.md) for before-and-after results and a comparison with other blockers.

### Build
- Built on Bezel 0.7.8 and Clack 0.10.10.

### Fixed
- Full-page screenshots wait for pictures to load and decode as they scroll, so lazy pictures no longer come out as empty boxes.
- Headless pages that store encryption keys no longer make macOS show "clackium wants to use your confidential information stored in clackium WebCrypto Master Key". Sessions now use a key that lives only in memory, and Keychain dialogs are off for headless pages.

## 0.5.5 — 2026-12-28

- Rebuilt macOS (Apple Silicon) desktop/headless binaries and Windows x86_64 desktop/headless archives cleanly on Bezel 0.7.7 and Clack 0.10.9.
- Aligned Windows desktop/favicon and macOS WebApp fallback version constants with `0.5.5`.

## 0.5.4 — 2026-12-28

Multi-site and SPA audit across 65+ live URLs, 345+ CLI checks, and synthetic LinkedIn/SPA/edge-case suites, followed by targeted root-cause fixes across Ad Shield, Smart Dark Mode, the desktop browser, and the headless/WebKit engine.

### Ad Shield (macOS & Windows)
- Fixed recycled SDUI/feed card and slot invalidation: observe `class`, `role`, `componentkey`, `data-occludable-job-id`, `data-urn`, `aria-label`, `hidden`, `contenteditable`, and `aria-modal` changes; revalidate existing `[data-ck-shield-slot]` markers independently so recycled listings and controls reappear cleanly.
- Ignored dormant/hidden disclosure labels (`hidden`, `<template>`, `inert`, and author CSS `display:none`/`visibility:hidden` from disclosure up to, not through, the owner) and scoped sponsored-descendant matching so nested sponsored quotes never hide organic parent cards.
- Fixed nested SDUI component owner selection to target the nearest actual update/job/listitem boundary; added localized disclosure matching (including Japanese `プロモーション` and Arabic `مُروَّج`/`مروج`) restricted to disclosure fields only.
- Re-evaluated route exclusions on SPA history changes (`navigation.currententrychange`, `pushState`/`replaceState` fallback, `popstate`/`pageshow`).
- Fixed right-rail `about:blank`/`srcdoc` iframe filtering: stopped hiding prose mentioning "Promoted", tracked transient skeleton frames (`Loading...`), rechecked reused hidden frames on in-place body updates, and restored author `display`/priority.
- Added open Shadow DOM card filtering and modal detection for scroll unlocking; protected open `:modal` `<dialog>` elements and ignored non-interactive stale dialogs; guarded mixed-purpose consent dialogs and moved ambiguous generic wrappers (`.ad-wrapper`, `.ad-container`, etc.) out of unconditional native CSS into guarded JS filtering.
- Windows parity: mirrored recycled-card, disclosure-visibility, localization, route-exclusion, and scoped-owner fixes, and gated cosmetic filtering at `window === window.top` so per-site Shield disable applies to embedded frames.

### Smart Dark Mode (macOS & Windows)
- Fixed explicit `-webkit-text-fill-color` staying dark on text and `::placeholder` in both light and Shadow DOM (paired placeholder fill + color; remapped non-transparent low-contrast text fill while excluding clipped gradients, masks, photos, and active editor text runs).
- Fixed ProseMirror/TipTap noneditable mention chips and one-sided editor color/background pairs without mutating serialized editor markup.
- Fixed sticky/fixed opaque navigation losing light ink over unrelated media/canvas after scroll by checking planned opaque intervening surfaces and ignoring invisible layers.
- Fixed newly scrolled content staying dark until toggle by promoting deferred offscreen nodes on viewport entry (`IntersectionObserver` / `contentvisibilityautostatechange` / bounded visible check), and prevented exposing low-contrast restored paint between budgeted frames.
- Added hue-preserving contrast-gated fallback for single-paint monochrome inline SVG wordmarks while keeping multicolor/gradient/filter/image exclusions.
- Fixed native-dark classification oscillation on nested opaque shells (e.g. dark inner shell over white outer wrapper) by weighting only exposed nearest-shell coverage.
- Observed `aria-selected`, `aria-expanded`, `aria-current`, and `aria-activedescendant` transitions and replanned affected options, siblings, and controlled panels.
- Normalized trailing-dot hostnames before disabled-host and native-dark lookups at document start on both macOS and Windows; added Windows parity for text-fill, placeholder fill, editor pairing, and open Shadow DOM.

### Desktop Browser (macOS & Windows)
- Tracked explicit `isStartPage` state instead of inferring start pages from `about:blank`, keeping populated `window.open('', '_blank')` + `document.write(...)` popups visible across tab switches.
- Parsed only the disposition token in `Content-Disposition` so `inline; filename=attachment.pdf` displays inline while true `attachment` responses download.
- Preserved WebKit configuration and returned managed viewable child windows for script-created popups in standalone web apps.
- Re-sent standalone web app install detection on BFCache `pageshow.persisted`.
- Distinguished exact-host favicon hits from provisional apex fallbacks and stopped forcing unconditional refresh on every finish so miss TTL cooldowns are respected.
- Fixed Copy Link/App URL to show an error toast when clipboard write fails or is unavailable.
- Windows parity: correlated navigation IDs and checked `IsSuccess` in `NavigationCompleted`, removed silent 511-byte standalone URL truncation, and preserved scheme/port when fetching favicons.

### Headless CLI, WebKit Engine, Extraction & Protocols
- Privacy: stripped raw `cookies` transport fields from default CLI `audit`, `run`, `screenshot`, and `pdf` JSON outputs after merging into the jar.
- Fixed positional CLI argument parsing in `session fill`/`type`/`select` so flags before/between arguments never shift the session name into the value.
- Filtered `fill`/`type`/`click`/`select` targets to visible, operation-compatible controls (e.g. never filling a checkbox for a text field) and returned explicit `not_actionable` errors for hidden/incompatible refs.
- Used selection-aware insertion/editing commands for `contenteditable` typing (preserving rich markup, `beforeinput` cancellation, and undo).
- Added open Shadow DOM traversal for snapshot/audit/label lookup (root-scoped IDREFs, empty/`plaintext-only` editables) and composed visible-content extraction (`text --js` / `markdown --js`).
- Stabilized immediate JS redirects before `eval`/actions, tracked stopped navigation identity so late subresource timeouts salvage committed pages with `timed_out`/`partial` metadata and stderr warnings, preserved sanitized redirect response history, and exposed HTTP status in `snapshot`.
- Fixed SPA history traversal (`history.pushState` + back/forward, including same-URL state entries) in WebDriver/CDP.
- WebDriver: generation-prefixed element handles return W3C `stale element reference` after navigation, cookie deletion uses `WKHTTPCookieStore` without destroying the live page, and per-command `script` timeouts are enforced and mapped to W3C `script timeout`.
- CDP: installed real document-start `WKUserScript`s for `Page.addScriptToEvaluateOnNewDocument`, mapped execution `contextId`s to live `WKContentWorld`s (rejecting unsupported `runImmediately`), backed navigation history with `WKBackForwardList`, and reported real `Page.getLayoutMetrics`. Guarded MCP cookie reconciliation against incomplete snapshots.
- Native extraction/HTML/CSS/HTTP: parsed leading sign, 3-digit grouping, and comma decimals in number extraction (rejecting ambiguous values like `1,000`), fixed `:scope` and disabled-fieldset first-`<legend>` selectors, replaced substring `display:none` checks with real inline declaration parsing, normalized spaces and case-insensitive encoded dot segments (`%2E%2E`) in URLs, skipped comments and raw-text elements during meta charset prescan, rejected binary/PDF bodies and unsupported native schemes (`about:`, `data:`) with clear errors, returned nonzero from `crawl` when all pages fail, and surfaced HTTP error status on rendered extraction.

### Regression Tests
- Added `tests/shield_audit_regression_test.m`, `tests/darkmode_audit_regression_test.m`, and `tests/desktop_audit_regression_test.m` (all 10 offscreen suites passing).

## 0.5.3 — 2026-12-28

Audited Clackium across 647 live websites and deep static/WebKit audits of Smart Dark Mode, Ad Shield, the desktop browser, updater, web apps, Windows backend, and headless engine.

### Smart Dark Mode (macOS & Windows)
- Cut visual defects on the 100 hardest sites from our 647-site live audit: dark-on-dark `60 -> 27` (-55%), light-on-light `26 -> 7` (-73%), white residual surfaces `76 -> 27` (-64%), bright gradients `14 -> 3` (-79%), low-contrast text `75 -> 32` (-57%), invisible SVGs `20 -> 9` (-55%), bright inputs `26 -> 6` (-77%), average bright area `34.7% -> 16.5%` (-52%), and average luminance `0.460 -> 0.293`.
- Fixed native-dark false positives/negatives across SPA routes, dark hero scrims over light bodies, gradients, and `rgba` alpha overlays; ensured `PRE_CSS` never hides author colors from the first mapper; handled `background-clip: text`, mask icons, form `-webkit-text-fill-color`/`caret-color`, pseudo-element badges, mixed multi-stop gradients, and legacy repeating light `body[background]` GIFs.
- Eliminated `CSSStyleDeclaration.prototype.setProperty`/`removeProperty` thrash loops on non-color rule updates, throttled steady-state reclassification, re-queued direct colored children when a container flips light->dark, raised frame/initial budgets (`12 ms` / `64 ms`), committed top-level landmark/app-shell containers synchronously alongside `html`/`body`, ensured `removeSheet()` always removes stray sheet nodes on teardown, and updated `tests/darkmode_boot_loop_test.m` to assert the real `__clackium-dm-pre` sheet ID.
- Fixed Windows Smart Dark Mode `-1` transparent sentinel handling, dynamic subtree/SPA re-processing, and `rgba()` alpha threshold detection.

### Ad Shield (macOS & Windows)
- Fixed Windows navigation stripping replacing POST form submissions with GETs or truncating URIs; restricted stripping to main-frame GET navigations.
- Fixed YouTube ad-skip accidentally seeking the main video when it precedes an ad player, plus player replacement/skip-button observation and deeper JSON payload pruning.
- Hardened CMP stub/privacy control handling (`#onetrust-pc-sdk`, GDPR state reporting), scroll-lock recovery (`.fc-ab-root` / YouTube enforcement dialogs), footer-phrase and global seam false positives, X organic author "Ad" false positives, LinkedIn promotion identity/style restoration, GPT stub callback safety, wildcard pause matching, and shared cache eviction races.
- Added missing tracking parameters (`srsltid`, `gad_source`, `gad_campaignid`, `gclsrc`) on both macOS and Windows, fixed unreachable Windows first-party YouTube rules, and aligned/sorted Windows ad-host (153 hosts) and tracking-key (49 keys) tables.

### Browser, Web Apps, Updater & Headless Engine
- Protected multi-window bookmarks/history/site-prefs persistence against last-writer clobbering on close, protected `active` and `needsSave` downloads during history trimming, and preserved deferred-save recovery paths.
- Made Web App reinstall atomic (sibling staging, strict write/`codesign` validation before swap), protected updater durable rollback on failed backup/swap, gated startup update checks on the Auto-update toggle, and prevented updater exit when relaunch fails.
- Fixed Smart Dark Mode re-enabling on inherited domain exceptions, made Shield policy generations atomic across rule-list compile and live tabs, centralized auth/signed URL strip guards across entrypoints, protected dirty tabs from automatic discard, cleared stale `installableApp` state on navigation, and tied `knownNativeHosts`/reveal signals to navigation generations.
- Fixed headless engine error propagation (no swallowed helper exceptions), failed `actions` on nav timeout/error, validated `run --actions` arrays/unknown steps, prevented silent viewport screenshot clamping and mislabeled selector `full_page` output, added full charset conversion in `platform/clackium_http.c`, and added `{"cookies":[...]}` wrapper support to `cookies import`.

## 0.5.2 — 2026-12-28

Fixed macOS downloads, right-click context menu download actions, Web App refresh safety, and Downloads UI layout/accessibility.

### Downloads & Context Menu (macOS)
- Fixed `NSURLErrorCannotCreateFile` / `kTCCErrorDomain Code=5` sandbox-extension failures when downloading to `~/Downloads` by staging every `WKDownload` in an isolated per-download cache subdirectory and atomically moving it into `~/Downloads` on completion (falling back safely to an `NSSavePanel` with `needsSave` preservation if `~/Downloads` access is blocked).
- Added `NSDownloadsFolderUsageDescription` to `Clackium.app` and standalone Web App bundles (`scripts/bundle_macos_app.sh`, `desktop/native/clackium_webapps.m`), and switched `CKWebAppRefreshAll` to atomic sibling-bundle staging/replacement with strict write and `codesign` error checking so running Web Apps are never mutated in place.
- Rewired and deduplicated WebKit native right-click download items (`Download Linked File`, `Download Linked File As…`, `Save Image to Downloads`, `Save Image As…`, `Download Media to Downloads`, `Save Media As…`) through the staged pipeline; upgraded `clackiumCtx` to capture `mousedown` (button 2) + `contextmenu`, Shadow DOM (`composedPath()`), overlay-covered images (`elementsFromPoint()`), `<picture>`, `<video>`/`<audio>`, `data:` and `blob:` URLs (originating `WKFrameInfo`, 100 MB cap, background decode/write).
- Added origin-safe `Referer` sanitization, idempotent cancellation cleanup in both completion handler and `didFailWithError:`, atomic Save As replacement, protected history trimming and `Clear Completed` (preserving `active` and `needsSave` records), delayed stale-staging cleanup protecting referenced records, `retryDownload` preserving original URL and `saveAs` flag, and clear interrupted-download error messages on restart.

### Downloads UI (`desktop/web/`)
- Rebuilt the Downloads tray and Settings > Downloads tab around a shared accessible row renderer with semantic keyboard buttons, distinct active/done/failed/cancelled/needsSave states, trailing non-overlapping action buttons (`Reveal`, `Save As…`, `Retry`, `Cancel`, `Remove`), widened file-extension chips (`WEBP`/`HTML`/`JSON`/`DMG`/`ZIP` never overflow), clearer progress ring/dot indicators, accurate byte-derived aggregate progress, active-first prioritization with `Show all`, `Escape`-to-close, live status announcements, and fixed Settings modal vertical positioning (`#modal.sheet.glass.wide`).

## 0.5.1 — 2026-12-28

Audited Smart Dark Mode and Ad Shield across 318 live websites and resolved rendering, contrast, ad-blocking, lifecycle, Metal, headless, and UI bugs across macOS and Windows.

### Smart Dark Mode (macOS & Windows)
- Fixed native-dark misclassification on bright sites (`yahoo.com`, `hubspot.com`, `tumblr.com` subdomains, and pages with full-viewport translucent cookie/modal backdrops or dark `theme-color` meta tags) while keeping genuine opaque dark app shells detected cleanly.
- Fixed invisible dark-on-dark and white-on-white contrast failures (including `linkedin.com`, `linkedin.com/jobs/`, `linkedin.com/company/`, `linkedin.com/learning/`, `github.com`, `google.com`, `marketwatch.com`, `clerk.com`, `tomshardware.com`, and mixed light/dark gradients).
- Fixed `planElement()` ordering, ancestor-first planning, deferred `needsRestore` restoration, mixed-gradient background recomputation, Shadow DOM variable scoping (dropped `:host *`), masked icon lifting, disabled SVG opacity preservation, `light-dark()` color parsing, and named light gradient colors.
- Replaced permanent churn blacklisting with a 1.5 s cooldown, coalesced stylesheet `load` reclassification, prioritized newly mounted modals/cards ahead of full-document walks, increased steady-state/initial frame budgets (`8 ms` / `32 ms`), and completed teardown/LRU hygiene (`svgCache`, `mapped`, timers, dataset flags).
- Windows parity: fixed disabled-host JSON serialization, replaced the 450-node cap with chunked `TreeWalker` traversal, enqueued MutationObserver descendants, added full teardown and theme reclassification, and ensured re-enabling Dark Mode clears `siteOff` immediately.

### Ad Shield (macOS & Windows)
- Eliminated all remaining visible ad containers in the 318-site audit (3 → 0 sites, adding `latimes.com` `.google-dfp-ad-wrapper`/`[data-ad-dynamic-height]` and `webmd.com` `#hp-ad-container`).
- Fixed Reddit Shreddit `bundlename*="ad"` over-matching (preserving `thread`/`header`/`upload`/`download`/`badge`/`admin`/`award` loaders), removed UK insurer `admiral.com`, narrowed overbroad third-party script rules, and tightened LinkedIn SDUI `role="listitem"` / `[componentkey]` promoted-card detection to prevent false positives.
- Added full 6-property unhide on recycled virtualized LinkedIn cards, `aria-label`/`data-urn` attribute observation, late-loading horizontal banner handling, CSS-hidden CMP scroll unlocking, X/Twitter overlay checks, guarded YouTube `JSON.parse`/`Response.prototype.json` pruning, `.ad-interrupting`/late-duration ad skip with mute restore, and 6-entry LRU content-rule cache retention (touching mtime on cache hits).
- Windows parity: added first-party tracker guard, YouTube mute-state save/restore, strict-mode `canRunAds` setter, percent-decoded query param stripping, valid JSON serialization, and `rootMo` detachment while attached.

### Rendering, Lifecycle, Metal, Headless & Desktop UI
- Fixed retain cycles in `desktop/native/clackium_bezel.m` (removed all 7 script message handlers on tab teardown and shutdown; routed `CADisplayLink` through a weak-target proxy), isolated `clackiumCtx` in a dedicated `WKContentWorld`, added main-frame origin validation for `clackiumDarkMode`, rebuilt `cachedShieldScript` synchronously before rule compilation, protected actively loading tabs from cold/discard eviction, fixed anti-flash veil timing and hidden-tab dark toggle reveal, added crash-reload veil and same-host favicon preservation, and switched Metal compositing to dynamic `backingScaleFactor`.
- Restricted Metal zero-swizzle fast path to sRGB (preventing Display P3 washout), added `CKMetalPurgeCaches()` memory-pressure hook (`desktop/native/clackium_metal.h/.m`), and fixed `sampleBox` zero-overlap edge weighting.
- Fixed macOS headless tiled full-page screenshot clamping, `{behavior: 'instant'}` scrolling, fragment-navigation log preservation, `DOMContentLoaded` wait correctness, and clamped `CKSleep` deadlines.
- Fixed desktop UI favicon freshness (`app.js`), hostless dark-mode toggle fallback, and CSS token/selector/specificity bugs (`styles.css`).
## 0.5.0 — 2026-12-28

### Custom Metal Compute Kernels & GPU/CPU/AV/Memory Efficiency (macOS)
- **Metal Compute Pipeline (`desktop/native/clackium_metal.m`):** Added Apple Silicon unified-memory Metal compute kernels (`ck_downscale_box_rgba8` and `ck_composite_glass_rgba8`) with GPU-side BGRA/RGBA format handling and zero-copy `MTLBuffer`-backed `CGImage` output for high-resolution (`>= 1 MP`) screenshot downscaling and desktop chrome+page compositing (bypassing Metal on small `< 1 MP` icons where CPU/ImageIO is faster). Verified 37% lower CPU time and faster wall time on 4K->1080p downscale vs Core Graphics, with exact layer-order parity for both standard and overlay chrome.
- **VideoToolbox Hardware Decode Diagnostics:** Probed native H.264, HEVC, VP9, and AV1 hardware decode capabilities via `VTIsHardwareDecodeSupported` and surfaced Metal/AV telemetry in desktop state.
- **Full Background Tab Lifecycle & Memory-Pressure Hibernation (`desktop/native/clackium_bezel.m`):** Implemented `Foreground -> BackgroundWarm -> BackgroundCold -> Discarded -> Restoring` tab states with macOS 14+ `WKInactiveSchedulingPolicyThrottle`, detached cold WebViews, `DISPATCH_SOURCE_TYPE_MEMORYPRESSURE` warning/critical LRU discarding (preserving `interactionState`, active audio/video, PiP, AirPlay, and active camera/microphone capture), lazy restoration on selection, background-opened tab autoplay suspension, and deferred reload for crashed background tabs (preventing memory-pressure reload storms).
- **Zero-Polling Ad Shield (`desktop/native/clackium_shield.m`):** Eliminated the continuous 600 ms YouTube `setInterval` polling loop in favor of event-driven `#movie_player` and grid `MutationObserver`s with reliable mute restoration, `pageshow`/bfcache reattachment, scroll-deferred X/LinkedIn cosmetic scans, and virtualized-feed card reuse restoration.
- **Bounded Smart Dark Mode (`desktop/native/clackium_darkmode.m`):** Replaced `querySelectorAll("*")` full-DOM materialization with resumable queue-capped `TreeWalker` traversal, unified <=4 ms steady-state frame budgets, removed forced `offsetTop` layout thrashing, capped external SVG fetches before allocation, cached `WKUserScript` compilation, and deferred hidden-tab live toggles until activation (32% faster on 5,000-node DOM).
- **ImageIO Favicon Downsampling & Incremental Chrome IPC (`clackium_favicons.m`, `desktop/web/app.js`, `styles.css`):** Downsampled raster favicons at decode time via `CGImageSourceCreateThumbnailAtIndex`, bounded prefetch concurrency to 4 with streaming byte caps, switched frequent progress/badge/navigation updates to incremental `tabDelta`/`historyAdd` and per-host favicon invalidation, added macOS 14+ `CADisplayLink` discrete-wheel smooth scrolling, and paused shimmer/backdrop blur effects under window occlusion, Low Power Mode, and Reduce Transparency.
- **Headless Memory Ceilings & Event-Driven Waits (`platform/macos/clackium_webkit.m`):** Enforced 8 MP per-tile and 32 MP full-page pixel budgets before resizing WebKit, wrapped tiled strips in `@autoreleasepool` with atomic ImageIO writes, separated active vs parked session media suspension, replaced 25 ms `wait_selector` polling with `MutationObserver` + bounded fallback, and enforced byte caps on console/network buffers.

### First-Class Windows Support (x86_64 CLI/Headless + Desktop)
- **Windows CLI & Headless Engine (`platform/windows/`):** Native WinHTTP client (TLS 1.2+, HTTP/2, connection pooling, strict certificate verification, atomic cookie persistence), Windows CNG (`BCrypt`) + dynamic DPAPI Chrome bridge primitives, WebView2 headless renderer with action array execution, inline HTML, base64/file screenshots & PDFs, parked-session `TrySuspend` + `MemoryUsageTargetLevel::LOW`, and dynamic EcoQoS (`SetProcessInformation` via `GetProcAddress`).
- **Windows Desktop Browser (`desktop/native/windows/`):** Full Bezel + WebView2 desktop browser sharing a single Chromium environment, DPI-scaled child tab layout, DirectComposition dynamic probing, background tab `TrySuspend` + `LOW` memory target (skipping audio-playing tabs), EcoQoS throttling, `--private` ephemeral profile isolation, dynamic Shield/Dark Mode script updates, bounded WinHTTP favicons, Update Contract v1 with running-`.exe` swap/rollback, and `.lnk` standalone Web Apps.
- **PicoSoft Verification Suite (`scripts/test-windows-picosoft.sh`):** Automated PE32+ import hygiene (`missing_imports=[]`, zero MinGW runtime DLLs), CLI & Desktop mock-WebView2 COM lifecycle, shutdown ordering, and `--private` isolation checks verified on macOS via PicoSoft.

## 0.4.0 — 2026-12-27

- **Liquid Glass Link Hover Preview:** Hovering or focusing any link (including inside Shadow DOM and iframes) now shows a sleek, click-through native macOS Liquid Glass URL pill in the bottom-left corner of the page canvas. Strips userinfo to prevent URL spoofing, emphasizes the hostname, truncates long paths cleanly, and automatically glides to the bottom-right corner whenever the cursor approaches so it never obscures content.
- **Nonmodal Overlay Click-Through & Navbar Hit-Testing Fix:** Fixed floating chrome overlays (Find bar, compact sidebar peek, standalone Web App top pill) intercepting clicks on underlying web pages — including top-bar navigation controls like LinkedIn's Notifications bell. Scoped nonmodal chrome hit-testing strictly to active chrome rects and tightened top-edge window dragging so page clicks always land on the first click.
- **Ad Shield Per-Site Isolation & Zero-False-Positive Cosmetic Filtering:** Fixed per-site Shield pausing (`Off on this site`) so it now disables both native content rules and injected Shield JavaScript atomically across `www.` and subdomains, reloads only the originating tab, and preserves functional site query parameters (such as LinkedIn's `lipi`, `midtoken`, and `midsig`). Hardened cosmetic filtering so unclassified empty SPA mount containers, legitimate interactive dialogs, and non-feed routes (`/notifications`, `/messaging`) are never hidden.
- **Smart Dark Mode Speedup & Transition Preservation:** Replaced global `* { transition: none }` mutation freezes with element-scoped color-only freezing so unrelated site CSS transitions (`opacity`, `transform`, popovers, drawers) keep animating smoothly. Eliminated per-text-node `elementsFromPoint()` layout thrashing and per-element stylesheet toggles, left `Element.prototype.attachShadow` untouched when Dark Mode is disabled, and tightened navigation veil reveals.
- **Desktop Browser Reliability:** Added crash-loop caps on WebContent process termination, fixed case-insensitive URL scheme detection (`HTTPS://`), fixed standalone Web App OAuth/sized `window.open` routing, deduplicated in-flight Web App manifest fetches, coalesced Shield badge updates, broadened modal Tab focus trapping, improved WebAuthn error/secure-context parity, and fixed disabled update check status reporting.
- **Headless Engine, HTTP Client & CLI Upgrades:** Added thread-safe libcurl DNS/TLS session sharing and per-thread reusable handles (up to 2.9× faster multi-page HTTPS crawls), fixed `XMLHttpRequest`/`fetch` in-flight tracking leaks that stalled `networkidle` on SPA sites, added true `--wait-until domcontentloaded` event detection, added bounded pre-screenshot font/icon readiness with a 0 ms fast path, implemented tiled full-page screenshots above 16,000 pt (with strict memory ceiling and explicit truncation/timeout metadata), added `--landscape` PDF orientation, fixed `crawl` `<base href>` resolution, added MCP protocol version negotiation, and brought CLI/session flag parity.
- **Regression Suite:** Added `tests/desktop_compat_and_perf_test.m` plus unit tests for MCP version negotiation, `<base href>` crawling, and short CLI value flags.

## 0.3.12 — 2026-12-27

- **Games can capture the mouse:** The desktop browser now answers the Pointer Lock API, in tabs, frames, popups and standalone Web Apps. First-person games and 3D tools hide the cursor and turn the camera without it running into the edge of the page. Only the focused window gets the mouse, and Esc always gives it back. Every request used to be refused.
- **Headless pages never take the mouse:** Screenshots, sessions and audits still refuse capture, so a test cannot grab the real pointer.
- **Regression test:** `tests/pointer_lock_test.m` drives a real WebKit request through the browser's own answer.

## 0.3.11 — 2026-12-27

- **Headless is silent:** Pages opened by screenshots, sessions, audits, CDP, WebDriver and MCP no longer reach the speakers. WebKit mutes the whole page, frames and later navigations included, and the page's own audio keeps running. `--sound` (or `CLACKIUM_SOUND=1`) turns the speakers back on. The desktop browser is unchanged.
- **`session audio` and the `audio` MCP tool:** Test sound without hearing it. Records what the page plays through Web Audio for `--seconds N` or between `start` and `stop`, reports peak and RMS level per audio context and the state of every media element, and saves a WAV with `-o`.
- **Regression test:** `tests/headless_mute_test.m` checks the mute, that it survives moving to another site, and that page audio still runs.

## 0.3.10 — 2026-12-26

- **Standalone Web App `Cmd+W` & `Cmd+Q` Fix:** Fixed `Cmd+W` silently failing in standalone Web Apps (like X and YouTube) when the stoplight close button was hidden at rest (which caused AppKit's `NSWindow -performClose:` to no-op). Replaced `performClose:` with direct window close + `bezel_quit(0)`, disabled Bezel's duplicate `Window → Close` menu item, added a Caps-Lock-safe local `Cmd+W`/`Cmd+Q` key monitor (closing OAuth popups first before closing the main Web App window), updated Web App App-menu labels (`Quit <AppName>` / `Hide <AppName>`), and synced `Info.plist`/`webapp.json` versions on Web App refresh.

## 0.3.9 — 2026-12-26

- **Native macOS iCloud Passwords & 2FA AutoFill (Touch ID, Zero Export):** Focusing any username, email, password, or one-time-code input now opens Clackium's isolated Liquid Glass autofill popover with a direct **iCloud Passwords…** trigger (and **Edit → AutoFill from iCloud Passwords…** / `⇧⌘\` across tabs, standalone Web Apps, and OAuth popups), invoking macOS's native Touch ID iCloud Keychain Passwords & Verification Codes picker (`NSAutoFillHeuristicController` / `_handleInsertFromPasswordsCommand:`) with nonce + real-click security gating.
- **Autofill Tab-Switch Fix & Passkey Fallback Upgrade:** Fixed a stale `focusout` timer that dismissed the autofill dropdown 180 ms after moving from Username to Password, added `box-sizing: border-box` alignment, added one-click **Use iCloud Passwords…** and **Request Apple Profile…** actions to the unentitled Passkey sheet, and surfaced **iCloud Passwords & 2FA** status + **Open Passwords** in **Settings → General**.

## 0.3.8 — 2026-12-26

- **Toolchain & Desktop Runtime Upgrade:** Rebuilt `Clackium.app` and `clackium-headless` on **Clack 0.10.2** and **Bezel 0.7.3** (signed, notarized, and stapled).

## 0.3.7 — 2026-12-26

- **Rich-Text Post Composers Fixed (LinkedIn TipTap/ProseMirror & Cross-Site Editors):** Stopped Smart Dark Mode from mutating inline `style` or `dataset` attributes inside `[contenteditable]` subtrees (which caused ProseMirror/TipTap's DOM-reconciling `MutationObserver` to enter an infinite microtask loop, freezing `prosemirror.net` and breaking LinkedIn's post composer). Rich-text editors are now styled cleanly via pure CSS (`color`, `-webkit-text-fill-color`, `caret-color`, transparent dark surface, and `::before` placeholder contrast) in both Light DOM and Shadow DOM with zero DOM mutations, clean HTML serialization, and clean teardown.
- **Smart Dark Mode Anti-Oscillation Circuit Breaker:** Added a per-element churn breaker (`untouchable` WeakSet after 6 rapid style/child-replacement fights within 250 ms) plus a per-frame synchronous microtask flush cap so no style-reconciling widget can ever freeze the main thread.
- **Standalone Web Apps `Cmd+W` Window Close:** Registered `File → Close Window` (`Cmd+W`) in standalone Web App mode (and wired `close-window` / `closeTab:` / popup-first `Cmd+W` handling) so `Cmd+W` cleanly closes Web Apps and frontmost OAuth popups.
- **Ad Shield Composer & Late-Iframe Hardening:** Excluded `[contenteditable]` / `textarea` / `[role="textbox"]` composers and active dialogs from overlay/seam collapse heuristics, broadened LinkedIn SDUI `Promoted` span matching, adjusted the follow-up sweep timer past the 1200 ms full-sweep gate, and added `load` + inner `MutationObserver` + delayed checks for late-populated 300×250 `about:blank` LinkedIn right-rail ad iframes while preserving legitimate frames.

## 0.3.6 — 2026-12-26

- **Smart Dark Mode Shadow DOM & Zero-Flash Transition Freeze:** Hooked open `Element.prototype.attachShadow` for instant Shadow DOM theming, extended `BASE`, `VARS`, `PSEUDO`, and `FREEZE` stylesheets into Shadow Roots via `adoptedStyleSheets` (overriding `.theme--light` custom properties inside portals such as LinkedIn's `#interop-outlet` Messaging box), and committed styles synchronously before double-rAF transition unfreeze so repeated DOM mutations can never trigger white-flash oscillation.
- **LinkedIn Right-Rail Ad Iframe Blocking:** Added same-origin `about:blank` 300×250 Promoted ad iframe detection to `clackium_shield.m` without touching legitimate embedded frames.
- **Regression Tests:** Added `tests/darkmode_shadow_flash_test.m` covering late `attachShadow`, rapid transitioned class/style mutations across Shadow DOM and Light DOM, dynamic shadow `<style>` injection, LinkedIn right-rail ad iframe blocking, and clean `setEnabled(false)` restoration.

## 0.3.5 — 2026-12-26

- **In-App Updater Version Sync Fix:** Read the active desktop version directly from `Info.plist` (`CFBundleShortVersionString`) instead of a hardcoded constant, added pre-download version monotonicity validation in `clackium_updater.m`, and added a build-time version-alignment guard in `scripts/bundle_macos_app.sh` so in-app updates never trigger false version-mismatch aborts.
- **Smart Dark Mode Fixes (LinkedIn & SPA/CDN Sites):** Expanded cross-origin CSS variable token discovery (`--color-background-*`, `--color-surface-*`, `--color-canvas-*`, `--color-text-*`), added `::before`/`::after` solid light backdrop darkening (fixing full-bleed beige pseudo-element sections on LinkedIn), added dynamic `<style>` injection and SPA root-wrapper re-checks so late-styled canvases never split light against dark cards, and enforced legible light placeholder contrast (`data-ck-ph`) on dark-surface inputs.
- **LinkedIn Promoted Feed Blocking & Background-Tab Ad Shield:** Upgraded `clackium_shield.m` with a dedicated `sweepLI` pass running on every DOM sweep for both classic Voyager and 2026 SDUI promoted feed posts (`Promoted · N followers` / `Promoted`, including infinite scroll) without affecting normal posts mentioning the word, and added a `visibilitychange` sweep trigger for background tabs.

## 0.3.4 — 2026-12-26

- **Direct iCloud Keychain Passkeys & Apple Web Browser Provisioning:**
- Fixed `ASAuthorizationController` ARC retention in `CKSecurityKeyDelegate` so native macOS Touch ID / iCloud Keychain passkey sheets are never dropped prematurely.
- Wired `ASAuthorizationWebBrowserPublicKeyCredentialManager` (`authorizationStateForPlatformCredentials` and `requestAuthorizationForPublicKeyCredentials:`) so macOS prompts cleanly for Passkeys Access for Web Browsers on first sign-in or from **Settings → General → iCloud Passkeys**.
- Guarded `ASAuthorizationWebBrowserSecurityKeyPublicKeyCredentialProvider` behind `@available(macOS 14.4, *)` (preventing macOS 14.0–14.3 crashes), forwarded `userVerificationPreference`, `attestationPreference`, `excludedCredentials`, and `pubKeyCredParams` (ES256/RS256/EdDSA), and mapped user cancellation cleanly to `NotAllowedError`.
- Hardened `scripts/bundle_macos_app.sh` to validate embedded Apple `.provisionprofile` entitlements (`com.apple.developer.web-browser.public-key-credential` + `dev.clackium.browser` + Team ID) and sign nested CLI helpers without `--deep` entitlement bleed.
- Added `scripts/install_passkey_profile.sh` and `docs/PASSKEYS.md` for one-command installation, signing, and notarization once Apple approves the Web Browser Passkey entitlement.

## 0.3.3 — 2026-12-26

- **Security Hardening Sweep (zero performance impact):**
- **Headless WebKit navigation isolation:** Blocked web-page-initiated `window.open('file://...')` and `file://` navigations in `platform/macos/clackium_webkit.m` unless explicitly requested by the caller.
- **Isolated Password Autofill content world:** Moved `clackiumAutofill` script and message handler into an isolated `WKContentWorld` (`dev.clackium.autofill`) unreachable from page JS, switched to natively generated 128-bit single-use random nonces, and enforced HTTPS-only autofill (except localhost).
- **Signed updater identity pinning:** Pinned both the native desktop updater and CLI updater on macOS to Apple Developer ID anchor + Team ID `T63VT9UAY2` (`dev.clackium.browser` for the app bundle) using `codesign -R =...` plus version-monotonicity verification.
- **Web App & Favicon hardening:** XML-escaped all `Info.plist` fields and enforced same-origin `http(s)` `start_url`/`scope` in `clackium webapp install`, added collision-safe ID/bundle disambiguation with atomic staging and exact-ID-first removal, hardened `clackiumWebApp` IPC (main-frame only, `securityOrigin`-derived host, strict field validation, `isValidJSONObject` guard), and blocked private/loopback/NAT64/obfuscated-IPv4 SSRF (including redirects) plus `file://` and >2 MB icon fetches.
- **Browser & HTTP server hardening:** Failed closed in `CKAuthenticateTouchID` when device authentication is unavailable, required confirmation sheets for non-`mailto:`/`tel:` external URL schemes, disabled automatic unsolicited JS popups and capped simultaneous popup windows at 4, added a strict CSP to `desktop/web/index.html`, stripped custom API-key headers (`X-Api-Key`/`X-Auth-Token`) on cross-origin redirects, enforced a 15-second total header read deadline on local HTTP servers, and wrote local JSON stores with `0600` permissions.

## 0.3.2 — 2026-12-26

- **Best-in-class private Ad & Tracker Shield (`100/100` on AdBlock Tester, 703 native WebKit DFA rules):** Expanded network, cosmetic, anti-adblock, and UI seam-healing coverage with zero telemetry — strips ads, trackers, consent/fundraiser overlays, legacy Flash ad units, and third-party floating Google One Tap prompts without breaking explicit Sign in with Google buttons; adds YouTube flat-grid ad removal with 3-column pre-Shorts reflow (zero blank holes), X.com Tailwind promoted-trend + Premium upsell stripping, BBC sticky subscription banner hiding, NYTimes editorial rail preservation, and LinkedIn One Tap / Jobs sign-in modal / promoted-post cleanup.
- **Smart Dark Mode & LinkedIn Polish:** Added cross-origin CDN `::after`/`::before` fade-out gradient darkening (fixing bright white truncation bands on LinkedIn Jobs and other CDN-styled sites), rounded dark-mode framing for embedded Sign in with Google buttons, and coalesced `MutationObserver` replan passes.
- **macOS Passkeys & Touch ID Improvements:** Added full macOS `ASAuthorizationWebBrowserPlatformPublicKeyCredentialProvider` + Hybrid QR support when signed with Apple's browser passkey provisioning profile (optional `CLACKIUM_PROVISION_PROFILE` support in `scripts/bundle_macos_app.sh`), WebAuthn L3 JSON option parsers, and eliminated the instant Error 1004 crash on Google Sign-In when no local passkey matches.
- **Compact Sidebar Stoplights & Reliability Polish:** Fixed macOS stoplight buttons lingering when clicking `+ New Tab` / Spotlight from the compact hover-peek sidebar; added soft post-commit fallback for streaming SPAs in headless `CKNavigate`, shorter negative favicon cache TTL on 403/5xx challenges, and clean word-boundary Web App title trimming.

## 0.3.1 — 2026-12-26

- **Fix WebContent freeze on Google Search & native-dark pages:** Fixed a synchronous `MutationObserver` microtask loop in Smart Dark Mode's early boot observer (`clackium_darkmode.m`) where pages declaring dark mode mid-parse (`<meta name="color-scheme" content="dark">`, dark `theme-color`, or inline dark `body` styles) caused the pre-paint stylesheet to be repeatedly added and removed on every microtask, pegging WebContent at 100% CPU and preventing the page from finishing load. Added an automated offscreen WebKit regression test (`tests/darkmode_boot_loop_test.m`).

## 0.3.0 — 2026-12-26

- **Full-Stack Performance Hill-Climb (Headless + Desktop + Web Apps):**
  - **Headless WebKit & Pure-Clack Engine:** Event-driven `CFRunLoopStop` async wakeups, zero-copy `CGImage` PNG encoding, deferred offscreen `NSWindow` backing store, one-time `CK_JS_HELPERS` injection, coalesced post-navigation JS reads, shared JSC VM reuse, no-op cookie jar fast path, single-pass `main_root()` extraction, cached CSS/regex spec compilation, `HashSet`-backed crawler deduplication with bounded worker pool, and `-O3` native builds — cutting cold screenshot memory footprint in half (**30.0 MiB** vs 64.3 MiB stock Chrome, **275 ms** vs 624 ms), fast Markdown to **22 ms**, and 200-page crawl to **86 ms** (~2,300 pages/sec).
  - **Desktop & Web App Runtime:** Decoupled base64 favicons out of 22 Hz tab/bookmark/history IPC snapshots into a shared client map + incremental `faviconDelta` updates (cutting tab-progress IPC payloads by >100×), shared `WKProcessPool` across tabs, cached `WKUserScript` singletons (fixing page context-menu script persistence too), eliminated synchronous forced reflows in Smart Dark Mode `frozen()` and background-tab timers, O(1) `Set` tracker lookup + throttled overflow sweeps in Ad & Tracker Shield, and async background favicon cache warm-load.
- **Real Favicons Everywhere (No Letter Fallback):** Fixed async bookmark/history reload and `toggleBookmark` wiping icons, added HTML `<head>` `<link rel="icon">` fallback probing, in-flight callback coalescing, subdomain-to-apex fallback, 512-entry LRU with bookmark host pinning, and full bookmark + recent history prefetching.
- **Bookmark Folders & Liquid Glass Bookmark Feedback:** Added bookmark folders across Start Page tiles, Bookmarks popover, and Settings → Bookmarks (`addBookmarkFolder`, `renameBookmarkFolder`, `deleteBookmarkFolder`, `moveBookmark`, `editBookmark`), plus a native click-through AppKit Liquid Glass `Added to Bookmarks` / `Removed from Bookmarks` feedback pill over live pages and Start Page.
- **Start Page Right-Click Context Menus & Cleaner Footer:** Added Liquid Glass right-click context menus for Start Page Web App tiles (*Open Web App*, *Open in New Tab*, *Copy App URL*, *Reveal in Finder*, *Remove Web App*), Favorite tiles (*Open*, *Open in New Tab*, *Open in Private Window*, *Copy Link*, *Edit Bookmark…*, *Remove from Bookmarks*), and Folder tiles; removed the Start Page `Shield Active · Smart Dark Mode` status bubble.

## 0.2.9 — 2026-12-26

- **Sidebar header alignment & reclaimed space:** Vertically centered Back, Forward, Reload, Downloads, and Toggle Sidebar dead-on with the macOS stoplight buttons (`--lights-cy`, dynamically synced from AppKit `standardWindowButton` metrics) in both Docked and Compact Hover-Peek modes, added a clean 14px gap past the green stoplight button, and tightened vertical rhythm above the address pill and tab list.

## 0.2.8 — 2026-12-26

- **Liquid Glass Start Page Update Indicator & Smooth One-Click Self-Updater:** Added an Antigravity-style Liquid Glass "Update Available" capsule on the Clackium Start Page with one-click **Update & Relaunch**, live streaming download progress (`NSURLSessionDownloadDelegate`), strict SHA-256 checksum + `codesign --verify --deep --strict` verification, atomic `.app` swap with durable rollback, automatic standalone Web App refresh, and instant `NSWorkspace` relaunch.
- **Zero-White-Flash Link Navigation:** Kept the WebKit page container transparent over Bezel's native gray Liquid Glass backdrop while navigations commit/load, restored opaque `drawsBackground` only after Smart Dark Mode and initial stylesheets settle, and injected host-aware dynamic dark mode scripts so opening links never flashes white.
- **Cleaner, Balanced Liquid Glass Sidebar & Settings Chrome Tab:** Added a Bookmarks popover icon on the bottom-left (4 evenly balanced dock icons: Bookmarks, Shield, Smart Dark Mode, Settings), moved `+ New Tab` directly below active tabs, moved Downloads directly to the left of Toggle Sidebar in the top nav row, upgraded the docked and floating peek sidebars to layered Liquid Glass with gray-until-hovered macOS stoplights that never bump page content down, and moved Chrome Bridge + Password Import into a dedicated **Chrome** tab in Settings (`Cmd+Shift+B`).
- **First-Party Native Favicon Engine & Cache:** Added a native origin favicon resolver (`clackium_favicons.m`) that extracts declared `<link rel="icon">`/`apple-touch-icon` and `/favicon.ico`, normalizes raster icons to crisp 64×64 Retina PNG data URIs (preserving SVGs natively), caches per host, and wires real favicons into sidebar tabs, Start Page Favorites, Bookmarks, History, and Spotlight instead of monogram letter boxes.
- **Safari & Chrome Web Platform Parity (Helium Multi-Site QA):** Added Zoom (`Cmd+=`/`Cmd+-`/`Cmd+0`), Print (`Cmd+P`) with `@media screen` dark-mode print isolation, custom right-click context menu (*Open Link in New Tab*, *Open Link in Private Window*, *Save Image to Downloads*), WebRTC camera/microphone permission prompts + `Info.plist` usage descriptions, dynamic Safari User-Agent detection, muted autoplay parity, stricter `PublicKeyCredential` AbortSignal/timeout compliance, dark-only `color-scheme: dark` detection (Linear.app), mid-luma accent text contrast (Hacker News), and expanded CNN/NPR ad cosmetic collapse.

## 0.2.7 — 2026-12-26

### Fixed
- **Root-fixed webpage clicking & scrolling in `Clackium.app` and Standalone Web Apps:** Fixed a Bezel startup z-order race where early window attachment ran during `buildWindow` (`showEarly`) before Bezel mounted `chromeWebView`, leaving `self.chromeWebView == nil` and stacking the transparent full-window chrome WebView permanently above `pageContainer` so clicks and scroll-wheel events never reached the webpage. Added dynamic `resolveChromeWebView`, deferred post-mount z-order repair, automatic `firstResponder` synchronization on overlay open/close and keyboard menu shortcuts, and clean first-click / first-scroll / focus-loss dismissal of transient hover overlays.
- **Search shortcut switched to `Cmd+K`:** Replaced `Cmd+L` with `Cmd+K` (`Search / Open Location...`) across the native macOS menu, JS shortcuts, and Start Page `⌘K` search badge; also stopped binding browser-only shortcuts (`Cmd+K`, `Cmd+T`, `Cmd+\`) in standalone Web Apps so web apps keep their own `Cmd+K` command palettes.

## 0.2.6 — 2026-12-26

### Scrolling, Link Clicking, Security & Performance Overhaul
- **Smooth Native Discrete Mouse-Wheel Scrolling (App-Wide & X.com):** Added a `CKWebView` subclass with 120Hz time-based smooth discrete mouse-wheel interpolation (window-local cursor hit-testing for inner scroll containers, low-speed macOS HID acceleration floor, instant direction-reversal reset, and untouched trackpad/zoom pass-through), restored WebKit's opaque `drawsBackground = YES` fast-scroll compositing path on navigation commit, and added instant scroll-to-dismiss for hover overlays.
- **Zero-Jank X.com & SPA Scrolling:** Made Clackium's Ad & Tracker Shield `MutationObserver` strictly incremental with `WeakSet` overlay caching, overflow recovery, scroll-pause deferral, and virtualizer-safe X.com promoted tweet/trend hiding (never `display:none` on positioned `cellInnerDiv` wrappers); switched Smart Dark Mode to root-only attribute observation on native-dark sites and `attributeOldValue` color-only style diffs on themed sites (0 transition freezes on virtualized `transform` updates, 4ms sync budget, `WeakRef` pruning).
- **Complete Link Clicking Fixes:** Fixed `target="_blank"` and `window.open('', '_blank')` links by returning real tab `WKWebView`s sharing WebKit's `WKWebViewConfiguration` (preserving POST forms, `Referer`, and `window.opener`), tightened OAuth popup detection (no false matches on `"sso"` substrings or blank links), added `Cmd+Click` and middle-click (`buttonNumber == 4`) new-tab support, fixed URL-bar blur dropping tab/Favorite clicks, fixed top-edge click-vs-drag threshold, gated `CKShieldStripURL` to fresh `GET` navigations so Back/Forward and auth redirects never break, added gesture-gated `mailto:`/`tel:` scheme forwarding, added WebKit file-upload/JS-dialog/error/crash handlers, and routed Web App external links cleanly to Clackium.
- **Clean Browser Architecture (Separate from Bezel):** Moved Clackium's desktop app source from `bezel/` to `desktop/` and removed duplicate legacy `platform/macos/clackium_{gui.m,shield.h,darkmode.h}` files — Ad Shield and Smart Dark Mode live solely in Clackium's browser engine (never in the Bezel framework).
- **Security & Stability:** Derived Passkey and Autofill origins/hosts strictly from WebKit `WKFrameInfo.securityOrigin` (fail-closed, public-suffix `rpId` checks, nonce-gated click-to-fill, popup support), fixed KVO `@"loading"` key and blocked-ad counter, guarded Web Apps and private windows from overwriting browser bookmarks/history/settings, eliminated 4-second `bridge status` subprocess polling in favor of zero-subprocess `stat()` jar watching, cached `CKWebAppList()` by mtime, and debounced/offloaded JSON persistence off the main thread.
- **Visual Polish:** Fixed dock Shield badge containment and dark/light contrast, centered Start Page and Private Start Page grids with the search pill, flush-aligned the compact peek sidebar to `top: 0`, centered the dock download progress ring, and improved Downloads drawer filename legibility (7/7 mirror screenshots passed visual QA).

## 0.2.5 — 2026-12-26

### Fixed
- **X.com ad blocking:** Fixed C-string regex escaping (`\\.` and `\\b`) so promoted trends (`Promoted by ...`) and promoted tweets (`placementTracking` + `Ad`/`Promoted` badges) are cleanly hidden, with virtualized `cellInnerDiv` recycling recovery so real tweets are never hidden on scroll, plus blocked `ads-api.x.com`/`ads.x.com`/`analytics.x.com` endpoints.
- **Private Browsing (`Cmd+Shift+N`) & New Window (`Cmd+N`):** Opens ephemeral private windows backed by `WKWebsiteDataStore.nonPersistentDataStore` with zero history, cookie, or download persistence and a crisp Private indicator.
- **Apple-Minimalist Start Page & Configurable Homepage:** Clackium now opens instantaneously to a clean, minimalist Liquid Glass Start Page (live clock, interactive search/address pill, Web Apps & Favorites shelf, Shield status) instead of forcing Google; configure any custom startup URL in Settings → General.
- **Native macOS Left-Panel Downloads Manager & Download Engine fixes:** Fixed WebKit downloads for `Content-Disposition: attachment` responses and `target="_blank"` `<a download>` links, added live `NSProgress` KVO streaming and persistence (`downloads.json`), and built a native macOS-style Downloads manager directly inside the left sidebar (`Cmd+Shift+J` or bottom dock button with circular progress ring, auto-expanding live progress cards, Open, Show in Finder, Cancel, and Clear).
- **Clean stoplight hover:** Removed the extra darker top-left chip so stoplights reveal on the seamless regular top Liquid Glass window background, and fixed Web App CSS specificity so `#main` pushes down 44px in lockstep.
- **Time-to-first-paint hill-climb (Clackium.app & Standalone Web Apps):** Eliminated main-thread startup JSON parsing (`cookies.json`, `bookmarks.json`, `history.json`), shared one pre-compiled `WKContentRuleListStore` DFA across Clackium and all Web Apps, started initial page navigation eagerly on window attach in parallel with chrome UI loading, added domain-first cookie import with per-app mtime tracking, deferred initial bridge status polling, and added instant native-dark host detection so YouTube, X, GitHub, and other dark apps render with zero veil delay.
- **Chrome Bridge public key packaging:** Stored the Chrome MV3 extension public RSA SubjectPublicKeyInfo key in standard PEM format (`chrome-bridge/extension-public-key.pem`) and inject it into `manifest.json` at app bundle / staging time for deterministic extension IDs with clean secret-scanner audits.

## 0.2.4 — 2026-12-26

### Fixed
- **Sign in with Google Popup Crash:** Fixed an `NSInvalidArgumentException` crash in `createWebViewWithConfiguration:` when opening OAuth popups (e.g., LinkedIn "Continue with Google") caused by re-registering `clackiumPasskey`/`clackiumAutofill` on WebKit's shared `userContentController`. OAuth popups now open cleanly with `window.opener`, `postMessage`, cookies, and `window.close()` intact.
- **Multi-Profile Offline Chrome Cookie Import:** Offline Chrome cookie import now merges cookies across all Chrome profiles sorted oldest-to-newest so logins stored in any profile (`Default`, `Profile 1`, `Profile 2`, etc.) are pulled cleanly with the freshest session winning.

## 0.2.3 — 2026-12-26

### Added
- **New Speedometer `C` Icon:** Redesigned the macOS app icon with a Pareto Cybernetics high-voltage CRT red-phosphor speedometer `C` on a machined obsidian squircle — crisp from 16px/32px up to 1024px on both dark and light Docks.
- **X.com Promoted Tweet & Trend Blocking:** Added surgical X (`x.com` / `twitter.com`) promoted post (`Ad` / `Promoted`) and promoted trend (`Promoted by`) filtering to the native Ad & Tracker Shield without touching regular tweets.

## 0.2.2 — 2026-12-26

### Added
- **Native macOS Passkeys (WebAuthn / Touch ID / Security Keys):** Bridges `navigator.credentials.create`, `navigator.credentials.get`, and `PublicKeyCredential` in `WKWebView` with native Touch ID (`LAContext`) + macOS Keychain ECDSA P-256 (`ES256`) passkeys and `AuthenticationServices` USB/NFC security key support.
- **Zero-PIN Saved Password Autofill:** Imports saved logins directly from Chrome's active profile (`Login Data`, works offline with Chrome closed) or Apple Passwords CSV export into Clackium's macOS Keychain (`com.clackium.passwords`) with a native Liquid Glass autofill dropdown on login fields.
- **Window Position, Size & Monitor Persistence:** Saves and restores the exact window frame across monitors (for both `Clackium.app` and every Standalone Web App) on relaunch.

### Fixed
- **Sign in with Google & OAuth Popups:** `createWebViewWithConfiguration` now opens real child popup windows using WebKit's passed `WKWebViewConfiguration` (preserving `window.opener`, `postMessage`, cookies, and `webViewDidClose`) so Sign in with Google, Apple, and GitHub OAuth popups complete cleanly.
- **Offline Chrome Login Ownership:** Fixed `clackium bridge pull/sync` defaulting `--profile` to `"Default"` instead of auto-detecting the active Chrome profile; added in-process Chrome Cookies DB import when Google Chrome is closed so Clackium owns its logins locally without needing Chrome open.
- **Fullscreen Top Bar & Hover-Reveal Corner Stoplights:** Removed `NSToolbar` on macOS fullscreen entry so no empty dark bar occludes the top of pages; in Compact Mode and Standalone Web Apps, stoplights stay hidden at rest for 100% unobstructed full-bleed content and pop smoothly out of a top-left Liquid Glass corner panel on hover (pushing content down cleanly).
- **Top-of-Window Click-and-Drag & Native `Cmd+D`:** Added native top-edge click-and-drag window moving (`performWindowDragWithEvent`) + double-click zoom and registered native `Cmd+D` bookmark menu shortcut so it works even when the web page has focus.
- **Instant Startup:** Skips redundant 1,787-cookie re-imports on launch when `cookies.json` is unchanged (since `WKWebsiteDataStore.defaultDataStore` already persists them) and uses cached `WKContentRuleList` lookup (`<2ms`) so pages load immediately without prolonged gray screens.
- **Broad Real-Web Ad Shield & Smart Dark Mode Fixes:** Added Admiral anti-adblock blocking (TechCrunch), CMP/cookie consent blocking (OneTrust/Sourcepoint/Didomi/Quantcast/PMC on The Verge & CNN), full chainable `googletag` stub, empty ad-slot wrapper collapsing, StackOverflow Collectives icon fix, Stripe/Amazon/Apple dark-mode gradient & over-photo text contrast fixes, and tightened link contrast to >=4.5:1.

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
