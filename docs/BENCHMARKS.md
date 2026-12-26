# Benchmarks

Measured on Apple silicon (macOS arm64) on December 26, 2026 via `bench/run_bench.sh` against stock Google Chrome (`--headless=new`, default settings, local HTTP fixtures, median of 5 runs).

| Workload | Clackium 0.2.0 | Stock Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 2.0 MB (1.3 MB headless, 699 KB Bezel UI) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 288 ms (59.3 MiB footprint) | 565 ms (64.3 MiB footprint) |
| Single-page HTML (JS on) | 559 ms (30.6 MiB footprint) | 962 ms (59.4 MiB footprint) |
| Warm session screenshot (10 shots) | 117 ms | — |
| Single-page Markdown (fast engine, no JS) | 39 ms (13.7 MiB footprint) | — |
| 200-page concurrent crawl (8 workers, no JS) | 221 ms (24.7 MiB footprint) | — |

## Method

- Both Clackium and stock Google Chrome run against the same local static + JS fixture server spawned by `bench/run_bench.sh`.
- Stock Chrome uses its default configuration changed only for `--headless=new` and the local fixture URL / output path.
- Clackium renders via macOS system WebKit for JS workloads and its pure-Clack HTML5/CSS4 engine for no-JS extraction and crawling.
