/* SPDX-License-Identifier: Apache-2.0
 *
 * clackium_shield_win.c - Windows Ad & Tracker Shield for Clackium Desktop.
 *
 * Fast sorted-table C host/tracker matcher, URL tracking-parameter stripper
 * (preserving LinkedIn lipi/midtoken/midsig), and event-driven cosmetic +
 * anti-adblock user script (zero polling intervals).
 */
#include "clackium_win_internal.h"

/* Strictly lexicographically sorted (ASCII) ad & tracker host table. */
#include "clackium_adhosts.h" /* Same file as ../clackium_adhosts.h: Bezel copies headers from the source's own folder only. */

static const char *const k_shield_hosts[] = {
    "2mdn.net",
    "33across.com",
    "3lift.com",
    "ad-delivery.net",
    "adcolony.com",
    "addthis.com",
    "adform.net",
    "adjust.com",
    "adlightning.com",
    "admantx.com",
    "adnxs.com",
    "adpushup.com",
    "adroll.com",
    "ads-twitter.com",
    "adsafeprotected.com",
    "adservice.google.com",
    "adsrvr.org",
    "adsymptotic.com",
    "adthrive.com",
    "adtrafficquality.google",
    "advertising.com",
    "amazon-adsystem.com",
    "amplitude.com",
    "an.facebook.com",
    "analytics.tiktok.com",
    "analytics.twitter.com",
    "analytics.x.com",
    "app-measurement.com",
    "appnexus.com",
    "appsflyer.com",
    "atdmt.com",
    "bat.bing.com",
    "bidswitch.net",
    "bluekai.com",
    "bounceexchange.com",
    "branch.io",
    "braze.com",
    "bugsnag.com",
    "casalemedia.com",
    "chartbeat.com",
    "chartbeat.net",
    "clarity.ms",
    "clicktale.net",
    "connatix.com",
    "contextweb.com",
    "criteo.com",
    "criteo.net",
    "crwdcntrl.net",
    "ct.pinterest.com",
    "demdex.net",
    "doubleclick.net",
    "doubleverify.com",
    "events.redditmedia.com",
    "exelator.com",
    "ezoic.com",
    "ezoic.net",
    "flashtalking.com",
    "freestar.com",
    "fullstory.com",
    "google-analytics.com",
    "googleadservices.com",
    "googlesyndication.com",
    "googletagmanager.com",
    "googletagservices.com",
    "gumgum.com",
    "heapanalytics.com",
    "hotjar.com",
    "hs-analytics.net",
    "htlbid.com",
    "iasds01.com",
    "imrworldwide.com",
    "indexexchange.com",
    "indexww.com",
    "innovid.com",
    "kargo.com",
    "kissmetrics.com",
    "krxd.net",
    "lijit.com",
    "liveramp.com",
    "magnite.com",
    "mathtag.com",
    "media.net",
    "mediavine.com",
    "mgid.com",
    "mixpanel.com",
    "mktoresp.com",
    "moatads.com",
    "mouseflow.com",
    "munchkin.marketo.net",
    "nativeads.com",
    "nativo.com",
    "nativo.net",
    "newrelic.com",
    "nitropay.com",
    "nr-data.net",
    "omtrdc.net",
    "openx.net",
    "optad360.io",
    "optimizely.com",
    "outbrain.com",
    "outbrainimg.com",
    "pagead2.googlesyndication.com",
    "pardot.com",
    "parsely.com",
    "permutive.com",
    "pixel.facebook.com",
    "pixel.redditmedia.com",
    "pixel.wp.com",
    "playwire.com",
    "primis.tech",
    "pub.network",
    "pubmatic.com",
    "px.ads.linkedin.com",
    "quantcount.com",
    "quantserve.com",
    "raptive.com",
    "revcontent.com",
    "rlcdn.com",
    "rollbar.com",
    "rubiconproject.com",
    "sc-static.net",
    "scorecardresearch.com",
    "seedtag.com",
    "segment.com",
    "segment.io",
    "sentry-cdn.com",
    "serving-sys.com",
    "setupad.com",
    "sharethis.com",
    "sharethrough.com",
    "sizmek.com",
    "smartadserver.com",
    "snap.licdn.com",
    "snigelweb.com",
    "sonobi.com",
    "sovrn.com",
    "spotx.tv",
    "spotxchange.com",
    "springserve.com",
    "stats.wp.com",
    "taboola.com",
    "taboolasyndication.com",
    "tapad.com",
    "teads.com",
    "teads.tv",
    "thetradedesk.com",
    "tr.linkedin.com",
    "tr.snapchat.com",
    "triplelift.com",
    "turn.com",
    "yieldmo.com",
    "zedo.com",
    "zergnet.com"
};

#define CK_SHIELD_HOST_COUNT ((int)(sizeof(k_shield_hosts) / sizeof(k_shield_hosts[0])))

static const char *const k_tracking_params[] = {
    "_ga", "_gac", "_gl", "_hsenc", "_hsmi", "_kx",
    "cmpid", "dclid", "epik", "fb_action_ids", "fb_action_types", "fb_ref",
    "fb_source", "fbclid", "gad_campaignid", "gad_source", "gbraid", "gclid",
    "gclsrc", "guccounter", "guce_referrer", "guce_referrer_sig", "icid", "igsh",
    "igshid", "li_fat_id", "mc_cid", "mc_eid", "mkt_tok", "msclkid",
    "ncid", "oly_anon_id", "oly_enc_id", "rb_clickid", "s_cid", "s_kwcid",
    "sc_cid", "srsltid", "ttclid", "twclid", "vero_conv", "vero_id",
    "wbraid", "wickedid", "wickedsource", "yclid", "ymclid", "ysclid",
    "zanpid",
};

#define CK_TRACKING_PARAM_COUNT ((int)(sizeof(k_tracking_params) / sizeof(k_tracking_params[0])))

static int ck_str_cmp_ptr(const void *key, const void *elem)
{
    const char *k = (const char *)key;
    const char *e = *(const char *const *)elem;
    return strcmp(k, e);
}

static int ck_host_matches_entry(const char *host, const char *pattern)
{
    size_t hl, pl;
    if (!host || !*host || !pattern || !*pattern) return 0;
    hl = strlen(host);
    pl = strlen(pattern);
    if (hl == pl && strcmp(host, pattern) == 0) return 1;
    if (hl > pl && host[hl - pl - 1] == '.' && strcmp(host + (hl - pl), pattern) == 0) return 1;
    return 0;
}

/* Explicit first-party telemetry, evaluated before the third-party guard. */
static const struct { const char *host, *path; } k_endpoints[] = {
    {"youtube.com", "/api/stats/ads"}, {"youtube.com", "/ptracking"},
    {"youtube.com", "/pagead/"}, {"youtube.com", "/youtubei/v1/log_event"},
    {"reddit.com", "/svc/shreddit/events"},
    {"x.com", "/i/api/1.1/jot/"}, {"twitter.com", "/i/api/1.1/jot/"}
};
static const char *const k_ad_paths[] = { "/pagead/", "/adserver/", "/gpt/pubads", "/gampad/ads" };
static const char *const k_ad_scripts[] = { "prebid.js", "prebid.min.js", "pagead.js", "adserver.js" };

int ck_shield_rule_count(void)
{
    return CK_SHIELD_HOST_COUNT + CK_ADHOST_COUNT + CK_TRACKING_PARAM_COUNT + ARRAYSIZE(k_endpoints) +
           ARRAYSIZE(k_ad_paths) + ARRAYSIZE(k_ad_scripts);
}

/* Match a persisted suffix just like location.hostname, including IPv6 brackets. */
static void ck_shield_normalize(const char *raw, char out[256])
{
    out[0] = '\0';
    if (!raw) return;
    while (isspace((unsigned char)*raw)) raw++;
    if (!strncmp(raw, "*.", 2)) raw += 2;
    if (!_strnicmp(raw, "www.", 4)) raw += 4;
    const char *end = raw + strcspn(raw, "/?#");
    const char *colon = memchr(raw, ':', (size_t)(end - raw));
    int wrap = 0;
    if (*raw == '[') {
        end = strchr(raw, ']');
        if (!end) return;
        end++;
    } else if (colon) {
        if (memchr(colon + 1, ':', (size_t)(end - colon - 1))) wrap = 1;
        else end = colon;
    }
    while (end > raw && (end[-1] == '.' || isspace((unsigned char)end[-1]))) end--;
    if (end <= raw || (size_t)(end - raw) + 2 * wrap >= 256) return;
    if (wrap) *out++ = '[';
    while (raw < end) *out++ = (char)tolower((unsigned char)*raw++);
    if (wrap) *out++ = ']';
    *out = '\0';
}

int ck_shield_host_in_list(const char *host, char **list, int count)
{
    char norm[256], pattern[256];
    if (!host || !*host || !list || count <= 0) return 0;
    ck_shield_normalize(host, norm);
    if (!norm[0]) return 0;
    for (int i = 0; i < count; i++) {
        ck_shield_normalize(list[i], pattern);
        if (ck_host_matches_entry(norm, pattern)) return 1;
    }
    return 0;
}

static int ck_host_is_tracker(const char *host)
{
    const char *p = host;
    while (p && *p) {
        if (bsearch(p, k_shield_hosts, (size_t)CK_SHIELD_HOST_COUNT,
                    sizeof(k_shield_hosts[0]), ck_str_cmp_ptr) ||
            bsearch(p, CK_ADHOSTS, (size_t)CK_ADHOST_COUNT,
                    sizeof(CK_ADHOSTS[0]), ck_str_cmp_ptr)) return 1;
        p = strchr(p, '.');
        if (!p) break;
        p++;
        if (!strchr(p, '.')) break;
    }
    return 0;
}

static int ck_protected_key(const char *key)
{
    static const char *const keys[] = {
        "access_token", "auth_token", "client_id", "code", "hash", "hmac",
        "id_token", "key-pair-id", "midsig", "oauth_signature", "policy", "redirect",
        "redirect_uri", "redirect_url", "relaystate", "response_type", "return_url", "returnurl",
        "samlrequest", "samlresponse", "sig", "signature", "signed", "state",
        "token", "x-amz-signature", "x-goog-signature", "x-ms-signature",
    };
    for (size_t i = 0; i < ARRAYSIZE(keys); i++) if (!strcmp(key, keys[i])) return 1;
    return 0;
}

static int ck_protected_destination(const char *host, const char *path)
{
    static const char *const hosts[] = { "accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "t.co" };
    static const char *const paths[] = {
        "account", "accounts", "auth", "authenticate", "authentication", "authorization",
        "authorize", "callback", "checkout", "log-in", "login", "logout",
        "oauth", "oauth2", "oauth2.0", "payment", "payments", "redirect",
        "redirect_uri", "redirector", "reset-password", "saml", "session", "sign-in",
        "sign-up", "signin", "signup", "sso",
    };
    for (size_t i = 0; i < ARRAYSIZE(hosts); i++) if (!strcmp(host, hosts[i])) return 1;
    while (path && *path == '/') {
        const char *segment = ++path;
        size_t n = strcspn(segment, "/?#");
        /* Decline ambiguous escaped paths rather than missing encoded auth segments. */
        if (memchr(segment, '%', n)) return 1;
        size_t stem = strcspn(segment, ".;/?#");
        for (size_t i = 0; i < ARRAYSIZE(paths); i++) {
            size_t len = strlen(paths[i]);
            if ((n == len || stem == len) && !_strnicmp(segment, paths[i], len)) return 1;
        }
        path += n;
    }
    return 0;
}

/* Use WinHTTP for authority parsing; never interpret a slash in the query as a path. */
static const char *ck_shield_parse(const char *url, char host[256], int stripping)
{
    if (!url || (_strnicmp(url, "https://", 8) && _strnicmp(url, "http://", 7))) return NULL;
    const char *authority = strstr(url, "://") + 3;
    const char *path = authority + strcspn(authority, "/?#");
    if (path == authority || memchr(authority, '@', (size_t)(path - authority))) return NULL;
    WCHAR *wide = ck_utf8_to_wide(url);
    if (!wide) return NULL;
    URL_COMPONENTS uc = {0};
    uc.dwStructSize = sizeof(uc);
    uc.dwHostNameLength = (DWORD)-1;
    char name[256];
    int n = 0;
    if (WinHttpCrackUrl(wide, 0, 0, &uc) && uc.dwHostNameLength && uc.dwHostNameLength < ARRAYSIZE(name)) {
        n = WideCharToMultiByte(CP_UTF8, 0, uc.lpszHostName, (int)uc.dwHostNameLength, name, sizeof(name)-1, NULL, NULL);
    }
    free(wide);
    if (!n) return NULL;
    name[n] = '\0';
    ck_shield_normalize(name, host);
    if (!*host || (stripping && ck_protected_destination(host, path))) return NULL;
    return path;
}

static int ck_path_matches(const char *path, size_t n, const char *rule)
{
    size_t len = strlen(rule);
    return len <= n && !memcmp(path, rule, len) &&
           (len == n || rule[len-1] == '/' || path[len] == '/');
}

int ck_shield_is_blocked_url(const char *req_url, const char *page_host,
                             char **disabled_hosts, int disabled_count)
{
    char req[256], page[256];
    ck_shield_normalize(page_host, page);
    if (!*page || ck_shield_host_in_list(page, disabled_hosts, disabled_count)) return 0;
    const char *path = ck_shield_parse(req_url, req, 0);
    if (!path) return 0;
    size_t n = strcspn(path, "?#");
    /* Publishers keep the pictures of their own videos with this ad company. */
    if (!strcmp(req, "video.primis.tech") && !strncmp(path, "/uploads/", 9) && n > 4 && !memcmp(path + n - 4, ".jpg", 4)) return 0;
    for (size_t i = 0; i < ARRAYSIZE(k_endpoints); i++) {
        if (ck_host_matches_entry(req, k_endpoints[i].host) && ck_path_matches(path, n, k_endpoints[i].path)) return 1;
    }
    if (ck_host_matches_entry(req, page) || ck_host_matches_entry(page, req)) return 0;
    if (ck_host_is_tracker(req)) return 1;
    const char *base = path + n;
    while (base > path && base[-1] != '/') base--;
    size_t len = n - (size_t)(base - path);
    if (!strcmp(req, "connect.facebook.net"))
        return ck_path_matches(path, n, "/signals/") || (len == sizeof("fbevents.js")-1 && !memcmp(base, "fbevents.js", len));
    if (ck_host_matches_entry(req, "facebook.com") && ck_path_matches(path, n, "/tr")) return 1;
    for (size_t i = 0; i < ARRAYSIZE(k_ad_paths); i++) if (ck_path_matches(path, n, k_ad_paths[i])) return 1;
    for (size_t i = 0; i < ARRAYSIZE(k_ad_scripts); i++) {
        if (len == strlen(k_ad_scripts[i]) && !_strnicmp(base, k_ad_scripts[i], len)) return 1;
    }
    return 0;
}

static int ck_is_tracking_param(const char *name, const char *norm_host)
{
    int is_yt, is_spot;
    if (!name || !*name) return 0;
    /* Explicitly preserve LinkedIn auth/session parameters. */
    if (strcmp(name, "lipi") == 0 || strcmp(name, "midtoken") == 0 ||
        strcmp(name, "midsig") == 0) {
        return 0;
    }
    if (strncmp(name, "utm_", 4) == 0 || strncmp(name, "hsa_", 4) == 0)
        return 1;
    if (bsearch(name, k_tracking_params, (size_t)CK_TRACKING_PARAM_COUNT,
                sizeof(k_tracking_params[0]), ck_str_cmp_ptr) != NULL) {
        return 1;
    }
    is_yt = norm_host && (ck_host_matches_entry(norm_host, "youtube.com") ||
                          ck_host_matches_entry(norm_host, "youtu.be"));
    is_spot = norm_host && ck_host_matches_entry(norm_host, "spotify.com");
    if (ck_host_matches_entry(norm_host, "linkedin.com") &&
        (!strcmp(name, "trk") || !strcmp(name, "trkinfo") || !strcmp(name, "trkemail"))) return 1;
    if ((ck_host_matches_entry(norm_host, "x.com") || ck_host_matches_entry(norm_host, "twitter.com")) &&
        (!strcmp(name, "ref_src") || !strcmp(name, "ref_url"))) return 1;
    if ((is_yt || is_spot) && strcmp(name, "si") == 0) return 1;
    if (is_yt && (strcmp(name, "pp") == 0 || strcmp(name, "feature") == 0)) return 1;
    return 0;
}

static int ck_hex_digit(unsigned char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

int ck_shield_strip_url(const char *url, char *out, size_t cap)
{
    const char *q, *frag, *p, *end;
    char norm_host[256];
    CKBuf b;
    int kept = 0, stripped = 0;

    if (!out || !cap || !url) return 0;
    const size_t len = strlen(url);
    if (len >= cap) { out[0] = '\0'; return 0; }
    memmove(out, url, len + 1);
    q = strchr(url, '?');
    if (!q || memchr(url, '#', (size_t)(q - url))) return 0;
    frag = strchr(q + 1, '#');
    end = frag ? frag : url + len;
    if (!ck_shield_parse(url, norm_host, 1)) return 0;

    ck_buf_init(&b);
    if (!ck_buf_reserve(&b, len)) return 0;
    ck_buf_append_n(&b, url, (size_t)(q - url));

    p = q + 1;
    while (p <= end) {
        const char *amp = memchr(p, '&', (size_t)(end - p));
        const char *seg_end = amp ? amp : end;
        const char *eq = memchr(p, '=', (size_t)(seg_end - p));
        size_t nlen = eq ? (size_t)(eq - p) : (size_t)(seg_end - p);
        char pname[128];
        size_t i, out_i = 0;

        for (i = 0; i < nlen && out_i + 1 < sizeof(pname); i++) {
            /* Decode names only; copy kept pairs directly from the encoded URL. */
            unsigned char c = (unsigned char)p[i];
            if (c == '%' && i + 2 < nlen) {
                int hi = ck_hex_digit((unsigned char)p[i + 1]);
                int lo = ck_hex_digit((unsigned char)p[i + 2]);
                if (hi >= 0 && lo >= 0) {
                    c = (unsigned char)((hi << 4) | lo);
                    i += 2;
                }
            }
            /* A decoded NUL must not truncate a longer name to a tracker key. */
            pname[out_i++] = c ? (char)tolower(c) : '%';
        }
        pname[out_i] = '\0';

        if (i < nlen || ck_protected_key(pname)) {
            ck_buf_free(&b);
            return 0;
        }
        if (ck_is_tracking_param(pname, norm_host)) {
            stripped++;
        } else {
            ck_buf_append_char(&b, kept == 0 ? '?' : '&');
            ck_buf_append_n(&b, p, (size_t)(seg_end - p));
            kept++;
        }
        if (!amp) break;
        p = amp + 1;
    }
    if (frag) ck_buf_append(&b, frag);

    if (stripped) memcpy(out, b.data, b.len + 1);
    ck_buf_free(&b);
    return stripped > 0 ? 1 : 0;
}

WCHAR *ck_shield_build_user_script_w(char **disabled_hosts, int disabled_count)
{
    CKBuf b;
    int i, emitted = 0;
    WCHAR *wide;

    ck_buf_init(&b);
    ck_buf_append(&b,
        "(function(){'use strict';try{"
        "if(window!==window.top||window.__ckShieldInstalled)return;window.__ckShieldInstalled=true;"
        "var D=[");
    for (i = 0; disabled_hosts && i < disabled_count; i++) {
        char normalized[256];
        ck_shield_normalize(disabled_hosts[i], normalized);
        if (!*normalized) continue;
        if (emitted++) ck_buf_append_char(&b, ',');
        ck_buf_append_json_str(&b, normalized);
    }
    ck_buf_append(&b,
        "];"
        "var curH=(location.hostname||'').toLowerCase().replace(/^www\\./,'').replace(/\\.$/,'');"
        "var under=function(h,d){return h===d||h.endsWith('.'+d);};"
        "if(D.some(function(h){return under(curH,h);}))return;"
        "var off=function(){return window.__clackiumShieldDisabled===true;};"
        "var count=0,post=function(){};"
        "var isYT=under(curH,'youtube.com');"
        "var st=document.createElement('style');st.id='__ck-shield-css';"
        "var css='[data-ck-shield-feed],ins.adsbygoogle,[id^=\"google_ads_\"],[id^=\"div-gpt-ad\"],[data-google-query-id],'+"
            "'iframe[src*=\"doubleclick.net\"],iframe[src*=\"googlesyndication.com\"],.taboola,.taboola-widget,.OUTBRAIN,.outbrain,[id^=\"taboola-\"],'+"
            "'[data-ad-slot],[data-ad-unit],[data-ad-container],[data-testid=\"ad-slot\"],[data-testid=\"ad-unit\"],.ad-slot,.ad-unit,amp-ad';"
        "if(under(curH,'reddit.com'))css+=',shreddit-ad-post,shreddit-comments-page-ad,shreddit-dynamic-ad-link,shreddit-comment-tree-ad,'+"
            "'shreddit-async-loader[bundlename^=\"ad_\"],.promotedlink,[data-testid=\"ad-post\"],faceplate-tracker[source=\"ads\"]';"
        "if(isYT)css+=',ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-promoted-sparkles-web-renderer,'+"
            "'ytd-display-ad-renderer,ytd-companion-slot-renderer,.ytp-ad-overlay-container,.ytp-ad-text-overlay,#player-ads,'+"
            "'ytd-rich-item-renderer:has(ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-display-ad-renderer,ytd-promoted-sparkles-web-renderer)';"
        "st.textContent=css+'{display:none!important;}';"
        "var injectCss=function(){if(!off())(document.head||document.documentElement).appendChild(st);};"
        "if(document.documentElement)injectCss();else document.addEventListener('DOMContentLoaded',injectCss,{once:true});"
        "if(window.canRunAds===undefined)window.canRunAds=true;"
        "if(window.isAdBlockActive===undefined)window.isAdBlockActive=false;"
        // Filter only disclosure UI. Mark the card itself; virtualization can reuse it
        // with different content and styles without replacing the DOM node.
        "var isX=under(curH,'x.com')||under(curH,'twitter.com'),isLI=under(curH,'linkedin.com');"
        "var feedAttr='data-ck-shield-feed',marked='['+feedAttr+']';"
        "var tweet='article[data-testid=\"tweet\"]',trend='[data-testid=\"trend\"]';"
        "var xSide='aside,[data-testid=\"sidebarColumn\"] section',placement='[data-testid=\"placementTracking\"]';"
        "var liUpdates='.feed-shared-update-v2,.occludable-update,[data-view-name=\"feed-full-update\"],[data-urn^=\"urn:li:activity\"],'+"
            "'.jobs-search-results__list-item,.job-card-container,.job-card-list,[data-job-id],[data-occludable-job-id],[data-view-name=\"job-card\"]';"
        "var sponsored='[data-urn^=\"urn:li:sponsored\" i]';"
        "var liOwners=liUpdates+',[role=\"listitem\"]',liCard=liOwners+',[componentkey],'+sponsored;"
        "var feedSel=(isX?tweet+','+trend+','+xSide:liCard)+','+marked;"
        "var liDisclosure='.update-components-actor__sub-description,.feed-shared-actor__sub-description,.job-card-container__footer-item,'+"
            "'.job-card-container__footer-job-state,.job-card-list__promotion-label,[data-view-name=\"feed-promotion-label\"]';"
        "var liPromoRe=/^(?:プロモーション|مُروَّج|مروج|(?:Promoted|Sponsored|Sponsorisé|Gesponsert|Promocionado|Patrocinado|Sponsorizzato|Gepromoot)(?:\\s*[\\u00b7\\u2022|]\\s*(?:[\\d,.]+[KMB]?\\s*followers?|Ad))?)$/i;"
        "var xDisclosure='[data-testid=\"promotedIndicator\"],[data-testid=\"socialContext\"],[data-testid=\"adLabel\"],[data-testid=\"promotedLabel\"],'+"
            "'[aria-label=\"Promoted\"],[aria-label=\"Ad\"]';"
        // A component can be a small actor/footer inside a card. A prior hide marker
        // is never a boundary: it may belong to yesterday's contents of the node.
        "var dormant='[hidden],template,[inert],[aria-hidden=\"true\"]';"
        "var protectedFeed='nav,[role=\"navigation\"],[role=\"menu\"],[role=\"menubar\"],[role=\"dialog\"],[role=\"alertdialog\"],dialog,[aria-modal=\"true\"],[contenteditable],'+dormant;"
        "var liExclude='a,button,[role=\"button\"],.feed-shared-update-v2__description,.update-components-text';"
        "var feedOwner=function(el){"
            "if(isX)return el.closest(tweet+','+trend+','+xSide);"
            "var owner=el.closest(liOwners+',article'),component=el.closest('[componentkey]');"
            "if(owner?.matches(liOwners))return owner;"
            "return !owner||owner.contains(component)?component:null;"
        "};"
        // Track only the path to a matching disclosure. The owner may already
        // be hidden by our own marker, so neither test it nor require layout.
        "var disclosurePath=new WeakSet();"
        "var disclosed=function(el,card){"
            "var active=true;"
            "for(var n=el;n!==card;n=n.parentElement){"
                "disclosurePath.add(n);"
                "var cs=getComputedStyle(n);if(cs.display==='none'||cs.visibility==='hidden')active=false;"
            "}"
            "return active;"
        "};"
        "var disclosure=function(card,sel,re,exclude){"
            "for(var el of card.querySelectorAll(sel)){"
                "if(el.closest(protectedFeed+','+exclude)||feedOwner(el)!==card)continue;"
                "if(re&&!re.test((el.getAttribute('aria-label')||'').trim().normalize())&&!re.test(el.textContent.trim().normalize()))continue;"
                "if(disclosed(el,card))return true;"
            "}"
            "return false;"
        "};"
        "var excludedRoute=function(){return isLI&&/^\\/(notifications|messaging|mypreferences|psettings|settings)(\\/|$)/i.test(location.pathname);};"
        "var feedReason=function(card){"
            "for(var n=card;n;n=n.getRootNode().host)if(n.closest(protectedFeed))return '';"
            "if(card.querySelector('dialog[open]'))return '';"
            "if(isX){"
                "if(card.matches(tweet+','+trend)){"
                    "if(card.closest(placement)||card.querySelector(placement))return 'placement';"
                    "var sel=xDisclosure+(card.matches(trend)?',span':'');"
                    "if(disclosure(card,sel,/^(Ad|Promoted(?: by .+)?)$/i,'a,[role=\"link\"],[data-testid=\"User-Name\"],[data-testid=\"UserName\"],[data-testid=\"tweetText\"],[data-testid=\"UserAvatar-Container\"]'))return 'disclosure';"
                "}else if(card.matches(xSide)&&!card.querySelector('article,main')){"
                    "var txt=card.textContent.trim();"
                    "if(txt.length<360&&/Subscribe to Premium/i.test(txt)&&/Get rid of ads|unlock/i.test(txt))return 'premium';"
                "}"
            "}else if(isLI&&!excludedRoute()&&card.matches(liCard)){"
                "if(card.matches(sponsored)&&!card.closest(liExclude)&&(card.matches(liOwners)||!feedOwner(card)?.matches(liOwners)))return 'sponsored';"
                "if(card.matches(liOwners)&&disclosure(card,sponsored,null,liExclude))return 'sponsored';"
                "if(disclosure(card,liDisclosure,liPromoRe,liExclude))return 'promotion';"
            "}"
            "return '';"
        "};"
        "var visitMatches=function(root,selector,fn){"
            "if(!root.isConnected||!root.querySelectorAll)return;"
            "if(root.matches?.(selector))fn(root);root.querySelectorAll(selector).forEach(fn);"
        "};"
        "var feedQueue=new Set(),feedTimer=0,routeDirty=false,excluded=excludedRoute();"
        "var feedRoots=new Map(),shadowStyles=new WeakMap(),rootsChanged=function(){};"
        "var scanFeed=function(n){if(isX||isLI)visitMatches(n,feedSel,function(card){feedQueue.add(card);});};"
        "var flushFeed=function(){"
            "feedTimer=0;"
            "if(routeDirty){routeDirty=false;for(var root of feedRoots.keys())scanFeed(root);}"
            "if(!off())feedQueue.forEach(function(card){"
                "if(!card.isConnected)return;"
                "var old=card.getAttribute(feedAttr),reason=feedReason(card);"
                "if(reason&&old!==reason){card.setAttribute(feedAttr,reason);if(!old)count++;}"
                "else if(!reason&&old)card.removeAttribute(feedAttr);"
            "});"
            "feedQueue.clear();post();"
        "};"
        "var scheduleFeed=function(){if(!feedTimer&&(routeDirty||feedQueue.size))feedTimer=setTimeout(flushFeed,50);};"
        "var routeChanged=function(){"
            "var next=excludedRoute();if(!feedRoots.size||excluded===next)return;"
            "excluded=next;routeDirty=true;scheduleFeed();"
        "};"
        "if(isLI){"
            "if(window.navigation?.addEventListener)window.navigation.addEventListener('currententrychange',routeChanged);"
            // Some documents expose Navigation but emit no entry event for history writes.
            "for(let key of ['pushState','replaceState'])try{"
                "let original=History.prototype[key];"
                "History.prototype[key]=function(...args){var result=original.apply(this,args);routeChanged();return result;};"
            "}catch(_){}"
            "window.addEventListener('popstate',routeChanged);"
        "}"
        "var feedOptions={childList:true,subtree:true,characterData:true,attributes:true,attributeOldValue:true,"
            "attributeFilter:['role','aria-label','hidden','aria-hidden','inert','contenteditable','aria-modal','open','class','style'].concat("
                "isX?['data-testid','href']:['componentkey','data-urn','data-view-name','data-job-id','data-occludable-job-id'])};"
        "var feedClasses=new Set((liUpdates+','+liDisclosure+','+liExclude).match(/\\.[\\w-]+/g));"
        "var relevantClass=function(m){"
            "var old=(m.oldValue||'').split(/\\s+/),now=m.target.classList;"
            "return old.some(c=>feedClasses.has('.'+c)&&!now.contains(c))||Array.from(now).some(c=>feedClasses.has('.'+c)&&!old.includes(c));"
        "};"
        "var invalidateFeed=function(m){"
            "var target=m.type==='characterData'?m.target.parentElement:m.target,attr=m.attributeName;"
            "if(!target?.closest)return;"
            "if(attr==='style'||attr==='class'&&(isX||!relevantClass(m))){"
                "if(disclosurePath.has(target)){var owner=feedOwner(target);if(owner)feedQueue.add(owner);}"
                "return;"
            "}"
            // Reclassifying a boundary may move ownership in either direction.
            "for(var card=target.closest(feedSel);card;card=card.parentElement?.closest(feedSel)){"
                "feedQueue.add(card);"
                "if((!attr||card!==target)&&card.matches(isX?tweet+','+trend:liOwners))break;"
            "}"
            "if(attr&&attr!=='aria-label'&&attr!=='href'){"
                "scanFeed(target);"
                "for(var root of feedRoots.keys())if(root.host&&target.contains(root.host))scanFeed(root);"
            "}"
        "};"

        // Observe open roots separately, including those built while detached. Share
        // discovery with scroll recovery; no dependency on appearance settings.
        "var discoverRoots=function(node){"
            "if(!node.isConnected||!node.querySelectorAll)return;"
            "if(node.shadowRoot)watchRoot(node.shadowRoot);"
            "for(var el of node.querySelectorAll('*'))if(el.shadowRoot)watchRoot(el.shadowRoot);"
        "};"
        "var rootMutations=function(records){"
            "var removed=false;"
            "for(var m of records){"
                "if(isX||isLI)invalidateFeed(m);"
                "for(var node of m.addedNodes)if(node.nodeType===1){scanFeed(node);discoverRoots(node);}"
                "if(m.removedNodes.length)removed=true;"
            "}"
            "if(removed)feedRoots.forEach(function(obs,root){"
                "if(!root.isConnected){obs.disconnect();feedRoots.delete(root);}"
                "else if(root.host&&shadowStyles.has(root)&&!shadowStyles.get(root).isConnected)root.append(shadowStyles.get(root));"
            "});"
            "scheduleFeed();rootsChanged();"
        "};"
        "var watchRoot=function(root){"
            "if(feedRoots.has(root)||!root.isConnected)return;"
            "var obs=new MutationObserver(rootMutations);feedRoots.set(root,obs);"
            "if(root.host&&(isX||isLI)){"
                "var style=shadowStyles.get(root)||document.createElement('style');"
                "if(!style.isConnected){style.textContent=marked+'{display:none!important}';root.append(style);}"
                "shadowStyles.set(root,style);"
            "}"
            "obs.observe(root,isX||isLI?feedOptions:{childList:true,subtree:true});"
            "scanFeed(root);discoverRoots(root);scheduleFeed();rootsChanged();"
        "};"
        "var shadowHooked=false;"
        "var startFeed=function(){"
            "if(off())return;"
            "if(!shadowHooked)try{"
                "var attach=Element.prototype.attachShadow;"
                "Element.prototype.attachShadow=function(...args){"
                    "var root=attach.apply(this,args);"
                    "if(root.mode==='open')queueMicrotask(function(){if(feedRoots.size)watchRoot(root);});"
                    "return root;"
                "};shadowHooked=true;"
            "}catch(_){}"
            "watchRoot(document);routeChanged();"
        "};"
        "var stopFeed=function(){"
            "feedRoots.forEach(function(obs){obs.disconnect();});feedRoots.clear();"
            "clearTimeout(feedTimer);feedTimer=0;feedQueue.clear();routeDirty=false;"
        "};"
        "if(isX||isLI){startFeed();window.addEventListener('pageshow',startFeed);}"
        "window.addEventListener('pagehide',stopFeed);"

        "if(isYT){"
        // The player can carry both program and ad videos during a transition.
        // A player class is enough to try native skip, never to identify media.
        "var playerSel='#movie_player,.html5-video-player';"
        "var skipSel='.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern';"
        "var adVideoSel='video.ytp-ad-video,video.ad-video,video[data-ad=\"true\"],video[data-ad-video=\"true\"],.video-ads video,.ytp-ad-video-container video';"
        "var player=null,ownedMute=null,clicked=new WeakSet(),adActive=false,paused=false;"
        "var restoreMute=function(){"
            "var v=ownedMute;if(!v)return;ownedMute=null;"
            "v.removeEventListener('volumechange',releaseMute);"
            "if(v.muted)v.muted=false;"
        "};"
        "var releaseMute=function(){if(ownedMute&&!ownedMute.muted)restoreMute();};"
        "var endAd=function(){restoreMute();adActive=false;clicked=new WeakSet();};"
        "var visible=function(el){"
            "return !el.closest('[hidden],[aria-hidden=\"true\"]')&&el.getClientRects().length&&getComputedStyle(el).visibility!=='hidden';"
        "};"
        "var checkAd=function(){"
            "if(off()||paused||!player?.isConnected||!player.matches('.ad-showing,.ad-interrupting')){endAd();return;}"
            "if(!adActive){adActive=true;count++;post();}"
            "var skip=Array.from(player.querySelectorAll(skipSel)).find(function(b){"
                "return !b.matches(':disabled,[disabled],[aria-disabled=\"true\"],.ytp-ad-skip-button-disabled')&&visible(b);"
            "});"
            "if(skip){"
                "restoreMute();"
                "if(!clicked.has(skip)){clicked.add(skip);skip.click();}"
                "return;"
            "}"
            "var media=Array.from(player.querySelectorAll(adVideoSel)).filter(function(v){"
                "return !v.matches('.html5-main-video,[data-main-video]')&&!v.ended&&(!v.paused||!v.readyState)&&visible(v);"
            "});"
            "var v=media.length===1?media[0]:null;"
            "if(v!==ownedMute)restoreMute();"
            "if(!v)return;"
            "if(!v.muted){ownedMute=v;v.addEventListener('volumechange',releaseMute);v.muted=true;}"
            "if(!v.paused&&!v.seeking&&v.readyState>=1&&isFinite(v.duration)&&v.duration>0.5&&v.currentTime<v.duration-0.05){"
                "try{v.currentTime=v.duration-0.05;}catch(_){}"
            "}"
        "};"
        "var relevant=skipSel+',video,.video-ads,.ytp-ad-video-container';"
        "var touches=function(n){return n.nodeType===1&&(n.matches(relevant)||n.querySelector(relevant));};"
        "var playerObs=new MutationObserver(function(records){"
            "var dirty=false;"
            "for(var m of records){"
                "if(m.type==='attributes'){"
                    "if(m.target===player||m.target.matches(relevant)||(ownedMute&&m.target.contains(ownedMute)))dirty=true;"
                    "if(m.attributeName==='disabled'&&m.oldValue!==null&&m.target.matches(skipSel))clicked.delete(m.target);"
                    "if(m.target.matches(skipSel)&&m.target.matches('[disabled],[aria-disabled=\"true\"],.ytp-ad-skip-button-disabled'))clicked.delete(m.target);"
                "}else if(Array.from(m.addedNodes).some(touches)||Array.from(m.removedNodes).some(touches))dirty=true;"
            "}"
            "if(dirty)checkAd();"
        "});"
        "var bindPlayer=function(){"
            "if(paused||off())return;"
            "var next=document.getElementById('movie_player')||document.querySelector('.html5-video-player');"
            "if(next!==player){"
                "playerObs.disconnect();endAd();player=next;"
                "if(player)playerObs.observe(player,{childList:true,subtree:true,attributes:true,attributeOldValue:true,"
                    "attributeFilter:['class','hidden','disabled','aria-disabled','aria-hidden','data-ad','data-ad-video','src']});"
            "}"
            "checkAd();"
        "};"
        "var rootObs=new MutationObserver(function(records){"
            "if(player?.isConnected)return;"
            "if(player||records.some(function(m){return Array.from(m.addedNodes).some(function(n){"
                "return n.nodeType===1&&(n.matches(playerSel)||n.querySelector(playerSel));"
            "});}))bindPlayer();"
        "});"
        "var onMedia=function(e){"
            "if(!player?.isConnected)bindPlayer();else if(player.contains(e.target))checkAd();"
        "};"
        "var mediaEvents=['playing','loadedmetadata','durationchange','emptied','ended','pause'];"
        "var stopPlayer=function(){"
            "paused=true;rootObs.disconnect();playerObs.disconnect();endAd();player=null;"
            "mediaEvents.forEach(function(name){document.removeEventListener(name,onMedia,true);});"
        "};"
        "var startPlayer=function(){"
            "if(off())return;paused=false;bindPlayer();"
            "rootObs.observe(document,{childList:true,subtree:true});"
            "mediaEvents.forEach(function(name){document.addEventListener(name,onMedia,true);});"
        "};"
        "window.addEventListener('yt-navigate-start',stopPlayer,true);"
        "window.addEventListener('yt-navigate-finish',startPlayer,true);"
        "window.addEventListener('pagehide',stopPlayer);window.addEventListener('pageshow',startPlayer);"
        "document.addEventListener('visibilitychange',function(){if(!document.hidden)bindPlayer();});"
        "startPlayer();"
        "}"
        "window.__ckShieldDisable=function(){"
            "window.__clackiumShieldDisabled=true;st.remove();if(isYT)stopPlayer();"
            "for(var root of feedRoots.keys())root.querySelectorAll(marked).forEach(function(el){el.removeAttribute(feedAttr);});stopFeed();"
        "};"
        "}catch(_){}})();");

    wide = ck_utf8_to_wide(b.data ? b.data : "");
    ck_buf_free(&b);
    return wide;
}
