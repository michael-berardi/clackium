# Clackium

A minimalist native macOS browser and headless agent engine — together in 3.7 MB.

**405× smaller than Chrome** (3.7 MB vs. 1.5 GB). **37 ms warm screenshots** and **317 ms cold screenshots** (vs. 372 ms) using **31% less RAM** (44.1 MiB vs. 64.1 MiB), with ads and trackers already gone. **~2,400 pages/sec** pure-Clack crawling. Native macOS and Windows desktop apps with zero Chromium.

[Website](https://paretocybernetics.com/projects/clackium/) · [Benchmarks](docs/BENCHMARKS.md) · [Architecture](docs/ARCHITECTURE.md) · [Chrome Bridge](docs/CHROME_BRIDGE.md) · [CDP & WebDriver](docs/CDP.md) · [MCP Tools](docs/MCP.md) · [Releases](https://github.com/michael-berardi/clackium/releases)

Automated QA, site crawls, and AI agents normally burn 1.5 GB of disk and hundreds of megabytes of RAM on headless Chrome — and still cannot access your signed-in sessions. Clackium replaces both with a **1.7 MB Liquid Glass desktop browser** powered by [Bezel](https://github.com/michael-berardi/bezel) and a **2.0 MB headless binary** written in [Clack](https://github.com/michael-berardi/clack), combining offscreen native WebKit rendering with a pure-Clack HTML5/CSS4 extraction engine.

## Benchmarks: Clackium vs. Stock Headless Chrome

Measured on Apple silicon (December 31, 2026) via `bench/run_bench.sh` against stock Google Chrome (`--headless=new`, local fixtures, median of three rounds of 5 runs):

| Workload | Clackium 0.8.0 | Headless Chrome | Advantage |
|---|---:|---:|---:|
| Size on disk | **3.7 MB** (2.0 MB CLI + 1.7 MB UI) | 1.5 GB | **405× smaller** |
| Cold 1280×720 PNG (JS on) | **317 ms** (44.1 MiB) | 372 ms (64.1 MiB) | **1.2× faster, 31% less RAM** |
| Single-page HTML (JS on) | **301 ms** (43.4 MiB) | 325 ms (58.2 MiB) | **1.1× faster, 25% less RAM** |
| Warm session screenshot | **37 ms** | — | Persistent offscreen session |
| Fast Markdown (no JS) | **37 ms** (24.6 MiB) | — | Pure-Clack HTML5/CSS4 |
| 200-page crawl (8 workers) | **83 ms** (38.0 MiB) | — | ~2,400 pages/sec |

[Full benchmarks and reproduction script](docs/BENCHMARKS.md)

## Why Clackium

- **One-click standalone macOS Web Apps:** Turn any site into a native Dock app with Liquid Glass chrome and zero Chromium footprint.
- **Ads gone, YouTube clean, and sponsors skipped:** Built-in ad and tracker blocking with uBlock-parity YouTube ad pruning (auto-synced daily from uAssets), native Clack SponsorBlock (k-anonymity SHA-256 prefix skip/mute/highlights across macOS and Windows), and page cleanup on screenshots, Markdown, MCP, and desktop tabs. [How it works and compares](docs/ADBLOCK.md)
- **Smart dark mode:** Applies contextual automatic dark mode without extensions.
- **Silent sound testing:** Headless pages never reach your speakers, yet `clackium session audio --seconds 3 -o out.wav` records what a game or app plays through Web Audio and reports its level.
- **Zero-window headless QA and WCAG audits:** Capture mobile (`375px`) and desktop (`1920px`) full-page screenshots and run accessibility audits completely offscreen — zero windows ever pop onto your display.
- **Bi-directional Chrome login bridge:** Reuse signed-in sessions from Chrome on demand for authenticated QA and agent workflows. [Chrome Bridge guide](docs/CHROME_BRIDGE.md)
- **Drop-in Playwright, Puppeteer, WebDriver, MCP, and WebMCP support:** Expose isolated-context CDP (`DOM`, `DOMStorage`, `Emulation`, `Screencast`, `WebMCP`; screenshot `clip` and custom PDF paper sizes on macOS) and WebDriver with `clackium serve`, save/load Playwright `storageState` (cookies + `localStorage`), discover page `navigator.modelContext` tools via `clackium tools`, or attach directly to coding agents via `clackium mcp` — with Private Network Access redirect/navigation protection enabled by default.

## Install

Prebuilt macOS Apple silicon binaries are Developer ID signed, notarized, and SHA-256 verified, alongside prebuilt Windows x86_64 CLI and Desktop archives on GitHub Releases. On Linux and Intel Macs, build from source below.

```sh
# Headless CLI (~1.6 MB download)
curl -fsSL https://raw.githubusercontent.com/michael-berardi/clackium/main/install.sh | sh

# Desktop browser Clackium.app on macOS (~2.0 MB download, also links CLI)
curl -fsSL https://raw.githubusercontent.com/michael-berardi/clackium/main/install.sh | sh -s -- --app
```

Build from source (requires Clack 0.10.12+ and Bezel 0.7.13+):

```sh
git clone https://github.com/michael-berardi/clackium.git
cd clackium
clack build --release .
bezel build --release -o .clack-out/clackium-desktop desktop
```

## First use

Open the desktop browser, install a standalone macOS Web App, capture an offscreen mobile screenshot, or run a WCAG 2.1 AA audit:

```sh
clackium app https://example.com
clackium webapp install https://www.youtube.com/ --name YouTube --dock
clackium screenshot https://example.com --mobile -o mobile.png
clackium audit https://example.com
```

Expose CDP/WebDriver or launch the MCP server:

```sh
clackium serve --cdp --webdriver --port 9222
clackium mcp
```

Sync authenticated sessions from Chrome:

```sh
clackium bridge install-host
clackium bridge sync
```

## Compatibility and limitations

- The Liquid Glass desktop app and offscreen WebKit renderer target macOS; Linux supports source builds of the fast pure-Clack extraction and crawl engine.
- Read [Updates](docs/updates.md) for signature verification and update controls.

## Privacy

- Clackium collects zero telemetry and requires no account.
- Cookies, bookmarks, history, and Web App configs stay local under mode `0600`; the Chrome bridge transfers cookies locally only when you invoke it.
- Update checks make at most one anonymous daily request to GitHub Releases with zero identifiers; disable via `CLACKIUM_NO_UPDATE_CHECK=1` or Settings -> Updates.
- Full details are in [PRIVACY.md](PRIVACY.md).

## License

[Apache 2.0](LICENSE). Built at [Pareto Cybernetics](https://paretocybernetics.com/projects/clackium/).
