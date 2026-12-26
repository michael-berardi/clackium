# Chrome bridge

Use the logins of your running Chrome in Clackium, and hand cookies back.

## Set up the extension

1. Open `chrome://extensions`, turn on Developer mode, choose **Load unpacked**, pick `chrome-bridge/`.
2. Copy the Extension ID from the extension popup.
3. Run `clackium bridge install-host --extension-id <id>` and reload the extension.

## Use

```sh
clackium bridge status
clackium bridge pull --domain example.com
clackium bridge push --domain example.com
```

`--via` picks the route: `extension`, `cdp` (with `--cdp-url`), `profile` (read the on-disk profile, pull
only), or `auto`.

## Safety

Cookies are logins. Limit transfers with `--domain`. The host accepts one extension ID, listens on a private
Unix socket (0600 in a 0700 folder), requires a random token and checks that the caller is the same user.
Agents that can call `bridge_pull` can use the sites you are signed in to.
