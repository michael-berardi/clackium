# Benchmarks

Measured on Apple silicon (macOS arm64) on December 27, 2026 via `bench/run_bench.sh` against stock Google Chrome (`--headless=new`, default settings, local HTTP fixtures, median of 5 runs).

| Workload | Clackium 0.4.0 | Stock Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 2.4 MB (1.4 MB headless, 1.0 MB Bezel UI) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 461 ms (29.7 MiB footprint) | 1,184 ms (67.2 MiB footprint) |
| Single-page HTML (JS on) | 381 ms (28.6 MiB footprint) | 701 ms (59.0 MiB footprint) |
| Warm session screenshot (10 shots) | 103 ms | — |
| Single-page Markdown (fast engine, no JS) | 29 ms (13.1 MiB footprint) | — |
| 200-page concurrent crawl (8 workers, no JS) | 124 ms (21.0 MiB footprint) | — |

## Method

- Both Clackium and stock Google Chrome run against the same local static + JS fixture server spawned by `bench/run_bench.sh`.
- Stock Chrome uses its default configuration changed only for `--headless=new` and the local fixture URL / output path.
- Clackium renders via macOS system WebKit for JS workloads and its pure-Clack HTML5/CSS4 engine with persistent per-thread HTTP/2 connections and shared DNS/TLS session caching for no-JS extraction and crawling.
