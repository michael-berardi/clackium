# Benchmarks

Measured on Apple silicon (macOS arm64) on December 28, 2026 via `bench/run_bench.sh` against stock Google Chrome (`--headless=new`, default settings, local HTTP fixtures, median of 5 runs).

| Workload | Clackium 0.5.0 | Stock Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 2.6 MB (1.4 MB headless, 1.2 MB Bezel UI) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 324 ms (30.1 MiB footprint) | 620 ms (64.3 MiB footprint) |
| Single-page HTML (JS on) | 283 ms (28.7 MiB footprint) | 546 ms (59.9 MiB footprint) |
| Warm session screenshot (10 shots) | 65 ms | — |
| Single-page Markdown (fast engine, no JS) | 25 ms (13.5 MiB footprint) | — |
| 200-page concurrent crawl (8 workers, no JS) | 88 ms (21.3 MiB footprint) | — |

### macOS Metal Compute & Smart Dark Mode Microbenchmarks

- **4K → 1080p high-DPI image downscale (15 frames, Apple M5 Max):** Custom Metal compute kernel (`ck_downscale_box_rgba8`) reduces CPU time by **37–41%** (`17.0 ms` CPU vs. `27.3–28.6 ms` CPU for Core Graphics) while automatically bypassing Metal below 1 MP so small icons stay on ImageIO/CPU.
- **Smart Dark Mode 5,000-node DOM pass:** Bounded `TreeWalker` + unified 4 ms steady-state frame scheduler themes 5,000 elements in **171–200 ms** (down from 251 ms in v0.4.0) with zero forced `offsetTop` layout thrashing.
- **Ad Shield on YouTube:** **0** `setInterval` polling timers (down from 100 ticks/min in v0.4.0), driven strictly by `#movie_player` and grid `MutationObserver`s.

## Method

- Both Clackium and stock Google Chrome run against the same local static + JS fixture server spawned by `bench/run_bench.sh`.
- Stock Chrome uses its default configuration changed only for `--headless=new` and the local fixture URL / output path.
- Clackium renders via macOS system WebKit (or Windows WebView2) for JS workloads and its pure-Clack HTML5/CSS4 engine with persistent per-thread HTTP/2 connections and shared DNS/TLS session caching for no-JS extraction and crawling.
