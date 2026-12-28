# Ad blocking

Clackium removes ads and trackers in three layers. The rendered layers run on macOS, in `Clackium.app` and in the headless commands. The extraction layer runs everywhere.

| Layer | What it does |
| --- | --- |
| Network rules | WebKit's own content blocker stops ad, tracker and ad-verification requests before they leave the machine. Rules are compiled once and cached. |
| Page cleaner | Removes what blocked requests leave behind: empty slots and the wrappers that reserve their space, "Advertisement" labels, sponsored cards, recommendation widgets, sticky bars and ad-block walls. |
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

32 ad-heavy home pages, each captured at 1920 px and 375 px with the shield off and on, December 28, 2026. Text was read from the images with OCR, so this counts what a reader would see.

| Ad labels, sponsor labels and ad-block notices visible | Shield off | Shield on |
| --- | ---: | ---: |
| 64 captures | 123 | 5 |

The five left are not ads: a footer link called "Advertising" and four "Recommended by" captions on a site's own staff picks.

Two of the 32 sites showed a bot check instead of their page, with the shield on and off. A third came out blank at 1920 px both ways. They stay in the count.

Across 61 home and article pages, the shield cut requests from 20,238 to 9,994.

## Compared with other blockers

The same recorded requests, given to each engine. The others ran with their own current lists: EasyList, EasyPrivacy, Peter Lowe's list and the uBlock filters for the first three, AdGuard Base and Tracking Protection for AdGuard.

**18 sites Clackium's rules had never been tuned on** (8,173 requests):

| Engine | Requests blocked |
| --- | ---: |
| uBlock Origin core 0.1.30 | 41.4% |
| Brave adblock-rust 0.14.0 | 41.4% |
| Ghostery adblocker 2.20.3 | 41.4% |
| AdGuard tsurlfilter 7.0.1 | 39.3% |
| **Clackium** | **36.9%** |

Of the requests at least two other engines blocked, Clackium blocked 84.1%. On 44 pages that were used to tune its rules, that figure is 94.0%.

The list-based engines block more, because their lists hold tens of thousands of community rules. Clackium ships about a thousand of its own and makes up for much of the difference on the page. Hosts seen on the 18 sites were added after this measurement, so the shipped rules block more there than the table shows.

How the approaches differ:

| | Clackium | uBlock Origin | Brave | AdGuard | Ghostery |
| --- | --- | --- | --- | --- | --- |
| Runs as | Part of the browser and CLI | Extension | Part of the browser | Extension or app | Extension |
| Rules from | Own rules | Community lists | Community lists | Own and community lists | Community lists |
| Lists update separately | No, with each release | Yes | Yes | Yes | Yes |
| Custom filters | No | Yes | Yes | Yes | Yes |
| Cleans Markdown and MCP output | Yes | No | No | No | No |

If you need custom filters or list subscriptions, use one of the others.

## Limits

- Ads served from the same address as the content, and ads stitched into a video stream, can get through.
- A "Sponsored by" line on an article that is itself sponsored stays, so you can tell what you are reading.
- Consent dialogs are left alone. They are the reader's choice to make.
- On Windows the app has a smaller shield, without the page cleaner. Rendered pages on Linux and in the Windows CLI are left as served.

## Sources

The rules and the page cleaner are original work under this project's license. No filter list or code from another blocker is included. Host names come from reading what ad-heavy pages request.
