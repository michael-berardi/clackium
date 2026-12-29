# Ad blocking

Clackium removes ads and trackers in three layers. The rendered layers run on macOS, in `Clackium.app` and in the headless commands. The extraction layer runs everywhere.

| Layer | What it does |
| --- | --- |
| Network rules | WebKit's own content blocker stops ad, tracker and ad-verification requests before they leave the machine. Rules are compiled once and cached. |
| Page cleaner | Removes what blocked requests leave behind: empty slots and the wrappers that reserve their space, "Advertisement" labels, sponsored cards, recommendation widgets, sticky bars, ad-block walls and Google's automatic sign-in prompt. Columns and card rows then take up the freed space. |
| Extraction | `markdown`, `text`, `links`, `extract` and the MCP tools drop ad blocks and ad labels, with or without JavaScript. |

The page cleaner marks elements instead of deleting them. If a box it hid later fills with real content, the box comes back. It works in open shadow roots, looks again as the page scrolls, and slows itself down on pages that change constantly.

Stand-ins for common ad and analytics scripts answer the calls that sites make without checking, so a blocked script does not take the page down with it.

## Turning it off

| Scope | How |
| --- | --- |
| One command | `--no-adblock` |
| Everything | `CLACKIUM_ADBLOCK=0` |
| MCP | `navigate` with `"adblock": false` |
| One site in the app | The shield menu, "Off on this site" |

`audit`, CDP and WebDriver load the page as served, because they are used to test your own pages.

## Before and after

15 ad-heavy home pages, each captured at 1920 px and 375 px with the shield off and on, December 28, 2026. Text was read from the images with OCR, so this counts what a reader would see. The two sets were taken about two hours apart.

| Ad labels, sponsor labels and ad-block notices visible | Shield off | Shield on |
| --- | ---: | ---: |
| 30 captures | 49 | 0 |

Home pages of 55 more sites were loaded with the shield off and on to look for damage. 53 loaded both ways, and none had a picture that broke because of the shield. The text that went missing was mostly ads and sponsored stories. On two sites some of the publisher's own recommended stories or video titles went with the widget that held them.

## Compared with other blockers

Each page was recorded once with nothing blocked. The same requests then went to every engine, December 28, 2026. uBlock Origin, Brave and Ghostery ran with EasyList, EasyPrivacy, Peter Lowe's list and the uBlock filters, Brave with its own lists on top. AdGuard ran with AdGuard Base and Tracking Protection. All lists were current that day.

**17 sites Clackium's rules had never seen** (12,130 requests). The rules were frozen before the first look:

| Engine | Requests blocked | Average per site |
| --- | ---: | ---: |
| **Clackium** | **67.1%** | **54.2%** |
| uBlock Origin core 0.1.30 | 65.7% | 53.6% |
| Brave adblock-rust 0.14.0 | 65.4% | 53.3% |
| Ghostery adblocker 2.20.3 | 65.3% | 53.2% |
| AdGuard tsurlfilter 7.0.1 | 61.1% | 49.5% |

Of the requests at least two other engines blocked, Clackium blocked 97.8%.

Two earlier rounds of 18 sites each were also scored before any tuning on them. Clackium led the first, 62.3% to 61.5% for uBlock Origin, and trailed uBlock Origin in the second, 71.3% to 71.5%. What it missed there was then added, before the round above.

This compares network rules only. It does not measure how each blocker cleans up the page, and a higher number is only better while pages keep working: see the check below. Two of the 17, fastcompany.com and parade.com, answered with only a few requests. They stay in the count.

**Sites used:** inc.com, fastcompany.com, parade.com, prevention.com, eatingwell.com, ew.com, nme.com, loudwire.com, cinemablend.com, distractify.com, kansascity.com, boston.com, moneycontrol.com, livemint.com, radiotimes.com, hellomagazine.com and bicycling.com.

How the approaches differ:

| | Clackium | uBlock Origin | Brave | AdGuard | Ghostery |
| --- | --- | --- | --- | --- | --- |
| Runs as | Part of the browser and CLI | Extension | Part of the browser | Extension or app | Extension |
| Rules from | Own rules | Community lists | Community lists | Own and community lists | Community lists |
| Lists update separately | YouTube rules daily (uAssets) + SponsorBlock live | Yes | Yes | Yes | Yes |
| Custom filters | No | Yes | Yes | Yes | Yes |
| Cleans Markdown and MCP output | Yes | No | No | No | No |

If you need custom filters or list subscriptions, use one of the others.

## YouTube ad blocking & SponsorBlock

Clackium ships a pure-Clack YouTube ad-shield and SponsorBlock engine (`desktop/native/clackium_youtube.cl`) compiled directly into both macOS and Windows desktop builds (and linked into the headless CLI) with zero extension overhead:

- **uBlock Origin parity on YouTube:** strips `adPlacements`, `playerAds`, `adSlots`, `legacyImportant`, enforcement payloads (`bkaEnforcementMessageViewModel`), feed/search ad renderers, and Shorts ads (`adClientParams.isAd`) at document-start (`ytInitialPlayerResponse`, `ytInitialData`), `JSON.parse`, `Response.prototype.json`/`text` (`/youtubei/v1/player`, `/get_watch`, `/browse`, `/next`, `/search`, `/reel/reel_watch_sequence`), and `XMLHttpRequest`. Preserves YouTube's `#player-ads` anti-adblock bait element, neutralizes `onAbnormalityDetected`, skips server-stitched ads (`SSAP, AD`), and fast-skips fallback player ads.
- **Automatic accuracy over time:** at most once per 24 hours in interactive desktop runs, Clackium's native Clack engine anonymously parses declarative YouTube JSON keys, custom-element ad renderers, and cosmetic exceptions (`#@#`) from uBlock Origin's public `uAssets` (`quick-fixes.txt` and `filters.txt`) with strict identifier allowlisting and zero remote code execution. You can also trigger an immediate sync from the Shield popover.
- **Built-in SponsorBlock:** queries `sponsor.ajay.app` via strict k-anonymity (only the first 4 hex chars of `SHA-256(videoId)` leave the device) with a bounded 256-file local LRU cache. Supports all 10 SponsorBlock categories (`sponsor`, `selfpromo`, `interaction`, `intro`, `outro`, `preview`, `music_offtopic`, `filler`, `poi_highlight`, `exclusive_access`), per-category modes (`Skip`, `Mute`, `Ask`, `Show`, `Off`), colored progress-bar overlays, highlight jump pins, full-video badges, and a translucent `Unskip` toast.

## Limits

- Ads served from the same address as the content, and ads stitched into a video stream, can get through.
- A "Sponsored by" line on an article that is itself sponsored stays, so you can tell what you are reading.
- Consent dialogs are left alone. They are the reader's choice to make.
- On Windows the desktop app includes the full YouTube uBlock-parity shield and Clack-backed SponsorBlock, while general-site cosmetic page cleaning remains macOS-only. Rendered pages on Linux and in the Windows CLI are left as served.

## Sources

The rules and the page cleaner are original work under this project's license. No filter list or code from another blocker is included. Host names come from three places: what ad-heavy pages request, the ad systems publishers name in their public `ads.txt` files, and the ad and analytics entries of third-party-web (MIT, see [Third-party data](THIRD_PARTY.md)).
