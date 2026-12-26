#!/usr/bin/env bash
# Build Clackium in release mode and assemble an ad-hoc signed Clackium.app.
# Usage: bundle_macos_app.sh [OUTPUT_DIR]   (default: dist)
# Contents/MacOS/clackium opens the browser without arguments and is the full CLI with them.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/dist}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
cd "$root"
[ "$(uname -s)" = Darwin ] || { echo "bundle_macos_app: macOS only" >&2; exit 1; }
for tool in clack bezel python3 sips iconutil codesign plutil; do
  command -v "$tool" >/dev/null || { echo "bundle_macos_app: missing tool: $tool" >&2; exit 1; }
done

version="$(sed -n 's/^version = "\(.*\)"/\1/p' clack.toml | head -1)"
[ -n "$version" ] || { echo "bundle_macos_app: no version in clack.toml" >&2; exit 1; }

repository="$(sed -n 's/^repository = "\(.*\)"/\1/p' clack.toml | head -1)"

clack build --release .
bin="$root/.clack-out/clackium"
[ -x "$bin" ] || { echo "bundle_macos_app: build produced no $bin" >&2; exit 1; }

desktop_bin="$root/.clack-out/clackium-desktop"
bezel build --release -o "$desktop_bin" "$root/bezel"
[ -x "$desktop_bin" ] || { echo "bundle_macos_app: bezel build produced no $desktop_bin" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Icon: a luminous "C" ring around a faceted prism on an obsidian-indigo squircle, drawn from signed distances.
python3 -I - "$work/icon.png" <<'PY'
import math, struct, sys, zlib

N = 1024

def clamp(v):
    return max(0.0, min(1.0, v))

def over(base, color, a):
    return tuple(base[i] * (1 - a) + color[i] * a for i in range(3))

def add(base, color, a):
    return tuple(min(255.0, base[i] + color[i] * a) for i in range(3))

def ramp(stops, t):
    t = clamp(t) * (len(stops) - 1)
    i = min(int(t), len(stops) - 2)
    return over(stops[i], stops[i + 1], t - i)

# Superellipse body on the 824 px macOS icon grid; the gradient length turns the field into a distance.
def squircle(px, py):
    x, y = abs(px - 512) / 412, abs(py - 512) / 412
    f = x ** 5 + y ** 5
    if f < 0.05:
        return -400.0
    r = f ** 0.2
    g = math.hypot(x ** 4, y ** 4) / r ** 4
    return (r - 1) * 412 / max(g, 0.2)

def triangle(px, py, pts):
    d = -1e9
    for i in range(3):
        (ax, ay), (bx, by) = pts[i], pts[(i + 1) % 3]
        ex, ey = bx - ax, by - ay
        d = max(d, ((px - ax) * ey - (py - ay) * ex) / math.hypot(ex, ey))
    return d

R, HALF, GAP = 236.0, 41.0, math.radians(42)
TIPS = [(512 + R * math.cos(GAP), 512 + s * R * math.sin(GAP)) for s in (1, -1)]
A, B, C, M = (512, 398), (616, 578), (408, 578), (512, 522)
FACES = [((A, M, C), (196, 246, 255)), ((A, B, M), (168, 150, 255)), ((M, B, C), (112, 176, 255))]
OBSIDIAN = [(48, 42, 104), (24, 22, 58), (9, 9, 22)]
LIGHT = [(110, 240, 255), (92, 150, 255), (150, 104, 255)]

rows = bytearray()
for y in range(N):
    rows.append(0)
    for x in range(N):
        px, py = x + 0.5, y + 0.5
        d = squircle(px, py)
        body = clamp(0.5 - d)
        shadow = 0.34 * math.exp(-(max(squircle(px, py - 12), 0) / 15) ** 2) if d > -1 else 0.0
        alpha = body + shadow * (1 - body)
        if alpha < 0.004:
            rows += b"\0\0\0\0"
            continue
        col = ramp(OBSIDIAN, (px * 0.35 + py) / 1290)
        dx, dy = px - 512, py - 512
        dist = math.hypot(dx, dy)
        col = add(col, (52, 60, 150), 0.55 * math.exp(-(dist / 250) ** 2))
        if d > -5:
            col = add(col, (150, 150, 220), 0.5 * clamp((d + 5) / 3) * clamp(1 - py / 640))
        # Round-capped ring, open to the right.
        if abs(math.atan2(dy, dx)) >= GAP:
            ring = abs(dist - R) - HALF
        else:
            ring = min(math.hypot(px - tx, py - ty) for tx, ty in TIPS) - HALF
        tone = ramp(LIGHT, (dx * 0.45 + dy + 300) / 600)
        if ring > 0:
            col = add(col, tone, 0.30 * math.exp(-ring / 34))
        lit = over(tone, (255, 255, 255), 0.32 * clamp(1 - abs(ring + HALF * 1.45) / 14) if dist > R else 0.0)
        col = over(col, lit, clamp(0.5 - ring))
        if 380 < px < 645 and 370 < py < 606:
            for pts, face in FACES:
                col = over(col, face, clamp(0.5 - triangle(px, py, pts)))
        col = tuple(c * body / alpha for c in col)
        rows += bytes((int(col[0]), int(col[1]), int(col[2]), int(alpha * 255)))

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

with open(sys.argv[1], "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", N, N, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(bytes(rows), 9)) + chunk(b"IEND", b""))
PY

iconset="$work/Clackium.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$work/icon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" "$work/icon.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done

app="$work/Clackium.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/Clackium.icns"
install -m 755 "$desktop_bin" "$app/Contents/MacOS/clackium-desktop"
install -m 755 "$bin" "$app/Contents/MacOS/clackium"
if [ -d "$root/chrome-bridge" ]; then
  cp -R "$root/chrome-bridge" "$app/Contents/Resources/chrome-bridge"
fi

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.clackium.browser</string>
  <key>CFBundleName</key><string>Clackium</string>
  <key>CFBundleDisplayName</key><string>Clackium</string>
  <key>CFBundleExecutable</key><string>clackium-desktop</string>
  <key>CFBundleIconFile</key><string>Clackium</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>CKRepository</key><string>$repository</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>Web URL</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
  </dict></array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>HTML document</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSItemContentTypes</key><array><string>public.html</string></array>
  </dict></array>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist" >/dev/null

SIGN_ID="${CODESIGN_IDENTITY:--}"
if [ "$SIGN_ID" = "-" ]; then
    codesign --force --sign - "$app/Contents/MacOS/clackium"
    codesign --force --deep --sign - "$app"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$app/Contents/MacOS/clackium"
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" "$app"
    codesign --verify --strict --verbose=2 "$app"
fi
codesign --verify --deep --strict "$app"

# The same binary must answer as a CLI from inside the bundle.
[ "$("$app/Contents/MacOS/clackium" --version)" = "clackium $version" ] || {
  echo "bundle_macos_app: bundled binary does not run as a CLI" >&2; exit 1; }

rm -rf "$out/Clackium.app"
mv "$app" "$out/Clackium.app"
echo "$out/Clackium.app"
