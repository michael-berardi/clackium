# Clackium

A fast native web browser written in Clack — shipping as both a minimalist macOS desktop browser and a lean headless engine for QA testing, scraping, and AI agents.

Teams running automated QA checks, site crawls, or agentic web tasks usually pay hundreds of megabytes of RAM and disk for headless Chromium, while still fighting to reuse logins from their everyday browser. Clackium replaces both: a 1.2 MB headless binary with a pure-Clack HTML5/CSS4 extraction engine plus offscreen native WebKit rendering, and a 1.4 MB Liquid Glass macOS desktop browser with a vertical sidebar, inset rounded canvas, built-in native WebKit ad & tracker shield, smart contextual automatic dark mode, built-in headless QA runner, and one-step bi-directional Chrome cookie bridge.

| Workload (local fixtures, stock Chrome) | Clackium 0.1.3 | Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 1.7 MB (1.2 MB headless) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 296 ms | 591 ms |
| Single-page HTML (JS on) | 230 ms | 373 ms |
| Warm session screenshot / Fast Markdown | 104 ms / 14 ms | — |

## Install

Prebuilt macOS Apple silicon downloads are Developer ID signed, notarized, and verified by checksum; on Linux and Intel Macs, build from source below.

```sh
# Headless CLI (~1.1 MB download)
curl -fsSL https://raw.githubusercontent.com/michael-berardi/clackium/main/install.sh | sh

# Desktop browser Clackium.app on macOS (~1.4 MB download, also links CLI)
curl -fsSL https://raw.githubusercontent.com/michael-berardi/clackium/main/install.sh | sh -s -- --app
```

Build from source with Clack 0.10.0+:

```sh
git clone https://github.com/michael-berardi/clackium.git
cd clackium
clack build --release .
```

## First use

Open the desktop browser, take a headless screenshot, run a WCAG accessibility audit, or extract clean Markdown:

```sh
clackium app https://example.com
clackium screenshot https://example.com --mobile -o mobile.png
clackium audit https://example.com
clackium markdown https://example.com
```

Run a persistent warm session, expose CDP/WebDriver for Playwright and Selenium, or start the MCP server:

```sh
clackium serve --cdp --webdriver --port 9222
clackium mcp
```

Bridge logins and cookies with your active Chrome browser:

```sh
clackium bridge install-host
clackium bridge sync
```

More details: [Architecture](docs/ARCHITECTURE.md), [Benchmarks](docs/BENCHMARKS.md), [Chrome Bridge](docs/CHROME_BRIDGE.md), [CDP and WebDriver](docs/CDP.md), [MCP Tools](docs/MCP.md), and [Updates](docs/updates.md).

## Privacy

Clackium collects zero telemetry and requires no account.
Cookies, bookmarks, and history stay on your computer under mode 0600, and the Chrome bridge moves cookies locally only when you enable or run it.
Update checks make at most one anonymous daily request to the GitHub latest-release record, with no identifiers, version, or machine info; disable them via `CLACKIUM_NO_UPDATE_CHECK=1` or Settings -> Updates.
Full details are in [PRIVACY.md](PRIVACY.md).

## License

Apache-2.0. See [LICENSE](LICENSE).
