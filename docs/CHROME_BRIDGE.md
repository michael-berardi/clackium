# Chrome bridge

Use the logins of your running Chrome in Clackium, and hand cookies back.

## Set up

1. Run `clackium bridge install-host`.
2. Open `chrome://extensions`, turn on Developer mode, choose **Load unpacked** and pick the folder that
   `clackium bridge extension-path` prints. `Clackium.app` bundles the extension; in a source checkout it is
   `chrome-bridge/`.

The extension ID is fixed (`olmfodaelmnacdidmenfknoojoifchbl`), so there is nothing to copy. If you loaded an
earlier version, reload it. `--browser` takes `chrome` (default), `chrome-beta`, `chrome-canary`,
`chrome-for-testing`, `chromium`, `brave`, `edge` or `all` (Chrome, Canary, Chromium, Brave, Edge).
`--extension-id <id>` registers another build of the extension.

## Use

```sh
clackium bridge status
clackium bridge pull --domain example.com
clackium bridge push --domain example.com
clackium bridge sync --domain example.com
```

`--via` picks the route: `extension`, `cdp` (with `--cdp-url`), `profile` (read the on-disk profile, pull
only), or `auto`.

`sync` pulls from the browser, then writes back only the cookies the browser lacks or holds differently.
`status` reports `host_installed`, `running` and `extension_connected`.

## Safety

Cookies are logins. Limit transfers with `--domain`. The host accepts one extension ID, listens on a private
Unix socket (0600 in a 0700 folder), requires a random token and checks that the caller is the same user.
Agents that can call `bridge_pull` can use the sites you are signed in to.
