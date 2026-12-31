# Chrome DevTools Protocol and WebDriver

```sh
clackium serve --cdp --port 9222
```

Discovery: `/json/version`, `/json/list`, `/json`, `/json/new` (PUT), `/json/close/<id>`, `/json/protocol`.
Each `/json/list` entry includes `devtoolsFrontendUrl` and CDP WebSocket upgrades allow the `devtools://devtools` origin so `chrome://inspect` works out of the box.

Domains: Browser, Target, Page, Runtime, DOM, DOMStorage, Network, Storage, Emulation, Input, Accessibility, Log, WebMCP.

This is a compatible subset, not the whole protocol. Unsupported methods return error `-32601`.

- Pages load as served, ads included. The ad shield is off for CDP and WebDriver.
- Non-default browser contexts (`Target.createBrowserContext`) use isolated in-memory cookie jars shared across targets in that context (routed via `browserContextId` without modifying the disk jar).
- `Page.setDocumentContent`, `Page.getResourceTree`, `Page.captureScreenshot` (including document-coordinate `clip` with `scale` on macOS), `Page.printToPDF` (`landscape`, plus `paperWidth`/`paperHeight` layout width on macOS without cropping full height), and `Page.startScreencast` / `stopScreencast` / `screencastFrameAck` are supported. Unsupported clip/paper options return explicit errors on Linux/Windows.
- `DOM.describeNode`, `DOM.resolveNode`, `DOM.requestNode`, `DOM.getAttributes`, `DOM.getBoxModel`, `DOM.getContentQuads`, `DOM.getNodeForLocation`, `DOM.focus`, and `DOM.scrollIntoViewIfNeeded` are supported.
- `DOMStorage.*` (`getDOMStorageItems`, `setDOMStorageItem`, `removeDOMStorageItem`, `clear`) and Playwright-compatible `Storage.getStorageState` / `Storage.setStorageState` are supported.
- `Emulation.setEmulatedMedia` applies native macOS `WKWebView.mediaType` (`screen`/`print`) and `NSAppearance` (`prefers-color-scheme`) alongside compound-query `matchMedia` overrides for `prefers-reduced-motion`, `forced-colors`, and `prefers-contrast` (preserving existing media when updating features alone).
- `WebMCP.enable`, `WebMCP.disable`, `WebMCP.listTools`, and `WebMCP.invokeTool` expose page-registered `navigator.modelContext` tools and declarative `<form toolname="...">` forms.
- Input events are dispatched from page script, so they are not trusted user gestures.
- Network events, request interception, downloads, frames and workers are not reported.
- Extra headers apply to page navigations.
- Client libraries that rely on unsupported features will fail on those calls.

## WebDriver

```sh
clackium serve --webdriver --port 4444
```

Point a W3C WebDriver client at `http://127.0.0.1:4444`. Sessions, navigation, elements, scripts,
screenshots, printing, cookies, window size and timeouts are supported. Frames, alerts, extra windows and
the Actions endpoint are not. Up to 8 sessions.
