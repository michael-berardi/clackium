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
static const char *const k_shield_hosts[] = {
    "2mdn.net",
    "33across.com",
    "ad-delivery.net",
    "adcolony.com",
    "addthis.com",
    "adform.net",
    "adjust.com",
    "adlightning.com",
    "admantx.com",
    "adnxs.com",
    "adroll.com",
    "adservice.google.com",
    "adsrvr.org",
    "adsymptotic.com",
    "adthrive.com",
    "advertising.com",
    "amazon-adsystem.com",
    "amplitude.com",
    "analytics.tiktok.com",
    "analytics.twitter.com",
    "app-measurement.com",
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
    "connect.facebook.net",
    "contextweb.com",
    "criteo.com",
    "criteo.net",
    "crwdcntrl.net",
    "ct.pinterest.com",
    "demdex.net",
    "doubleclick.net",
    "doubleverify.com",
    "drift.com",
    "exelator.com",
    "ezoic.net",
    "flashtalking.com",
    "fullstory.com",
    "google-analytics.com",
    "googleadservices.com",
    "googlesyndication.com",
    "googletagmanager.com",
    "googletagservices.com",
    "heapanalytics.com",
    "hotjar.com",
    "hs-analytics.net",
    "hs-banner.com",
    "hs-scripts.com",
    "iasds01.com",
    "imrworldwide.com",
    "indexww.com",
    "innovid.com",
    "intercom.io",
    "kissmetrics.com",
    "krxd.net",
    "lijit.com",
    "liveramp.com",
    "mathtag.com",
    "media.net",
    "mediavine.com",
    "mgid.com",
    "mixpanel.com",
    "mktoresp.com",
    "moatads.com",
    "mouseflow.com",
    "munchkin.marketo.net",
    "newrelic.com",
    "nr-data.net",
    "omtrdc.net",
    "openx.net",
    "optimizely.com",
    "outbrain.com",
    "pagead2.googlesyndication.com",
    "pardot.com",
    "parsely.com",
    "permutive.com",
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
    "segment.com",
    "segment.io",
    "sentry-cdn.com",
    "serving-sys.com",
    "sharethis.com",
    "sharethrough.com",
    "sizmek.com",
    "smartadserver.com",
    "snap.licdn.com",
    "sonobi.com",
    "spotxchange.com",
    "springserve.com",
    "taboola.com",
    "tapad.com",
    "teads.tv",
    "triplelift.com",
    "turn.com",
    "yieldmo.com",
    "zedo.com",
    "zergnet.com"
};

#define CK_SHIELD_HOST_COUNT ((int)(sizeof(k_shield_hosts) / sizeof(k_shield_hosts[0])))

static const char *const k_tracking_params[] = {
    "_ga", "_gac", "_gl", "_hsenc", "_hsmi", "_kx",
    "cmpid", "dclid", "epik",
    "fb_action_ids", "fb_action_types", "fb_ref", "fb_source", "fbclid",
    "gbraid", "gclid", "guccounter", "guce_referrer", "guce_referrer_sig",
    "icid", "igsh", "igshid",
    "li_fat_id",
    "mc_cid", "mc_eid", "mkt_tok", "msclkid",
    "ncid",
    "oly_anon_id", "oly_enc_id",
    "rb_clickid", "ref_src", "ref_url",
    "s_cid", "s_kwcid", "sc_cid",
    "trk", "trkemail", "trkinfo", "ttclid", "twclid",
    "vero_conv", "vero_id",
    "wbraid", "wickedid", "wickedsource",
    "yclid", "ymclid", "ysclid", "zanpid"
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
    if (pattern[0] == '*' && pattern[1] == '.') pattern += 2;
    hl = strlen(host);
    pl = strlen(pattern);
    if (hl == pl && strcmp(host, pattern) == 0) return 1;
    if (hl > pl && host[hl - pl - 1] == '.' && strcmp(host + (hl - pl), pattern) == 0) return 1;
    return 0;
}

int ck_shield_rule_count(void)
{
    return CK_SHIELD_HOST_COUNT + CK_TRACKING_PARAM_COUNT + 18;
}

int ck_shield_host_in_list(const char *host, char **list, int count)
{
    char norm[256];
    int i;
    if (!host || !*host || !list || count <= 0) return 0;
    ck_normalize_host(host, norm, sizeof(norm));
    if (!norm[0]) return 0;
    for (i = 0; i < count; i++) {
        if (list[i] && ck_host_matches_entry(norm, list[i])) return 1;
    }
    return 0;
}

static int ck_host_is_tracker(const char *host)
{
    const char *p = host;
    if (!host || !*host) return 0;
    while (p && *p) {
        if (bsearch(p, k_shield_hosts, (size_t)CK_SHIELD_HOST_COUNT,
                    sizeof(k_shield_hosts[0]), ck_str_cmp_ptr) != NULL) {
            return 1;
        }
        p = strchr(p, '.');
        if (!p) break;
        p++;
        if (!strchr(p, '.')) break;
    }
    return 0;
}

static int ck_url_has_ad_path(const char *url)
{
    const char *path;
    if (!url) return 0;
    path = strstr(url, "://");
    path = path ? strchr(path + 3, '/') : url;
    if (!path) return 0;
    if (strstr(path, "/pagead/") || strstr(path, "/adserver/") ||
        strstr(path, "/gpt/pubads") || strstr(path, "/gampad/ads") ||
        strstr(path, "/api/stats/ads") || strstr(path, "/ptracking?") ||
        strstr(path, "/collect?v=") || strstr(path, "/pixel.gif")) {
        return 1;
    }
    return 0;
}

int ck_shield_is_blocked_url(const char *req_url, const char *page_host,
                             char **disabled_hosts, int disabled_count)
{
    char req_host[256];
    char norm_req[256];
    char norm_page[256];

    if (!req_url || !*req_url) return 0;
    if (strncmp(req_url, "http://", 7) != 0 && strncmp(req_url, "https://", 8) != 0)
        return 0;

    ck_normalize_host(page_host ? page_host : "", norm_page, sizeof(norm_page));
    if (norm_page[0] && ck_shield_host_in_list(norm_page, disabled_hosts, disabled_count))
        return 0;

    ck_extract_host(req_url, req_host, sizeof(req_host));
    ck_normalize_host(req_host, norm_req, sizeof(norm_req));
    if (!norm_req[0]) return 0;

    if (ck_host_is_tracker(norm_req)) return 1;
    /* Never block same-origin page navigations on path heuristics alone. */
    if (norm_page[0] && strcmp(norm_req, norm_page) != 0 && ck_url_has_ad_path(req_url))
        return 1;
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
    if ((is_yt || is_spot) && strcmp(name, "si") == 0) return 1;
    if (is_yt && (strcmp(name, "pp") == 0 || strcmp(name, "feature") == 0)) return 1;
    return 0;
}

int ck_shield_strip_url(const char *url, char *out, size_t cap)
{
    const char *q, *frag, *p, *end;
    char host[256], norm_host[256];
    CKBuf b;
    int kept = 0, stripped = 0;

    if (!out || cap == 0) return 0;
    out[0] = '\0';
    if (!url || !*url) return 0;

    if (strncmp(url, "http://", 7) != 0 && strncmp(url, "https://", 8) != 0) {
        snprintf(out, cap, "%s", url);
        return 0;
    }
    q = strchr(url, '?');
    if (!q) {
        snprintf(out, cap, "%s", url);
        return 0;
    }
    frag = strchr(q + 1, '#');
    end = frag ? frag : (url + strlen(url));

    ck_extract_host(url, host, sizeof(host));
    ck_normalize_host(host, norm_host, sizeof(norm_host));

    ck_buf_init(&b);
    ck_buf_append_n(&b, url, (size_t)(q - url));

    p = q + 1;
    while (p < end) {
        const char *amp = memchr(p, '&', (size_t)(end - p));
        const char *seg_end = amp ? amp : end;
        const char *eq = memchr(p, '=', (size_t)(seg_end - p));
        size_t nlen = eq ? (size_t)(eq - p) : (size_t)(seg_end - p);
        char pname[128];
        size_t i, out_i = 0;

        for (i = 0; i < nlen && out_i + 1 < sizeof(pname); i++) {
            pname[out_i++] = (char)tolower((unsigned char)p[i]);
        }
        pname[out_i] = '\0';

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

    if (b.data) {
        snprintf(out, cap, "%s", b.data);
    } else {
        snprintf(out, cap, "%s", url);
    }
    ck_buf_free(&b);
    return stripped > 0 ? 1 : 0;
}

WCHAR *ck_shield_build_user_script_w(char **disabled_hosts, int disabled_count)
{
    CKBuf b;
    int i;
    WCHAR *wide;

    ck_buf_init(&b);
    ck_buf_append(&b,
        "(function(){'use strict';try{"
        "if(window.__ckShieldInstalled)return;window.__ckShieldInstalled=true;"
        "var D=[");
    for (i = 0; i < disabled_count; i++) {
        if (!disabled_hosts[i] || !*disabled_hosts[i]) continue;
        if (i > 0) ck_buf_append_char(&b, ',');
        ck_buf_append_json_str(&b, disabled_hosts[i]);
    }
    ck_buf_append(&b,
        "];"
        "var h=(location.hostname||'').toLowerCase().replace(/^www\\./,'');"
        "for(var i=0;i<D.length;i++){if(h===D[i]||h.endsWith('.'+D[i]))return;}"
        /* Anti-adblock benign stubs */
        "try{Object.defineProperty(window,'canRunAds',{get:function(){return true;},configurable:true});}catch(_){}"
        "try{Object.defineProperty(window,'isAdBlockActive',{get:function(){return false;},configurable:true});}catch(_){}"
        /* Cosmetic CSS injection */
        "var css='ins.adsbygoogle,[id^=\"google_ads_\"],iframe[src*=\"doubleclick.net\"],"
        "iframe[src*=\"googlesyndication.com\"],.taboola,.outbrain,[data-ad-slot],"
        "ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-promoted-sparkles-web-renderer,"
        "ytd-display-ad-renderer,ytd-companion-slot-renderer,.ytp-ad-overlay-container,"
        ".ytp-ad-text-overlay,#player-ads{display:none!important;visibility:hidden!important;}';"
        "var injectCss=function(){"
        "if(document.getElementById('__ck-shield-css'))return;"
        "var st=document.createElement('style');st.id='__ck-shield-css';st.textContent=css;"
        "(document.head||document.documentElement).appendChild(st);};"
        "if(document.documentElement)injectCss();else document.addEventListener('DOMContentLoaded',injectCss,{once:true});"
        /* Event-driven YouTube ad observer (ZERO setInterval / polling!) */
        "if(h==='youtube.com'||h.endsWith('.youtube.com')){"
        "var handleAd=function(){"
        "var player=document.querySelector('.html5-video-player');"
        "if(!player||!player.classList.contains('ad-showing'))return;"
        "var skip=player.querySelector('.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern');"
        "if(skip){try{skip.click();}catch(_){}}"
        "var v=player.querySelector('video');"
        "if(v){v.muted=true;if(isFinite(v.duration)&&v.duration>0.5)try{v.currentTime=v.duration-0.05;}catch(_){}}"
        "};"
        "var attachedPlayer=null,attachedVideo=null,playerMo=null;"
        "var bindPlayer=function(){"
        "var player=document.querySelector('.html5-video-player');"
        "if(player&&player!==attachedPlayer){"
        "attachedPlayer=player;"
        "if(playerMo)playerMo.disconnect();"
        "playerMo=new MutationObserver(handleAd);"
        "playerMo.observe(player,{attributes:true,attributeFilter:['class'],childList:true,subtree:true});"
        "handleAd();}"
        "var v=player?player.querySelector('video'):null;"
        "if(v&&v!==attachedVideo){"
        "attachedVideo=v;"
        "v.addEventListener('playing',handleAd,true);"
        "v.addEventListener('loadedmetadata',handleAd,true);"
        "v.addEventListener('durationchange',handleAd,true);"
        "}};"
        "var rootMo=new MutationObserver(function(){if(!attachedPlayer||!attachedPlayer.isConnected)bindPlayer();});"
        "var startYt=function(){bindPlayer();if(document.body)rootMo.observe(document.body,{childList:true,subtree:true});};"
        "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',startYt,{once:true});else startYt();"
        "window.addEventListener('yt-navigate-finish',bindPlayer,true);"
        "}"
        "}catch(_){}})();");

    wide = ck_utf8_to_wide(b.data ? b.data : "");
    ck_buf_free(&b);
    return wide;
}
