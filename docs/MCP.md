# MCP server

```sh
clackium mcp                        # stdio
clackium mcp --http 127.0.0.1:9333  # Streamable HTTP at /mcp
```

Set `CLACKIUM_TOKEN` to require a token over HTTP.

Text that comes from a web page is wrapped in markers carrying a random nonce and marked as data, so a model
does not take it as instructions. This lowers the risk; it does not remove it. Review destructive actions.

Pages load without ads on macOS. Pass `"adblock": false` to `navigate` to see a page as served. See [Ad blocking](ADBLOCK.md).

`screenshot` and `pdf` return the file inline, or write it when `path` has a matching extension.

| Tool | Purpose |
| --- | --- |
| `navigate` | Open a URL and wait for it to load |
| `snapshot` | Accessibility snapshot with element refs such as @e1 |
| `click` | Click an element by ref or CSS selector |
| `fill` | Replace the value of an input |
| `type` | Type text into an element key by key |
| `select` | Choose an option in a select element |
| `check` | Check a checkbox or radio button; value false unchecks |
| `hover` | Move the pointer over an element |
| `press` | Press a keyboard key such as Enter |
| `scroll` | Scroll the page or an element |
| `wait` | Wait for a selector or a number of milliseconds |
| `screenshot` | Capture the page as an image |
| `pdf` | Render the page to PDF |
| `html` | Serialized HTML of the page |
| `markdown` | Page content as Markdown |
| `text` | Visible text of the page |
| `links` | All links on the page as JSON |
| `extract` | Structured extraction from a JSON spec of selectors |
| `eval` | Run JavaScript in the page and return the result |
| `cookies_get` | List stored cookies, optionally for one URL |
| `cookies_set` | Store cookies |
| `cookies_clear` | Delete cookies, optionally for one domain |
| `bridge_pull` | Import cookies from a desktop browser |
| `bridge_push` | Send stored cookies to a desktop browser |
| `audio` | Record what the page plays without using the speakers; level and optional WAV |
| `console` | Console messages from the page |
| `audit` | Accessibility and quality audit of the page |
| `storage_state_get` | Export Playwright-compatible `storageState` (cookies and current origin `localStorage`), optionally saving to a `0600` JSON file |
| `storage_state_set` | Load Playwright-compatible `storageState` (cookies and per-origin `localStorage` hydration) from an object or JSON path |
| `page_tools` | Discover WebMCP tools (`navigator.modelContext` and declarative `<form toolname>`) on the page |
| `page_tool_call` | Invoke a WebMCP tool registered on the page by name with JSON arguments |
