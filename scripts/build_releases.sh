#!/usr/bin/env bash
# Builds both release distributions from the same codebase:
#   1. clackium-headless-<version>-<os>-<arch>.tar.gz  (lean headless CLI/CDP/WebDriver/MCP/QA binary)
#   2. Clackium-<version>-macos-<arch>.zip             (full Clackium.app desktop browser + embedded headless CLI)
#   3. SHA256SUMS
set -euo pipefail

export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' clack.toml | head -n 1)"
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
[ "$ARCH" = "x86_64" ] && ARCH="x64"
[ "$OS" = "darwin" ] && OS="macos"

cmp desktop/native/clackium_adhosts.h desktop/native/windows/clackium_adhosts.h || { echo "error: the macOS and Windows copies of clackium_adhosts.h differ" >&2; exit 1; }

DIST="$ROOT/dist/release-$VERSION"
rm -rf "$DIST"
mkdir -p "$DIST"

echo "==> Building full Clackium (desktop + headless) v$VERSION"
clack build --release .
cp .clack-out/clackium "$DIST/clackium"

echo "==> Building lean Clackium Headless v$VERSION"
cp clack.toml "$DIST/.clack.toml.bak"
trap 'mv "$DIST/.clack.toml.bak" "$ROOT/clack.toml" 2>/dev/null || true' EXIT
cp clack.headless.toml clack.toml
clack build --release .
cp .clack-out/clackium-headless "$DIST/clackium-headless"
mv "$DIST/.clack.toml.bak" clack.toml
trap - EXIT

# Restore full release build in .clack-out/clackium
clack build --release .

echo "==> Packaging clackium-headless archive (sanitized ownership)"
STAGE_HL="$DIST/stage-headless"
mkdir -p "$STAGE_HL"
if [ -n "${CODESIGN_IDENTITY:-}" ] && [ "${CODESIGN_IDENTITY}" != "-" ] && [ "$OS" = "macos" ]; then
    codesign --force --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$DIST/clackium-headless"
    codesign --verify --strict --verbose=2 "$DIST/clackium-headless"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        echo "==> Notarizing clackium-headless"
        ditto -c -k "$DIST/clackium-headless" "$DIST/clackium-headless-notary.zip"
        xcrun notarytool submit "$DIST/clackium-headless-notary.zip" --keychain-profile "$NOTARY_PROFILE" --wait
        rm -f "$DIST/clackium-headless-notary.zip"
    fi
fi
cp "$DIST/clackium-headless" "$STAGE_HL/clackium-headless"
cp "$DIST/clackium-headless" "$STAGE_HL/clackium"
cp LICENSE PRIVACY.md README.md "$STAGE_HL/"
cp -R chrome-bridge "$STAGE_HL/chrome-bridge"
HL_ARCHIVE="$DIST/clackium-headless-${VERSION}-${OS}-${ARCH}.tar.gz"
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel -czf "$HL_ARCHIVE" -C "$STAGE_HL" .
rm -rf "$STAGE_HL"

# Verify no local username leaked into tar headers
if tar -tzvf "$HL_ARCHIVE" | grep -qvE 'root[/ ]+wheel|root[/ ]+root'; then
    echo "error: non-sanitized ownership detected in $HL_ARCHIVE" >&2
    tar -tzvf "$HL_ARCHIVE" >&2
    exit 1
fi

if [ "$OS" = "macos" ] && [ -x "$ROOT/scripts/bundle_macos_app.sh" ]; then
    echo "==> Building Clackium.app desktop bundle"
    "$ROOT/scripts/bundle_macos_app.sh" "$DIST"
    STAGE_APP="$DIST/stage-app"
    mkdir -p "$STAGE_APP"
    cp -R "$DIST/Clackium.app" "$STAGE_APP/Clackium.app"
    cp LICENSE PRIVACY.md README.md "$STAGE_APP/"
    if [ -n "${CODESIGN_IDENTITY:-}" ] && [ "${CODESIGN_IDENTITY}" != "-" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
        echo "==> Notarizing and stapling Clackium.app"
        ditto -c -k --keepParent "$DIST/Clackium.app" "$DIST/Clackium-notary.zip"
        xcrun notarytool submit "$DIST/Clackium-notary.zip" --keychain-profile "$NOTARY_PROFILE" --wait
        rm -f "$DIST/Clackium-notary.zip"
        xcrun stapler staple "$DIST/Clackium.app"
        xcrun stapler validate "$DIST/Clackium.app"
        spctl -a -t exec -vv "$DIST/Clackium.app"
        rm -rf "$STAGE_APP/Clackium.app"
        cp -R "$DIST/Clackium.app" "$STAGE_APP/Clackium.app"
    fi
    (cd "$STAGE_APP" && COPYFILE_DISABLE=1 ditto -c -k --sequesterRsrc . "$DIST/Clackium-${VERSION}-macos-${ARCH}.zip")
    rm -rf "$STAGE_APP"
fi

if command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    echo "==> Cross-compiling Windows x86_64 CLI & Desktop"
    clack build --target x86_64-pc-windows-gnu --release -o "$DIST/clackium-x64.exe" .
    bezel build --target x86_64-pc-windows-gnu --release --no-bundle -o "$DIST/Clackium-win-x64.exe" desktop
    STAGE_WIN_CLI="$DIST/stage-win-cli"
    mkdir -p "$STAGE_WIN_CLI"
    cp "$DIST/clackium-x64.exe" "$STAGE_WIN_CLI/clackium.exe"
    cp LICENSE PRIVACY.md README.md "$STAGE_WIN_CLI/"
    cp -R chrome-bridge "$STAGE_WIN_CLI/chrome-bridge"
    (cd "$STAGE_WIN_CLI" && COPYFILE_DISABLE=1 ditto -c -k . "$DIST/clackium-headless-${VERSION}-windows-x86_64.zip")
    rm -rf "$STAGE_WIN_CLI"
    STAGE_WIN_APP="$DIST/stage-win-app"
    mkdir -p "$STAGE_WIN_APP"
    cp "$DIST/Clackium-win-x64.exe" "$STAGE_WIN_APP/Clackium.exe"
    cp "$DIST/clackium-x64.exe" "$STAGE_WIN_APP/clackium.exe"
    cp LICENSE PRIVACY.md README.md "$STAGE_WIN_APP/"
    (cd "$STAGE_WIN_APP" && COPYFILE_DISABLE=1 ditto -c -k . "$DIST/Clackium-${VERSION}-windows-x86_64.zip")
    rm -rf "$STAGE_WIN_APP"
fi

echo "==> Generating SHA256SUMS"
(cd "$DIST" && shasum -a 256 clackium-headless-*.tar.gz clackium-headless-*-windows-*.zip Clackium-*.zip 2>/dev/null > SHA256SUMS || shasum -a 256 clackium-headless-*.tar.gz > SHA256SUMS)
cat "$DIST/SHA256SUMS"
echo "==> Release artifacts ready in $DIST"
