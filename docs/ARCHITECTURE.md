# Architecture

One binary. A native web engine does the rendering; Clack modules do everything else.

| Layer | Modules |
| --- | --- |
| Engine | `render`, `platform/` (WebKit on macOS, WebKitGTK on Linux) |
| Documents | `html`, `dom`, `css`, `extract` |
| Network | `http_client`, `cookies`, `ws` |
| Tools | `mcp` (`Browser` and `call_tool`, shared by MCP, HTTP API and sessions) |
| Protocols | `cdp`, `webdriver`, `server` |
| Desktop | `gui` |
| Upkeep | `update` |

## Threads

The engine may only be driven from the main thread. `server` reads sockets on worker threads and sends each
request to the main thread over a channel, so render calls run one at a time and share no locks. A slow page
therefore delays other requests to the same server. Run several servers on different ports for parallel work.

## Server access

- Listens on `127.0.0.1` by default. Another address requires a token.
- Without a token, the `Host` header must be a loopback name, which blocks DNS rebinding.
- Requests carrying a non-local `Origin` are refused.
- A token is sent as `Authorization: Bearer <token>` or `?token=<token>`.
- Network and MCP surfaces navigate only to `http`, `https`, `about` and `data` URLs.

## HTTP API

`GET /health`, `GET /metrics`, `GET /v1/tools`, and `POST /v1/<tool>` with the tool arguments as JSON.

## Sessions

`clackium session` talks to a background process over a Unix socket (mode 0600, folder 0700), one JSON line
each way. The process exits after 30 idle minutes.

## Offscreen animation timing (macOS)

WebKit pauses the document timeline in hidden or occluded windows. The headless view's deferred host
reports a visible, unoccluded viewport without ordering a window onscreen or accepting focus. The CLI
session daemon runs the main run loop between commands so WebKit can deliver frames during idle waits.
Captures sample the live page, not a forced end state. Use `--wait-ms` or a `wait` action to capture a
later frame. WebKit still evaluates `prefers-reduced-motion` against the system setting.
