# Privacy

Clackium has no telemetry, accounts, or analytics. Cookies, history, and bookmarks stay on your computer.

Network traffic consists of the pages you or your tools open, address-bar web searches you submit, optional k-anonymity SponsorBlock lookups on YouTube, optional daily declarative YouTube rule syncs, and the optional daily update check.

- **Address-bar search (`Clackium.app`):** typing a non-URL search query into the desktop omnibar navigates to DuckDuckGo (`duckduckgo.com/?q=...`). Typing a URL goes directly to that address.
- **Desktop browsing data (`Clackium.app`):** uses WebKit's persistent website data store (`WKWebsiteDataStore.defaultDataStore` on macOS, WebKitGTK data manager on Linux) for normal cookies, cache, and site storage; headless commands use isolated non-persistent WebKit stores.
- **Update check:** at most once per 24 hours, one anonymous GET to the public GitHub latest-release record with User-Agent `clackium-update-check`. No user ID, current version, usage, or machine info is sent. In the CLI it is automatically off without a TTY, in `CI`, and in headless/server/MCP modes. In `Clackium.app` it runs in the background once per day and can be turned off in **Settings -> Updates** or via `CLACKIUM_NO_UPDATE_CHECK=1`. See [docs/updates.md](docs/updates.md).
- **Chrome bridge:** cookies move strictly locally between your Chrome profile and Clackium over a user-only Unix socket (mode `0600` with a random token and peer-UID verification) or a loopback-only CDP port (`127.0.0.1` / `localhost` / `[::1]`), and only when you invoke or enable it.
- **Agents and automation clients:** any local client you connect to `serve`, `session`, or `mcp` can read the pages and cookies it requests.

Headless pages never read or write the login Keychain. The Chrome bridge is the one exception: it asks for Chrome's cookie key when you run it.

- **SponsorBlock on YouTube (`Clackium.app`, macOS & Windows):** when you open a YouTube video with SponsorBlock enabled, Clackium computes the SHA-256 hash of the video ID locally in Clack and sends only the first 4 hex characters to `sponsor.ajay.app/api/skipSegments/<prefix>` (strict k-anonymity). The full video ID, cookies, referrer, and account data never leave your machine. Results are cached locally (bounded to 256 files) and SponsorBlock can be disabled anytime in the Shield popover.
- **YouTube ad-rule freshness (`Clackium.app`):** at most once per 24 hours in interactive desktop mode (never in headless or mirror runs), Clackium anonymously downloads declarative YouTube ad keys and renderer names from uBlock Origin's public `uAssets` lists (`quick-fixes.txt` and `filters.txt`). No remote code is executed — only strictly allowlisted JSON key names and custom-element tags are parsed and cached locally.

Local files: compiled ad-block rules under `~/Library/Caches/dev.clackium.browser/` (macOS), cookie jar, bookmarks, and history under `~/.local/share/clackium/` (mode `0600`), update preferences under `~/.config/clackium/`, and bounded update cache/logs under the platform cache directory.
