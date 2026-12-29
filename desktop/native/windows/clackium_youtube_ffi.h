/* SPDX-License-Identifier: Apache-2.0
 * C/ObjC FFI bridge to desktop/native/clackium_youtube.cl (SponsorBlock + uBlock YouTube rules).
 * Works in Bezel desktop builds (BEZEL_HAS_CLACK_APP), Clack CLI builds (CLACKIUM_HAS_YOUTUBE_CL),
 * and standalone C/ObjC tests (built-in baseline fallback). */
#ifndef CLACKIUM_YOUTUBE_FFI_H
#define CLACKIUM_YOUTUBE_FFI_H

#include <stdlib.h>
#include <string.h>

#if defined(BEZEL_HAS_CLACK_APP) || defined(CLACKIUM_HAS_YOUTUBE_CL)
#include "clack_rt.h"

extern ClackString ck_yt_get_bundle_json(void);
extern ClackString ck_sb_lookup_video(ClackString video_id);
extern ClackString ck_sb_get_state_json(void);
extern ClackString ck_sb_update_json(ClackString payload);

static inline char *ck_yt_copy_clack_str(ClackString s) {
    char *out = (char *)malloc(s.len + 1);
    if (out) {
        if (s.len && s.data) memcpy(out, s.data, s.len);
        out[s.len] = '\0';
    }
    clack_str_drop(&s);
    return out;
}

static inline char *ck_yt_ffi_bundle_json(void) {
    return ck_yt_copy_clack_str(ck_yt_get_bundle_json());
}

static inline char *ck_yt_ffi_sb_lookup(const char *video_id) {
    ClackString arg = clack_str_from_cstr(video_id ? video_id : "");
    ClackString res = ck_sb_lookup_video(arg);
    clack_str_drop(&arg);
    return ck_yt_copy_clack_str(res);
}

static inline char *ck_yt_ffi_sb_state(void) {
    return ck_yt_copy_clack_str(ck_sb_get_state_json());
}

static inline char *ck_yt_ffi_sb_update(const char *payload_json) {
    ClackString arg = clack_str_from_cstr(payload_json ? payload_json : "{}");
    ClackString res = ck_sb_update_json(arg);
    clack_str_drop(&arg);
    return ck_yt_copy_clack_str(res);
}

#else

static inline char *ck_yt_ffi_dup(const char *s) {
    size_t n = strlen(s);
    char *out = (char *)malloc(n + 1);
    if (out) memcpy(out, s, n + 1);
    return out;
}

static inline char *ck_yt_ffi_bundle_json(void) {
    return ck_yt_ffi_dup(
        "{\"rules\":{\"version\":1,\"updatedAt\":0,\"source\":\"baseline\","
        "\"adKeys\":[\"adPlacements\",\"playerAds\",\"adSlots\",\"adBreakHeartbeatParams\","
        "\"adBreaks\",\"adParams\",\"adSafetyReason\",\"adThrottling\",\"legacyImportant\"],"
        "\"replaceKeys\":[\"adPlacements\",\"adSlots\",\"playerAds\"],"
        "\"adRenderers\":[\"adSlotRenderer\",\"promotedSparklesWebRenderer\","
        "\"promotedSparklesTextSearchRenderer\",\"promotedVideoRenderer\",\"displayAdRenderer\","
        "\"inFeedAdLayoutRenderer\",\"brandVideoShelfRenderer\",\"brandVideoSingletonRenderer\","
        "\"bannerPromoRenderer\",\"statementBannerRenderer\",\"mealbarPromoRenderer\","
        "\"primetimePromoRenderer\",\"compactPromotedItemRenderer\",\"compactPromotedVideoRenderer\","
        "\"searchPyvRenderer\",\"videoDisplayFullButtonedRenderer\"],"
        "\"adElements\":[\"ytd-ad-slot-renderer\",\"ytd-in-feed-ad-layout-renderer\","
        "\"ytd-display-ad-renderer\",\"ytd-promoted-sparkles-web-renderer\","
        "\"ytd-promoted-sparkles-text-search-renderer\",\"ytd-promoted-video-renderer\","
        "\"ytd-banner-promo-renderer\",\"ytd-statement-banner-renderer\","
        "\"ytd-brand-video-shelf-renderer\",\"ytd-brand-video-singleton-renderer\","
        "\"ytd-companion-slot-renderer\",\"ytd-action-companion-ad-renderer\","
        "\"ytd-primetime-promo-renderer\",\"ytd-enforcement-message-view-model\","
        "\"ytm-ad-slot-renderer\",\"ytm-promoted-sparkles-web-renderer\","
        "\"ytm-promoted-video-renderer\",\"ytm-companion-ad-renderer\"],"
        "\"neverHide\":[\"#player-ads\"]},"
        "\"sponsorblock\":{\"enabled\":true,\"showNotice\":true,\"autoRefreshRules\":true,"
        "\"categories\":{\"sponsor\":\"skip\",\"selfpromo\":\"skip\",\"interaction\":\"skip\","
        "\"intro\":\"skip\",\"outro\":\"skip\",\"preview\":\"off\",\"music_offtopic\":\"skip\","
        "\"filler\":\"off\",\"exclusive_access\":\"show\",\"poi_highlight\":\"show\"},"
        "\"segmentsSkipped\":0,\"timeSavedSec\":0}}");
}

static inline char *ck_yt_ffi_sb_lookup(const char *video_id) {
    (void)video_id;
    return ck_yt_ffi_dup("{\"ok\":true,\"enabled\":true,\"segments\":[]}");
}

static inline char *ck_yt_ffi_sb_state(void) {
    return ck_yt_ffi_dup(
        "{\"config\":{\"enabled\":true,\"showNotice\":true,\"autoRefreshRules\":true,"
        "\"categories\":{\"sponsor\":\"skip\",\"selfpromo\":\"skip\",\"interaction\":\"skip\","
        "\"intro\":\"skip\",\"outro\":\"skip\",\"preview\":\"off\",\"music_offtopic\":\"skip\","
        "\"filler\":\"off\",\"exclusive_access\":\"show\",\"poi_highlight\":\"show\"},"
        "\"segmentsSkipped\":0,\"timeSavedSec\":0},"
        "\"rules\":{\"source\":\"baseline\",\"updatedAt\":0,\"adKeys\":9,\"adRenderers\":16,\"adElements\":18}}");
}

static inline char *ck_yt_ffi_sb_update(const char *payload_json) {
    (void)payload_json;
    return ck_yt_ffi_sb_state();
}

#endif
#endif
