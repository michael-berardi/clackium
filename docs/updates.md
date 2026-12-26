<!-- update-contract: v1 -->
# Updates

Clackium checks for newer stable releases once a day and makes updating one step.

## Desktop app (`Clackium.app`)

When a newer version is available, `Clackium.app` shows a non-modal banner with **Install Update**, **Remind Me Later**, **Skip This Version**, and an opt-in checkbox to install future updates automatically (off by default). Open **Settings -> Updates** to check now, change automatic check/install preferences, or see the current version. Downloads are verified against the release's `SHA256SUMS` and swapped in with one rollback copy kept.

## Command line (`clackium` / `clackium-headless`)

After an interactive command finishes in a terminal, Clackium may print a short notice when a newer release exists.

| Command | Effect |
| --- | --- |
| `clackium update` | Show the new version and notes, then install it |
| `clackium update --check` | Report only: exit 0 current, 10 update available, 1 check failed |
| `clackium update --skip` | Hide the notice until a newer version |
| `clackium update --auto on\|off\|status` | Automatic updates (off by default) |
| `clackium update --rollback` | Restore the previous binary |

- One anonymous GET to the public latest-release record, at most once every 24 hours, with no identifiers or telemetry.
- CLI checks are automatically off without a terminal, in `CI`, in headless/server/MCP modes, or with `CLACKIUM_NO_UPDATE_CHECK=1`.
- `"check_disabled": true` in `~/.config/clackium/update.json` (or Settings -> Updates in `Clackium.app`) disables update checks everywhere.
- Downloads are verified against `SHA256SUMS` and swapped atomically, keeping one previous copy for rollback (cleaned up after the new version runs, at most 7 days).
- Homebrew installs update via `brew upgrade clackium`.
- The release repository comes from the `repository` field in `clack.toml`. A build without it never checks.

- Prebuilt macOS Apple silicon releases are Developer ID signed, Apple notarized, and verified by `SHA256SUMS` before swapping; the in-app updater also checks Developer ID team continuity. On Linux and Intel Macs, build from source with `clack build --release .`.
