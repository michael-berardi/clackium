#!/bin/sh
# Installs Clackium from a GitHub release after verifying its SHA-256 checksum.
# Usage:
#   sh install.sh              # installs the lean headless CLI to ~/.local/bin/clackium
#   sh install.sh --app        # on macOS, installs Clackium.app to /Applications and links CLI
# Optional env: CLACKIUM_REPO, CLACKIUM_VERSION, CLACKIUM_BIN_DIR, CLACKIUM_APP_DIR
set -eu

repo="${CLACKIUM_REPO:-michael-berardi/clackium}"
bin_dir="${CLACKIUM_BIN_DIR:-$HOME/.local/bin}"
app_dir="${CLACKIUM_APP_DIR:-/Applications}"
mode="headless"
for arg in "$@"; do
  case "$arg" in
    --app|--desktop) mode="app" ;;
    --headless|--cli) mode="headless" ;;
    -h|--help)
      echo "Usage: sh install.sh [--headless | --app]"
      exit 0
      ;;
  esac
done

fetch() { curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --tlsv1.2 "$@"; }

case "$(uname -s)" in
  Darwin) os=macos ;;
  Linux) os=linux ;;
  *) echo "install: unsupported system $(uname -s)" >&2; exit 1 ;;
esac
arch="$(uname -m)"
[ "$arch" = x86_64 ] && arch=x64

version="${CLACKIUM_VERSION:-}"
if [ -z "$version" ]; then
  record="$(fetch "https://api.github.com/repos/$repo/releases/latest")"
  version="$(printf '%s' "$record" | sed -n 's/.*"tag_name": *"v\{0,1\}\([0-9][0-9.]*\)".*/\1/p' | head -n 1)"
fi
[ -n "$version" ] || { echo "install: cannot read the latest release version" >&2; exit 1; }

base="https://github.com/$repo/releases/download/v$version"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"; rm -f "$bin_dir/clackium.new"' EXIT INT TERM

fetch --output "$tmp/SHA256SUMS" "$base/SHA256SUMS"

verify_file() {
  local fname="$1"
  expected="$(awk -v n="$fname" '$2 == n || $2 == "*" n { print $1 }' "$tmp/SHA256SUMS")"
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$tmp/$fname" | awk '{ print $1 }')"
  else
    actual="$(shasum -a 256 "$tmp/$fname" | awk '{ print $1 }')"
  fi
  [ -n "$expected" ] && [ "$expected" = "$actual" ] || { echo "install: checksum mismatch for $fname" >&2; exit 1; }
}

if [ "$mode" = "app" ]; then
  if [ "$os" != "macos" ]; then
    echo "install: --app is for macOS; on Linux build from source with GTK/WebKitGTK" >&2
    exit 1
  fi
  name="Clackium-$version-macos-$arch.zip"
  fetch --output "$tmp/$name" "$base/$name"
  verify_file "$name"
  mkdir -p "$tmp/unpacked" "$bin_dir"
  ditto -x -k "$tmp/$name" "$tmp/unpacked"
  had_prev=0
  if [ -d "$app_dir/Clackium.app" ]; then
    rm -rf "$app_dir/Clackium.app.previous"
    mv "$app_dir/Clackium.app" "$app_dir/Clackium.app.previous"
    had_prev=1
  fi
  if ! mv "$tmp/unpacked/Clackium.app" "$app_dir/Clackium.app"; then
    [ "$had_prev" = "1" ] && mv "$app_dir/Clackium.app.previous" "$app_dir/Clackium.app" || true
    echo "install: failed to move Clackium.app into $app_dir" >&2
    exit 1
  fi
  ln -sf "$app_dir/Clackium.app/Contents/MacOS/clackium" "$bin_dir/clackium"
  echo "installed Clackium.app $version to $app_dir/Clackium.app (CLI linked at $bin_dir/clackium)"
else
  name="clackium-headless-$version-$os-$arch.tar.gz"
  fetch --output "$tmp/$name" "$base/$name"
  verify_file "$name"
  mkdir -p "$tmp/unpacked" "$bin_dir"
  tar -xzf "$tmp/$name" -C "$tmp/unpacked"
  cp "$tmp/unpacked/clackium" "$bin_dir/clackium.new"
  chmod 755 "$bin_dir/clackium.new"
  [ -f "$bin_dir/clackium" ] && cp "$bin_dir/clackium" "$bin_dir/clackium.previous"
  mv -f "$bin_dir/clackium.new" "$bin_dir/clackium"
  echo "installed clackium $version to $bin_dir/clackium"
fi
