# Benchmarks

Measured on Apple silicon (macOS arm64) on January 1, 2027 via `bench/run_bench.sh` against stock Google Chrome (`--headless=new`, default settings, local HTTP fixtures, 5 runs). The ad shield was on, as it is by default. Heavy background builds were running on the machine, which slows wall times on both sides.

| Workload | Clackium 0.8.1 | Stock Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 3.8 MB (2.1 MB headless, 1.8 MB Bezel UI) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 434 ms (44.1 MiB footprint) | 477 ms (64.1 MiB footprint) |
| Single-page HTML (JS on) | 409 ms (44.0 MiB footprint) | 392 ms (58.4 MiB footprint) |
| Warm session screenshot (10 shots) | 34 ms | — |
| Single-page Markdown (fast engine, no JS) | 49 ms (25.2 MiB footprint) | — |
| 200-page concurrent crawl (8 workers, no JS) | 109 ms (41.1 MiB footprint) | — |

*Note: Built on Clack 0.10.13 + Bezel 0.7.13; footprint matches v0.8.0 (`44.1 MiB` WebKit screenshot vs `64.1 MiB` Chrome) and warm session screenshots improved to `34 ms` (from `178 ms` in v0.6.0).* <!-- audit: older clack -->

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
