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
for vf in clack.headless.toml desktop/bezel.toml; do
  fv="$(sed -n 's/^version = "\(.*\)"/\1/p' "$vf" | head -1)"
  [ "$fv" = "$version" ] || { echo "bundle_macos_app: version drift in $vf ($fv != $version)" >&2; exit 1; }
done
for sf in src/main.cl src/update.cl; do
  grep -q "VERSION: &str = \"$version\"" "$sf" || { echo "bundle_macos_app: version drift in $sf (!= $version)" >&2; exit 1; }
done
grep -q "CKFallbackVersion = @\"$version\"" desktop/native/clackium_bezel.m || { echo "bundle_macos_app: version drift in desktop/native/clackium_bezel.m (!= $version)" >&2; exit 1; }

repository="$(sed -n 's/^repository = "\(.*\)"/\1/p' clack.toml | head -1)"

clack build --release .
bin="$root/.clack-out/clackium"
[ -x "$bin" ] || { echo "bundle_macos_app: build produced no $bin" >&2; exit 1; }

desktop_bin="$root/.clack-out/clackium-desktop"
bezel build --release -o "$desktop_bin" "$root/desktop"
[ -x "$desktop_bin" ] || { echo "bundle_macos_app: bezel build produced no $desktop_bin" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Icon: Pareto Cybernetics high-voltage CRT red-phosphor speedometer 'C' on machined obsidian squircle.
python3 -I - "$work/icon.png" <<'PY'
import math, struct, sys, zlib

N = 1024

def clamp(v, lo=0.0, hi=1.0):
    return lo if v < lo else (hi if v > hi else v)

def smoothstep(e0, e1, x):
    t = clamp((x - e0) / (e1 - e0))
    return t * t * (3.0 - 2.0 * t)

def mix(a, b, t):
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)

def over(base, color, a):
    a = clamp(a)
    return (base[0] * (1.0 - a) + color[0] * a,
            base[1] * (1.0 - a) + color[1] * a,
            base[2] * (1.0 - a) + color[2] * a)

def add_glow(base, color, a):
    return (min(255.0, base[0] + color[0] * a),
            min(255.0, base[1] + color[1] * a),
            min(255.0, base[2] + color[2] * a))

def squircle(px, py):
    x, y = abs(px - 512.0) / 412.0, abs(py - 512.0) / 412.0
    p = x**5 + y**5
    if p == 0.0:
        return -412.0
    f = p**0.2 - 1.0
    g = p**-0.8 * math.hypot(x**4, y**4)
    return (f / g) * 412.0

def sd_seg(dx, dy, ax, ay, bx, by):
    pax, pay = dx - ax, dy - ay
    bax, bay = bx - ax, by - ay
    denom = bax * bax + bay * bay
    h = clamp((pax * bax + pay * bay) / denom) if denom > 0 else 0.0
    return math.hypot(pax - bax * h, pay - bay * h), h

# True Pareto Cybernetics High-Voltage CRT Red Phosphor on Machined Obsidian Black (NO peach/salmon washout!)
BG_EDGE    = (15.0, 14.0, 17.0)   # Machined charcoal-obsidian outer so tile reads cleanly on dark Dock!
BG_CENTER  = (7.0, 5.0, 7.0)      # Deep CRT obsidian recess
CRIMSON_LO = (150.0, 12.0, 10.0)  # Deep smoldering red
PHOSPHOR   = (255.0, 40.0, 26.0)  # Pure high-voltage Pareto Cybernetics crimson phosphor (#ff281a / #ff3b28)
SCARLET_HI = (255.0, 74.0, 48.0)  # Bright scarlet redline
CORE_HOT   = (255.0, 165.0, 130.0)# Tight razor-thin incandescent filament (NOT wide peach!)

# Optical-balanced open-right C shifted +22px right inside the squircle so it feels centered!
CX, CY = 536.0, 512.0
R_ARC = 252.0
HALF_W = 46.0          # Bold 92px C stroke -> unmistakable iconic 'C' even at 16px/32px!
OPEN_DEG = 52.0        # Crisp wide open mouth on right (-52 deg to +52 deg) so 'C' NEVER closes at 32px!
OPEN_RAD = math.radians(OPEN_DEG)
SWEEP_RAD = 2.0 * math.pi - 2.0 * OPEN_RAD

# Needle tucked cleanly INSIDE the inner dial (r=162px) pointing clockwise into the upper-right redline (-38 deg)
# so it NEVER bridges across the right-hand opening of the 'C' at 32px!
NEEDLE_ANG = math.radians(-38.0)
NX, NY = math.cos(NEEDLE_ANG), math.sin(NEEDLE_ANG)

# 9 crisp bold tachometer ticks (clean at 1024px AND legible at 64px without muddying 32px!)
TICKS = []
N_TICKS = 9
for i in range(N_TICKS):
    t = i / (N_TICKS - 1)
    # Clockwise sweep: starts at bottom-left/bottom-right (+52 deg), sweeps clockwise through bottom -> left -> top -> redline (-52 deg)
    ang = OPEN_RAD + t * SWEEP_RAD
    ca, sa = math.cos(ang), math.sin(ang)
    redline = (i >= N_TICKS - 2)
    r_out = R_ARC - HALF_W - 18.0
    r_in = r_out - (36.0 if (i % 2 == 0 or redline) else 24.0)
    tw = 7.0 if (i % 2 == 0 or redline) else 5.0
    TICKS.append((ca * r_in, sa * r_in, ca * r_out, sa * r_out, tw, t, redline))

# Sharp radial-cut terminal planes for the C arc (machined racing gauge terminals, NOT soft round sausage tubes!)
# Normal vectors pointing into the open gap from the two cut faces
T1_COS, T1_SIN = math.cos(OPEN_RAD), math.sin(OPEN_RAD)       # bottom-right terminal radial vector
T2_COS, T2_SIN = math.cos(-OPEN_RAD), math.sin(-OPEN_RAD)     # top-right terminal radial vector

def sd_cut_arc(dx, dy):
    r = math.hypot(dx, dy)
    ang = math.atan2(dy, dx)
    if ang < 0.0:
        ang += 2.0 * math.pi
    in_arc = (ang >= OPEN_RAD) and (ang <= 2.0 * math.pi - OPEN_RAD)
    if in_arc:
        t = (ang - OPEN_RAD) / SWEEP_RAD
        # Crisp slight corner fillet (8px) at the machined radial end cuts
        d_rad = abs(r - R_ARC) - HALF_W
        d_end1 = (ang - OPEN_RAD) * r
        d_end2 = ((2.0 * math.pi - OPEN_RAD) - ang) * r
        d_end = min(d_end1, d_end2)
        if d_rad < 0.0 and d_end < 10.0:
            # Tiny 8px precision bevel at the corner of the radial cut
            return max(d_rad, -d_end)
        return d_rad, t
    else:
        # Distance to the closer radial cut segment [R_ARC - HALF_W, R_ARC + HALF_W]
        # Top-right cut (-OPEN_RAD) vs bottom-right cut (+OPEN_RAD)
        if dy >= 0.0:
            d, _ = sd_seg(dx, dy, T1_COS * (R_ARC - HALF_W), T1_SIN * (R_ARC - HALF_W),
                          T1_COS * (R_ARC + HALF_W), T1_SIN * (R_ARC + HALF_W))
            return d, 0.0
        else:
            d, _ = sd_seg(dx, dy, T2_COS * (R_ARC - HALF_W), T2_SIN * (R_ARC - HALF_W),
                          T2_COS * (R_ARC + HALF_W), T2_SIN * (R_ARC + HALF_W))
            return d, 1.0

rows = bytearray()
for y in range(N):
    rows.append(0)
    dy = y - CY
    for x in range(N):
        dsq = squircle(x, y)
        alpha = clamp(0.5 - dsq)
        if alpha <= 0.0:
            rows.extend((0, 0, 0, 0))
            continue

        dx = x - CX
        r = math.hypot(dx, dy)

        # 1. Machined dark-obsidian squircle with crisp top-lit subtle gradient (pops cleanly on BOTH dark & light Docks!)
        top_t = clamp((924.0 - y) / 824.0)
        radial_d = clamp(r / 440.0)
        col = mix(BG_CENTER, BG_EDGE, 0.35 + 0.50 * radial_d + 0.25 * top_t)

        # Subtle CRT phosphor ambient pool behind the dial
        col = add_glow(col, (120.0, 12.0, 10.0), 0.16 * math.exp(-((r / 330.0) ** 2)))

        # 2. Signed distance to crisp radial-cut C arc (zero seams, smooth continuous clockwise energy ramp!)
        ang = math.atan2(dy, dx)
        if ang < 0.0:
            ang += 2.0 * math.pi
        if (ang >= OPEN_RAD) and (ang <= 2.0 * math.pi - OPEN_RAD):
            t_arc = (ang - OPEN_RAD) / SWEEP_RAD
            d_arc = abs(r - R_ARC) - HALF_W
        else:
            if dy >= 0.0:
                d_arc, _ = sd_seg(dx, dy, T1_COS * (R_ARC - HALF_W), T1_SIN * (R_ARC - HALF_W),
                                  T1_COS * (R_ARC + HALF_W), T1_SIN * (R_ARC + HALF_W))
                t_arc = 0.0
            else:
                d_arc, _ = sd_seg(dx, dy, T2_COS * (R_ARC - HALF_W), T2_SIN * (R_ARC - HALF_W),
                                  T2_COS * (R_ARC + HALF_W), T2_SIN * (R_ARC + HALF_W))
                t_arc = 1.0

        # Smooth, continuous high-voltage crimson phosphor ramp (no abrupt cutoff anywhere!)
        # Bottom-right start -> rich crimson -> vivid #ff281a around the C -> intense scarlet redline at top-right!
        e = smoothstep(0.0, 1.0, t_arc)
        arc_col = mix(CRIMSON_LO, PHOSPHOR, smoothstep(0.0, 0.55, e))
        arc_col = mix(arc_col, SCARLET_HI, smoothstep(0.55, 1.0, e))

        # Tight, disciplined CRT phosphor glow (keeps the interior dark and C silhouette razor-sharp at 32px!)
        if d_arc > 0.0:
            g_str = (0.20 + 0.24 * e) * math.exp(-d_arc / 30.0)
            col = add_glow(col, PHOSPHOR, g_str)

        # 3. Bold precision tachometer ticks tucked cleanly inside the C
        if 110.0 < r < 205.0:
            for ax, ay, bx, by, tw, tt, redline in TICKS:
                dt, _ = sd_seg(dx, dy, ax, ay, bx, by)
                dt -= tw
                if dt < 1.5:
                    tcol = SCARLET_HI if redline else mix(CRIMSON_LO, PHOSPHOR, 0.35 + 0.65 * tt)
                    col = over(col, tcol, clamp(0.5 - dt) * (0.95 if redline else 0.72))

        # 4. Crisp solid C arc body with tight incandescent centerline filament
        arc_cov = clamp(0.5 - d_arc)
        if arc_cov > 0.0:
            # Tight inner phosphor filament (sharp & high-voltage, not milky peach)
            core = math.exp(-((abs(r - R_ARC) / (HALF_W * 0.30)) ** 2))
            body_col = mix(arc_col, CORE_HOT, core * (0.14 + 0.36 * smoothstep(0.4, 1.0, e)))
            # Subtle dark outer bevel edge for precision machined feel
            edge_shade = smoothstep(HALF_W - 7.0, HALF_W, abs(r - R_ARC))
            body_col = mix(body_col, (body_col[0] * 0.76, body_col[1] * 0.65, body_col[2] * 0.65), edge_shade * 0.55)
            col = over(col, body_col, arc_cov)

        # 5. Razor-tapered speedometer needle tucked cleanly INSIDE the C (length 168px -> NEVER crosses C gap!)
        dn, h_n = sd_seg(dx, dy, -NX * 32.0, -NY * 32.0, NX * 168.0, NY * 168.0)
        nw = 15.0 * (1.0 - h_n) + 3.2 * h_n
        dn_edge = dn - nw
        if dn_edge > 0.0 and dn_edge < 26.0:
            col = add_glow(col, PHOSPHOR, 0.28 * math.exp(-dn_edge / 11.0))
        if dn_edge < 1.5:
            ncov = clamp(0.5 - dn_edge)
            # Crisp crimson body with razor hot tip
            ncol = mix(PHOSPHOR, CORE_HOT, smoothstep(0.35, 0.96, h_n))
            col = over(col, ncol, ncov)

        # 6. Tight machined center pivot hub (dark cap + crisp red phosphor ring)
        if r < 42.0:
            if r < 34.0:
                col = over(col, (16.0, 12.0, 14.0), clamp(34.0 - r))
            hub_ring = abs(r - 30.0) - 5.0
            if hub_ring < 1.5:
                col = over(col, PHOSPHOR, clamp(0.5 - hub_ring))
            if r < 10.0:
                col = over(col, SCARLET_HI, clamp(10.0 - r))

        # 7. Crisp machined squircle perimeter bevel (guarantees clean separation on BOTH dark and light macOS Docks!)
        if dsq > -14.0:
            rim = clamp(1.0 - abs(dsq + 3.0) / 3.0)
            top_rim = clamp((620.0 - y) / 520.0)
            rim_col = mix((78.0, 42.0, 44.0), (225.0, 68.0, 56.0), 0.28 + 0.52 * top_rim)
            col = over(col, rim_col, rim * (0.65 + 0.25 * top_rim))

        rows.extend((int(clamp(col[0], 0, 255)), int(clamp(col[1], 0, 255)), int(clamp(col[2], 0, 255)), int(alpha * 255.0 + 0.5)))

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

ihdr = struct.pack(">IIBBBBB", N, N, 8, 6, 0, 0, 0)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(rows), 6)) + chunk(b"IEND", b"")
with open(sys.argv[1], "wb") as f:
    f.write(png)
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
  if [ -f "$app/Contents/Resources/chrome-bridge/extension-public-key.spki.txt" ]; then
    ext_key=$(grep -v '^-----' "$app/Contents/Resources/chrome-bridge/extension-public-key.spki.txt" | tr -d '\r\n')
    clack -e "
      let p = \"$app/Contents/Resources/chrome-bridge/manifest.json\";
      let raw = std::fs::read_to_string(p).unwrap();
      let mut out = Vec::new();
      for line in raw.lines() {
          out.push(line.to_string());
          if line.trim_start().starts_with(\"\\\"version\\\":\") {
              out.push(\"  \\\"key\\\": \\\"$ext_key\\\",\".to_string());
          }
      }
      std::fs::write(p, out.join(\"\\n\") + \"\\n\").unwrap();
    "
    rm -f "$app/Contents/Resources/chrome-bridge/extension-public-key.spki.txt"
  fi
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
  <key>NSCameraUsageDescription</key><string>Clackium needs camera access when a website requests your camera.</string>
  <key>NSMicrophoneUsageDescription</key><string>Clackium needs microphone access when a website requests your microphone.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Clackium saves files you download to your Downloads folder.</string>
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

PROV_PROFILE="${CLACKIUM_PROVISION_PROFILE:-$HOME/.config/clackium/Clackium.provisionprofile}"
ENT_ARGS=()
ENT_FILE=""
if [ -f "$PROV_PROFILE" ]; then
    PROF_XML="$(mktemp "${TMPDIR:-/tmp}/clackium-prof.XXXXXX.plist")"
    if ! security cms -D -i "$PROV_PROFILE" > "$PROF_XML" 2>/dev/null; then
        rm -f "$PROF_XML"
        echo "bundle_macos_app: invalid provisioning profile (security cms -D failed): $PROV_PROFILE" >&2
        exit 1
    fi
    PROF_HAS_PK="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.web-browser.public-key-credential' "$PROF_XML" 2>/dev/null || true)"
    PROF_APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$PROF_XML" 2>/dev/null || true)"
    PROF_TEAM_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.team-identifier' "$PROF_XML" 2>/dev/null || true)"
    rm -f "$PROF_XML"
    if [ "$PROF_HAS_PK" != "true" ]; then
        echo "bundle_macos_app: provisioning profile lacks com.apple.developer.web-browser.public-key-credential=true: $PROV_PROFILE" >&2
        exit 1
    fi
    TEAM_ID="${PROF_TEAM_ID:-$(echo "${CODESIGN_IDENTITY:-}" | sed -n 's/.*(\([A-Z0-9]*\)).*/\1/p')}"
    APP_ID="${PROF_APP_ID:-${TEAM_ID}.dev.clackium.browser}"
    if [ "$APP_ID" != "${TEAM_ID}.dev.clackium.browser" ]; then
        echo "bundle_macos_app: provisioning profile app identifier ($APP_ID) does not match ${TEAM_ID}.dev.clackium.browser" >&2
        exit 1
    fi
    cp "$PROV_PROFILE" "$app/Contents/embedded.provisionprofile"
    ENT_FILE="$(mktemp "${TMPDIR:-/tmp}/clackium-ent.XXXXXX.plist")"
    cat > "$ENT_FILE" <<ENTPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.application-identifier</key><string>${APP_ID}</string>
  <key>com.apple.developer.team-identifier</key><string>${TEAM_ID}</string>
  <key>com.apple.developer.web-browser.public-key-credential</key><true/>
  <key>keychain-access-groups</key><array><string>${APP_ID}</string></array>
</dict></plist>
ENTPLIST
    ENT_ARGS=(--entitlements "$ENT_FILE")
    echo "bundle_macos_app: embedded Apple Web Browser Passkey provisioning profile (${APP_ID})" >&2
fi

SIGN_ID="${CODESIGN_IDENTITY:--}"
if [ "$SIGN_ID" = "-" ]; then
    codesign --force --sign - "$app/Contents/MacOS/clackium"
    codesign --force --sign - "$app"
else
    # Sign nested headless CLI binary without browser passkey entitlements, then sign the app bundle itself (no --deep bleed).
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$app/Contents/MacOS/clackium"
    codesign --force --options runtime --timestamp ${ENT_ARGS[@]+"${ENT_ARGS[@]}"} --sign "$SIGN_ID" "$app"
    codesign --verify --strict --verbose=2 "$app"
fi
[ -n "$ENT_FILE" ] && rm -f "$ENT_FILE"
codesign --verify --deep --strict "$app"

# The same binary must answer as a CLI from inside the bundle.
[ "$("$app/Contents/MacOS/clackium" --version)" = "clackium $version" ] || {
  echo "bundle_macos_app: bundled binary does not run as a CLI" >&2; exit 1; }

rm -rf "$out/Clackium.app"
mv "$app" "$out/Clackium.app"
echo "$out/Clackium.app"
