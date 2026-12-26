#!/usr/bin/env bash
# Validates and installs an Apple Developer ID provisioning profile granting
# com.apple.developer.web-browser.public-key-credential for dev.clackium.browser,
# then rebuilds, signs, (optionally notarizes), verifies, and installs Clackium.app.
set -euo pipefail

if [ $# -lt 1 ]; then
    echo "Usage: $0 /path/to/Clackium.provisionprofile" >&2
    echo "" >&2
    echo "Request Apple's managed browser passkey entitlement at:" >&2
    echo "  https://developer.apple.com/contact/request/macos-browsers-passkeys/" >&2
    exit 2
fi

SRC="$1"
if [ ! -f "$SRC" ]; then
    echo "error: file not found: $SRC" >&2
    exit 1
fi

TMP_PLIST="$(mktemp "${TMPDIR:-/tmp}/clackium-profile-check.XXXXXX.plist")"
trap 'rm -f "$TMP_PLIST"' EXIT

if ! security cms -D -i "$SRC" > "$TMP_PLIST" 2>/dev/null; then
    echo "error: not a valid CMS-signed Apple provisioning profile: $SRC" >&2
    exit 1
fi

HAS_PK="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.web-browser.public-key-credential' "$TMP_PLIST" 2>/dev/null || true)"
APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$TMP_PLIST" 2>/dev/null || true)"
TEAM_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.team-identifier' "$TMP_PLIST" 2>/dev/null || true)"
PROF_NAME="$(/usr/libexec/PlistBuddy -c 'Print :Name' "$TMP_PLIST" 2>/dev/null || true)"

if [ "$HAS_PK" != "true" ]; then
    echo "error: profile '$PROF_NAME' does not contain com.apple.developer.web-browser.public-key-credential=true" >&2
    exit 1
fi
if [ "$APP_ID" != "${TEAM_ID}.dev.clackium.browser" ]; then
    echo "error: profile app identifier is '$APP_ID' (expected '${TEAM_ID}.dev.clackium.browser')" >&2
    exit 1
fi

DEST_DIR="$HOME/.config/clackium"
DEST="$DEST_DIR/Clackium.provisionprofile"
mkdir -p "$DEST_DIR"
chmod 700 "$DEST_DIR"
install -m 600 "$SRC" "$DEST"
echo "Installed validated Apple Web Browser Passkey profile ($PROF_NAME, $APP_ID) -> $DEST"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ -z "${CODESIGN_IDENTITY:-}" ]; then
    CODESIGN_IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:.*('"$TEAM_ID"')\)"/\1/p' | head -n 1)"
fi
if [ -z "${CODESIGN_IDENTITY:-}" ]; then
    echo "error: no Developer ID Application signing identity found for team $TEAM_ID" >&2
    exit 1
fi

echo "==> Rebuilding and signing Clackium.app with iCloud Passkey entitlement ($CODESIGN_IDENTITY)"
export CODESIGN_IDENTITY
export CLACKIUM_PROVISION_PROFILE="$DEST"
clack build --release .
OUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clackium-pk-build.XXXXXX")"
trap 'rm -rf "$TMP_PLIST" "$OUT_DIR"' EXIT
"$ROOT/scripts/bundle_macos_app.sh" "$OUT_DIR"

if ! codesign -d --entitlements - "$OUT_DIR/Clackium.app" 2>&1 | grep -q 'com.apple.developer.web-browser.public-key-credential'; then
    echo "error: signed Clackium.app is missing com.apple.developer.web-browser.public-key-credential" >&2
    exit 1
fi

if [ -n "${NOTARY_PROFILE:-}" ]; then
    echo "==> Notarizing and stapling Clackium.app"
    ditto -c -k --keepParent "$OUT_DIR/Clackium.app" "$OUT_DIR/Clackium-notary.zip"
    xcrun notarytool submit "$OUT_DIR/Clackium-notary.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$OUT_DIR/Clackium.app"
    xcrun stapler validate "$OUT_DIR/Clackium.app"
fi

echo "==> Installing /Applications/Clackium.app (atomic swap with rollback)"
rm -rf /Applications/Clackium.app.staging
cp -R "$OUT_DIR/Clackium.app" /Applications/Clackium.app.staging
if [ -d /Applications/Clackium.app ]; then
    rm -rf /Applications/Clackium.app.rollback
    mv /Applications/Clackium.app /Applications/Clackium.app.rollback
fi
mv /Applications/Clackium.app.staging /Applications/Clackium.app
spctl -a -t exec -vv /Applications/Clackium.app || true
echo "Done. Quit and reopen Clackium.app — macOS iCloud Keychain + Touch ID Passkeys are now active."
