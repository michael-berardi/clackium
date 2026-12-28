# Benchmarks

Measured on Apple silicon (macOS arm64) on December 28, 2026 via `bench/run_bench.sh` against stock Google Chrome (`--headless=new`, default settings, local HTTP fixtures, three rounds of 5 runs, middle round shown). The ad shield was on, as it is by default. Other work was running on the machine, which slows both sides.

| Workload | Clackium 0.6.0 | Stock Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 3.3 MB (1.8 MB headless, 1.5 MB Bezel UI) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 330 ms (30.1 MiB footprint) | 633 ms (64.7 MiB footprint) |
| Single-page HTML (JS on) | 327 ms (28.9 MiB footprint) | 394 ms (59.1 MiB footprint) |
| Warm session screenshot (10 shots) | 178 ms | — |
| Single-page Markdown (fast engine, no JS) | 22 ms (7.7 MiB footprint) | — |
| 200-page concurrent crawl (8 workers, no JS) | 63 ms (11.9 MiB footprint) | — |

### macOS Metal Compute & Smart Dark Mode Microbenchmarks

- **4K → 1080p high-DPI image downscale (15 frames, Apple M5 Max):** Custom Metal compute kernel (`ck_downscale_box_rgba8`) reduces CPU time by **37–41%** (`17.0 ms` CPU vs. `27.3–28.6 ms` CPU for Core Graphics) while automatically bypassing Metal below 1 MP so small icons stay on ImageIO/CPU.
- **Smart Dark Mode 5,000-node DOM pass:** Bounded `TreeWalker` + unified 4 ms steady-state frame scheduler themes 5,000 elements in **171–200 ms** (down from 251 ms in v0.4.0) with zero forced `offsetTop` layout thrashing.
- **Ad Shield on YouTube:** **0** `setInterval` polling timers (down from 100 ticks/min in v0.4.0), driven strictly by `#movie_player` and grid `MutationObserver`s.

## Ad blocking

Before-and-after results and a comparison with uBlock Origin, Brave, AdGuard and Ghostery are in [Ad blocking](ADBLOCK.md).

## Method

- Both Clackium and stock Google Chrome run against the same local static + JS fixture server spawned by `bench/run_bench.sh`.
- Stock Chrome uses its default configuration changed only for `--headless=new` and the local fixture URL / output path.
- Clackium renders via macOS system WebKit (or Windows WebView2) for JS workloads and its pure-Clack HTML5/CSS4 engine with persistent per-thread HTTP/2 connections and shared DNS/TLS session caching for no-JS extraction and crawling.
