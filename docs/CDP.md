# Chrome DevTools Protocol and WebDriver

```sh
clackium serve --cdp --port 9222
```

Discovery: `/json/version`, `/json/list`, `/json`, `/json/new` (PUT), `/json/close/<id>`, `/json/protocol`.

Domains: Browser, Target, Page, Runtime, DOM, Network, Storage, Emulation, Input, Accessibility, Log.

This is a compatible subset, not the whole protocol. Unsupported methods return error `-32601`.

- Pages load as served, ads included. The ad shield is off for CDP and WebDriver.
- Input events are dispatched from page script, so they are not trusted user gestures.
- Network events, request interception, downloads, frames and workers are not reported.
- Browser contexts are accepted but share one cookie jar.
- Extra headers apply to page navigations.
- Client libraries that rely on unsupported features will fail on those calls.

## WebDriver

```sh
clackium serve --webdriver --port 4444
```

Point a W3C WebDriver client at `http://127.0.0.1:4444`. Sessions, navigation, elements, scripts,
screenshots, printing, cookies, window size and timeouts are supported. Frames, alerts, extra windows and
the Actions endpoint are not. Up to 8 sessions.
