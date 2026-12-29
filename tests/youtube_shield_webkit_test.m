// SPDX-License-Identifier: Apache-2.0
// Real offscreen WKWebView regression tests for Clackium's YouTube uBlock-parity Ad Shield
// and SponsorBlock player bridge.
// Build & run:
//   clang -fobjc-arc -O2 -framework Cocoa -framework WebKit -framework Security \
//     -Idesktop/native tests/youtube_shield_webkit_test.m -o /tmp/yt_test && /tmp/yt_test

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include "clackium_shield.m"

static int gFailed = 0;

static void check(BOOL ok, const char *name) {
    if (ok) {
        printf("PASS [%s]\n", name);
    } else {
        fprintf(stderr, "FAIL [%s]\n", name);
        gFailed++;
    }
}

@interface YTMsgCapture : NSObject <WKScriptMessageHandler, WKNavigationDelegate>
@property(nonatomic, strong) NSMutableArray *messages;
@property(nonatomic, assign) BOOL loaded;
@end

@implementation YTMsgCapture
- (instancetype)init {
    self = [super init];
    _messages = [NSMutableArray array];
    return self;
}
- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)msg {
    if (msg.body) [self.messages addObject:msg.body];
}
- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)nav {
    self.loaded = YES;
}
@end

static void pumpRunLoop(NSTimeInterval secs) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:secs];
    while ([until timeIntervalSinceNow] > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

static id evalJS(WKWebView *wv, NSString *js) {
    __block id result = nil;
    __block BOOL done = NO;
    [wv evaluateJavaScript:js completionHandler:^(id r, NSError *e) {
        if (e) fprintf(stderr, "JS error: %s\n", e.localizedDescription.UTF8String);
        result = r;
        done = YES;
    }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (!done && [deadline timeIntervalSinceNow] > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return result;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
        YTMsgCapture *cap = [YTMsgCapture new];
        [cfg.userContentController addScriptMessageHandler:cap name:@"clackiumShield"];
        [cfg.userContentController addUserScript:CKShieldUserScriptWithDisabledHosts(nil)];

        WKWebView *wv = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 720) configuration:cfg];
        wv.navigationDelegate = cap;

        NSString *html =
            @"<!doctype html><html><head><title>YouTube Test</title><script>"
            @"var ytInitialPlayerResponse = {"
            @"  videoDetails: { videoId: 'ByhVrrP1QkQ', title: 'Real Video' },"
            @"  playabilityStatus: { status: 'OK' },"
            @"  adPlacements: [{ adPlacementRenderer: { id: 1 } }],"
            @"  playerAds: [{ playerLegacyDesktopWatchAdsRenderer: {} }],"
            @"  adSlots: [{ adSlotRenderer: {} }],"
            @"  legacyImportant: true,"
            @"  auxiliaryUi: { messageRenderers: { bkaEnforcementMessageViewModel: { title: 'Ad blockers violate...' }, keepMe: 1 } }"
            @"};"
            @"var ytInitialData = {"
            @"  contents: { twoColumnBrowseResultsRenderer: { tabs: [{ tabRenderer: { content: { richGridRenderer: { contents: ["
            @"    { richItemRenderer: { content: { adSlotRenderer: { id: 'ad1' } } } },"
            @"    { richItemRenderer: { content: { videoRenderer: { videoId: 'real1' } } } },"
            @"    { richItemRenderer: { content: { promotedSparklesWebRenderer: { id: 'ad2' } } } }"
            @"  ] } } } }] } },"
            @"  entries: ["
            @"    { command: { reelWatchEndpoint: { videoId: 'shortAd', adClientParams: { isAd: true } } } },"
            @"    { command: { reelWatchEndpoint: { videoId: 'shortReal' } } }"
            @"  ]"
            @"};"
            @"</script></head><body>"
            @"<div id='player-ads' style='height:10px'><ytd-ad-slot-renderer id='slot-ad'>Ad</ytd-ad-slot-renderer></div>"
            @"<div id='movie_player' class='html5-video-player' style='position:relative;width:640px;height:360px'>"
            @"  <video class='html5-main-video'></video>"
            @"  <div class='ytp-progress-bar' style='position:relative;width:600px;height:6px'></div>"
            @"</div>"
            @"</body></html>";

        [wv loadHTMLString:html baseURL:[NSURL URLWithString:@"https://www.youtube.com/watch?v=ByhVrrP1QkQ"]];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
        while (!cap.loaded && [deadline timeIntervalSinceNow] > 0) {
            [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        pumpRunLoop(0.25);

        // 1. Document-start ytInitialPlayerResponse pruning
        id r1 = evalJS(wv, @"(function(){ var p = window.ytInitialPlayerResponse; return { "
            @"hasAdPlacements: 'adPlacements' in p, hasPlayerAds: 'playerAds' in p, hasAdSlots: 'adSlots' in p, "
            @"hasLegacy: 'legacyImportant' in p, hasEnf: !!(p.auxiliaryUi && p.auxiliaryUi.messageRenderers && p.auxiliaryUi.messageRenderers.bkaEnforcementMessageViewModel), "
            @"keptVideo: p.videoDetails && p.videoDetails.videoId === 'ByhVrrP1QkQ', "
            @"keptMsg: !!(p.auxiliaryUi && p.auxiliaryUi.messageRenderers && p.auxiliaryUi.messageRenderers.keepMe === 1) }; })()");
        check([r1[@"hasAdPlacements"] boolValue] == NO && [r1[@"hasPlayerAds"] boolValue] == NO &&
              [r1[@"hasAdSlots"] boolValue] == NO && [r1[@"hasLegacy"] boolValue] == NO &&
              [r1[@"hasEnf"] boolValue] == NO && [r1[@"keptVideo"] boolValue] == YES &&
              [r1[@"keptMsg"] boolValue] == YES, "ytInitialPlayerResponse-pruned-safely");

        // 2. Document-start ytInitialData feed & Shorts ad pruning
        id r2 = evalJS(wv, @"(function(){ var d = window.ytInitialData;"
            @"var items = d.contents.twoColumnBrowseResultsRenderer.tabs[0].tabRenderer.content.richGridRenderer.contents;"
            @"return { feedCount: items.length, feedId: items[0] && items[0].richItemRenderer.content.videoRenderer.videoId, "
            @"shortsCount: d.entries.length, shortId: d.entries[0] && d.entries[0].command.reelWatchEndpoint.videoId }; })()");
        check([r2[@"feedCount"] intValue] == 1 && [r2[@"feedId"] isEqual:@"real1"] &&
              [r2[@"shortsCount"] intValue] == 1 && [r2[@"shortId"] isEqual:@"shortReal"], "ytInitialData-feed-and-shorts-pruned");

        // 3. JSON.parse pruning
        id r3 = evalJS(wv, @"(function(){ var j = JSON.parse('{\"videoDetails\":{\"videoId\":\"x\"},\"adPlacements\":[1],\"adSlots\":[2],\"playerAds\":[3]}');"
            @"return !('adPlacements' in j) && !('adSlots' in j) && !('playerAds' in j) && j.videoDetails.videoId === 'x'; })()");
        check([r3 boolValue] == YES, "json-parse-pruned");

        // 4. #player-ads bait container is NOT hidden (uAssets exception), while ytd-ad-slot-renderer inside IS hidden
        id r4 = evalJS(wv, @"(function(){ return { "
            @"baitDisplay: getComputedStyle(document.getElementById('player-ads')).display,"
            @"adSlotDisplay: getComputedStyle(document.getElementById('slot-ad')).display }; })()");
        check(![r4[@"baitDisplay"] isEqual:@"none"] && [r4[@"adSlotDisplay"] isEqual:@"none"], "player-ads-bait-preserved-slot-hidden");

        // 5. Anti-adblock Promise.prototype.then onAbnormalityDetected neutralization
        id r5 = evalJS(wv, @"(function(){ window.__abFired = false; var fn = function(){ /* onAbnormalityDetected */ window.__abFired = true; }; "
            @"Promise.resolve(1).then(fn); return true; })()");
        pumpRunLoop(0.05);
        id r5b = evalJS(wv, @"window.__abFired === false");
        check([r5 boolValue] && [r5b boolValue], "anti-adblock-abnormality-neutralized");

        // 6. Native SponsorBlock lookup message fired for ByhVrrP1QkQ
        BOOL gotLookup = NO;
        for (id m in cap.messages) {
            if ([m isKindOfClass:NSDictionary.class] && [m[@"op"] isEqual:@"sbLookup"] && [m[@"videoId"] isEqual:@"ByhVrrP1QkQ"]) {
                gotLookup = YES; break;
            }
        }
        check(gotLookup, "sponsorblock-native-lookup-requested");

        // 7. SponsorBlock segment markers, auto-skip + Unskip toast, mute + restore, full-video badge
        id r7 = evalJS(wv, @"(function(){"
            @"var v = document.querySelector('video.html5-main-video');"
            @"var curT = 0, isMuted = false;"
            @"Object.defineProperty(v, 'duration', { configurable: true, get: function(){ return 300; } });"
            @"Object.defineProperty(v, 'currentTime', { configurable: true, get: function(){ return curT; }, set: function(x){ curT = x; } });"
            @"Object.defineProperty(v, 'muted', { configurable: true, get: function(){ return isMuted; }, set: function(x){ isMuted = !!x; } });"
            @"window.__ckSBApply({ ok: true, enabled: true, videoId: 'ByhVrrP1QkQ', showNotice: true, segments: ["
            @"  { uuid: 'full-1', category: 'exclusive_access', label: 'Exclusive Access', color: '#008a5c', action: 'full', start: 0, end: 0 },"
            @"  { uuid: 'skip-1', category: 'sponsor', label: 'Sponsor', color: '#00d400', action: 'skip', start: 50, end: 90 },"
            @"  { uuid: 'mute-1', category: 'selfpromo', label: 'Self Promotion', color: '#ffff00', action: 'mute', start: 120, end: 140 },"
            @"  { uuid: 'poi-1', category: 'poi_highlight', label: 'Highlight', color: '#ff1684', action: 'poi', start: 200, end: 200 }"
            @"] });"
            @"var bars = document.querySelectorAll('.ck-sb-bar').length;"
            @"var pins = document.querySelectorAll('.ck-sb-poi').length;"
            @"var badge = !!document.querySelector('.ck-sb-badge');"
            // Trigger skip segment at t=55 -> should seek to 90 and show Unskip toast
            @"curT = 55; v.dispatchEvent(new Event('timeupdate'));"
            @"var afterSkipT = curT;"
            @"var hasToast = !!document.querySelector('.ck-sb-toast');"
            // Click Unskip -> should jump back to 50 and NOT re-skip on next timeupdate
            @"var btn = document.querySelector('.ck-sb-btn'); if (btn) btn.click();"
            @"var afterUnskipT = curT;"
            @"v.dispatchEvent(new Event('timeupdate'));"
            @"var stayedAfterUnskip = curT;"
            // Enter mute segment at t=125 -> muted=true; exit at t=145 -> muted=false
            @"curT = 125; v.dispatchEvent(new Event('timeupdate'));"
            @"var mutedInside = isMuted;"
            @"curT = 145; v.dispatchEvent(new Event('timeupdate'));"
            @"var mutedOutside = isMuted;"
            @"return { bars: bars, pins: pins, badge: badge, afterSkipT: afterSkipT, hasToast: hasToast, "
            @"  afterUnskipT: afterUnskipT, stayedAfterUnskip: stayedAfterUnskip, mutedInside: mutedInside, mutedOutside: mutedOutside };"
            @"})()");
        check([r7[@"bars"] intValue] == 2 && [r7[@"pins"] intValue] == 1 && [r7[@"badge"] boolValue] == YES, "sponsorblock-markers-poi-badge-rendered");
        check([r7[@"afterSkipT"] doubleValue] == 90.0 && [r7[@"hasToast"] boolValue] == YES, "sponsorblock-auto-skip-and-toast");
        check([r7[@"afterUnskipT"] doubleValue] == 50.0 && [r7[@"stayedAfterUnskip"] doubleValue] == 50.0, "sponsorblock-unskip-restores-and-stays");
        check([r7[@"mutedInside"] boolValue] == YES && [r7[@"mutedOutside"] boolValue] == NO, "sponsorblock-mute-and-restore");

        // 8. Verify sbSkipped telemetry message posted locally to Clack native bridge
        BOOL gotSkipped = NO;
        for (id m in cap.messages) {
            if ([m isKindOfClass:NSDictionary.class] && [m[@"op"] isEqual:@"sbSkipped"] && [m[@"category"] isEqual:@"sponsor"]) {
                gotSkipped = YES; break;
            }
        }
        check(gotSkipped, "sponsorblock-skip-reported-to-native");

        // 9. Verify yt-navigate-start does NOT pause/kill listeners and hidden 0x0 bar never shadows visible bar
        id r9 = evalJS(wv, @"(function(){"
            @"window.dispatchEvent(new Event('yt-navigate-start'));"
            @"var hiddenP = document.createElement('div'); hiddenP.className = 'html5-video-player'; hiddenP.style.cssText = 'width:0;height:0;overflow:hidden;';"
            @"var hiddenBar = document.createElement('div'); hiddenBar.className = 'ytp-progress-bar'; hiddenP.appendChild(hiddenBar);"
            @"document.body.insertBefore(hiddenP, document.body.firstChild);"
            @"var mp = document.getElementById('movie_player'); mp.style.cssText = 'width:800px;height:450px;position:relative;';"
            @"var visBar = mp.querySelector('.ytp-progress-bar'); visBar.style.cssText = 'width:760px;height:6px;position:relative;';"
            @"window.dispatchEvent(new Event('yt-navigate-finish'));"
            @"window.__ckSBApply({ ok: true, enabled: true, showNotice: true, videoId: 'ByhVrrP1QkQ', segments: ["
            @"  { uuid: 'sp-vis', category: 'sponsor', label: 'Sponsor', color: '#00d400', action: 'skip', start: 60, end: 120 }"
            @"] });"
            @"var inVis = !!visBar.querySelector('.ck-sb-previewbar .ck-sb-bar');"
            @"var inHid = !!hiddenBar.querySelector('.ck-sb-previewbar');"
            @"var seg = visBar.querySelector('.ck-sb-bar');"
            @"var sr = seg ? seg.getBoundingClientRect() : {left:0,width:0,top:0,height:0};"
            @"visBar.dispatchEvent(new MouseEvent('mousemove', { clientX: sr.left + sr.width / 2, clientY: sr.top + 2, bubbles: true }));"
            @"var tip = document.querySelector('.ck-sb-tip');"
            @"return { inVis: inVis, inHid: inHid, tipText: tip ? tip.textContent : '', tipDisp: tip ? getComputedStyle(tip).display : 'none' };"
            @"})()");
        check([r9[@"inVis"] boolValue] && ![r9[@"inHid"] boolValue], "visible-bar-chosen-after-spa-navigate");
        check([r9[@"tipText"] isEqual:@"Sponsor"] && [r9[@"tipDisp"] isEqual:@"flex"], "hover-tooltip-shows-sponsor");

        // 10. Verify static Content Blocker rules never block youtubei/v1/att/log or hide #player-ads
        NSString *rulesJSON = CKShieldRulesJSON(@[]);
        check(![rulesJSON containsString:@"youtubei/v1/att/log"] && ![rulesJSON containsString:@"#player-ads"], "content-rules-preserve-att-log-and-player-ads");

        if (gFailed > 0) {
            fprintf(stderr, "%d test(s) failed\n", gFailed);
            return 1;
        }
        printf("ALL 14/14 YOUTUBE SHIELD + SPONSORBLOCK WEBKIT TESTS PASSED\n");
        return 0;
    }
}
