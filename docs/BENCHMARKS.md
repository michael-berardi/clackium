# Benchmarks

Measured on Apple silicon (macOS arm64) on December 26, 2026 via `bench/run_bench.sh` against stock Google Chrome (`--headless=new`, default settings, local HTTP fixtures, median of 5 runs).

| Workload | Clackium 0.3.0 | Stock Headless Chrome |
| --- | ---: | ---: |
| Size on disk | 2.4 MB (1.4 MB headless, 1.0 MB Bezel UI) | 1.5 GB |
| Cold 1280×720 PNG screenshot (JS on) | 275 ms (30.0 MiB footprint) | 624 ms (64.3 MiB footprint) |
| Single-page HTML (JS on) | 326 ms (28.7 MiB footprint) | 529 ms (59.0 MiB footprint) |
| Warm session screenshot (10 shots) | 105 ms | — |
| Single-page Markdown (fast engine, no JS) | 22 ms (12.8 MiB footprint) | — |
| 200-page concurrent crawl (8 workers, no JS) | 86 ms (21.1 MiB footprint) | — |

## Method

- Both Clackium and stock Google Chrome run against the same local static + JS fixture server spawned by `bench/run_bench.sh`.
- Stock Chrome uses its default configuration changed only for `--headless=new` and the local fixture URL / output path.
- Clackium renders via macOS system WebKit for JS workloads and its pure-Clack HTML5/CSS4 engine for no-JS extraction and crawling.
