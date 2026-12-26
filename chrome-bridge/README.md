# Clackium Bridge

A browser extension that lets Clackium use the logins of your running Chrome, and hand cookies back to it.

## Install

1. Run `clackium bridge install-host`.
2. Open `chrome://extensions`, turn on Developer mode, choose **Load unpacked** and pick this folder
   (`clackium bridge extension-path` prints it; `Clackium.app` bundles it).

The extension ID is fixed, and the host accepts that one ID only.

## Use

- **Sync Now** copies the browser's cookies (of the listed domains, or all) into Clackium's cookie jar.
- **Live sync** is off by default. When on, cookie changes in the browser reach the jar, and new or changed jar
  cookies reach the browser. Removals made only in the jar are not mirrored.
- Clackium can also read, set and remove cookies on request while the browser is open.

## Privacy and security

- No network requests and no telemetry. The extension talks only to the native host on this computer.
- The host listens on a Unix socket (mode 0600, in a 0700 folder), requires a random 256-bit token and checks
  that the caller is the same user.
- Permissions: `cookies` and `<all_urls>` to read and write cookies, `nativeMessaging` to reach Clackium,
  `storage` for the settings above, `alarms` to reconnect.
