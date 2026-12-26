# Clackium

A fast native web browser written in Clack and [Bezel](https://github.com/michael-berardi/bezel) — shipping as both a minimalist macOS Liquid Glass desktop browser with standalone Web Apps and a lean headless engine for QA testing, scraping, and AI agents.

Teams running automated QA checks, site crawls, or agentic web tasks usually pay hundreds of megabytes of RAM and disk for headless Chromium, while still fighting to reuse logins from their everyday browser. Clackium replaces both: a 1.3 MB headless binary with a pure-Clack HTML5/CSS4 extraction engine plus offscreen native WebKit rendering, and a 699 KB Bezel-powered Liquid Glass macOS desktop browser with vertical tabs, one-click standalone Web Apps (zero Chromium), a native WebKit ad and tracker shield, smart contextual automatic dark mode, built-in headless QA runner, and bi-directional Chrome cookie bridge.

| Workload (local fixtures, stock Chrome) | Clackium 0.2.0 | Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 2.0 MB (1.3 MB headless, 699 KB Bezel UI) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 288 ms | 565 ms |
| Single-page HTML (JS on) | 559 ms | 962 ms |
| Warm session screenshot / Fast Markdown | 117 ms / 39 ms | — |

## Install

Prebuilt macOS Apple silicon downloads are Developer ID signed, notarized, and verified by checksum; on Linux and Intel Macs, build from source below.

```sh
# Headless CLI (~1.2 MB download)
curl -fsSL https://raw.githubusercontent.com/michael-berardi/clackium/main/install.sh | sh

# Desktop browser Clackium.app on macOS (~1.6 MB download, also links CLI)
curl -fsSL https://raw.githubusercontent.com/michael-berardi/clackium/main/install.sh | sh -s -- --app
```

Build from source with Clack 0.10.0+ and Bezel 0.7.1+:

```sh
git clone https://github.com/michael-berardi/clackium.git
cd clackium
clack build --release .
bezel build --release -o .clack-out/clackium-desktop bezel
```

## First use

Open the desktop browser, install any site as a standalone macOS Web App, take a headless screenshot, or run a WCAG audit:

```sh
clackium app https://example.com
clackium webapp install https://www.youtube.com/ --name YouTube --dock
clackium screenshot https://example.com --mobile -o mobile.png
clackium audit https://example.com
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
Cookies, bookmarks, history, and installed web app configs stay on your computer under mode 0600, and the Chrome bridge moves cookies locally only when you enable or run it.
Update checks make at most one anonymous daily request to the GitHub latest-release record, with no identifiers, version, or machine info; disable them via `CLACKIUM_NO_UPDATE_CHECK=1` or Settings -> Updates.
Full details are in [PRIVACY.md](PRIVACY.md).

## License

Apache-2.0. See [LICENSE](LICENSE).
