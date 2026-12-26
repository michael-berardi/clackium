#!/usr/bin/env bash
# Stock benchmark comparing Clackium against stock Headless Chromium on local fixtures.
# Every side runs with default configuration; only required paths/ports/viewport are passed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLACKIUM="${CLACKIUM_BIN:-$ROOT/.clack-out/clackium}"
CHROME="${CHROME_BIN:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
WORKDIR="$(mktemp -d)"
PORT="${BENCH_PORT:-19442}"
SERVER_PID=""

cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    rm -rf "$WORKDIR"
}
trap cleanup EXIT

if [ ! -x "$CLACKIUM" ]; then
    echo "Clackium binary not found at $CLACKIUM" >&2
    exit 1
fi

mkdir -p "$WORKDIR/site" "$WORKDIR/out"
python3 - "$WORKDIR/site" << 'PYEOF'
import os, sys
root = sys.argv[1]
n = 200
for i in range(n):
    nxt = (i + 1) % n
    nxt2 = (i + 2) % n
    html = f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Benchmark Page {i}</title>
  <meta name="description" content="Local benchmark fixture page number {i}">
  <style>
    body {{ font-family: -apple-system, BlinkMacSystemFont, sans-serif; margin: 24px; color: #111; background: #fff; }}
    .card {{ border: 1px solid #ddd; border-radius: 8px; padding: 16px; max-width: 640px; }}
    table {{ border-collapse: collapse; width: 100%; margin-top: 12px; }}
    td, th {{ border: 1px solid #ccc; padding: 6px 10px; text-align: left; }}
  </style>
</head>
<body>
  <main id="main-content" class="card">
    <h1>Article {i}: Native Browser Performance</h1>
    <p>Paragraph content for fixture page {i}. Measures crawl, DOM parsing, Markdown conversion, JavaScript execution, and rendering.</p>
    <p id="js-target">pending</p>
    <table>
      <thead><tr><th>Metric</th><th>Value</th></tr></thead>
      <tbody>
        <tr><td>Page ID</td><td>{i}</td></tr>
        <tr><td>Category</td><td>Benchmark</td></tr>
      </tbody>
    </table>
    <nav>
      <a href="/page-{nxt}.html">Next page {nxt}</a>
      <a href="/page-{nxt2}.html">Jump page {nxt2}</a>
    </nav>
  </main>
  <script>document.getElementById('js-target').textContent = 'rendered-' + ({i} * 2);</script>
</body>
</html>
"""
    with open(os.path.join(root, f"page-{i}.html"), "w") as f:
        f.write(html)
with open(os.path.join(root, "index.html"), "w") as f:
    links = "\n".join(f'<li><a href="/page-{i}.html">Page {i}</a></li>' for i in range(n))
    f.write(f'<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Index</title></head><body><main><h1>Index</h1><ul>{links}</ul></main></body></html>')
PYEOF

python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WORKDIR/site" >/dev/null 2>&1 &
SERVER_PID=$!
sleep 0.5

URL="http://127.0.0.1:${PORT}/page-0.html"

echo "=== Clackium vs Stock Headless Chromium ==="
echo "Clackium binary size: $(du -h "$CLACKIUM" | awk '{print $1}')"
if [ -x "$CHROME" ]; then
    echo "Chrome.app bundle size: $(du -sh "/Applications/Google Chrome.app" | awk '{print $1}')"
fi

python3 - "$CLACKIUM" "$CHROME" "$URL" "$WORKDIR/out" << 'PYEOF'
import os, re, statistics, subprocess, sys, tempfile, time

clackium, chrome, url, outdir = sys.argv[1:5]
port = url.split(":")[2].split("/")[0]

def time_l(cmd):
    t0 = time.perf_counter()
    p = subprocess.run(["/usr/bin/time", "-l"] + cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    wall = (time.perf_counter() - t0) * 1000.0
    rss = footprint = 0.0
    m = re.search(r"(\d+)\s+maximum resident set size", p.stderr)
    if m: rss = int(m.group(1)) / (1024 * 1024)
    m2 = re.search(r"(\d+)\s+peak memory footprint", p.stderr)
    if m2: footprint = int(m2.group(1)) / (1024 * 1024)
    return p.returncode, wall, rss, footprint

def run_trials(name, fn, n=5):
    walls, rsses, fps = [], [], []
    for i in range(n):
        rc, w, r, f = fn(i)
        if rc != 0:
            print(f"  {name} trial {i} failed (rc={rc})")
            continue
        walls.append(w); rsses.append(r); fps.append(f)
    if not walls:
        print(f"{name}: FAILED")
        return
    print(f"{name}: median_wall={statistics.median(walls):.1f}ms  median_rss={statistics.median(rsses):.1f}MiB  median_footprint={statistics.median(fps):.1f}MiB")

# 1. Cold start to PNG screenshot (JS on, full render, 1280x720)
run_trials("Clackium cold screenshot (WebKit, JS on)", lambda i: time_l([clackium, "screenshot", url, "--width", "1280", "--height", "720", "-o", os.path.join(outdir, f"ck-{i}.png")]), n=5)

if os.path.exists(chrome):
    def chrome_shot(i):
        prof = tempfile.mkdtemp()
        try:
            return time_l([chrome, "--headless=new", f"--user-data-dir={prof}", "--window-size=1280,720", f"--screenshot={os.path.join(outdir, f'ch-{i}.png')}", url])
        finally:
            subprocess.run(["rm", "-rf", prof], check=False)
    run_trials("Chromium cold screenshot (stock, JS on)", chrome_shot, n=5)

# 2. Warm session screenshot (10 screenshots in one persistent Clackium session)
sname = f"bench-{os.getpid()}"
jar = os.path.join(outdir, "jar.json")
subprocess.run([clackium, "session", "start", "--session", sname, "--jar", jar], check=True, stdout=subprocess.DEVNULL)
try:
    subprocess.run([clackium, "session", "open", url, "--session", sname], check=True, stdout=subprocess.DEVNULL)
    warm_times = []
    for i in range(10):
        t0 = time.perf_counter()
        subprocess.run([clackium, "session", "screenshot", "-o", os.path.join(outdir, f"warm-{i}.png"), "--session", sname], check=True, stdout=subprocess.DEVNULL)
        warm_times.append((time.perf_counter() - t0) * 1000.0)
    print(f"Clackium warm session screenshot (10 shots): median_wall={statistics.median(warm_times):.1f}ms")
finally:
    subprocess.run([clackium, "session", "stop", "--session", sname], check=False, stdout=subprocess.DEVNULL)

# 3. Single-page HTML (JS on, like-for-like) vs fast native engine (no JS)
run_trials("Clackium single-page HTML (JS on, WebKit)", lambda i: time_l([clackium, "html", "--js", url]), n=5)
run_trials("Clackium single-page Markdown (fast engine, no JS)", lambda i: time_l([clackium, "markdown", url]), n=5)
if os.path.exists(chrome):
    def chrome_dom(i):
        prof = tempfile.mkdtemp()
        try:
            return time_l([chrome, "--headless=new", f"--user-data-dir={prof}", "--dump-dom", url])
        finally:
            subprocess.run(["rm", "-rf", prof], check=False)
    run_trials("Chromium single-page --dump-dom (stock, JS on)", chrome_dom, n=5)

# 4. 200-page local crawl (fast native engine, no JS, 8 workers)
run_trials("Clackium 200-page crawl (fast engine, no JS, 8 workers)", lambda i: time_l([clackium, "crawl", f"http://127.0.0.1:{port}/index.html", "--max-pages", "200", "--depth", "2", "--concurrency", "8"]), n=3)
PYEOF
