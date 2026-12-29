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
#include "clackium_youtube_ffi.h"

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
    {"x.com", "/i/api/1.1/jot/"}, {"twitter.com", "/i/api/1.1/jot/"},
    {"x.com", "/i/api/1.1/promoted_content/"}, {"twitter.com", "/i/api/1.1/promoted_content/"},
    {"ads-api.x.com", "/"}, {"ads.x.com", "/"}, {"ads-api.twitter.com", "/"}, {"ads.twitter.com", "/"},
    {"px.ads.linkedin.com", "/"}, {"ads.linkedin.com", "/"}, {"ponf.linkedin.com", "/"},
    {"linkedin.com", "/tscp-serving/"}, {"linkedin.com", "/ad/start"}, {"linkedin.com", "/li/track"}
};
static const char *const k_ad_paths[] = { "/pagead/", "/adserver/", "/gpt/pubads", "/gampad/ads", "/videoads/" };
static const char *const k_ad_scripts[] = { "prebid.js", "prebid.min.js", "pagead.js", "adserver.js" };

int ck_shield_rule_count(void)
{
    return CK_SHIELD_HOST_COUNT + CK_ADHOST_COUNT + CK_TRACKING_PARAM_COUNT + ARRAYSIZE(k_endpoints) + 2 +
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
    if (ck_host_matches_entry(req, "youtube.com")) {
        if (n >= 13 && !memcmp(path, "/get_midroll_", 13)) return 1;
        if (ck_path_matches(path, n, "/api/stats/qoe") && path[n] == '?') {
            const char *q = path + n + 1;
            const char *frag = strchr(q, '#');
            const char *hit = strstr(q, "adformat=");
            if (hit && (!frag || hit < frag)) return 1;
        }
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
    char *yt_bundle = ck_yt_ffi_bundle_json();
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
        "];");
    ck_buf_append(&b, "var YB=");
    ck_buf_append(&b, (yt_bundle && *yt_bundle) ? yt_bundle : "{}");
    ck_buf_append(&b, ";");
    free(yt_bundle);
    ck_buf_append(&b,
        "if(typeof YB==='undefined')var YB={};"
        "var curH=(location.hostname||'').toLowerCase().replace(/^www\\./,'').replace(/\\.$/,'');"
        "var under=function(h,d){return h===d||h.endsWith('.'+d);};"
        "if(D.some(function(h){return under(curH,h);}))return;"
        "var off=function(){return window.__clackiumShieldDisabled===true;};"
        "var count=0,post=function(){};"
        "var isYT=under(curH,'youtube.com');"
        "var st=document.createElement('style');st.id='__ck-shield-css';"
        "var css='[data-ck-shield-feed],[data-ck-shield-cell],ins.adsbygoogle,[id^=\"google_ads_\"],[id^=\"div-gpt-ad\"],[data-google-query-id],'+"
            "'iframe[src*=\"doubleclick.net\"],iframe[src*=\"googlesyndication.com\"],.taboola,.taboola-widget,.OUTBRAIN,.outbrain,[id^=\"taboola-\"],'+"
            "'[data-ad-slot],[data-ad-unit],[data-ad-container],[data-testid=\"ad-slot\"],[data-testid=\"ad-unit\"],.ad-slot,.ad-unit,amp-ad';"
        "if(under(curH,'reddit.com'))css+=',shreddit-ad-post,shreddit-comments-page-ad,shreddit-dynamic-ad-link,shreddit-comment-tree-ad,'+"
            "'shreddit-async-loader[bundlename^=\"ad_\"],.promotedlink,[data-testid=\"ad-post\"],faceplate-tracker[source=\"ads\"]';"
        "if(under(curH,'linkedin.com'))css+=',.ad-banner-container,section.ad-banner-container,.ad-banner,[data-ad-banner],[componentkey*=\"urn:li:sponsoredContentV2\"],'+"
            "'[data-sponsored-tracking-url],article[data-is-sponsored=\"true\"],li[data-is-sponsored=\"true\"],iframe[componentkey$=\"_ad\"],iframe[title=\"Advertisement\" i],iframe.ad-banner';"
        "if(under(curH,'x.com')||under(curH,'twitter.com'))css+=',a[href*=\"src=promoted_trend_click\"],[data-href*=\"src=promoted_trend_click\"],.promoted-account';"
        "st.textContent=css+'{display:none!important;}';"
        "var injectCss=function(){if(!off()&&!st.isConnected){var host=document.head||document.documentElement;if(host)host.appendChild(st);}};"
        "if(document.documentElement)injectCss();else document.addEventListener('DOMContentLoaded',injectCss,{once:true});"
        "if(window.canRunAds===undefined)window.canRunAds=true;"
        "if(window.isAdBlockActive===undefined)window.isAdBlockActive=false;"
        // Filter only disclosure UI and API-level promoted payloads. Mark cards cleanly;
        // virtualized lists can reuse nodes with organic content without replacing them.
        "var isX=under(curH,'x.com')||under(curH,'twitter.com'),isLI=under(curH,'linkedin.com');"
        "var liPromoWord='(?:Promoted|Sponsored|Sponsorisé|Post sponsorisé|Gesponsert|Anzeige|Promocionado|Patrocinado|Sponsorizzato|Post sponsorizzato|Gepromoot|Promowane|Treść promowana|Promovido|Promovat|Продвигается|Реклама|Marknadsfört|Promoveret|Promotert|Mainostettu|Sponzorováno|Propagováno|Dipromosikan|Nai-promote|Öne çıkarılan içerik|促銷內容|广告|広告|プロモーション|프로모션|ได้รับการโปรโมท|الترويج|مُروَّج|مروج)';"
        "var liPromoRe=new RegExp('^[\\\\u00b7\\\\u2022|\\\\s]*(?:'+liPromoWord+'(?:\\\\s*[\\\\u00b7\\\\u2022|\\\\u2013\\\\u2014-]\\\\s*(?:[\\\\d,.]+[KMB]?\\\\s*followers?|Ad|Edited|Sponsored|Promoted|Easy Apply|Actively recruiting|\\\\d+[mhdw]|))?|[\\\\d,.]+[KMB]?\\\\s*followers?\\\\s*[\\\\u00b7\\\\u2022|\\\\u2013\\\\u2014-]\\\\s*'+liPromoWord+'|(?:Promoted|Sponsored|Sponsorisé|Gesponsert|Promocionado|Patrocinado|Sponsorizzato|Gepromoot)\\\\s+(?:by|par|von|por|da|door)\\\\s+.{1,80})[\\\\u00b7\\\\u2022|\\\\s]*$','i');"
        "var xPromoRe=/^(?:Ad|Ads|Promoted(?:\\s+Post|\\s+by\\s+.{1,80})?|Sponsored(?:\\s+by\\s+.{1,80})?|Anzeige|Gesponsert|Sponsorisé|Promocionado|Patrocinado|Patrocinat|Sponsorizzato|Gepromoot|Promowane|Promowany\\s+Post|Promovido|Promovat|Post\\s+promovat|Реклама|Uitgelicht|Sponsorlu|Promotert|Promoveret|Sponsrad|Mainostettu|Sponzorováno|Ajánlott|Προωθημένο|Dipromosikan|Được\\s+quảng\\s+bá|推廣|推广|推薦|推荐|プロモーション|プロモポスト|프로모션|광고|ประชาสัมพันธ์|प्रचारित|বিজ্ঞাপিত|مُروَّج|مروج|إعلان|מקודם|Publicidad|Publicité)$/i;"
        "if(isX){"
            "var xEntryIdAd=/^(?:promoted[-_]|promotedTweet-|tweet-promoted-)|-promoted-(?:tweet|item|trend|user|account|module)/i;"
            "var xQuickRe=/promotedMetadata|promoted_content|PromotedTweet|prerollMetadata|\"preroll\"|promoted[-_](?:tweet|trend|account|user|item)|promotedTweet-/i;"
            "var isXApiUrl=function(u){try{var p=new URL(u,location.href);return (under(p.hostname,'x.com')||under(p.hostname,'twitter.com'))&&/^\\/i\\/api\\/(?:graphql|2|1\\.1)\\//i.test(p.pathname);}catch(_){return false;}};"
            "var isXCursor=function(x){"
                "if(!x||typeof x!=='object')return false;"
                "if(typeof x.entryId==='string'&&/^cursor-/i.test(x.entryId))return true;"
                "var c=x.content;return !!(c&&(c.entryType==='TimelineTimelineCursor'||c.cursorType||c.operation?.cursor));"
            "};"
            "var isXAdObj=function(x){"
                "if(!x||typeof x!=='object'||isXCursor(x))return false;"
                "if(typeof x.entryId==='string'&&xEntryIdAd.test(x.entryId))return true;"
                "if(x.promotedMetadata||x.promoted_content)return true;"
                "var c=x.content,ic=x.itemContent||(c&&c.itemContent)||(x.item&&x.item.itemContent)||(c&&c.item&&c.item.content);"
                "if(ic&&(ic.promotedMetadata||ic.tweet?.promotedMetadata||ic.user?.promotedMetadata||ic.trend?.promotedMetadata||ic.tweetDisplayType==='PromotedTweet'))return true;"
                "var cei=(c&&c.clientEventInfo)||(ic&&ic.clientEventInfo)||(x.item&&x.item.clientEventInfo);"
                "if(cei&&typeof cei.component==='string'&&/promoted/i.test(cei.component))return true;"
                "return false;"
            "};"
            "var pruneX=function(root){"
                "if(off()||!root||typeof root!=='object')return root;"
                "var seen=new WeakSet(),removed=0;"
                "var walk=function(o,d){"
                    "if(!o||typeof o!=='object'||d>24||seen.has(o))return;"
                    "seen.add(o);"
                    "if(Array.isArray(o)){"
                        "for(var i=o.length-1;i>=0;i--){"
                            "var it=o[i];"
                            "if(isXAdObj(it)){o.splice(i,1);removed++;continue;}"
                            "if(it&&typeof it==='object'){"
                                "if(it.type==='TimelineReplaceEntry'&&isXAdObj(it.entry)){o.splice(i,1);removed++;continue;}"
                                "var items=it.content&&Array.isArray(it.content.items)?it.content.items:null;"
                                "var had=items?items.length:0;"
                                "walk(it,d+1);"
                                "if(had>0&&items.length===0){o.splice(i,1);continue;}"
                            "}"
                        "}"
                        "return;"
                    "}"
                    "if(o.preroll&&typeof o.preroll==='object'){delete o.preroll;removed++;}"
                    "if(o.prerollMetadata&&typeof o.prerollMetadata==='object'){delete o.prerollMetadata;removed++;}"
                    "var keys=Object.keys(o);"
                    "for(var j=0;j<keys.length;j++){var val=o[keys[j]];if(val&&typeof val==='object')walk(val,d+1);}"
                "};"
                "walk(root,0);if(removed){count+=removed;post();}return root;"
            "};"
            "var origXParse=JSON.parse;"
            "var pruneXText=function(txt){"
                "if(off()||typeof txt!=='string'||!xQuickRe.test(txt))return txt;"
                "try{var obj=origXParse(txt);var before=count;pruneX(obj);return count>before?JSON.stringify(obj):txt;}catch(_){return txt;}"
            "};"
            "JSON.parse=function(text,reviver){"
                "var v=origXParse.apply(this,arguments);"
                "if(reviver||typeof text!=='string'||!xQuickRe.test(text))return v;"
                "try{return pruneX(v);}catch(_){return v;}"
            "};"
            "if(typeof Response!=='undefined'){"
                "if(Response.prototype.json){"
                    "var origXRJson=Response.prototype.json;"
                    "Response.prototype.json=function(){var p=origXRJson.apply(this,arguments);return isXApiUrl(this.url)?p.then(pruneX):p;};"
                "}"
                "if(Response.prototype.text){"
                    "var origXRText=Response.prototype.text;"
                    "Response.prototype.text=function(){var p=origXRText.apply(this,arguments);return isXApiUrl(this.url)?p.then(pruneXText):p;};"
                "}"
            "}"
            "if(typeof XMLHttpRequest!=='undefined')try{"
                "var origXOpen=XMLHttpRequest.prototype.open;"
                "XMLHttpRequest.prototype.open=function(m,u){this.__ckXUrl=typeof u==='string'?u:'';this.__ckXRaw=null;this.__ckXClean=null;this.__ckXObj=null;return origXOpen.apply(this,arguments);};"
                "var xRtDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'responseText');"
                "if(xRtDesc&&xRtDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'responseText',{configurable:true,get:function(){"
                        "var txt=xRtDesc.get.call(this);"
                        "if(!off()&&this.__ckXUrl&&isXApiUrl(this.__ckXUrl)&&typeof txt==='string'){"
                            "if(this.__ckXRaw===txt)return this.__ckXClean;"
                            "this.__ckXRaw=txt;this.__ckXClean=pruneXText(txt);return this.__ckXClean;"
                        "}"
                        "return txt;"
                    "}});"
                "}"
                "var xResDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'response');"
                "if(xResDesc&&xResDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'response',{configurable:true,get:function(){"
                        "var val=xResDesc.get.call(this);"
                        "if(!off()&&this.__ckXUrl&&isXApiUrl(this.__ckXUrl)){"
                            "if(typeof val==='string'){"
                                "if(this.__ckXRaw===val)return this.__ckXClean;"
                                "this.__ckXRaw=val;this.__ckXClean=pruneXText(val);return this.__ckXClean;"
                            "}"
                            "if(val&&typeof val==='object'&&this.responseType==='json'){"
                                "if(this.__ckXObj!==val){this.__ckXObj=val;try{pruneX(val);}catch(_){}}"
                            "}"
                        "}"
                        "return val;"
                    "}});"
                "}"
            "}catch(_){}"
        "}"
        "if(isLI){"
            "var liQuickRe=/urn:li:(?:sponsored|fsd_ad|fs_ad|ad[:_(])|sponsoredContent|isSponsored|adMetadata|PROMOTED|\"Promoted\"|\"Sponsored\"/i;"
            "var liUrnAdRe=/urn:li:(?:sponsored|fsd_ad|fs_ad|ad[:_(])/i;"
            "var isLIApiUrl=function(u){try{var p=new URL(u,location.href);return under(p.hostname,'linkedin.com')&&/^\\/voyager\\/api\\/(?:graphql|feed\\/|jobs\\/|search\\/)/i.test(p.pathname)&&!/messaging|notification|setting|preference/i.test(p.pathname+p.search);}catch(_){return false;}};"
            "var isLISponsoredEnt=function(e){"
                "if(!e||typeof e!=='object')return false;"
                "if(typeof e.entityUrn==='string'&&liUrnAdRe.test(e.entityUrn))return true;"
                "if(typeof e.urn==='string'&&liUrnAdRe.test(e.urn))return true;"
                "if(e.metadata&&e.metadata.isSponsored===true)return true;"
                "if(e.isSponsored===true||e.adMetadata||e.sponsoredContent)return true;"
                "var sub=e.actor&&e.actor.subDescription&&typeof e.actor.subDescription.text==='string'?e.actor.subDescription.text.trim():'';"
                "if(sub&&liPromoRe.test(sub))return true;"
                "var desc=e.actor&&e.actor.description&&typeof e.actor.description.text==='string'?e.actor.description.text.trim():'';"
                "if(desc&&liPromoRe.test(desc))return true;"
                "if(Array.isArray(e.footerItems)&&e.footerItems.some(function(fi){return fi&&(fi.type==='PROMOTED'||(fi.text&&typeof fi.text.text==='string'&&liPromoRe.test(fi.text.text.trim())));}))return true;"
                "return false;"
            "};"
            "var pruneLI=function(root){"
                "if(off()||!root||typeof root!=='object')return root;"
                "var bad=new Set(),seen=new WeakSet(),removed=0;"
                "if(Array.isArray(root.included)){"
                    "for(var i=0;i<root.included.length;i++){"
                        "var e=root.included[i];"
                        "if(isLISponsoredEnt(e)){"
                            "if(typeof e.entityUrn==='string')bad.add(e.entityUrn);"
                            "if(typeof e.urn==='string')bad.add(e.urn);"
                        "}"
                    "}"
                    "for(var i=0;i<root.included.length;i++){"
                        "var e=root.included[i];if(!e||typeof e!=='object')continue;"
                        "var ref=e['*update']||e.updateUrn||e['*jobPostingCard'];"
                        "if(typeof ref==='string'&&(bad.has(ref)||liUrnAdRe.test(ref))&&typeof e.entityUrn==='string')bad.add(e.entityUrn);"
                    "}"
                "}"
                "var isBadItem=function(it){"
                    "if(typeof it==='string')return bad.has(it)||liUrnAdRe.test(it);"
                    "if(it&&typeof it==='object'){"
                        "if(isLISponsoredEnt(it))return true;"
                        "var ref=it['*update']||it.updateUrn||it.entityUrn||it.urn||it['*jobPostingCard'];"
                        "if(typeof ref==='string'&&(bad.has(ref)||liUrnAdRe.test(ref)))return true;"
                    "}"
                    "return false;"
                "};"
                "var walk=function(o,d){"
                    "if(!o||typeof o!=='object'||d>18||seen.has(o))return;"
                    "seen.add(o);"
                    "if(Array.isArray(o)){for(var i=0;i<o.length;i++)walk(o[i],d+1);return;}"
                    "var keys=Object.keys(o);"
                    "for(var j=0;j<keys.length;j++){"
                        "var k=keys[j],val=o[k];"
                        "if(k==='included')continue;"
                        "if((k==='elements'||k==='*elements')&&Array.isArray(val)){"
                            "for(var m=val.length-1;m>=0;m--){if(isBadItem(val[m])){val.splice(m,1);removed++;}}"
                        "}"
                        "if(val&&typeof val==='object')walk(val,d+1);"
                    "}"
                "};"
                "walk(root,0);if(removed){count+=removed;post();}return root;"
            "};"
            "var origLIParse=JSON.parse;"
            "var pruneLIText=function(txt){"
                "if(off()||typeof txt!=='string'||!liQuickRe.test(txt))return txt;"
                "try{var obj=origLIParse(txt);var before=count;pruneLI(obj);return count>before?JSON.stringify(obj):txt;}catch(_){return txt;}"
            "};"
            "JSON.parse=function(text,reviver){"
                "var v=origLIParse.apply(this,arguments);"
                "if(reviver||typeof text!=='string'||!liQuickRe.test(text)||/^\\/(notifications|messaging|mypreferences|psettings|settings)(\\/|$)/i.test(location.pathname))return v;"
                "try{return pruneLI(v);}catch(_){return v;}"
            "};"
            "if(typeof Response!=='undefined'){"
                "if(Response.prototype.json){"
                    "var origLIRJson=Response.prototype.json;"
                    "Response.prototype.json=function(){var p=origLIRJson.apply(this,arguments);return isLIApiUrl(this.url)?p.then(pruneLI):p;};"
                "}"
                "if(Response.prototype.text){"
                    "var origLIRText=Response.prototype.text;"
                    "Response.prototype.text=function(){var p=origLIRText.apply(this,arguments);return isLIApiUrl(this.url)?p.then(pruneLIText):p;};"
                "}"
            "}"
            "if(typeof XMLHttpRequest!=='undefined')try{"
                "var origLIOpen=XMLHttpRequest.prototype.open;"
                "XMLHttpRequest.prototype.open=function(m,u){this.__ckLIUrl=typeof u==='string'?u:'';this.__ckLIRaw=null;this.__ckLIClean=null;this.__ckLIObj=null;return origLIOpen.apply(this,arguments);};"
                "var liRtDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'responseText');"
                "if(liRtDesc&&liRtDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'responseText',{configurable:true,get:function(){"
                        "var txt=liRtDesc.get.call(this);"
                        "if(!off()&&this.__ckLIUrl&&isLIApiUrl(this.__ckLIUrl)&&typeof txt==='string'){"
                            "if(this.__ckLIRaw===txt)return this.__ckLIClean;"
                            "this.__ckLIRaw=txt;this.__ckLIClean=pruneLIText(txt);return this.__ckLIClean;"
                        "}"
                        "return txt;"
                    "}});"
                "}"
                "var liResDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'response');"
                "if(liResDesc&&liResDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'response',{configurable:true,get:function(){"
                        "var val=liResDesc.get.call(this);"
                        "if(!off()&&this.__ckLIUrl&&isLIApiUrl(this.__ckLIUrl)){"
                            "if(typeof val==='string'){"
                                "if(this.__ckLIRaw===val)return this.__ckLIClean;"
                                "this.__ckLIRaw=val;this.__ckLIClean=pruneLIText(val);return this.__ckLIClean;"
                            "}"
                            "if(val&&typeof val==='object'&&this.responseType==='json'){"
                                "if(this.__ckLIObj!==val){this.__ckLIObj=val;try{pruneLI(val);}catch(_){}}"
                            "}"
                        "}"
                        "return val;"
                    "}});"
                "}"
            "}catch(_){}"
        "}"
    );
    ck_buf_append(&b,
        "var feedAttr='data-ck-shield-feed',cellAttr='data-ck-shield-cell',marked='['+feedAttr+']';"
        "var tweet='article[data-testid=\"tweet\"]',trend='[data-testid=\"trend\"]';"
        "var xCell='[data-testid=\"UserCell\"],[data-testid=\"eventHero\"],[id^=\"urt\"]>ul>li,div[role=\"article\"]';"
        "var xSide='aside,[data-testid=\"sidebarColumn\"] section,[data-testid=\"sidebarColumn\"] div[role=\"region\"]';"
        "var xCellWrap='[data-testid=\"cellInnerDiv\"]>div',placement='[data-testid=\"placementTracking\"]';"
        "var xCard=tweet+','+trend+','+xCell+','+xSide+','+xCellWrap;"
        "var liUpdates='.feed-shared-update-v2,.occludable-update,[data-view-name=\"feed-full-update\"],[data-urn^=\"urn:li:activity\"],'+"
            "'div[data-testid=\"mainFeed\"]>div[data-display-contents=\"true\"],[componentkey*=\"MAIN_FEED_\"]>div[data-display-contents=\"true\"],'+"
            "'.jobs-search-results__list-item,.scaffold-layout__list-item,.job-card-container,.job-card-list,[data-job-id],[data-occludable-job-id],[data-view-name=\"job-card\"],'+"
            "'.msg-conversation-listitem';"
        "var sponsored='[data-urn^=\"urn:li:sponsored\" i],[data-urn*=\"urn:li:sponsored\" i],[data-id*=\"urn:li:sponsored\" i],[componentkey*=\"urn:li:sponsored\" i],'+"
            "'[data-sponsored-tracking-url],[data-is-sponsored=\"true\"],article[data-is-sponsored=\"true\"],li[data-is-sponsored=\"true\"],[data-view-name*=\"feed-ad\" i],[data-ad-banner]';"
        "var liRail='aside section,.scaffold-layout__aside section,.scaffold-layout__aside .artdeco-card,[data-testid=\"rightRail\"] section';"
        "var liOwners=liUpdates+',[role=\"listitem\"]',liCard=liOwners+',[componentkey],'+sponsored+','+liRail;"
        "var feedSel=(isX?xCard:liCard)+','+marked;"
        "var liDisclosure='.update-components-actor__sub-description,.update-components-actor__sub-description--tla,.update-components-actor__description,'+"
            "'.feed-shared-actor__sub-description,.feed-shared-actor__description,.job-card-container__footer-item,'+"
            "'.job-card-container__footer-job-state,.job-card-list__promotion-label,.job-card-list__footer-wrapper li,.job-card-container__footer-wrapper li,'+"
            "'.msg-conversation-card__pill,.msg-s-message-list__sponsored-label,[data-view-name=\"feed-promotion-label\"],[data-view-name=\"job-card-promotion-label\"],[data-test-promoted-label]';"
        "var liFeedCtx='[data-testid=\"mainFeed\"],[componentkey*=\"MAIN_FEED_\"],[componentkey*=\"FeedType_\"],.scaffold-layout__main,.core-rail,.scaffold-layout__list,.jobs-search-results-list,.jobs-search-two-pane__results,.search-results-container,.reusable-search__entity-result-list,.msg-overlay-list-bubble__conversations-list,.msg-conversations-container__conversations-list';"
        "var xDisclosure='[data-testid=\"promotedIndicator\"],[data-testid=\"socialContext\"],[data-testid=\"adLabel\"],[data-testid=\"promotedLabel\"],'+"
            "'[class*=\"data-ad-disclosure\"],[id$=\"-promoted\"],[aria-label=\"Promoted\"],[aria-label=\"Ad\"]';"
        "var xAdMarks='[data-testid$=\"-impression-pixel\"],[class*=\"data-ad-disclosure\"],[id$=\"-promoted\"],a[href*=\"?twclid=\"],a[href*=\"&twclid=\"],a[href*=\"src=promoted_trend_click\"],[data-href*=\"src=promoted_trend_click\"],a[aria-label=\"Follow the action\"]';"
        "var xPromoSvg='svg path[d$=\"10H8.996V8h7v7z\"],svg path[d*=\"M19.498 3h-15c-1.381\"]';"
        // A component can be a small actor/footer inside a card. A prior hide marker
        // is never a boundary: it may belong to yesterday's contents of the node.
        "var dormant='[hidden],template,[inert],[aria-hidden=\"true\"]';"
        "var protectedBase='nav,[role=\"navigation\"],[role=\"menu\"],[role=\"menubar\"],[role=\"dialog\"],[role=\"alertdialog\"],dialog,[aria-modal=\"true\"],[contenteditable],[hidden],template,[inert]';"
        "var protectedFeed=protectedBase+',[aria-hidden=\"true\"]';"
        "var liProse='.feed-shared-update-v2__description,.update-components-text,.update-components-commentary,.feed-shared-inline-show-more-text,'+"
            "'.update-components-article__title,.comments-comment-item,.comments-comments-list,[data-view-name=\"feed-commentary\"],'+"
            "'[data-testid=\"expandable-text-box\"],[data-view-name=\"feed-update-commentary\"],.feed-shared-text,blockquote,pre,code';"
        "var liExclude='button,[role=\"button\"],'+liProse;"
        "var xExclude='[data-testid=\"User-Name\"],[data-testid=\"UserName\"],[data-testid=\"tweetText\"],[data-testid=\"UserAvatar-Container\"],'+"
            "'[data-testid=\"card.wrapper\"],[data-testid=\"cardPoll\"],[data-testid=\"tweetPhoto\"],[data-testid=\"videoPlayer\"],'+"
            "'[data-testid=\"reply\"],[data-testid=\"retweet\"],[data-testid=\"like\"],[data-testid=\"bookmark\"],time';"
        "var cleanText=function(el){"
            "var out='';"
            "var walk=function(n){"
                "if(n.nodeType===3){out+=n.data;return;}"
                "if(n.nodeType!==1)return;"
                "if(n!==el&&(n.hidden||n.style?.display==='none'||n.style?.visibility==='hidden'||n.style?.opacity==='0'||n.style?.fontSize==='0px'||n.matches('.visually-hidden,.sr-only,.a11y-text,script,style,noscript')))return;"
                "for(var c=n.firstChild;c;c=c.nextSibling)walk(c);"
            "};"
            "walk(el);"
            "var strip=function(v){return v.replace(/[\\u200b-\\u200f\\u2060\\ufeff\\u00ad]/g,'').replace(/\\s+/g,' ').trim().normalize();};"
            "var t=strip(out);"
            "if(t)return t;"
            "return strip(el.textContent||'');"
        "};"
        "var feedOwner=function(el){"
            "if(isX){"
                "var xo=el.closest(tweet+','+trend+','+xCell+','+xSide);"
                "if(xo)return xo;"
                "return el.closest(xCellWrap);"
            "}"
            "var owner=el.closest(liOwners+',article'),component=el.closest('[componentkey]');"
            "if(owner?.matches(liOwners))return owner;"
            "if(!owner&&el.closest(liRail))return el.closest(liRail);"
            "return !owner||owner.contains(component)?component:null;"
        "};"
        // Track only the path to a matching disclosure. The owner may already
        // be hidden by our own marker, so neither test it nor require layout.
        "var disclosurePath=new WeakSet();"
        "var disclosed=function(el,card){"
            "var active=true;"
            "for(var n=el;n&&n!==card;n=n.parentElement){"
                "disclosurePath.add(n);"
                "var cs=getComputedStyle(n);if(cs.display==='none'||cs.visibility==='hidden')active=false;"
            "}"
            "return active;"
        "};"
        "var disclosure=function(card,sel,re,exclude,allowAriaHiddenLeaf){"
            "var prot=allowAriaHiddenLeaf?protectedBase:protectedFeed;"
            "for(var el of card.querySelectorAll(sel)){"
                "if(el.closest(prot+(exclude?','+exclude:''))||feedOwner(el)!==card)continue;"
                "if(allowAriaHiddenLeaf&&el.parentElement&&el.parentElement!==card&&el.parentElement.closest('[aria-hidden=\"true\"]')&&!el.parentElement.matches(liDisclosure))continue;"
                "if(re){"
                    "var al=(el.getAttribute('aria-label')||'').trim().normalize();"
                    "var tx=cleanText(el);"
                    "if(!al&&!tx){"
                        "var ps=function(p){var c=getComputedStyle(el,p).content;return c&&c!=='none'&&c!=='normal'?c.replace(/^[\"']|[\"']$/g,'').trim().normalize():'';};"
                        "tx=ps('::before')||ps('::after');"
                    "}"
                    "if((!al||!re.test(al))&&(!tx||!re.test(tx)))continue;"
                "}"
                "if(disclosed(el,card))return true;"
            "}"
            "return false;"
        "};"
        "var excludedRoute=function(){return isLI&&/^\\/(notifications|mypreferences|psettings|settings)(\\/|$)/i.test(location.pathname);};"
        "var isMessagingRoute=function(){return isLI&&/^\\/messaging(\\/|$)/i.test(location.pathname);};"
        "var isLIRealFeedCard=function(card){return !card.matches('.msg-conversation-listitem')&&(card.matches(liUpdates)||!!card.closest(liFeedCtx));};"
        "var feedReason=function(card){"
            "for(var n=card;n;n=n.getRootNode().host)if(n.closest(protectedFeed))return '';"
            "if(card.querySelector('dialog[open]'))return '';"
            "if(isX){"
                "if(card.matches(tweet+','+trend+','+xCell)){"
                    "if(card.closest(placement)||card.querySelector(placement))return 'placement';"
                    "for(var am of card.querySelectorAll(xAdMarks))if(!am.closest(protectedBase)&&feedOwner(am)===card)return 'admark';"
                    "for(var sv of card.querySelectorAll(xPromoSvg))if(!sv.closest(protectedBase+','+xExclude)&&feedOwner(sv)===card&&disclosed(sv,card))return 'icon';"
                    "var ex=card.matches(trend+',[data-testid=\"UserCell\"],[data-testid=\"eventHero\"]')?xExclude:'a,[role=\"link\"],'+xExclude;"
                    "if(disclosure(card,xDisclosure,xPromoRe,ex,true))return 'disclosure';"
                    "for(var sp of card.querySelectorAll('span,div')){"
                        "if(sp.childElementCount>2||sp.closest(protectedBase+','+ex)||sp.querySelector(ex)||feedOwner(sp)!==card)continue;"
                        "var stx=cleanText(sp);"
                        "if(stx&&stx.length<=60&&xPromoRe.test(stx)&&disclosed(sp,card))return 'disclosure';"
                    "}"
                "}else if(card.matches(xCellWrap)){"
                    "if(card.querySelector(tweet+','+trend+','+xCell))return '';"
                    "if(card.querySelector(placement+','+xAdMarks))return 'placement';"
                    "for(var hd of card.querySelectorAll('h2,span')){"
                        "if(hd.childElementCount>2||hd.closest(protectedBase))continue;"
                        "if(/^(?:Promoted Post|Promowany Post|Post promovat|プロモポスト)$/i.test(cleanText(hd))&&disclosed(hd,card))return 'disclosure';"
                    "}"
                    "var ct=card.textContent.trim();"
                    "if(ct.length<360&&!card.querySelector('nav,[role=\"navigation\"],form,input,textarea')&&/(?:Subscribe to Premium|Upgrade to Premium|Go ad-free)/i.test(ct)&&/(?:Get rid of ads|ad-free|unlock|subscribe)/i.test(ct))return 'premium';"
                "}else if(card.matches(xSide)&&!card.querySelector('article,main')){"
                    "var txt=card.textContent.trim();"
                    "if(txt.length<420&&/(?:Subscribe to Premium|Upgrade to Premium|Try Premium|Ad-free)/i.test(txt)&&/(?:Get rid of ads|unlock|subscribe|revenue|experience)/i.test(txt))return 'premium';"
                "}"
            "}else if(isLI&&!excludedRoute()&&card.matches(liCard)){"
                "if(isMessagingRoute()&&!card.matches('.msg-conversation-listitem'))return '';"
                "if(card.matches(liRail)&&!card.matches(liOwners)){"
                    "if(card.querySelector('iframe[title=\"Advertisement\" i],iframe[componentkey$=\"_ad\"],.ad-banner,.ad-banner-container,[data-ad-banner]'))return 'rail-ad';"
                    "for(var rb of card.querySelectorAll('span,p,div')){"
                        "if(rb.childElementCount>1||rb.closest(protectedBase+','+liExclude))continue;"
                        "if(/^(?:Ad|Promoted|Sponsored)$/i.test(cleanText(rb))&&disclosed(rb,card))return 'rail-ad';"
                    "}"
                    "return '';"
                "}"
                "if(card.matches(sponsored)&&!card.closest(liExclude)&&(card.matches(liOwners)||!feedOwner(card)?.matches(liOwners)))return 'sponsored';"
                "if(card.matches(liOwners)&&disclosure(card,sponsored,null,liExclude,false))return 'sponsored';"
                "if(disclosure(card,liDisclosure,liPromoRe,liExclude,true))return 'promotion';"
                "if(isLIRealFeedCard(card)){"
                    "for(var al of card.querySelectorAll('a[href*=\"/ad/\"],a[href*=\"li_fat_id=\"]'))if(!al.closest(protectedBase+','+liProse)&&feedOwner(al)===card&&disclosed(al,card))return 'sponsored';"
                    "for(var el of card.querySelectorAll('p,span,li,div')){"
                        "if(el.childElementCount>2||el.closest(protectedBase+','+liExclude)||el.querySelector(liProse)||feedOwner(el)!==card)continue;"
                        "if(el.parentElement&&el.parentElement!==card&&el.parentElement.closest('[aria-hidden=\"true\"]')&&!el.parentElement.matches(liDisclosure))continue;"
                        "var lt=cleanText(el);"
                        "if(lt&&lt.length<=90&&liPromoRe.test(lt)&&disclosed(el,card))return 'promotion';"
                    "}"
                "}"
            "}"
            "return '';"
        "};"
        "var visitMatches=function(root,selector,fn){"
            "if(!root.isConnected||!root.querySelectorAll)return;"
            "if(root.matches?.(selector))fn(root);root.querySelectorAll(selector).forEach(fn);"
        "};"
        "var cellExclusive=function(w){"
            "if(!w.querySelector(marked))return false;"
            "if(isLI)return w.querySelectorAll('[role=\"listitem\"]').length<=1;"
            "var cell=w.closest('[data-testid=\"cellInnerDiv\"]');"
            "return !!cell&&!cell.querySelector('nav,[role=\"navigation\"]')&&cell.querySelectorAll(tweet+','+trend+','+xCell).length<=1;"
        "};"
        "var syncXCell=function(card,hide){"
            "if(isLI&&card.matches('[role=\"listitem\"]')){"
                "var dc=card.parentElement;"
                "if(dc&&dc.matches('div[data-display-contents=\"true\"]')){"
                    "if(hide&&cellExclusive(dc))dc.setAttribute(cellAttr,'');"
                    "else if(!cellExclusive(dc))dc.removeAttribute(cellAttr);"
                "}"
                "return;"
            "}"
            "if(!isX||!card.matches(tweet+','+trend+','+xCell))return;"
            "var cell=card.closest('[data-testid=\"cellInnerDiv\"]');if(!cell)return;"
            "var wrap=card;while(wrap.parentElement&&wrap.parentElement!==cell)wrap=wrap.parentElement;"
            "if(wrap===card||wrap.parentElement!==cell)return;"
            "if(hide&&cellExclusive(wrap))wrap.setAttribute(cellAttr,'');"
            "else if(!cellExclusive(wrap))wrap.removeAttribute(cellAttr);"
        "};"
        "var feedQueue=new Set(),feedTimer=0,routeDirty=false,excluded=excludedRoute(),lastPath=location.pathname;"
        "var feedRoots=new Map(),shadowStyles=new WeakMap(),rootsChanged=function(){};"
        "var scanFeed=function(n){if(isX||isLI)visitMatches(n,feedSel,function(card){feedQueue.add(card);});};"
        "var flushFeed=function(){"
            "feedTimer=0;injectCss();"
            "if(routeDirty){routeDirty=false;for(var root of feedRoots.keys())scanFeed(root);}"
            "if(!off()){"
                "feedQueue.forEach(function(card){"
                    "if(!card.isConnected)return;"
                    "var old=card.getAttribute(feedAttr),reason=feedReason(card);"
                    "if(reason&&old!==reason){card.setAttribute(feedAttr,reason);syncXCell(card,true);if(!old)count++;}"
                    "else if(!reason){if(old)card.removeAttribute(feedAttr);syncXCell(card,false);}"
                "});"
                "for(var root of feedRoots.keys())root.querySelectorAll('['+cellAttr+']').forEach(function(w){if(!cellExclusive(w))w.removeAttribute(cellAttr);});"
            "}"
            "feedQueue.clear();post();"
        "};"
        "var scheduleFeed=function(){if(!feedTimer&&(routeDirty||feedQueue.size))feedTimer=setTimeout(flushFeed,50);};"
        "var routeChanged=function(){"
            "var next=excludedRoute(),path=location.pathname;"
            "if(!feedRoots.size||(excluded===next&&lastPath===path))return;"
            "excluded=next;lastPath=path;routeDirty=true;scheduleFeed();"
        "};"
        "if(isLI||isX){"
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
                "isX?['data-testid','href','data-href','id']:['componentkey','data-urn','data-id','data-view-name','data-job-id','data-occludable-job-id','data-is-sponsored','data-sponsored-tracking-url','data-display-contents'])};"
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
                "if((!attr||card!==target)&&card.matches(isX?tweet+','+trend+','+xCell:liOwners))break;"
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
                "else{"
                    "if(root.host&&shadowStyles.has(root)&&!shadowStyles.get(root).isConnected)root.append(shadowStyles.get(root));"
                    "root.querySelectorAll('['+cellAttr+']').forEach(function(w){if(!cellExclusive(w))w.removeAttribute(cellAttr);});"
                "}"
            "});"
            "scheduleFeed();rootsChanged();"
        "};"
        "var watchRoot=function(root){"
            "if(feedRoots.has(root)||!root.isConnected)return;"
            "var obs=new MutationObserver(rootMutations);feedRoots.set(root,obs);"
            "if(root.host&&(isX||isLI)){"
                "var style=shadowStyles.get(root)||document.createElement('style');"
                "if(!style.isConnected){style.textContent=marked+',['+cellAttr+']{display:none!important}';root.append(style);}"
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
        "if(isX||isLI){startFeed();window.addEventListener('pageshow',startFeed);document.addEventListener('DOMContentLoaded',function(){if(!off()){routeDirty=true;scheduleFeed();}},{once:true});}"
        "window.addEventListener('pagehide',stopFeed);"

        "if(isYT){"
        // Rules & SponsorBlock config computed natively in Clack (clackium_youtube.cl) with live uAssets sync.
            "var ytR=(YB&&YB.rules)||{};"
            "var sbCfg=(YB&&YB.sponsorblock)||{enabled:true,showNotice:true};"
            "var adKeys=Array.isArray(ytR.adKeys)&&ytR.adKeys.length?ytR.adKeys:['adPlacements','playerAds','adSlots','adBreakHeartbeatParams','adBreaks','adParams','adSafetyReason','adThrottling','legacyImportant'];"
            "var repKeys=Array.isArray(ytR.replaceKeys)&&ytR.replaceKeys.length?ytR.replaceKeys:['adPlacements','adSlots','playerAds'];"
            "var adRenderers=Array.isArray(ytR.adRenderers)&&ytR.adRenderers.length?ytR.adRenderers:['adSlotRenderer','promotedSparklesWebRenderer','promotedSparklesTextSearchRenderer','promotedVideoRenderer','displayAdRenderer','inFeedAdLayoutRenderer','brandVideoShelfRenderer','brandVideoSingletonRenderer','bannerPromoRenderer','statementBannerRenderer','mealbarPromoRenderer','primetimePromoRenderer','compactPromotedItemRenderer','compactPromotedVideoRenderer','searchPyvRenderer','videoDisplayFullButtonedRenderer'];"
            "var adElems=Array.isArray(ytR.adElements)&&ytR.adElements.length?ytR.adElements:['ytd-ad-slot-renderer','ytd-in-feed-ad-layout-renderer','ytd-display-ad-renderer','ytd-promoted-sparkles-web-renderer','ytd-promoted-sparkles-text-search-renderer','ytd-promoted-video-renderer','ytd-banner-promo-renderer','ytd-statement-banner-renderer','ytd-brand-video-shelf-renderer','ytd-brand-video-singleton-renderer','ytd-companion-slot-renderer','ytd-action-companion-ad-renderer','ytd-primetime-promo-renderer','ytd-enforcement-message-view-model','ytm-ad-slot-renderer','ytm-promoted-sparkles-web-renderer','ytm-promoted-video-renderer','ytm-companion-ad-renderer'];"
            "var neverHide=new Set(Array.isArray(ytR.neverHide)?ytR.neverHide:['#player-ads']);"
            "var adItem=function(x){"
                "if(!x||typeof x!=='object')return false;"
                "if(x.command&&x.command.reelWatchEndpoint&&x.command.reelWatchEndpoint.adClientParams&&x.command.reelWatchEndpoint.adClientParams.isAd)return true;"
                "var item=x?.richItemRenderer?.content||x;"
                "if(!item||typeof item!=='object')return false;"
                "for(var i=0;i<adRenderers.length;i++)if(item[adRenderers[i]])return true;"
                "return false;"
            "};"
            "var feedKeys=['contents','entries','list','twoColumnBrowseResultsRenderer','singleColumnBrowseResultsRenderer','tabs','tabRenderer','content',"
                "'richGridRenderer','sectionListRenderer','itemSectionRenderer','shelfRenderer','horizontalListRenderer','items',"
                "'twoColumnWatchNextResults','secondaryResults','results','continuationContents','sectionListContinuation','itemSectionContinuation',"
                "'onResponseReceivedActions','onResponseReceivedEndpoints','onResponseReceivedCommands','appendContinuationItemsAction',"
                "'reloadContinuationItemsCommand','continuationItems','watchNextResponse','playerResponse'];"
            "var pruneYT=function(v){"
                "if(off()||!v||typeof v!=='object')return v;"
                "var removed=false,budget=2400;"
                "var strip=function(obj){"
                    "if(!obj||typeof obj!=='object')return;"
                    "for(var ki=0;ki<adKeys.length;ki++){var key=adKeys[ki];if(Object.prototype.hasOwnProperty.call(obj,key)){delete obj[key];removed=true;}}"
                    "if(obj.auxiliaryUi&&obj.auxiliaryUi.messageRenderers){"
                        "var mr=obj.auxiliaryUi.messageRenderers;"
                        "if(mr.bkaEnforcementMessageViewModel){delete mr.bkaEnforcementMessageViewModel;removed=true;}"
                        "if(mr.enforcementMessageViewModel){delete mr.enforcementMessageViewModel;removed=true;}"
                    "}"
                "};"
                "var visit=function(obj,depth){"
                    "if(--budget<0||!obj||typeof obj!=='object'||depth>16)return;"
                    "if(Array.isArray(obj)){"
                        "for(var i=obj.length-1;i>=0&&budget>0;i--){"
                            "if(adItem(obj[i])){obj.splice(i,1);removed=true;budget--;}"
                            "else{strip(obj[i]);visit(obj[i],depth+1);}"
                        "}"
                    "}else{"
                        "for(var fk=0;fk<feedKeys.length;fk++){var k=feedKeys[fk];if(obj[k])visit(obj[k],depth+1);}"
                    "}"
                "};"
                "try{"
                    "if(Array.isArray(v)){visit(v,0);}"
                    "else{"
                        "var feed=v.contents||v.entries||v.continuationContents||v.onResponseReceivedActions||v.onResponseReceivedEndpoints||v.onResponseReceivedCommands||v.watchNextResponse;"
                        "if(v.videoDetails||v.playabilityStatus||v.streamingData||v.responseContext||v.auxiliaryUi||feed)strip(v);"
                        "if(v.playerResponse)strip(v.playerResponse);"
                        "if(feed)visit(v,0);"
                    "}"
                "}catch(_){}"
                "if(removed){count++;post();}return v;"
            "};"
            // Document-start traps on ytInitialPlayerResponse & ytInitialData (uBlock json-prune parity for SSR HTML)
            "var trapYTGlobal=function(name){"
                "try{"
                    "var cur=window[name];if(cur&&typeof cur==='object')cur=pruneYT(cur);"
                    "Object.defineProperty(window,name,{configurable:true,enumerable:true,"
                        "get:function(){return cur;},"
                        "set:function(val){cur=(val&&typeof val==='object')?pruneYT(val):val;}});"
                "}catch(_){}"
            "};"
            "trapYTGlobal('ytInitialPlayerResponse');trapYTGlobal('ytInitialData');"
            "var ytQuickRe=new RegExp('(?:\"(?:'+adKeys.concat(adRenderers).join('|')+'|adClientParams|bkaEnforcementMessageViewModel)\")\\\\s*:');"
            "var ytRepRe=new RegExp('\"('+repKeys.join('|')+')\"\\\\s*:','g');"
            "var ytApiPath=/^\\/youtubei\\/v\\d+\\/(player|browse|next|search|get_watch|reel\\/reel_watch_sequence)$/;"
            "var isYTApiUrl=function(u){try{var p=new URL(u,location.href);return under(p.hostname,'youtube.com')&&ytApiPath.test(p.pathname);}catch(_){return false;}};"
            "var origParse=JSON.parse;"
            "JSON.parse=function(text,reviver){"
                "var v=origParse.apply(this,arguments);"
                "if(reviver||typeof text!=='string'||!ytQuickRe.test(text))return v;"
                "return pruneYT(v);"
            "};"
            // Wrap Response.prototype.json AND Response.prototype.text (uBlock trusted-rpfr parity for /get_watch & /player)
            "if(typeof Response!=='undefined'){"
                "if(Response.prototype.json){"
                    "var origRJson=Response.prototype.json;"
                    "Response.prototype.json=function(){"
                        "var parsed=origRJson.apply(this,arguments);"
                        "if(isYTApiUrl(this.url))return parsed.then(pruneYT);"
                        "return parsed;"
                    "};"
                "}"
                "if(Response.prototype.text){"
                    "var origRText=Response.prototype.text;"
                    "Response.prototype.text=function(){"
                        "var p=origRText.apply(this,arguments);"
                        "if(isYTApiUrl(this.url))return p.then(function(txt){"
                            "if(off()||typeof txt!=='string'||!ytRepRe.test(txt))return txt;"
                            "ytRepRe.lastIndex=0;count++;post();return txt.replace(ytRepRe,'\"no_$1\":');"
                        "});"
                        "return p;"
                    "};"
                "}"
            "}"
            // Wrap XMLHttpRequest for /youtubei/v1/(player|get_watch|browse|next|search|reel) (uBlock trusted-replace-xhr-response parity)
            "if(typeof XMLHttpRequest!=='undefined'){"
                "try{"
                    "var origOpen=XMLHttpRequest.prototype.open;"
                    "XMLHttpRequest.prototype.open=function(m,u){this.__ckYtUrl=typeof u==='string'?u:'';return origOpen.apply(this,arguments);};"
                    "var rtDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'responseText');"
                    "if(rtDesc&&rtDesc.get){"
                        "Object.defineProperty(XMLHttpRequest.prototype,'responseText',{configurable:true,get:function(){"
                            "var txt=rtDesc.get.call(this);"
                            "if(!off()&&this.__ckYtUrl&&isYTApiUrl(this.__ckYtUrl)&&typeof txt==='string'&&ytRepRe.test(txt)){"
                                "ytRepRe.lastIndex=0;count++;post();return txt.replace(ytRepRe,'\"no_$1\":');"
                            "}"
                            "return txt;"
                        "}});"
                    "}"
                "}catch(_){}"
            "}"
            // Neutralize YouTube anti-adblock onAbnormalityDetected probe (uAssets quick-fixes parity)
            "try{"
                "var origThen=Promise.prototype.then;"
                "Promise.prototype.then=function(onF,onR){"
                    "if(!off()&&typeof onF==='function'&&Function.prototype.toString.call(onF).indexOf('onAbnormalityDetected')!==-1){onF=function(){};}"
                    "return origThen.call(this,onF,onR);"
                "};"
            "}catch(_){}"
            // Scoped YouTube cosmetic ad CSS (honors #player-ads bait exception from uAssets)
            "var ytCssEl=null;"
            "var injectYtCss=function(){"
                "if(off()||(ytCssEl&&ytCssEl.isConnected))return;"
                "var hideList=adElems.filter(function(e){return !neverHide.has(e);});"
                "var rules=hideList.join(',')+',#masthead-ad,ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer),ytd-rich-section-renderer:has(ytd-statement-banner-renderer),tp-yt-paper-dialog:has(ytd-enforcement-message-view-model),.ytp-ad-overlay-container,.ytp-ad-message-container,.ytp-ad-text-overlay,.ytp-ad-action-interstitial{display:none!important}';"
                "rules+='.ck-sb-previewbar{position:absolute;left:0;right:0;top:0;bottom:0;width:100%;height:100%;margin:0;padding:0;pointer-events:none;z-index:42;transform:scaleY(0.6);transition:transform .1s cubic-bezier(.4,0,1,1);overflow:visible}'+"
                    "'.ytp-delhi-modern .ck-sb-previewbar{transform:scaleY(0.667);transition:transform .2s cubic-bezier(.05,0,0,1)}'+"
                    "'.ytp-big-mode .ck-sb-previewbar{transform:translateY(-0.5px) scaleY(0.625)}'+"
                    "'.ytp-progress-bar-container:hover .ck-sb-previewbar,.ytp-progress-bar:hover .ck-sb-previewbar,.ytp-progress-bar-hover .ck-sb-previewbar,.ytp-drag .ck-sb-previewbar,.ytp-scrubbing-active .ck-sb-previewbar,.ytp-touch-mode .ck-sb-previewbar{transform:scaleY(1)!important}'+"
                    "'.ytChapteredProgressBarHost .ck-sb-previewbar,.ytProgressBarLineHost .ck-sb-previewbar,.YtChapteredProgressBarHost .ck-sb-previewbar,.YtProgressBarLineHost .ck-sb-previewbar,.YtmProgressBarProgressBarLine .ck-sb-previewbar{transform:none!important}'+"
                    "'.ck-sb-bar{position:absolute;top:0;height:100%;min-width:3px;pointer-events:none;opacity:1;border-radius:1px;box-shadow:0 0 1px rgba(0,0,0,.35)}'+"
                    "'.ck-sb-poi{position:absolute;top:-3px;width:6px;height:calc(100% + 6px);margin-left:-3px;border-radius:3px;pointer-events:none;z-index:43;box-shadow:0 0 0 1px rgba(0,0,0,.45)}'+"
                    "'.ck-sb-tip{position:absolute;bottom:calc(100% + 14px);transform:translateX(-50%);z-index:72;display:none;align-items:center;gap:6px;padding:4px 9px;border-radius:7px;background:rgba(15,15,18,.92);color:#fff;font:600 11.5px/1.15 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;white-space:nowrap;pointer-events:none;box-shadow:0 4px 14px rgba(0,0,0,.45);border:1px solid rgba(255,255,255,.16)}'+"
                    "'.ck-sb-toast{position:absolute;left:16px;bottom:68px;z-index:70;display:flex;align-items:center;gap:10px;padding:7px 12px;border-radius:10px;background:rgba(18,18,22,.88);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);color:#fff;font:500 12.5px/1.2 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;box-shadow:0 6px 20px rgba(0,0,0,.38);border:1px solid rgba(255,255,255,.14)}'+"
                    "'.ck-sb-dot{width:8px;height:8px;border-radius:50%;flex:none}'+"
                    "'.ck-sb-btn{border:0;border-radius:6px;padding:4px 9px;background:rgba(255,255,255,.16);color:#fff;font:600 12px/1 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;cursor:pointer}'+"
                    "'.ck-sb-btn:hover{background:rgba(255,255,255,.28)}'+"
                    "'.ck-sb-badge{position:absolute;top:14px;right:14px;z-index:65;display:flex;align-items:center;gap:6px;padding:5px 10px;border-radius:999px;background:rgba(18,18,22,.82);backdrop-filter:blur(10px);-webkit-backdrop-filter:blur(10px);color:#fff;font:600 11.5px/1.1 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;border:1px solid rgba(255,255,255,.14)}';"
                "ytCssEl=document.createElement('style');ytCssEl.setAttribute('data-ck-yt','1');ytCssEl.textContent=rules;"
                "(document.head||document.documentElement).appendChild(ytCssEl);"
            "};"
            "if(document.documentElement)injectYtCss();else document.addEventListener('DOMContentLoaded',injectYtCss,{once:true});"
            // Player ad-skip, SSAP (server-stitched ad) bypass, and SponsorBlock engine
            "var playerSel='#movie_player,.html5-video-player';"
            "var skipSel='.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-skip-ad-button-modern';"
            "var adOverlaySel='.ytp-ad-player-overlay,.ytp-ad-player-overlay-layout,.ytp-ad-simple-ad-badge,.ytp-ad-duration-remaining,.ytp-ad-visit-advertiser-button,.ytp-ad-text,.ytp-ad-preview-container';"
            "var adVideoSel='video.ytp-ad-video,video.ad-video,video[data-ad=\"true\"],video[data-ad-video=\"true\"],.video-ads video,.ytp-ad-video-container video';"
            "var player=null,ownedMute=null,ownedRate=null,savedRate=1,clicked=new WeakSet(),adActive=false,paused=false;"
            "var restoreMute=function(){"
                "var v=ownedMute;if(v){ownedMute=null;v.removeEventListener('volumechange',releaseMute);if(v.muted)v.muted=false;}"
                "var vr=ownedRate;if(vr){ownedRate=null;try{vr.playbackRate=savedRate||1;}catch(_){}}"
            "};"
            "var releaseMute=function(){if(ownedMute&&!ownedMute.muted)restoreMute();};"
            "var endAd=function(){var was=adActive;restoreMute();adActive=false;clicked=new WeakSet();if(was&&typeof sbEnsureMarkers==='function')sbEnsureMarkers();};"
            "var visible=function(el){"
                "return !el.closest('[hidden],[aria-hidden=\"true\"]')&&el.getClientRects().length&&getComputedStyle(el).visibility!=='hidden';"
            "};"
            "var checkAd=function(){"
                "if(off()||paused||!player?.isConnected){endAd();return;}"
                // SSAP (server-stitched ad placement) check from uAssets quick-fixes
                "try{"
                    "var st=player.getStatsForNerds?.(),pr=player.getProgressState?.();"
                    "if(st&&typeof st.debug_info==='string'&&st.debug_info.indexOf('SSAP, AD')===0&&pr&&pr.duration>0){"
                        "if(!adActive){adActive=true;count++;post();}"
                        "player.seekTo?.(pr.duration);return;"
                    "}"
                "}catch(_){}"
                "if(!player.matches('.ad-showing,.ad-interrupting')){endAd();return;}"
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
                // Modern YouTube plays pre/mid-roll ads directly in .html5-main-video; only touch it when ad overlay confirms ad state.
                "if(!v&&player.querySelector(adOverlaySel)){"
                    "var mv=player.querySelector('video.html5-main-video');"
                    "if(mv&&!mv.ended&&visible(mv))v=mv;"
                "}"
                "if(v!==ownedMute)restoreMute();"
                "if(!v)return;"
                "if(!v.muted){ownedMute=v;v.addEventListener('volumechange',releaseMute);v.muted=true;}"
                "if(!ownedRate){savedRate=v.playbackRate||1;ownedRate=v;try{v.playbackRate=16;}catch(_){}}"
                "if(!v.paused&&!v.seeking&&v.readyState>=1&&isFinite(v.duration)&&v.duration>0.5&&v.currentTime<v.duration-0.05){"
                    "try{v.currentTime=v.duration-0.05;}catch(_){}"
                "}"
            "};"
            // ---- SponsorBlock In-Page Player Bridge (data & k-anonymity API live in native Clack) ----
            "var sbVid='',sbAppliedVid='',sbReqAt=0,sbSegs=[],sbSkipped=new Set(),sbUnskipped=new Set(),sbMutedSeg=null,sbWasMuted=false;"
            "var sbToastEl=null,sbToastTimer=0,sbBadgeEl=null,sbManualUuid='',sbBarEl=null,sbBarHost=null,sbLastDur=0,sbTipEl=null,sbTipHost=null;"
            "var sbBarSel='.ytp-progress-bar,.ytChapteredProgressBarHost,.ytProgressBarLineHost,.YtChapteredProgressBarHost,.YtProgressBarLineHost,.YtmProgressBarProgressBarLine,.progress-bar-line,#progress-bar-line';"
            "var sbFindBar=function(p){"
                "var pickVis=function(root){"
                    "if(!root||!root.querySelectorAll)return null;"
                    "var list=Array.from(root.querySelectorAll(sbBarSel));"
                    "for(var i=0;i<list.length;i++){var el=list[i];if(!el.isConnected||el.closest('[hidden]'))continue;var r=el.getBoundingClientRect();if(r.width>10)return el;}"
                    "return null;"
                "};"
                "return pickVis(p)||pickVis(document)||(p&&p.querySelector(sbBarSel))||document.querySelector(sbBarSel);"
            "};"
            "var getYTVideoId=function(){"
                "try{"
                    "var p=location.pathname||'',sp=new URLSearchParams(location.search||'');"
                    "var id=sp.get('v')||'';"
                    "if(!id){var m=p.match(/^\\/(?:shorts|embed|live)\\/([A-Za-z0-9_-]{11})(?:[/?#]|$)/);if(m)id=m[1];}"
                    "if(!id&&player&&typeof player.getVideoData==='function'){"
                        "var pr=player.getBoundingClientRect();"
                        "if(pr.width>40&&pr.height>40){var vd=player.getVideoData();if(vd&&vd.video_id)id=vd.video_id;}"
                    "}"
                    "return /^[A-Za-z0-9_-]{11}$/.test(id)?id:'';"
                "}catch(_){return '';}"
            "};"
            "var sbGetDur=function(v,bar){"
                "if(v&&isFinite(v.duration)&&v.duration>0)return v.duration;"
                "try{if(player&&typeof player.getDuration==='function'){var d=player.getDuration();if(isFinite(d)&&d>0)return d;}}catch(_){}"
                "try{var b=bar||sbFindBar(player);var am=b&&parseFloat(b.getAttribute('aria-valuemax'));if(isFinite(am)&&am>0)return am;}catch(_){}"
                "return 0;"
            "};"
            "var sbHideTip=function(){if(sbTipEl)sbTipEl.style.display='none';};"
            "var sbClearUI=function(){"
                "clearTimeout(sbToastTimer);sbToastTimer=0;sbManualUuid='';sbBarEl=null;sbBarHost=null;sbLastDur=0;"
                "if(sbToastEl){sbToastEl.remove();sbToastEl=null;}"
                "if(sbBadgeEl){sbBadgeEl.remove();sbBadgeEl=null;}"
                "sbHideTip();"
                "document.querySelectorAll('.ck-sb-previewbar,.ck-sb-bar,.ck-sb-poi').forEach(function(n){n.remove();});"
            "};"
            "var sbRestoreMute=function(v){"
                "if(!sbMutedSeg)return;sbMutedSeg=null;"
                "if(v&&!sbWasMuted&&v.muted)v.muted=false;"
            "};"
            "var sbShowToast=function(color,text,btnText,onBtn,ms){"
                "if(!player||!player.isConnected)return;"
                "clearTimeout(sbToastTimer);if(sbToastEl)sbToastEl.remove();"
                "var el=document.createElement('div');el.className='ck-sb-toast';"
                "var dot=document.createElement('span');dot.className='ck-sb-dot';dot.style.background=color||'#00d400';"
                "var sp=document.createElement('span');sp.textContent=text;"
                "el.appendChild(dot);el.appendChild(sp);"
                "if(btnText&&onBtn){"
                    "var b=document.createElement('button');b.type='button';b.className='ck-sb-btn';b.textContent=btnText;"
                    "b.addEventListener('click',function(ev){ev.stopPropagation();onBtn();if(sbToastEl){sbToastEl.remove();sbToastEl=null;}});"
                    "el.appendChild(b);"
                "}"
                "player.appendChild(el);sbToastEl=el;"
                "if(ms>0)sbToastTimer=setTimeout(function(){if(sbToastEl===el){el.remove();sbToastEl=null;}},ms);"
            "};"
            "var sbBindHoverTip=function(bar){"
                "var host=(bar&&bar.closest&&bar.closest('.ytp-progress-bar-container'))||bar;"
                "if(!host||host===sbTipHost)return;"
                "sbTipHost=host;"
                "if(!host.__ckSbTipBound){"
                    "host.__ckSbTipBound=true;"
                    "host.addEventListener('mousemove',function(ev){"
                        "if(off()||!sbCfg.enabled||!sbSegs.length||!sbLastDur||!sbBarHost){sbHideTip();return;}"
                        "var r=sbBarHost.getBoundingClientRect();if(r.width<10){sbHideTip();return;}"
                        "var ratio=Math.max(0,Math.min(1,(ev.clientX-r.left)/r.width));"
                        "var sec=ratio*sbLastDur,hit=null,bestSpan=1e9;"
                        "for(var i=0;i<sbSegs.length;i++){"
                            "var s=sbSegs[i];if(s.action==='full')continue;"
                            "if(s.action==='poi'){if(Math.abs(sec-s.start)<Math.max(1.5,sbLastDur*0.008)){hit=s;bestSpan=0;}}"
                            "else if(sec>=s.start&&sec<=s.end&&(s.end-s.start)<bestSpan){hit=s;bestSpan=s.end-s.start;}"
                        "}"
                        "if(!hit){sbHideTip();return;}"
                        "if(!sbTipEl||!sbTipEl.isConnected){"
                            "sbTipEl=document.createElement('div');sbTipEl.className='ck-sb-tip';"
                            "var d=document.createElement('span');d.className='ck-sb-dot';"
                            "var l=document.createElement('span');"
                            "sbTipEl.appendChild(d);sbTipEl.appendChild(l);host.appendChild(sbTipEl);"
                        "}else if(sbTipEl.parentElement!==host){host.appendChild(sbTipEl);}"
                        "sbTipEl.firstChild.style.background=hit.color||'#00d400';"
                        "sbTipEl.lastChild.textContent=hit.label||hit.category;"
                        "sbTipEl.style.left=Math.max(40,Math.min(r.width-40,ev.clientX-r.left))+'px';"
                        "sbTipEl.style.display='flex';"
                    "},{passive:true});"
                    "host.addEventListener('mouseleave',sbHideTip,{passive:true});"
                "}"
            "};"
            "var sbRenderMarkers=function(){"
                "injectYtCss();"
                "document.querySelectorAll('.ck-sb-previewbar,.ck-sb-bar,.ck-sb-poi').forEach(function(n){n.remove();});"
                "sbBarEl=null;sbBarHost=null;sbLastDur=0;sbHideTip();"
                "if(sbBadgeEl){sbBadgeEl.remove();sbBadgeEl=null;}"
                "if(off()||!sbCfg.enabled||!player||!player.isConnected||player.matches('.ad-showing,.ad-interrupting')||!sbSegs.length)return;"
                "var v=player.querySelector('video.html5-main-video')||player.querySelector('video');"
                "var bar=sbFindBar(player);"
                "var dur=sbGetDur(v,bar);"
                "var wrap=null;"
                "if(bar&&dur>0){"
                    "if(getComputedStyle(bar).position==='static')bar.style.position='relative';"
                    "wrap=document.createElement('div');wrap.className='ck-sb-previewbar';wrap.setAttribute('aria-hidden','true');"
                    "wrap.style.cssText='position:absolute;left:0;right:0;top:0;bottom:0;width:100%;height:100%;margin:0;padding:0;pointer-events:none;z-index:42;overflow:visible;';"
                "}"
                "var fullSeg=null,poiSeg=null;"
                "var ordered=sbSegs.slice().sort(function(a,b){"
                    "var da=(a.end||0)-(a.start||0),db=(b.end||0)-(b.start||0);"
                    "if(Math.abs(db-da)>0.2)return db-da;"
                    "return (a.category==='sponsor'?1:0)-(b.category==='sponsor'?1:0);"
                "});"
                "for(var i=0;i<ordered.length;i++){"
                    "var s=ordered[i];"
                    "if(s.action==='full'){fullSeg=s;continue;}"
                    "if(s.action==='poi'){poiSeg=s;}"
                    "if(wrap){"
                        "if(s.action==='poi'){"
                            "var pin=document.createElement('div');pin.className='ck-sb-poi';"
                            "pin.style.left=Math.max(0,Math.min(100,(s.start/dur)*100))+'%';"
                            "pin.style.background=s.color||'#ff1684';pin.title=s.label||'Highlight';"
                            "wrap.appendChild(pin);"
                        "}else if(s.end>s.start){"
                            "var seg=document.createElement('div');seg.className='ck-sb-bar';"
                            "var l=Math.max(0,Math.min(100,(s.start/dur)*100));"
                            "var r=Math.max(l,Math.min(100,(s.end/dur)*100));"
                            "seg.style.cssText='position:absolute;top:0;height:100%;min-width:3px;pointer-events:none;opacity:1;border-radius:1px;left:'+l+'%;width:'+(r-l)+'%;background:'+(s.color||'#00d400')+';';"
                            "seg.title=s.label||s.category;"
                            "wrap.appendChild(seg);"
                        "}"
                    "}"
                "}"
                "if(wrap&&wrap.childNodes.length){bar.appendChild(wrap);sbBarEl=wrap;sbBarHost=bar;sbLastDur=dur;sbBindHoverTip(bar);}"
                "if(fullSeg){"
                    "var bg=document.createElement('div');bg.className='ck-sb-badge';"
                    "var d=document.createElement('span');d.className='ck-sb-dot';d.style.background=fullSeg.color||'#00d400';"
                    "var t=document.createElement('span');t.textContent='Full-video '+(fullSeg.label||fullSeg.category);"
                    "bg.appendChild(d);bg.appendChild(t);player.appendChild(bg);sbBadgeEl=bg;"
                "}"
                "if(poiSeg&&v&&v.currentTime<poiSeg.start-1&&sbCfg.showNotice!==false&&!sbSkipped.has('poi:'+poiSeg.uuid)){"
                    "var ps=poiSeg;sbSkipped.add('poi:'+ps.uuid);"
                    "sbShowToast(ps.color,'Highlight available','Jump',function(){try{v.currentTime=ps.start;}catch(_){}},6500);"
                "}"
            "};"
            "var sbEnsureMarkers=function(){"
                "if(off()||!sbCfg.enabled||!sbSegs.length||!player||!player.isConnected||player.matches('.ad-showing,.ad-interrupting'))return;"
                "injectYtCss();"
                "var v=player.querySelector('video.html5-main-video')||player.querySelector('video');"
                "var curBar=sbFindBar(player);"
                "var dur=sbGetDur(v,curBar);"
                "var staleHost=curBar&&sbBarEl&&(sbBarEl.parentElement!==curBar);"
                "var zeroHost=curBar&&sbBarEl&&(sbBarEl.getBoundingClientRect().width<1&&curBar.getBoundingClientRect().width>10);"
                "if(dur>0&&(!sbBarEl||!sbBarEl.isConnected||staleHost||zeroHost||Math.abs(dur-sbLastDur)>0.5))sbRenderMarkers();"
            "};"
            "var sbTick=function(v){"
                "if(off()||!sbCfg.enabled||!v||!player||!player.isConnected||player.matches('.ad-showing,.ad-interrupting'))return;"
                "var curVid=getYTVideoId();"
                "if(!curVid)return;"
                "if(curVid!==sbVid){sbRequest(false);return;}"
                "if(sbAppliedVid!==curVid){sbRequest(false);return;}"
                "if(!sbSegs.length)return;"
                "sbEnsureMarkers();"
                "var t=v.currentTime;if(!isFinite(t))return;"
                "var dur=sbGetDur(v);"
                "var inMute=null,inManual=null;"
                "for(var i=0;i<sbSegs.length;i++){"
                    "var s=sbSegs[i];"
                    "if(s.action==='skip'){"
                        "if(t>=s.start&&t<s.end-0.15&&!sbUnskipped.has(s.uuid)){"
                            "if(t===0&&v.paused&&s.start===0)continue;"
                            "var target=(dur>0)?Math.min(s.end,dur-0.05):s.end;"
                            "try{v.currentTime=target;}catch(_){}"
                            "try{if(Math.abs(v.currentTime-target)>0.5&&typeof player.seekTo==='function')player.seekTo(target,true);}catch(_){}"
                            "if(!sbSkipped.has(s.uuid)){"
                                "sbSkipped.add(s.uuid);"
                                "try{window.chrome?.webview?.postMessage({type:'sbSkipped',seconds:Math.max(0,s.end-s.start),category:s.category});}catch(_){}"
                            "}"
                            "if(sbCfg.showNotice!==false){"
                                "(function(seg){"
                                    "sbShowToast(seg.color,'Skipped '+(seg.label||seg.category),'Unskip',function(){"
                                        "sbUnskipped.add(seg.uuid);try{v.currentTime=seg.start;}catch(_){}"
                                    "},4500);"
                                "})(s);"
                            "}"
                            "return;"
                        "}"
                    "}else if(s.action==='mute'){"
                        "if(t>=s.start&&t<s.end-0.1&&!sbUnskipped.has(s.uuid))inMute=s;"
                    "}else if(s.action==='manual'){"
                        "if(t>=s.start&&t<s.end-0.1&&!sbUnskipped.has(s.uuid))inManual=s;"
                    "}"
                "}"
                "if(inMute){"
                    "if(!sbMutedSeg){sbMutedSeg=inMute.uuid;sbWasMuted=!!v.muted;if(!v.muted)v.muted=true;}"
                "}else if(sbMutedSeg){sbRestoreMute(v);}"
                "if(inManual&&sbManualUuid!==inManual.uuid){"
                    "sbManualUuid=inManual.uuid;"
                    "(function(seg){"
                        "sbShowToast(seg.color,seg.label||seg.category,'Skip',function(){"
                            "sbUnskipped.add(seg.uuid);try{v.currentTime=seg.end;}catch(_){}"
                            "try{window.chrome?.webview?.postMessage({type:'sbSkipped',seconds:Math.max(0,seg.end-seg.start),category:seg.category});}catch(_){}"
                        "},0);"
                    "})(inManual);"
                "}else if(!inManual&&sbManualUuid){"
                    "sbManualUuid='';if(sbToastEl){sbToastEl.remove();sbToastEl=null;}"
                "}"
            "};"
            "var sbRequest=function(force){"
                "if(off()||!sbCfg.enabled){sbVid='';sbAppliedVid='';sbSegs=[];sbClearUI();return;}"
                "var vid=getYTVideoId();"
                "if(!vid){sbVid='';sbAppliedVid='';sbSegs=[];sbClearUI();return;}"
                "var now=Date.now();"
                "if(!force&&vid===sbVid){"
                    "if(sbAppliedVid===vid){sbEnsureMarkers();return;}"
                    "if(now-sbReqAt<1500)return;"
                "}else{"
                    "sbVid=vid;sbAppliedVid='';sbSegs=[];sbSkipped.clear();sbUnskipped.clear();sbMutedSeg=null;sbClearUI();"
                "}"
                "sbReqAt=now;"
                "try{window.chrome?.webview?.postMessage({type:'sbLookup',videoId:vid});}catch(_){}"
            "};"
            "window.__ckSBApply=function(res){"
                "if(!res||typeof res!=='object')return;"
                "if(typeof res.enabled==='boolean')sbCfg.enabled=res.enabled;"
                "if(typeof res.showNotice==='boolean')sbCfg.showNotice=res.showNotice;"
                "var cur=getYTVideoId();"
                "if(res.videoId&&cur&&res.videoId!==cur)return;"
                "sbVid=res.videoId||cur||sbVid;sbAppliedVid=sbVid;"
                "sbSegs=Array.isArray(res.segments)?res.segments:[];"
                "sbRenderMarkers();"
                "var v=player&&(player.querySelector('video.html5-main-video')||player.querySelector('video'));"
                "if(v)sbTick(v);"
            "};"
            "window.__ckSBRefresh=function(state){"
                "if(state&&state.config){sbCfg=state.config;}"
                "sbRequest(true);"
            "};"
            // Dynamic grid ad removal (removes empty ytd-rich-item-renderer cells left by ad slots)
            "var grid=null,gridSel='ytd-rich-grid-renderer',gridAds=adElems.join(',');"
            "var cleanGrid=function(root){"
                "if(off()||!root?.isConnected||root.nodeType!==1)return;"
                "var remove=function(ad){"
                    "var item=ad.closest('ytd-rich-item-renderer');"
                    "if(item?.isConnected&&grid.contains(item)){item.remove();count++;}"
                "};"
                "if(root.matches(gridAds))remove(root);"
                "root.querySelectorAll(gridAds).forEach(remove);"
            "};"
            "var gridObs=new MutationObserver(function(records){"
                "if(!grid?.isConnected||off())return;"
                "if(grid.matches(gridSel)&&grid.querySelector('#contents')){bindGrid();return;}"
                "for(var m of records)m.addedNodes.forEach(cleanGrid);post();"
            "});"
            "var bindGrid=function(){"
                "if(paused||off())return;"
                "var next=document.querySelector(gridSel+' #contents')||document.querySelector(gridSel);"
                "if(next===grid)return;"
                "gridObs.disconnect();grid=next;"
                "if(grid){gridObs.observe(grid,{childList:true,subtree:true});cleanGrid(grid);post();}"
            "};"
            "var relevant=skipSel+',video,.video-ads,.ytp-ad-video-container,.ytp-progress-bar';"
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
                "if(dirty){checkAd();sbEnsureMarkers();}"
            "});"
            "var pickPlayer=function(){"
                "var mp=document.getElementById('movie_player');"
                "if(mp&&mp.isConnected&&!mp.closest('[hidden]')){var r=mp.getBoundingClientRect();if(r.width>40&&r.height>40)return mp;}"
                "var list=Array.from(document.querySelectorAll(playerSel));"
                "for(var i=0;i<list.length;i++){var el=list[i];if(!el.isConnected||el.closest('[hidden]'))continue;var r=el.getBoundingClientRect();if(r.width>40&&r.height>40)return el;}"
                "return mp||list[0]||null;"
            "};"
            "var bindPlayer=function(){"
                "if(paused||off())return;"
                "var next=pickPlayer();"
                "if(next!==player){"
                    "playerObs.disconnect();endAd();player=next;"
                    "if(player)playerObs.observe(player,{childList:true,subtree:true,attributes:true,attributeOldValue:true,"
                        "attributeFilter:['class','hidden','disabled','aria-disabled','aria-hidden','data-ad','data-ad-video','src']});"
                    "sbRenderMarkers();"
                "}"
                "checkAd();sbRequest(false);sbEnsureMarkers();"
            "};"
            "var rootObs=new MutationObserver(function(records){"
                "var vis=player&&player.isConnected&&player.getBoundingClientRect().width>40;"
                "if(!vis&&(player||records.some(function(m){return Array.from(m.addedNodes).some(function(n){"
                    "return n.nodeType===1&&(n.matches(playerSel)||n.querySelector(playerSel));"
                "});})))bindPlayer();"
                "if(!grid?.isConnected&&(grid||records.some(function(m){return Array.from(m.addedNodes).some(function(n){"
                    "return n.nodeType===1&&(n.matches(gridSel)||n.querySelector(gridSel));"
                "});})))bindGrid();"
            "});"
            "var onMedia=function(e){"
                "var tp=e.target&&e.target.closest&&e.target.closest(playerSel);"
                "if(!player?.isConnected||(tp&&tp!==player&&tp.getBoundingClientRect().width>40))bindPlayer();"
                "if(player&&player.contains(e.target)){"
                    "checkAd();"
                    "if(e.target&&e.target.tagName==='VIDEO'){"
                        "if(e.type==='loadedmetadata'||e.type==='durationchange'||e.type==='loadeddata'||e.type==='canplay')sbRenderMarkers();"
                        "sbTick(e.target);"
                    "}"
                "}"
            "};"
            "var mediaEvents=['playing','loadedmetadata','loadeddata','canplay','durationchange','emptied','ended','pause','timeupdate','seeking'];"
            "var sbResetVideo=function(){"
                "endAd();sbVid='';sbAppliedVid='';sbSegs=[];sbSkipped.clear();sbUnskipped.clear();sbRestoreMute(null);sbClearUI();"
            "};"
            "var stopPlayer=function(){"
                "paused=true;rootObs.disconnect();playerObs.disconnect();gridObs.disconnect();grid=null;sbResetVideo();player=null;"
                "mediaEvents.forEach(function(name){document.removeEventListener(name,onMedia,true);});"
            "};"
            "var startPlayer=function(){"
                "if(off())return;paused=false;bindPlayer();bindGrid();"
                "rootObs.observe(document,{childList:true,subtree:true});"
                "mediaEvents.forEach(function(name){document.addEventListener(name,onMedia,true);});"
                "sbRequest(false);"
            "};"
            "var onRoute=function(){setTimeout(function(){if(off())return;if(paused)startPlayer();else{bindPlayer();bindGrid();sbRequest(false);}},60);};"
            "try{"
                "var origPush=history.pushState,origRep=history.replaceState;"
                "if(typeof origPush==='function')history.pushState=function(){var r=origPush.apply(this,arguments);onRoute();return r;};"
                "if(typeof origRep==='function')history.replaceState=function(){var r=origRep.apply(this,arguments);onRoute();return r;};"
            "}catch(_){}"
            "window.addEventListener('yt-navigate-start',function(){if(!off()){sbResetVideo();}},true);"
            "window.addEventListener('yt-navigate-finish',function(){if(!off()){if(paused)startPlayer();else{bindPlayer();bindGrid();sbRequest(false);setTimeout(sbEnsureMarkers,300);}}},true);"
            "window.addEventListener('yt-page-data-updated',onRoute,true);"
            "window.addEventListener('popstate',onRoute);"
            "window.addEventListener('resize',function(){if(!off())sbEnsureMarkers();},{passive:true});"
            "document.addEventListener('fullscreenchange',function(){if(!off())setTimeout(sbEnsureMarkers,120);});"
            "document.addEventListener('DOMContentLoaded',function(){if(!paused&&!off()){bindPlayer();sbRequest(false);}},{once:true});"
            "window.addEventListener('pagehide',stopPlayer);window.addEventListener('pageshow',startPlayer);"
            "document.addEventListener('visibilitychange',function(){if(!document.hidden&&!off()){bindPlayer();bindGrid();sbEnsureMarkers();}});"
            "startPlayer();"
        "}"
        "window.__ckShieldDisable=function(){"
            "window.__clackiumShieldDisabled=true;st.remove();if(isYT){stopPlayer();if(ytCssEl){ytCssEl.remove();ytCssEl=null;}}"
            "for(var root of feedRoots.keys()){root.querySelectorAll(marked).forEach(function(el){el.removeAttribute(feedAttr);});root.querySelectorAll('['+cellAttr+']').forEach(function(el){el.removeAttribute(cellAttr);});}stopFeed();"
        "};"
        "}catch(_){}})();");

    wide = ck_utf8_to_wide(b.data ? b.data : "");
    ck_buf_free(&b);
    return wide;
}
