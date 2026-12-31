/* Headless WebKit engine: offscreen only. No window is ever ordered in, the
 * process never gets a Dock icon and never takes focus. TLS uses system defaults. */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include <arpa/inet.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <ImageIO/ImageIO.h>
#import <Security/Security.h>
#define CK_WANT_PAGE_SCRIPTS
#include "clackium_platform.h"
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* The desktop app's ad and tracker shield, shared as is. */
extern void CKShieldCompileRuleList(NSArray<NSString *> *disabledHosts, void (^done)(WKContentRuleList *list, NSError *err));
extern WKUserScript *CKShieldUserScript(void);

static const NSUInteger CKMaxLog = 2000;
static const NSUInteger CKMaxLogBytes = 2 * 1024 * 1024;       /* 2 MiB per log buffer */
static const NSUInteger CKMaxLogMsgBytes = 16384;              /* 16 KiB single message cap */
static const double CKMaxPagePoints = 16000;
static const double CKMaxTiledPagePoints = 48000;
static const double CKMaxTilePixels = 8388608.0;               /* 8 MiP (~32 MiB RGBA8) max per tile */
static const double CKMaxFullPagePixels = 33554432.0;          /* 32 MiP (~128 MiB RGBA8) max full-page output */

typedef CGImageRef (*CKMetalDownscaleFn)(CGImageRef src, size_t dstW, size_t dstH);
static CGImageRef CKTryMetalDownscale(CGImageRef src, size_t dstW, size_t dstH) {
    if (!src || dstW == 0 || dstH == 0) return NULL;
    size_t sw = CGImageGetWidth(src), sh = CGImageGetHeight(src);
    if ((uint64_t)sw * (uint64_t)sh < 1000000ULL) return NULL;
    static CKMetalDownscaleFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (CKMetalDownscaleFn)dlsym(RTLD_DEFAULT, "CKMetalDownscaleCGImage");
    });
    return fn ? fn(src, dstW, dstH) : NULL;
}

#pragma mark - JSON and run loop

static char *CKEncode(id obj) {
    NSData *d = [NSJSONSerialization isValidJSONObject:obj] ? [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil] : nil;
    if (!d) return strdup("{\"ok\":false,\"error\":\"response_not_serializable\"}");
    return strndup(d.bytes, d.length);
}
static char *CKError(NSString *msg) { return CKEncode(@{@"ok": @NO, @"error": msg}); }
static id CKDecode(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return nil;
    return [NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil];
}
static NSDictionary *CKDecodeObject(const char *s) {
    if (!s) return nil;
    id o = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:s length:strlen(s)] options:0 error:nil];
    return [o isKindOfClass:[NSDictionary class]] ? o : nil;
}
static NSString *CKStr(NSDictionary *d, NSString *k) {
    id v = d[k];
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    return @"";
}
static double CKNum(NSDictionary *d, NSString *k, double dflt) {
    id v = d[k];
    return [v isKindOfClass:[NSNumber class]] ? [v doubleValue] : dflt;
}
static BOOL CKFlag(NSDictionary *d, NSString *k, BOOL dflt) { return CKNum(d, k, dflt) != 0; }

/* Set while CKPump waits, so a completion can end the run-loop slice at once. */
static int CKPumping;
static void CKWake(void) { if (CKPumping > 0) CFRunLoopStop(CFRunLoopGetMain()); }
static void CKSpin(NSTimeInterval s) {
    @autoreleasepool {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:s]];
    }
}
static BOOL CKPump(NSDate *deadline, BOOL (^ready)(void)) {
    NSTimeInterval slice = 0.002;
    while (!ready()) {
        NSTimeInterval rem = deadline.timeIntervalSinceNow;
        if (rem <= 0) return NO;
        CKPumping++;
        CKSpin(MIN(slice, rem));
        CKPumping--;
        if (slice < 0.050) slice = MIN(0.050, slice * 1.6);
    }
    return YES;
}
static void CKSleep(double ms) {
    if (ms <= 0) return;
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    for (;;) {
        NSTimeInterval rem = end.timeIntervalSinceNow;
        if (rem <= 0) break;
        NSTimeInterval step = MIN(0.02, rem);
        BOOL ran = NO;
        @autoreleasepool {
            ran = [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:step]];
        }
        if (!ran) [NSThread sleepForTimeInterval:step];
    }
}

#pragma mark - Session

/* WebKit checks both window visibility and occlusion before advancing the
 * document timeline. Report a drawable viewport, but never order the deferred
 * window into the WindowServer, even if a view requests it. */
@interface CKOffscreenWindow : NSWindow
@end
@implementation CKOffscreenWindow
- (BOOL)isVisible { return YES; }
- (NSWindowOcclusionState)occlusionState { return NSWindowOcclusionStateVisible; }
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)otherWin {
    if (place == NSWindowOut) [super orderWindow:place relativeTo:otherWin];
}
@end

@interface CKSession : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) NSMutableArray *console;
@property (nonatomic, strong) NSMutableArray *network;
@property (nonatomic, assign) NSUInteger consoleBytes;
@property (nonatomic, assign) NSUInteger networkBytes;
@property (nonatomic, strong) WKNavigation *pending, *stopped;
@property (nonatomic, assign) BOOL awaitingStart;
@property (nonatomic, assign) NSUInteger documentGeneration, traversalGeneration, nextHistoryID, nextScriptID;
@property (nonatomic, strong) NSMapTable<WKBackForwardListItem *, NSNumber *> *historyIDs;
@property (nonatomic, strong) NSMutableDictionary<NSString *, WKUserScript *> *scripts;
@property (nonatomic, strong) NSMutableDictionary<NSString *, WKContentWorld *> *worlds;
@property (nonatomic, strong) NSMutableDictionary *documentRequest, *previousRequest;
@property (nonatomic, strong) NSDate *requestStart;
@property (nonatomic, assign) NSUInteger navGeneration;
@property (nonatomic, copy) NSString *navError;
@property (nonatomic, assign) BOOL navDone;
@property (nonatomic, assign) BOOL navCommitted, navSalvaged, allowFileNav, allowPrivateNetwork;
@property (nonatomic, assign) NSInteger navSpace;
@property (nonatomic, assign) BOOL persistent, parked, userPausedMedia;
@property (nonatomic, strong) WKUserScript *shield;
@property (nonatomic, assign) long long shieldHits;
@property (nonatomic, assign) NSInteger status;
@property (nonatomic, assign) double width, height, dpr, timeoutMs;
@end

enum { CKAddrLoopback = 0, CKAddrPrivate = 1, CKAddrPublic = 2 };

static NSInteger CKClassifyIPv4(uint32_t ip) {
    uint8_t a = (uint8_t)((ip >> 24) & 0xff);
    uint8_t b = (uint8_t)((ip >> 16) & 0xff);
    if (a == 127 || a == 0) return CKAddrLoopback;
    if (a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) ||
        (a == 169 && b == 254) || (a == 100 && b >= 64 && b <= 127) || a >= 224) {
        return CKAddrPrivate;
    }
    return CKAddrPublic;
}

static NSInteger CKAddressSpaceForURL(NSURL *u) {
    NSString *rawHost = u.host ?: @"";
    NSString *decoded = [rawHost stringByRemovingPercentEncoding];
    if (!decoded) return CKAddrPrivate;
    const char *rawBytes = decoded.UTF8String;
    if (!rawBytes || !*rawBytes) return CKAddrPrivate;
    for (const unsigned char *q = (const unsigned char *)rawBytes; *q; q++) {
        if (*q >= 0x80 || *q < 0x20) return CKAddrPrivate;
    }
    NSString *host = decoded.lowercaseString;
    while ([host hasSuffix:@"."]) host = [host substringToIndex:host.length - 1];
    if (!host.length) return CKAddrPrivate;
    if ([host isEqualToString:@"localhost"] || [host hasSuffix:@".localhost"]) return CKAddrLoopback;
    NSString *clean = host;
    if ([clean hasPrefix:@"["] && [clean hasSuffix:@"]"] && clean.length > 2) {
        clean = [clean substringWithRange:NSMakeRange(1, clean.length - 2)];
    }
    NSRange pct = [clean rangeOfString:@"%"];
    if (pct.location != NSNotFound) clean = [clean substringToIndex:pct.location];
    const char *cs = clean.UTF8String;
    if (!cs) return CKAddrPrivate;
    struct in_addr a4;
    if (inet_pton(AF_INET, cs, &a4) == 1) {
        return CKClassifyIPv4(ntohl(a4.s_addr));
    }
    struct in6_addr a6;
    if (inet_pton(AF_INET6, cs, &a6) == 1) {
        const uint8_t *b = a6.s6_addr;
        BOOL z15 = YES;
        for (int i = 0; i < 15; i++) if (b[i] != 0) { z15 = NO; break; }
        if (z15 && (b[15] == 0 || b[15] == 1)) return CKAddrLoopback;
        BOOL mapped = YES;
        for (int i = 0; i < 10; i++) if (b[i] != 0) { mapped = NO; break; }
        if (mapped && b[10] == 0xff && b[11] == 0xff) {
            uint32_t ip4 = ((uint32_t)b[12] << 24) | ((uint32_t)b[13] << 16) | ((uint32_t)b[14] << 8) | (uint32_t)b[15];
            return CKClassifyIPv4(ip4);
        }
        uint16_t g0 = ((uint16_t)b[0] << 8) | (uint16_t)b[1];
        if ((g0 & 0xfe00) == 0xfc00 || (g0 & 0xffc0) == 0xfe80 || (g0 & 0xff00) == 0xff00) return CKAddrPrivate;
        return CKAddrPublic;
    }
    // Catch legacy numeric IPv4 (e.g. 0x7f000001, 2130706433, 0177.0.0.1) via inet_aton.
    if (inet_aton(cs, &a4) == 1) {
        return CKClassifyIPv4(ntohl(a4.s_addr));
    }
    return CKAddrPublic;
}

static BOOL CKPrivateNetworkAllowed(NSDictionary *req) {
    if (req && CKFlag(req, @"allow_private_network", NO)) return YES;
    const char *env = getenv("CLACKIUM_ALLOW_PRIVATE_NETWORK");
    if (!env || !*env) return NO;
    return (!strcmp(env, "1") || !strcasecmp(env, "true") || !strcasecmp(env, "yes"));
}

/* Anchor jumps may go through policy without any provisional load callbacks. */
static BOOL CKFragmentOnly(NSURL *from, NSURL *to) {
    if (!from || !to || (!from.fragment && !to.fragment)) return NO;
    NSURLComponents *a = [NSURLComponents componentsWithURL:from resolvingAgainstBaseURL:YES];
    NSURLComponents *b = [NSURLComponents componentsWithURL:to resolvingAgainstBaseURL:YES];
    a.fragment = nil;
    b.fragment = nil;
    return [a.URL isEqual:b.URL];
}

static NSString *CKLogURL(NSURL *url) {
    if (!url) return @"";
    NSURLComponents *c = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    c.user = nil; c.password = nil; c.query = nil; c.fragment = nil;
    return c.string ?: @"";
}

@implementation CKSession
/* A replacement can be approved before the previous completion arrives.
 * Neither that completion nor stopLoading's cancellation belongs to the new load. */
- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(WKNavigation *)n {
    self.navGeneration++;
    self.pending = n;
    self.awaitingStart = NO;
    self.navDone = NO;
    self.navCommitted = NO;
    self.navError = nil;
    self.status = 0;
    CKWake();
}
- (void)finish:(WKNavigation *)n error:(NSError *)e {
    if (n != self.pending || n == self.stopped || self.awaitingStart) return;
    if (e && e.code == NSURLErrorCancelled && self.navError) return;
    self.navError = e.localizedDescription;
    self.navDone = YES;
    CKWake();
}
- (void)webView:(WKWebView *)w didCommitNavigation:(WKNavigation *)n {
    self.documentGeneration++;
    if (n == self.pending && !self.awaitingStart) { self.navCommitted = YES; CKWake(); }
}
- (void)webView:(WKWebView *)w didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)n {
    if (n != self.pending) return;
    // A server redirect receives another action policy but no second didStart.
    // The intermediate status and response length are not exposed by WebKit.
    self.awaitingStart = NO;
    self.previousRequest[@"redirect_to"] = self.documentRequest[@"url"] ?: CKLogURL(w.URL);
}
- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n { [self finish:n error:nil]; }
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self finish:n error:e]; }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self finish:n error:e]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w {
    self.navGeneration++;
    self.navError = @"web content process terminated";
    self.navDone = YES;
    CKWake();
}
- (void)webView:(WKWebView *)w decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
    if (r.forMainFrame) {
        if ([r.response isKindOfClass:[NSHTTPURLResponse class]]) self.status = ((NSHTTPURLResponse *)r.response).statusCode;
        self.documentRequest[@"url"] = CKLogURL(r.response.URL);
        if (self.status) self.documentRequest[@"status"] = @(self.status);
        if (r.response.expectedContentLength >= 0) self.documentRequest[@"size"] = @(r.response.expectedContentLength);
        self.documentRequest[@"duration_ms"] = @(llround(-self.requestStart.timeIntervalSinceNow * 1000));
    }
    if (r.forMainFrame && !r.canShowMIMEType) {
        self.navError = [NSString stringWithFormat:@"unsupported content type %@", r.response.MIMEType];
        self.navDone = YES;
        CKWake();
        decide(WKNavigationResponsePolicyCancel);
        return;
    }
    decide(WKNavigationResponsePolicyAllow);
}
- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    NSURL *u = a.request.URL;
    NSString *scheme = u.scheme.lowercaseString ?: @"";
    if ([scheme isEqualToString:@"file"] && !self.allowFileNav) {
        if (a.targetFrame.isMainFrame) {
            self.navGeneration++;
            self.navError = @"file navigation not permitted";
            self.navDone = YES;
            CKWake();
        }
        decide(WKNavigationActionPolicyCancel);
        return;
    }
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        NSInteger targetSpace = CKAddressSpaceForURL(u);
        if (!self.allowPrivateNetwork && targetSpace < self.navSpace) {
            if (a.targetFrame.isMainFrame) {
                self.navGeneration++;
                self.navError = [NSString stringWithFormat:@"private network navigation blocked: %@ (set CLACKIUM_ALLOW_PRIVATE_NETWORK=1 to allow)", u.host ?: @""];
                self.navDone = YES;
                CKWake();
            }
            decide(WKNavigationActionPolicyCancel);
            return;
        }
        if (a.targetFrame.isMainFrame) {
            self.allowFileNav = NO;
            if (targetSpace > self.navSpace) self.navSpace = targetSpace;
        }
    }
    if (a.targetFrame.isMainFrame && !CKFragmentOnly(w.URL, u)) {
        self.previousRequest = self.documentRequest;
        if (self.previousRequest && !self.previousRequest[@"duration_ms"])
            self.previousRequest[@"duration_ms"] = @(llround(-self.requestStart.timeIntervalSinceNow * 1000));
        self.requestStart = [NSDate date];
        self.documentRequest = [@{@"url": CKLogURL(u), @"type": @"document"} mutableCopy];
        if (a.request.HTTPMethod) self.documentRequest[@"method"] = a.request.HTTPMethod;
        if (self.network.count < CKMaxLog) [self.network addObject:self.documentRequest];
        self.navGeneration++;
        self.awaitingStart = YES;
        self.navDone = self.navCommitted = NO;
        self.navError = nil;
    }
    decide(WKNavigationActionPolicyAllow);
}
/* New-window links load in place: allow only http, https, and about. */
- (WKWebView *)webView:(WKWebView *)w createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    NSString *scheme = a.request.URL.scheme.lowercaseString ?: @"";
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"about"]) {
        [w loadRequest:a.request];
    }
    return nil;
}
- (void)userContentController:(WKUserContentController *)u didReceiveScriptMessage:(WKScriptMessage *)m {
    (void)u;
    if ([m.name isEqual:@"ckTraversal"] && m.frameInfo.isMainFrame) {
        self.traversalGeneration++;
        CKWake();
        return;
    }
    if ([m.name isEqual:@"clackiumShield"]) {
        id n = [m.body isKindOfClass:[NSDictionary class]] ? m.body[@"blocked"] : nil;
        if (m.frameInfo.isMainFrame && [n isKindOfClass:[NSNumber class]]) self.shieldHits = MAX(0, [n longLongValue]);
        return;
    }
    if (![m.body isKindOfClass:[NSString class]]) return;
    NSString *raw = (NSString *)m.body;
    NSUInteger msgBytes = [raw lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (msgBytes == 0 || msgBytes > CKMaxLogMsgBytes) return;
    BOOL isConsole = [raw containsString:@"\"k\":\"console\""] || [raw containsString:@"\"k\": \"console\""];
    if (isConsole) {
        if (self.console.count >= CKMaxLog || self.consoleBytes + msgBytes > CKMaxLogBytes) return;
    } else {
        if (self.network.count >= CKMaxLog || self.networkBytes + msgBytes > CKMaxLogBytes) return;
    }
    NSDictionary *d = CKDecode(raw);
    if (![d isKindOfClass:[NSDictionary class]]) return;
    NSString *kind = CKStr(d, @"k");
    BOOL consoleKind = [kind isEqualToString:@"console"];
    NSMutableArray *log = consoleKind ? self.console : self.network;
    NSUInteger curBytes = consoleKind ? self.consoleBytes : self.networkBytes;
    if (log.count >= CKMaxLog || curBytes + msgBytes > CKMaxLogBytes) return;
    NSMutableDictionary *entry = [d mutableCopy];
    [entry removeObjectForKey:@"k"];
    [log addObject:entry];
    if (consoleKind) self.consoleBytes += msgBytes;
    else self.networkBytes += msgBytes;
}
@end

static NSMutableDictionary<NSNumber *, CKSession *> *CKSessions;
static int64_t CKNextId = 1;

/* Private device-scale switch, used only when the running WebKit still has it. */
static void CKPrivateDouble(id obj, NSString *name, double v) {
    SEL s = NSSelectorFromString(name);
    if (![obj respondsToSelector:s]) return;
    CGFloat arg = v;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:[obj methodSignatureForSelector:s]];
    inv.selector = s;
    [inv setArgument:&arg atIndex:2];
    [inv invokeWithTarget:obj];
}

/* Mutes every media element and audio context of the page, frames included. The page cannot tell and its audio still runs. */
static BOOL CKMute(WKWebView *web) {
    SEL s = NSSelectorFromString(@"_setPageMuted:");
    if (![web respondsToSelector:s]) return NO;
    NSInteger audio = 1; /* _WKMediaAudioMuted */
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:[web methodSignatureForSelector:s]];
    inv.selector = s;
    [inv setArgument:&audio atIndex:2];
    [inv invokeWithTarget:web];
    return YES;
}

static double CKEffectiveScale(CKSession *s) {
    double backing = s.window.backingScaleFactor > 0 ? s.window.backingScaleFactor : 1.0;
    return MAX(MAX(s.dpr, backing), 1.0);
}

static double CKMaxHeightForBudget(double width, double scale, double maxPixels, double maxPts) {
    double denom = MAX(1.0, width * scale * scale);
    double h = floor(maxPixels / denom);
    return MAX(1.0, MIN(maxPts, h));
}

static void CKResize(CKSession *s, double w, double h) {
    double cw = MIN(MAX(w, 1.0), 8192.0);
    double maxH = CKMaxHeightForBudget(cw, CKEffectiveScale(s), CKMaxTilePixels, CKMaxPagePoints);
    double ch = MIN(MAX(h, 1.0), maxH);
    [s.window setContentSize:NSMakeSize(cw, ch)];
    s.web.frame = NSMakeRect(0, 0, cw, ch);
}

static NSString *CKApplyViewport(CKSession *s, NSDictionary *req) {
    double w = CKNum(req, @"width", s.width), h = CKNum(req, @"height", s.height);
    double dpr = CKNum(req, @"dpr", s.dpr);
    if (!(w >= 1 && w <= 8192 && dpr >= 0.5 && dpr <= 4))
        return @"unsupported viewport: width must be 1..8192 and dpr 0.5..4";
    double scale = MAX(MAX(dpr, s.window.backingScaleFactor > 0 ? s.window.backingScaleFactor : 1.0), 1.0);
    double maxH = CKMaxHeightForBudget(w, scale, CKMaxTilePixels, 8192.0);
    if (!(h >= 1 && h <= maxH))
        return [NSString stringWithFormat:@"unsupported viewport %gx%g: height must be 1..%.0f at width %g and effective scale %g", w, h, maxH, w, scale];
    if (dpr != s.dpr) {
        s.dpr = dpr;
        CKPrivateDouble(s.web, @"_setOverrideDeviceScaleFactor:", dpr);
    }
    if (w != s.width || h != s.height) CKResize(s, w, h);
    s.width = w; s.height = h;
    NSString *ua = CKStr(req, @"user_agent");
    if (ua.length) s.web.customUserAgent = ua;
    return nil;
}

static void CKDestroy(CKSession *s) {
    if (!s) return;
    [s.web stopLoading];
    [s.web.configuration.userContentController removeScriptMessageHandlerForName:@"ck"];
    if (s.shield) [s.web.configuration.userContentController removeScriptMessageHandlerForName:@"clackiumShield"];
    [s.web.configuration.userContentController removeScriptMessageHandlerForName:@"ckTraversal" contentWorld:WKContentWorld.defaultClientWorld];
    s.web.navigationDelegate = nil;
    s.web.UIDelegate = nil;
    [s.web removeFromSuperview];
    [s.window close];
    s.web = nil;
    s.window = nil;
    CKSpin(0.001);
}

static void CKParkSession(CKSession *s) {
    if (!s || !s.persistent || s.parked || !s.web) return;
    s.parked = YES;
    if (@available(macOS 14.0, *)) {
        s.web.configuration.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicySuspend;
    }
    if (@available(macOS 12.0, *)) {
        [s.web setAllMediaPlaybackSuspended:YES completionHandler:nil];
    }
}

static void CKUnparkSession(CKSession *s, NSDictionary *req) {
    if (!s || !s.parked || !s.web) return;
    s.parked = NO;
    if (@available(macOS 14.0, *)) {
        s.web.configuration.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    }
    if (@available(macOS 12.0, *)) {
        if (CKFlag(req, @"pause_media", NO)) s.userPausedMedia = YES;
        else if (CKFlag(req, @"resume_media", NO)) s.userPausedMedia = NO;
        if (!s.userPausedMedia) {
            [s.web setAllMediaPlaybackSuspended:NO completionHandler:nil];
        }
    }
}

/* WebKit wraps CryptoKeys that a page stores with a master key it keeps in the login Keychain. Any
 * build whose signature differs from the one that made that item gets a permission dialog, on
 * screen, from a headless process. Sessions keep nothing on disk, so a key that lives as long as
 * the process does the same job: hand WebKit that one and it never opens the Keychain. */
@interface CKStoreDelegate : NSObject
@end
@implementation CKStoreDelegate
- (void)webCryptoMasterKey:(void (^)(NSData *))done {
    static NSData *key;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint8_t raw[16]; /* WebKit's wrapping format takes a 128-bit key */
        if (SecRandomCopyBytes(kSecRandomDefault, sizeof raw, raw) == errSecSuccess) key = [NSData dataWithBytes:raw length:sizeof raw];
    });
    done(key);
}
@end

static void CKKeepOutOfKeychain(WKWebsiteDataStore *store) {
    static CKStoreDelegate *delegate; /* the store holds it weakly */
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        delegate = [CKStoreDelegate new];
        /* Second lock, for a WebKit without the hook: a Keychain call that needs a dialog fails instead. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        SecKeychainSetUserInteractionAllowed(false);
#pragma clang diagnostic pop
    });
    SEL set = NSSelectorFromString(@"set_delegate:");
    if ([store respondsToSelector:set]) ((void (*)(id, SEL, id))[store methodForSelector:set])(store, set, delegate);
}

static CKSession *CKCreate(void) {
    [NSApplication sharedApplication];
    if (!NSApp.running) [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

    CKSession *s = [CKSession new];
    s.console = [NSMutableArray new];
    s.network = [NSMutableArray new];
    s.historyIDs = [NSMapTable weakToStrongObjectsMapTable];
    s.scripts = [NSMutableDictionary new];
    s.worlds = [NSMutableDictionary new];
    s.width = 1280; s.height = 720; s.dpr = 1; s.timeoutMs = 15000;

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    CKKeepOutOfKeychain(cfg.websiteDataStore);
    cfg.applicationNameForUserAgent = @"Version/18.0 Safari/605.1.15";
    if (@available(macOS 14.0, *)) cfg.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    [cfg.userContentController addScriptMessageHandler:s name:@"ck"];
    // Listen before page scripts, in a separate world. Traversal may not change the URL.
    [cfg.userContentController addScriptMessageHandler:s contentWorld:WKContentWorld.defaultClientWorld name:@"ckTraversal"];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:
        @"for (const type of ['popstate','hashchange']) addEventListener(type, e => {"
        @"if (e.isTrusted) webkit.messageHandlers.ckTraversal.postMessage(null); }, true);"
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:WKContentWorld.defaultClientWorld]];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@(CK_JS_HOOKS)
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];

    NSRect frame = NSMakeRect(0, 0, s.width, s.height);
    s.window = [[CKOffscreenWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, s.width, s.height)
                styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    s.window.releasedWhenClosed = NO;
    s.web = [[WKWebView alloc] initWithFrame:frame configuration:cfg];
    s.web.navigationDelegate = s;
    s.web.UIDelegate = s;
    CKPrivateDouble(s.web, @"_setOverrideDeviceScaleFactor:", s.dpr);
    if (!ck_sound_wanted() && !CKMute(s.web)) {
        fputs("clackium: this WebKit cannot mute a page; refusing to open one that could be heard (--sound allows it)\n", stderr);
        /* Clean up script message handler and delegates to prevent retain cycle on failure. */
        CKDestroy(s);
        return nil;
    }
    [s.window.contentView addSubview:s.web];
    return s;
}

#pragma mark - JavaScript

/* Run an async function body and return what it resolved to, undecoded. */
static id CKCallRaw(CKSession *s, NSString *body, NSDictionary *args, WKContentWorld *world, NSDate *deadline, NSString **err) {
    __block BOOL done = NO;
    __block id value = nil;
    __block NSString *failure = nil;
    [s.web callAsyncJavaScript:body arguments:args inFrame:nil inContentWorld:world completionHandler:^(id r, NSError *e) {
        value = r;
        if (e) failure = e.userInfo[@"WKJavaScriptExceptionMessage"] ?: e.localizedDescription;
        done = YES;
        CKWake();
    }];
    if (!CKPump(deadline, ^BOOL { return done; })) failure = @"timeout";
    if (err) *err = failure;
    return failure ? nil : value;
}
/* The body must resolve to a JSON string or null. */
static id CKCall(CKSession *s, NSString *body, NSDictionary *args, WKContentWorld *world, NSDate *deadline, NSString **err) {
    return CKDecode(CKCallRaw(s, body, args, world, deadline, err));
}
/* Evaluate `expr` with the helpers as `__h`. They are sent only to a document
 * that does not have them yet; without them nothing in `expr` runs. */
static id CKWithHelpers(CKSession *s, NSString *expr, NSDictionary *args, NSDate *deadline, NSString **err) {
    NSString *body = [NSString stringWithFormat:@"const __h = window.__ckh; if (!__h) return 0; return JSON.stringify(%@);", expr];
    id raw = CKCallRaw(s, body, args, WKContentWorld.defaultClientWorld, deadline, err);
    if ([raw isKindOfClass:[NSNumber class]]) {
        body = [NSString stringWithFormat:@"%s\nconst __h = window.__ckh; return JSON.stringify(%@);", CK_JS_HELPERS, expr];
        raw = CKCallRaw(s, body, args, WKContentWorld.defaultClientWorld, deadline, err);
    }
    return CKDecode(raw);
}
static id CKHelper(CKSession *s, NSString *expr, NSDictionary *args, NSDate *deadline, NSString **err) {
    return CKWithHelpers(s, [@"__h." stringByAppendingString:expr], args, deadline, err);
}
static NSString *CKWaitSelector(CKSession *s, NSString *target, NSDate *deadline) {
    NSString *waitBody =
        @"if (!window.__ckh) return 'no_helpers';"
        @"const __h = window.__ckh;"
        @"try { if (__h.exists(t)) return 'found'; } catch (e) { return String(e); }"
        @"const ms = Math.max(0, Math.floor(timeoutMs));"
        @"if (ms <= 0) return 'timeout';"
        @"return await new Promise((resolve) => {"
        @"  let settled = false, mo = null, timer = 0, poll = 0;"
        @"  const finish = (v) => {"
        @"    if (settled) return; settled = true;"
        @"    if (mo) { try { mo.disconnect(); } catch (e) {} mo = null; }"
        @"    if (timer) { clearTimeout(timer); timer = 0; }"
        @"    if (poll) { clearInterval(poll); poll = 0; }"
        @"    window.removeEventListener('pagehide', onNav);"
        @"    window.removeEventListener('beforeunload', onNav);"
        @"    resolve(v);"
        @"  };"
        @"  const onNav = () => finish('nav');"
        @"  const check = () => { try { if (__h.exists(t)) finish('found'); } catch (e) { finish(String(e)); } };"
        @"  window.addEventListener('pagehide', onNav, { once: true });"
        @"  window.addEventListener('beforeunload', onNav, { once: true });"
        @"  try {"
        @"    const root = document.documentElement || document;"
        @"    mo = new MutationObserver(check);"
        @"    mo.observe(root, { childList: true, subtree: true, attributes: true, characterData: true });"
        @"  } catch (e) { finish(String(e)); return; }"
        @"  poll = setInterval(check, 100);"
        @"  timer = setTimeout(() => { check(); finish('timeout'); }, ms);"
        @"  check();"
        @"});";

    for (;;) {
        NSTimeInterval rem = deadline.timeIntervalSinceNow;
        if (rem <= 0) return @"timeout";
        NSUInteger generation = s.navGeneration;
        NSString *err = nil;
        id raw = CKCallRaw(s, waitBody, @{@"t": target, @"timeoutMs": @(rem * 1000.0)}, WKContentWorld.defaultClientWorld, deadline, &err);
        if ([raw isEqual:@"found"]) return nil;
        if ([raw isEqual:@"no_helpers"]) {
            NSString *inject = [NSString stringWithFormat:@"%s\nreturn 1;", CK_JS_HELPERS];
            if (CKCallRaw(s, inject, @{}, WKContentWorld.defaultClientWorld, deadline, &err)) continue;
        }
        if ([raw isKindOfClass:[NSString class]] && ![raw isEqual:@"nav"] && ![raw isEqual:@"no_helpers"]) return raw;
        if (![raw isEqual:@"nav"] && generation == s.navGeneration && !s.web.loading)
            return err ?: @"selector check failed";
        /* Only reattach the observer when navigation interrupted the wait. */
        if (!CKPump(deadline, ^BOOL { return !s.web.loading; })) return @"timeout";
        if (s.navError) return [@"navigation: " stringByAppendingString:s.navError];
    }
}
static int js_syntax_ok(const char *script) {
    static JSGlobalContextRef ctx;
    if (!ctx) ctx = JSGlobalContextCreate(NULL);
    JSStringRef s = JSStringCreateWithUTF8CString(script);
    bool ok = JSCheckScriptSyntax(ctx, s, NULL, 1, NULL);
    JSStringRelease(s);
    return ok;
}

/* Page source is compiled as a function body, never passed to eval, so a content
 * security policy without 'unsafe-eval' cannot block it. Syntax is checked first
 * (nothing runs), so the source executes exactly once. */
static int body_parses(const char *head, size_t n, const char *mid, const char *tail, const char *end) {
    size_t cap = n + strlen(mid) + strlen(tail) + strlen(end) + 32;
    char *t = malloc(cap);
    if (!t) return 0;
    snprintf(t, cap, "(async () => {\n%.*s%s%s%s\n})", (int)n, head, mid, tail, end);
    int ok = js_syntax_ok(t);
    free(t);
    return ok;
}

/* A malloc'd body returning the value of an expression, or of the last statement
 * when one can be split off; otherwise the source itself (explicit `return`). */
static char *eval_body(const char *src) {
    static const char open[] = "return await (\n", close[] = "\n);";
    size_t n = strlen(src);
    while (n && strchr(" \t\r\n;", src[n - 1])) n--;
    char *s = strndup(src, n), *out = NULL;
    if (!s) return NULL;
    size_t cap = strlen(src) + sizeof open + sizeof close + 2;
    if (body_parses("", 0, open, s, close)) {
        if ((out = malloc(cap))) snprintf(out, cap, "%s%s%s", open, s, close);
    }
    for (size_t i = n, tries = 0; !out && i-- > 1 && tries < 256;) {
        if (s[i] != ';' && s[i] != '\n') continue;
        const char *tail = s + i + 1;
        while (*tail && strchr(" \t\r\n", *tail)) tail++;
        /* A newline before these continues the statement instead of ending it. */
        if (!*tail || (s[i] == '\n' && strchr("([`+-/.*,?:&|=<>", *tail))) continue;
        tries++;
        if (body_parses(s, i + 1, "@", "", "")) continue; /* split inside a comment */
        if (!body_parses(s, i + 1, "\nreturn await (\n", tail, close)) continue;
        if ((out = malloc(cap))) snprintf(out, cap, "%.*s\n%s%s%s", (int)(i + 1), s, open, tail, close);
    }
    free(s);
    return out ? out : strdup(src);
}

static WKContentWorld *CKWorld(CKSession *s, NSString *name) {
    if (!name.length) return WKContentWorld.pageWorld;
    if (!s.worlds[name]) s.worlds[name] = [WKContentWorld worldWithName:name];
    return s.worlds[name];
}

static id CKEvalInWorld(CKSession *s, NSString *src, WKContentWorld *world, NSDate *deadline, NSString **err) {
    char *body = eval_body(src.UTF8String ?: "");
    if (!body) { if (err) *err = @"out of memory"; return nil; }
    NSString *js = [NSString stringWithFormat:
        @"const v = await (async () => {\n%@\n})(); const j = JSON.stringify(v); return j === undefined ? null : j;", @(body)];
    free(body);
    return CKCall(s, js, @{@"__ckGeneration": @(s.documentGeneration)}, world, deadline, err);
}

static id CKEval(CKSession *s, NSString *src, NSDate *deadline, NSString **err) {
    return CKEvalInWorld(s, src, WKContentWorld.pageWorld, deadline, err);
}

#pragma mark - Cookies

static NSArray<NSHTTPCookie *> *CKAllCookies(CKSession *s, NSDate *deadline) {
    __block NSArray *out = nil;
    [s.web.configuration.websiteDataStore.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *c) { out = c; CKWake(); }];
    return CKPump(deadline, ^BOOL { return out != nil; }) ? out : nil;
}
static BOOL CKDeleteCookies(CKSession *s, NSArray *removed, NSDate *deadline) {
    NSArray *all = CKAllCookies(s, deadline);
    if (!all) return NO;
    WKHTTPCookieStore *store = s.web.configuration.websiteDataStore.httpCookieStore;
    __block NSUInteger waiting = 0;
    for (NSHTTPCookie *c in all) {
        for (NSDictionary *key in removed) {
            if (![key isKindOfClass:NSDictionary.class] || ![c.name isEqual:CKStr(key, @"name")] ||
                ![c.path isEqual:CKStr(key, @"path")] || ![c.domain.lowercaseString isEqual:CKStr(key, @"domain").lowercaseString]) continue;
            waiting++;
            [store deleteCookie:c completionHandler:^{ if (--waiting == 0) CKWake(); }];
            break;
        }
    }
    return CKPump(deadline, ^BOOL { return waiting == 0; });
}
static void CKSetCookies(CKSession *s, NSArray *cookies, NSDate *deadline) {
    if (![cookies isKindOfClass:[NSArray class]]) return;
    __block NSUInteger waiting = 0;
    for (NSDictionary *c in cookies) {
        if (![c isKindOfClass:[NSDictionary class]] || !CKStr(c, @"name").length || !CKStr(c, @"domain").length) continue;
        NSMutableDictionary *p = [NSMutableDictionary new];
        p[NSHTTPCookieName] = CKStr(c, @"name");
        p[NSHTTPCookieValue] = CKStr(c, @"value");
        p[NSHTTPCookieDomain] = CKStr(c, @"domain");
        p[NSHTTPCookiePath] = CKStr(c, @"path").length ? CKStr(c, @"path") : @"/";
        double exp = CKNum(c, @"expires", 0);
        if (exp > 0) p[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:exp];
        if (CKFlag(c, @"secure", NO)) p[NSHTTPCookieSecure] = @"TRUE";
        if (CKFlag(c, @"http_only", NO)) p[@"HttpOnly"] = @"TRUE";
        NSString *ss = CKStr(c, @"same_site").lowercaseString;
        if ([ss isEqualToString:@"lax"]) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteLax;
        if ([ss isEqualToString:@"strict"]) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteStrict;
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:p];
        if (!cookie) continue;
        waiting++;
        [s.web.configuration.websiteDataStore.httpCookieStore setCookie:cookie completionHandler:^{ if (--waiting == 0) CKWake(); }];
    }
    CKPump(deadline, ^BOOL { return waiting == 0; });
}
static NSArray *CKCookieJSON(NSArray<NSHTTPCookie *> *cookies) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSHTTPCookie *c in cookies) {
        NSString *ss = @"";
        if ([c.sameSitePolicy.lowercaseString isEqualToString:@"lax"]) ss = @"Lax";
        if ([c.sameSitePolicy.lowercaseString isEqualToString:@"strict"]) ss = @"Strict";
        [out addObject:@{@"name": c.name, @"value": c.value, @"domain": c.domain, @"path": c.path,
            @"expires": @((long long)(c.expiresDate ? c.expiresDate.timeIntervalSince1970 : 0)),
            @"secure": c.secure ? @YES : @NO, @"http_only": c.HTTPOnly ? @YES : @NO, @"same_site": ss}];
    }
    return out;
}

#pragma mark - Navigation

static BOOL CKWaitIdle(CKSession *s, NSDate *deadline) {
    NSDate *quietSince = [NSDate date];
    double last = -1;
    double sleepMs = 25.0;
    while (deadline.timeIntervalSinceNow > 0) {
        /* The counter lives in the page world and state() in ours: ask both at once. */
        __block id busy = nil;
        [s.web callAsyncJavaScript:@"return window.__ckNet ? (window.__ckNet.activeCount ? window.__ckNet.activeCount() : window.__ckNet.inflight) : 0;" arguments:@{} inFrame:nil
                    inContentWorld:WKContentWorld.pageWorld completionHandler:^(id r, NSError *e) { (void)e; busy = r ?: @0; CKWake(); }];
        NSDictionary *st = CKHelper(s, @"state()", @{}, deadline, NULL);
        CKPump(deadline, ^BOOL { return busy != nil; });
        id inflight = busy;
        double count = [st isKindOfClass:[NSDictionary class]] ? CKNum(st, @"resources", 0) : 0;
        BOOL active = (count != last || [inflight doubleValue] > 0 || s.web.loading);
        if (active) {
            quietSince = [NSDate date];
            sleepMs = MIN(100.0, sleepMs * 1.4);
        } else {
            sleepMs = 40.0;
        }
        last = count;
        double quietSec = -quietSince.timeIntervalSinceNow;
        if (quietSec >= 0.5) return YES;
        double toQuietMs = (0.5 - quietSec) * 1000.0 + 5.0;
        double waitMs = active ? sleepMs : MIN(sleepMs, toQuietMs);
        CKSleep(MIN(waitMs, MAX(0.0, deadline.timeIntervalSinceNow * 1000.0)));
    }
    return NO;
}

static NSDictionary *CKHistory(CKSession *s, NSInteger wanted, WKBackForwardListItem **target) {
    WKBackForwardList *list = s.web.backForwardList;
    NSMutableArray *entries = [NSMutableArray new];
    NSInteger current = list.backList.count;
    for (NSInteger i = -current; i <= (NSInteger)list.forwardList.count; i++) {
        WKBackForwardListItem *item = [list itemAtIndex:i];
        if (!item) continue;
        NSNumber *key = [s.historyIDs objectForKey:item];
        if (!key) {
            key = @(++s.nextHistoryID);
            [s.historyIDs setObject:key forKey:item];
        }
        if (target && key.integerValue == wanted) *target = item;
        [entries addObject:@{@"id": key, @"url": item.URL.absoluteString ?: @"", @"title": item.title ?: @"",
                             @"userTypedURL": item.initialURL.absoluteString ?: @"", @"transitionType": @"other"}];
    }
    return @{@"currentIndex": @(current), @"entries": entries};
}

static NSString *CKDocumentScript(CKSession *s, NSDictionary *params, BOOL install, NSMutableDictionary *resp) {
    WKUserContentController *controller = s.web.configuration.userContentController;
    if (install) {
        if (![params[@"source"] isKindOfClass:NSString.class]) return @"missing script source";
        NSString *name = CKStr(params, @"worldName");
        WKContentWorld *world = CKWorld(s, name);
        WKUserScript *script = [[WKUserScript alloc] initWithSource:params[@"source"] injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:world];
        NSString *key = @(++s.nextScriptID).stringValue;
        s.scripts[key] = script;
        [controller addUserScript:script];
        resp[@"script_result"] = @{@"identifier": key};
    } else {
        NSString *key = CKStr(params, @"identifier");
        WKUserScript *script = s.scripts[key];
        if (!script) return @"unknown script identifier";
        NSArray *registered = controller.userScripts;
        [controller removeAllUserScripts];
        for (WKUserScript *other in registered) if (other != script) [controller addUserScript:other];
        [s.scripts removeObjectForKey:key];
        resp[@"script_result"] = @{};
    }
    return nil;
}

static NSString *CKNavigate(CKSession *s, NSDictionary *req, NSDate *deadline) {
    s.navSalvaged = NO;
    NSString *url = CKStr(req, @"url"), *op = CKStr(req, @"navigation");
    BOOL hasHtml = [req[@"html"] isKindOfClass:[NSString class]];
    if (!url.length && !hasHtml && !op.length) return nil;
    NSURL *u = url.length ? [NSURL URLWithString:url] : [NSURL URLWithString:@"about:blank"];
    if (!u || (url.length && !u.scheme)) return [@"invalid url: " stringByAppendingString:url];
    WKBackForwardListItem *item = nil;
    BOOL refresh = [op isEqual:@"refresh"];
    if (op.length && !refresh) {
        if ([op isEqual:@"back"]) item = s.web.backForwardList.backItem;
        else if ([op isEqual:@"forward"]) item = s.web.backForwardList.forwardItem;
        else {
            CKHistory(s, CKNum(req, @"entry_id", -1), &item);
            if (!item) return @"unknown history entry";
        }
        if (!item || item == s.web.backForwardList.currentItem) return nil;
        u = item.URL;
    }
    BOOL fragmentOnly = !item && !hasHtml && !refresh && CKFragmentOnly(s.web.URL, u);
    NSUInteger document = s.documentGeneration, traversal = s.traversalGeneration;
    s.awaitingStart = NO;
    s.navDone = NO;
    s.navCommitted = NO;
    s.navError = nil;
    s.allowPrivateNetwork = CKPrivateNetworkAllowed(req);
    if (!op.length) s.allowFileNav = u.fileURL;
    {
        NSURL *spaceURL = refresh ? (s.web.URL ?: u) : u;
        NSString *ns = spaceURL.scheme.lowercaseString ?: @"";
        if ([ns isEqualToString:@"http"] || [ns isEqualToString:@"https"]) {
            s.navSpace = CKAddressSpaceForURL(spaceURL);
        } else {
            s.navSpace = CKAddrLoopback;
        }
    }
    if (item) {
        s.pending = [s.web goToBackForwardListItem:item];
    } else if (refresh) {
        s.pending = [s.web reload];
    } else if (hasHtml) {
        s.pending = [s.web loadHTMLString:req[@"html"] baseURL:u];
    } else if (u.fileURL) {
        s.pending = [s.web loadFileURL:u allowingReadAccessToURL:u.URLByDeletingLastPathComponent];
    } else {
        NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
        NSDictionary *headers = req[@"headers"];
        if ([headers isKindOfClass:[NSDictionary class]])
            for (NSString *k in headers) [r setValue:CKStr(headers, k) forHTTPHeaderField:k];
        s.pending = [s.web loadRequest:r];
    }
    if (!s.pending && !item) return nil;
    if (fragmentOnly) {
        // An anchor jump updates URL without didCommit/didFinish callbacks.
        BOOL reached = CKPump(deadline, ^BOOL { return [s.web.URL isEqual:u] || s.navDone; });
        s.pending = nil;
        if (!reached) return @"timeout: navigation";
        return s.navError ? [@"navigation: " stringByAppendingString:s.navError] : nil;
    }
    [s.console removeAllObjects];
    [s.network removeAllObjects];
    s.documentRequest = s.previousRequest = nil;
    s.consoleBytes = 0;
    s.networkBytes = 0;
    s.status = hasHtml ? 200 : 0;
    BOOL dcl = [CKStr(req, @"wait_until").lowercaseString isEqualToString:@"domcontentloaded"];
    BOOL ok = NO;
    while (deadline.timeIntervalSinceNow > 0) {
        if (!CKPump(deadline, ^BOOL {
            // Item identity distinguishes same-URL state entries. A list update alone
            // can precede a cross-document commit, so require a traversal event too.
            if (item && document == s.documentGeneration && traversal != s.traversalGeneration &&
                s.web.backForwardList.currentItem == item && !s.web.loading && !s.navError) {
                s.awaitingStart = NO;
                s.navDone = YES;
            }
            return s.navDone || (dcl && s.navCommitted);
        })) break;
        NSUInteger generation = s.navGeneration;
        if (!s.navDone) {
            NSDate *probe = [deadline earlierDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
            id ready = CKCallRaw(s, @"return !!(window.__ckDcl || document.readyState === 'complete');", @{}, WKContentWorld.pageWorld, probe, NULL);
            if (![ready boolValue]) { CKSleep(10); continue; }
        }
        // Let an inline location replacement reach policy/start before any user code runs.
        CKSleep(MIN(25, MAX(0, deadline.timeIntervalSinceNow * 1000)));
        if (generation == s.navGeneration && !s.awaitingStart && (dcl || !s.web.loading || s.navError)) {
            ok = YES;
            break;
        }
    }
    if (!ok) {
        s.stopped = s.pending;
        s.navSalvaged = s.navCommitted;
        [s.web stopLoading];
        if (!s.navSalvaged) return @"timeout: navigation";
        CKSleep(120);
    }
    return s.navError ? [@"navigation: " stringByAppendingString:s.navError] : nil;
}

static NSString *CKScreenshot(CKSession *s, NSDictionary *req, NSDate *deadline, NSMutableDictionary *resp);

/* Turns the ad shield on or off for later page loads. Rules are compiled once per machine and
 * looked up after that. A failure is an error: a page must not load unprotected by surprise. */
static NSString *CKSetShield(CKSession *s, BOOL on) {
    if (on == (s.shield != nil)) return nil;
    WKUserContentController *c = s.web.configuration.userContentController;
    if (!on) {
        [c removeAllContentRuleLists];
        [c removeScriptMessageHandlerForName:@"clackiumShield"];
        NSArray<WKUserScript *> *all = [c.userScripts copy];
        [c removeAllUserScripts];
        for (WKUserScript *u in all) if (u != s.shield) [c addUserScript:u];
        s.shield = nil;
        return nil;
    }
    __block BOOL done = NO;
    __block WKContentRuleList *rules = nil;
    __block NSString *failure = nil;
    CKShieldCompileRuleList(@[], ^(WKContentRuleList *list, NSError *e) {
        rules = list; failure = e.localizedDescription; done = YES;
        CKWake();
    });
    CKPump([NSDate dateWithTimeIntervalSinceNow:30], ^BOOL { return done; });
    if (!rules) return [@"adblock: " stringByAppendingString:failure ?: @"rules were not ready in time"];
    s.shield = CKShieldUserScript();
    [c addContentRuleList:rules];
    [c addScriptMessageHandler:s name:@"clackiumShield"];
    [c addUserScript:s.shield];
    return nil;
}

static NSString *CKValidateRequest(NSDictionary *req) {
    if (CKFlag(req, @"full_page", NO) && CKStr(req, @"screenshot_selector").length)
        return @"screenshot: full_page and screenshot_selector are mutually exclusive";
    NSArray *actions = req[@"actions"];
    if (!actions) return nil;
    if (![actions isKindOfClass:[NSArray class]]) return @"actions must be an array";
    NSArray *ops = @[@"click", @"fill", @"type", @"select", @"check", @"hover", @"press", @"scroll", @"wait", @"screenshot"];
    for (NSDictionary *a in actions) {
        if (![a isKindOfClass:[NSDictionary class]]) return @"action is not an object";
        NSString *op = CKStr(a, @"op");
        if (![ops containsObject:op]) return [@"unknown action: " stringByAppendingString:op];
        if ([op isEqualToString:@"screenshot"]) {
            if (![a[@"path"] isKindOfClass:[NSString class]] || !CKStr(a, @"path").length) return @"screenshot action requires a path";
            if (CKFlag(a, @"full_page", NO) && CKStr(a, @"target").length) return @"screenshot: full_page and target are mutually exclusive";
        }
    }
    return nil;
}

/* Give DOM handlers a turn, then wait for the matching delegate completion,
 * not just isLoading (which can change before a failure is delivered). */
static NSString *CKSettle(CKSession *s, NSUInteger generation, NSDate *deadline, BOOL giveTurn) {
    if (giveTurn) CKSleep(MIN(30.0, MAX(0.0, deadline.timeIntervalSinceNow * 1000)));
    BOOL ready = CKPump(deadline, ^BOOL {
        return s.navGeneration != generation ? s.navDone : !s.web.loading;
    });
    if (s.navGeneration != generation && s.navError) return [@"navigation: " stringByAppendingString:s.navError];
    if (!ready || deadline.timeIntervalSinceNow <= 0) {
        if (s.web.loading) [s.web stopLoading];
        return @"timeout: action settling or navigation";
    }
    return nil;
}

static NSString *CKActions(CKSession *s, NSArray *actions, NSDate *deadline, NSMutableArray *results) {
    for (NSDictionary *a in actions) {
        NSString *op = CKStr(a, @"op"), *target = CKStr(a, @"target"), *value = CKStr(a, @"value");
        NSString *error = nil;
        NSUInteger generation = s.navGeneration;
        NSDate *limit = [deadline earlierDate:[NSDate dateWithTimeIntervalSinceNow:5]];
        NSMutableDictionary *result = [@{@"op": op, @"target": target} mutableCopy];
        if ([op isEqualToString:@"wait"]) {
            if (target.length) error = CKWaitSelector(s, target, deadline);
            else {
                double ms = 0;
                NSScanner *scanner = [NSScanner scannerWithString:value];
                if (![scanner scanDouble:&ms] || !scanner.isAtEnd || !isfinite(ms) || ms < 0) error = @"wait requires a target or nonnegative milliseconds";
                else if (ms > deadline.timeIntervalSinceNow * 1000) error = @"timeout: wait exceeds remaining deadline";
                else CKSleep(ms);
            }
        } else if ([op isEqualToString:@"screenshot"]) {
            NSMutableDictionary *shot = [a mutableCopy];
            shot[@"screenshot"] = a[@"path"];
            shot[@"screenshot_selector"] = target;
            error = CKScreenshot(s, shot, deadline, result);
        } else {
            for (;;) {
                NSString *jsErr = nil;
                NSDictionary *r = CKHelper(s, @"act(o, t, v)", @{@"o": op, @"t": target, @"v": value}, deadline, &jsErr);
                if (jsErr) error = jsErr;
                else if ([r isKindOfClass:[NSDictionary class]] && CKFlag(r, @"ok", NO)) error = nil;
                else error = [r isKindOfClass:[NSDictionary class]] ? CKStr(r, @"error") : @"no result";
                if (![error isEqualToString:@"not_found"] || limit.timeIntervalSinceNow <= 0) break;
                CKSleep(25);
            }
        }
        if (!error) error = CKSettle(s, generation, deadline, ![op isEqualToString:@"wait"] && ![op isEqualToString:@"screenshot"]);
        result[@"ok"] = error ? @NO : @YES;
        result[@"error"] = error ?: @"";
        [results addObject:result];
        if (error) return [NSString stringWithFormat:@"action %@ %@: %@", op, target, error];
    }
    return nil;
}

#pragma mark - Capture

static void CKWaitReadyToPaint(CKSession *s, NSDate *deadline) {
    double remMs = deadline.timeIntervalSinceNow * 1000.0;
    if (remMs <= 20.0) return;
    double capMs = MIN(350.0, remMs);
    NSDate *paintDeadline = [NSDate dateWithTimeIntervalSinceNow:(capMs + 50.0) / 1000.0];
    CKWithHelpers(s, @"await __h.readyToPaint(ms)", @{@"ms": @(capMs)}, paintDeadline, NULL);
}

static CGColorSpaceRef CKCaptureColorSpace(void) {
    static CGColorSpaceRef cs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    });
    return cs;
}

static NSImage *CKSnapshotImage(CKSession *s, NSRect rect, NSDate *deadline, NSString **err) {
    /* Enforce 8 MiP tile ceiling BEFORE asking WebKit to allocate a snapshot backing store. */
    double backing = s.window.backingScaleFactor > 0 ? s.window.backingScaleFactor : 1.0;
    double maxTileH = CKMaxHeightForBudget(MAX(1.0, rect.size.width), MAX(s.dpr, backing), CKMaxTilePixels, CKMaxPagePoints);
    if (rect.size.height > maxTileH) {
        if (err) *err = [NSString stringWithFormat:@"snapshot exceeds tile limit of %.0f points", maxTileH];
        return nil;
    }
    WKSnapshotConfiguration *cfg = [WKSnapshotConfiguration new];
    cfg.rect = rect;
    cfg.snapshotWidth = @(rect.size.width * s.dpr / backing);
    cfg.afterScreenUpdates = YES;
    __block BOOL done = NO;
    __block NSImage *image = nil;
    __block NSString *failure = nil;
    [s.web takeSnapshotWithConfiguration:cfg completionHandler:^(NSImage *i, NSError *e) {
        image = i;
        failure = e.localizedDescription;
        done = YES;
        CKWake();
    }];
    if (!CKPump(deadline, ^BOOL { return done; })) failure = @"timeout";
    if (!image && err) *err = failure ?: @"no image";
    return image;
}

static NSData *CKEncodeCGImageData(CGImageRef cg, BOOL jpeg, double quality) {
    if (!cg) return nil;
    NSMutableData *out = [NSMutableData data];
    CFStringRef uti = jpeg ? CFSTR("public.jpeg") : CFSTR("public.png");
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, uti, 1, NULL);
    if (!dest) return nil;
    NSDictionary *props = jpeg ? @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(quality)} : nil;
    CGImageDestinationAddImage(dest, cg, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok ? out : nil;
}

static NSString *CKWriteCGImageAtomically(CGImageRef cg, NSString *path, BOOL jpeg, double quality) {
    if (!cg || !path.length) return @"invalid image output";
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSString *tmp = [NSString stringWithFormat:@"%@/.cktmp-%d-%u", dir.length ? dir : @".", (int)getpid(), arc4random()];
    NSURL *tmpURL = [NSURL fileURLWithPath:tmp];
    CFStringRef uti = jpeg ? CFSTR("public.jpeg") : CFSTR("public.png");
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)tmpURL, uti, 1, NULL);
    if (!dest) return @"screenshot write: image destination creation failed";
    NSDictionary *props = jpeg ? @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(quality)} : nil;
    CGImageDestinationAddImage(dest, cg, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    if (!ok) {
        unlink(tmp.fileSystemRepresentation);
        return @"screenshot write: image encode failed";
    }
    if (rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        unlink(tmp.fileSystemRepresentation);
        return [NSString stringWithFormat:@"screenshot write: %s", strerror(errno)];
    }
    return nil;
}

/* Snapshot `rect` (view points) returning a retained CGImageRef at exactly rect * dpr pixels.
 * Uses Metal box downscale when downscaling snapshots >= 1,000,000 source pixels, with CPU fallback. */
static CGImageRef CKCaptureCGImageScaled(CKSession *s, NSRect rect, double extraScale, NSDate *deadline, NSString **err) CF_RETURNS_RETAINED {
    @autoreleasepool {
        NSImage *image = CKSnapshotImage(s, rect, deadline, err);
        CGImageRef cg = image ? [image CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
        if (!cg) { if (err && !*err) *err = @"no image"; return NULL; }

        double scale = s.dpr * (extraScale > 0.0 ? extraScale : 1.0);
        size_t w = (size_t)MAX(1LL, llround(rect.size.width * scale));
        size_t h = (size_t)MAX(1LL, llround(rect.size.height * scale));
        size_t srcW = CGImageGetWidth(cg), srcH = CGImageGetHeight(cg);
        if (srcW == w && srcH == h) {
            return CGImageRetain(cg);
        }
        if (w <= srcW && h <= srcH && (w < srcW || h < srcH)) {
            CGImageRef metalScaled = CKTryMetalDownscale(cg, w, h);
            if (metalScaled) return metalScaled;
        }
        CGColorSpaceRef cs = CKCaptureColorSpace();
        CGBitmapInfo bi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big;
        CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs, bi);
        if (!ctx) { if (err) *err = @"bitmap allocation failed"; return NULL; }
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), cg);
        CGImageRef out = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        if (!out && err) *err = @"bitmap image creation failed";
        return out;
    }
}

static CGImageRef CKCaptureCGImage(CKSession *s, NSRect rect, NSDate *deadline, NSString **err) CF_RETURNS_RETAINED {
    return CKCaptureCGImageScaled(s, rect, 1.0, deadline, err);
}

static void CKWaitForImages(CKSession *s, double cap, NSDate *deadline);
static CGImageRef CKTiledClipCGImage(CKSession *s, double cx, double cy, double cw, double ch, double clipScale, double viewH, NSDate *deadline, NSString **err) CF_RETURNS_RETAINED {
    double scale = s.dpr * (clipScale > 0.0 ? clipScale : 1.0);
    if (ch > CKMaxTiledPagePoints || cw > CKMaxPagePoints) {
        if (err) *err = @"clip rect exceeds max page dimensions";
        return NULL;
    }
    double totalPx = (cw * scale) * (ch * scale);
    if (totalPx > (double)CKMaxFullPagePixels) {
        if (err) *err = @"clip rect exceeds max pixel budget";
        return NULL;
    }
    size_t totalW = (size_t)MAX(1LL, llround(cw * scale));
    size_t totalH = (size_t)MAX(1LL, llround(ch * scale));
    CGColorSpaceRef cs = CKCaptureColorSpace();
    CGBitmapInfo bi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big;
    CGContextRef ctx = CGBitmapContextCreate(NULL, totalW, totalH, 8, totalW * 4, cs, bi);
    if (!ctx) {
        if (err) *err = @"clip bitmap allocation failed";
        return NULL;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    double offY = 0.0;
    int iter = 0;
    while (offY + 0.5 < ch && iter++ < 64 && deadline.timeIntervalSinceNow > 0) {
        BOOL tileFailed = NO;
        @autoreleasepool {
            double docY = cy + offY;
            CKEval(s, [NSString stringWithFormat:@"scrollTo({left: %f, top: %f, behavior: 'instant'})", cx, docY], deadline, NULL);
            CKSleep(35);
            if (offY > 0.0) CKWaitForImages(s, 1.5, deadline);
            NSDictionary *actual = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
            double actualX = [actual isKindOfClass:[NSDictionary class]] ? CKNum(actual, @"x", 0.0) : 0.0;
            double actualY = [actual isKindOfClass:[NSDictionary class]] ? CKNum(actual, @"y", 0.0) : 0.0;
            double curW = s.web.bounds.size.width;
            double curH = s.web.bounds.size.height;
            double viewX = cx - actualX;
            double viewY = docY - actualY;
            if (viewX < -0.5 || viewX + cw > curW + 0.5 || viewY < -0.5 || viewY >= curH - 0.5) {
                if (err) *err = @"clip rect is outside the capturable document bounds";
                tileFailed = YES;
            } else {
                double maxTileH = CKMaxHeightForBudget(curW, CKEffectiveScale(s), CKMaxTilePixels, CKMaxPagePoints);
                double availH = MIN(curH - MAX(0.0, viewY), maxTileH);
                double takeH = MIN(ch - offY, availH);
                if (takeH < 0.5) {
                    if (err) *err = @"clip rect is outside the capturable document bounds";
                    tileFailed = YES;
                } else {
                    NSString *snapErr = nil;
                    NSImage *strip = CKSnapshotImage(s, NSMakeRect(MAX(0.0, viewX), MAX(0.0, viewY), cw, takeH), deadline, &snapErr);
                    CGImageRef cg = strip ? [strip CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
                    if (!cg) {
                        if (err) *err = snapErr ?: @"clip tile capture failed";
                        tileFailed = YES;
                    } else {
                        NSInteger topPx = llround(offY * scale);
                        NSInteger stripPxH = MAX(1, MIN((NSInteger)totalH - topPx, llround(takeH * scale)));
                        CGContextDrawImage(ctx, CGRectMake(0, (CGFloat)((NSInteger)totalH - topPx - stripPxH), (CGFloat)totalW, (CGFloat)stripPxH), cg);
                        offY += takeH;
                    }
                }
            }
        }
        if (tileFailed) {
            CGContextRelease(ctx);
            return NULL;
        }
    }
    if (offY + 0.5 < ch) {
        if (err && !*err) *err = @"timeout capturing tiled clip";
        CGContextRelease(ctx);
        return NULL;
    }
    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!out && err) *err = @"clip bitmap image creation failed";
    return out;
}

static CGImageRef CKTiledFullPageCGImage(CKSession *s, double fullHeight, double viewH, double *capturedOut, NSString **truncReasonOut, NSDate *deadline, NSString **err) CF_RETURNS_RETAINED {
    double maxFullH = CKMaxHeightForBudget(s.width, s.dpr, CKMaxFullPagePixels, CKMaxTiledPagePoints);
    double targetH = MIN(fullHeight, maxFullH);
    if (targetH <= viewH && targetH <= CKMaxHeightForBudget(s.width, CKEffectiveScale(s), CKMaxTilePixels, CKMaxPagePoints)) {
        *capturedOut = targetH;
        return CKCaptureCGImage(s, NSMakeRect(0, 0, s.width, targetH), deadline, err);
    }
    size_t totalW = (size_t)MAX(1LL, llround(s.width * s.dpr));
    size_t totalH = (size_t)MAX(1LL, llround(targetH * s.dpr));
    CGColorSpaceRef cs = CKCaptureColorSpace();
    CGBitmapInfo bi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big;
    CGContextRef ctx = CGBitmapContextCreate(NULL, totalW, totalH, 8, totalW * 4, cs, bi);
    if (!ctx) {
        if (err) *err = @"full-page bitmap allocation failed";
        return NULL;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    double docY = 0;
    int iter = 0;
    while (docY < targetH && iter++ < 64 && deadline.timeIntervalSinceNow > 0) {
        BOOL tileFailed = NO;
        BOOL stopLoop = NO;
        @autoreleasepool {
            double takeH = MIN(viewH, targetH - docY);
            if (takeH < 1.0) { stopLoop = YES; }
            else {
                CKEval(s, [NSString stringWithFormat:@"scrollTo({left: 0, top: %f, behavior: 'instant'})", docY], deadline, NULL);
                CKSleep(35);
                if (docY > 0) CKWaitForImages(s, 1.5, deadline);
                NSNumber *syNum = CKEval(s, @"scrollY", deadline, NULL);
                double actualY = [syNum isKindOfClass:[NSNumber class]] ? [syNum doubleValue] : docY;
                if (docY > 0 && actualY + viewH <= docY + 0.5) { stopLoop = YES; }
                else {
                    double viewY = MAX(0.0, docY - actualY);
                    if (viewY >= viewH) { stopLoop = YES; }
                    else {
                        // Recheck after scrolling: the backing scale can change between tiles.
                        double maxTileH = CKMaxHeightForBudget(s.width, CKEffectiveScale(s), CKMaxTilePixels, CKMaxPagePoints);
                        takeH = MIN(takeH, MIN(viewH - viewY, maxTileH));
                        if (takeH < 1.0) { stopLoop = YES; }
                        else {
                            NSString *snapErr = nil;
                            NSImage *strip = CKSnapshotImage(s, NSMakeRect(0, viewY, s.width, takeH), deadline, &snapErr);
                            CGImageRef cg = strip ? [strip CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
                            if (!cg) {
                                if (err) *err = snapErr ?: @"tile capture failed";
                                tileFailed = YES;
                            } else {
                                NSInteger topPx = llround(docY * s.dpr);
                                NSInteger stripPxH = MAX(1, MIN((NSInteger)totalH - topPx, llround(takeH * s.dpr)));
                                CGContextDrawImage(ctx, CGRectMake(0, (CGFloat)((NSInteger)totalH - topPx - stripPxH), (CGFloat)totalW, (CGFloat)stripPxH), cg);
                                docY += takeH;
                            }
                        }
                    }
                }
            }
        }
        if (tileFailed) {
            CGContextRelease(ctx);
            return NULL;
        }
        if (stopLoop) break;
    }
    *capturedOut = docY;
    if (truncReasonOut && docY + 0.5 < fullHeight) {
        if (deadline.timeIntervalSinceNow <= 0) *truncReasonOut = @"timeout";
        else if (iter >= 64 && docY + 0.5 < targetH) *truncReasonOut = @"max_tiles";
        else if (docY + 0.5 < targetH) *truncReasonOut = @"scroll_stalled";
    }
    if (docY < 1.0) {
        CGContextRelease(ctx);
        if (err) *err = (deadline.timeIntervalSinceNow <= 0) ? @"full-page capture timed out" : @"full-page capture produced no tiles";
        return NULL;
    }
    CGImageRef stitched = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!stitched) {
        if (err) *err = @"tile stitch failed";
        return NULL;
    }
    size_t actualPxH = (size_t)MAX(1LL, MIN((long long)totalH, llround(docY * s.dpr)));
    if (actualPxH < totalH) {
        CGImageRef cropped = CGImageCreateWithImageInRect(stitched, CGRectMake(0, 0, (CGFloat)totalW, (CGFloat)actualPxH));
        if (cropped) {
            CGImageRelease(stitched);
            return cropped;
        }
    }
    return stitched;
}

static NSString *CKDeliver(NSData *data, NSString *path, BOOL base64, NSString *kind, NSMutableDictionary *resp) {
    if (path.length) {
        NSError *e = nil;
        if (![data writeToFile:path options:NSDataWritingAtomic error:&e])
            return [NSString stringWithFormat:@"%@ write: %@", kind, e.localizedDescription];
        resp[[kind stringByAppendingString:@"_path"]] = path;
    }
    if (base64 || !path.length) resp[[kind stringByAppendingString:@"_base64"]] = [data base64EncodedStringWithOptions:0];
    return nil;
}

static NSString *CKDeliverCGImage(CGImageRef cg, NSString *path, BOOL base64, BOOL jpeg, double quality, NSMutableDictionary *resp) {
    if (!cg) return @"screenshot: encode failed";
    if (path.length && !base64) {
        NSString *wErr = CKWriteCGImageAtomically(cg, path, jpeg, quality);
        if (wErr) return wErr;
        resp[@"screenshot_path"] = path;
        return nil;
    }
    NSData *d = CKEncodeCGImageData(cg, jpeg, quality);
    if (!d) return @"screenshot: encode failed";
    return CKDeliver(d, path, base64, @"screenshot", resp);
}

/* A taller viewport brings lazy images into view, and they start loading only then. Wait for the ones
 * that will be in the picture, up to `cap` seconds, so a slow image does not come out as a white box. */
static void CKWaitForImages(CKSession *s, double cap, NSDate *deadline) {
    NSDate *end = [[NSDate dateWithTimeIntervalSinceNow:cap] earlierDate:deadline];
    for (int quiet = 0; quiet < 2 && end.timeIntervalSinceNow > 0;) {
        NSNumber *n = CKEval(s, @"[...document.images].filter(i => { if (i.complete) return false; const r = i.getBoundingClientRect();"
            @" return r.width > 20 && r.height > 20 && r.bottom > 0 && r.top < innerHeight && r.right > 0 && r.left < innerWidth; }).length", end, NULL);
        quiet = [n isKindOfClass:[NSNumber class]] && n.intValue > 0 ? 0 : quiet + 1;
        CKSleep(quiet ? 60 : 100);
    }
    // Loaded is not drawn: a picture that decodes in the background still paints as an empty box.
    double left = MIN(1.0, end.timeIntervalSinceNow);
    if (left > 0.05) CKEval(s, [NSString stringWithFormat:@"await Promise.race([new Promise(r => setTimeout(r, %d)), Promise.allSettled([...document.images].filter(i => {"
        @" const r = i.getBoundingClientRect(); return i.naturalWidth > 0 && r.width > 20 && r.height > 20 && r.bottom > 0 && r.top < innerHeight && r.right > 0 && r.left < innerWidth; })"
        @".map(i => i.decode()))]); return 1", (int)(left * 1000)], end, NULL);
}

static NSString *CKScreenshot(CKSession *s, NSDictionary *req, NSDate *deadline, NSMutableDictionary *resp) {
    NSString *path = CKStr(req, @"screenshot"), *element = CKStr(req, @"screenshot_selector");
    BOOL full = CKFlag(req, @"full_page", NO), b64 = CKFlag(req, @"screenshot_base64", NO);
    NSDictionary *clip = [req[@"screenshot_clip"] isKindOfClass:[NSDictionary class]] ? req[@"screenshot_clip"] : nil;
    if (!path.length && !b64 && !element.length && !full && !clip) return nil;
    BOOL jpeg = [CKStr(req, @"screenshot_format").lowercaseString isEqualToString:@"jpeg"];
    double quality = MIN(MAX(CKNum(req, @"screenshot_quality", 85), 1), 100) / 100.0;

    NSRect rect = NSMakeRect(0, 0, s.width, s.height);
    BOOL grown = NO;
    BOOL tiled = NO;
    BOOL tiledClip = NO;
    double clipDocX = 0.0, clipDocY = 0.0, clipDocW = 0.0, clipDocH = 0.0;
    double fullH = s.height;
    double tileH = CKMaxHeightForBudget(s.width, CKEffectiveScale(s), CKMaxTilePixels, CKMaxPagePoints);
    double maxFullH = CKMaxHeightForBudget(s.width, s.dpr, CKMaxFullPagePixels, CKMaxTiledPagePoints);
    NSDictionary *scroll = nil;
    double clipScale = 1.0;
    NSString *error = nil;
    if (element.length) {
        scroll = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
        CKWaitReadyToPaint(s, deadline);
        NSString *why = nil;
        NSDictionary *r = CKHelper(s, @"scrollRect(t)", @{@"t": element}, deadline, &why);
        if (![r isKindOfClass:[NSDictionary class]]) error = why ?: [@"screenshot: element not found: " stringByAppendingString:element];
        else {
            double viewH = s.height;
            double eh = CKNum(r, @"height", 0);
            if (eh > s.height) {
                viewH = MIN(ceil(eh) + 20.0, tileH);
                if (viewH > s.height) {
                    CKResize(s, s.width, viewH);
                    grown = YES;
                    CKSleep(80);
                    r = CKHelper(s, @"scrollRect(t)", @{@"t": element}, deadline, &why);
                }
            }
            if (![r isKindOfClass:[NSDictionary class]]) error = why ?: [@"screenshot: element not found: " stringByAppendingString:element];
            else {
                NSRect er = NSMakeRect(CKNum(r, @"x", 0), CKNum(r, @"y", 0), CKNum(r, @"width", 0), CKNum(r, @"height", 0));
                rect = NSIntersectionRect(NSMakeRect(0, 0, s.width, viewH), er);
                if (NSIsEmptyRect(rect)) error = @"screenshot: element has no visible area";
                else if (!NSEqualRects(rect, er)) error = @"screenshot: element would be clipped by the viewport; increase width or height";
                else CKSleep(30);
            }
        }
    } else if (clip) {
        double cx = CKNum(clip, @"x", 0.0);
        double cy = CKNum(clip, @"y", 0.0);
        double cw = CKNum(clip, @"width", 0.0);
        double ch = CKNum(clip, @"height", 0.0);
        double sc = CKNum(clip, @"scale", 1.0);
        if (cw <= 0.0 || ch <= 0.0 || cx < 0.0 || cy < 0.0 || !isfinite(cx) || !isfinite(cy) || !isfinite(cw) || !isfinite(ch)) {
            error = @"screenshot: clip x/y must be non-negative and width/height must be positive";
        } else if (!isfinite(sc) || sc <= 0.0 || sc > 4.0) {
            error = @"screenshot: clip scale must be in (0, 4]";
        } else {
            clipScale = sc;
            scroll = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
            if (ch > tileH) {
                double targetW = MAX(s.width, ceil(cw));
                double targetH = MAX(s.height, tileH);
                if (targetW > CKMaxPagePoints) {
                    error = @"screenshot: clip width exceeds max page dimensions";
                } else {
                    if (targetW != s.width || targetH != s.height) {
                        CKResize(s, targetW, targetH);
                        grown = YES;
                        CKSleep(80);
                    }
                    CKWaitReadyToPaint(s, deadline);
                    tiledClip = YES;
                    clipDocX = cx; clipDocY = cy; clipDocW = cw; clipDocH = ch;
                }
            } else {
                CKEval(s, [NSString stringWithFormat:@"scrollTo({left: %f, top: %f, behavior: 'instant'})", cx, cy], deadline, NULL);
                CKWaitReadyToPaint(s, deadline);
                NSDictionary *actual = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
                double sx = [actual isKindOfClass:[NSDictionary class]] ? CKNum(actual, @"x", 0.0) : 0.0;
                double sy = [actual isKindOfClass:[NSDictionary class]] ? CKNum(actual, @"y", 0.0) : 0.0;
                double vx = cx - sx;
                double vy = cy - sy;
                double curW = s.web.bounds.size.width;
                double curH = s.web.bounds.size.height;
                double needW = ceil(MAX(curW, vx + cw));
                double needH = ceil(MAX(curH, vy + ch));
                if ((needW > curW || needH > curH) && needW <= CKMaxPagePoints && needH <= tileH) {
                    CKResize(s, needW, needH);
                    grown = YES;
                    CKSleep(60);
                    CKEval(s, [NSString stringWithFormat:@"scrollTo({left: %f, top: %f, behavior: 'instant'})", cx, cy], deadline, NULL);
                    CKWaitReadyToPaint(s, deadline);
                    actual = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
                    sx = [actual isKindOfClass:[NSDictionary class]] ? CKNum(actual, @"x", 0.0) : 0.0;
                    sy = [actual isKindOfClass:[NSDictionary class]] ? CKNum(actual, @"y", 0.0) : 0.0;
                    vx = cx - sx;
                    vy = cy - sy;
                    curW = s.web.bounds.size.width;
                    curH = s.web.bounds.size.height;
                }
                if (vx < -0.5 || vy < -0.5 || vx + cw > curW + 0.5 || vy + ch > curH + 0.5) {
                    // Fall back to tiled clip when vy + ch exceeds one tile (e.g. near document bottom).
                    double targetW = MAX(s.width, ceil(cw));
                    double targetH = MAX(s.height, tileH);
                    if (targetW <= CKMaxPagePoints) {
                        if (targetW != s.web.bounds.size.width || targetH != s.web.bounds.size.height) {
                            CKResize(s, targetW, targetH);
                            grown = YES;
                            CKSleep(60);
                        }
                        tiledClip = YES;
                        clipDocX = cx; clipDocY = cy; clipDocW = cw; clipDocH = ch;
                    } else {
                        error = @"screenshot: clip rect is outside the capturable viewport bounds";
                    }
                } else {
                    rect = NSMakeRect(MAX(0.0, vx), MAX(0.0, vy), MIN(cw, curW - MAX(0.0, vx)), MIN(ch, curH - MAX(0.0, vy)));
                }
            }
        }
    } else if (full) {
        scroll = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
        CKEval(s, @"scrollTo({left: 0, top: 0, behavior: 'instant'})", deadline, NULL);
        CKWaitReadyToPaint(s, deadline);
        NSString *why = nil;
        NSDictionary *size = CKHelper(s, @"size()", @{}, deadline, &why);
        if (![size isKindOfClass:[NSDictionary class]] || ![size[@"h"] isKindOfClass:[NSNumber class]])
            error = why ?: @"screenshot: cannot determine full page height";
        else fullH = MAX(CKNum(size, @"h", s.height), s.height);
        double targetH = MIN(fullH, maxFullH);
        if (targetH > tileH) {
            if (tileH > s.height) { CKResize(s, s.width, tileH); grown = YES; }
            tiled = YES;
            CKSleep(120);
            CKWaitReadyToPaint(s, deadline);
            CKWaitForImages(s, 4, deadline);
        } else {
            if (targetH > s.height) { CKResize(s, s.width, targetH); grown = YES; CKSleep(120); CKWaitReadyToPaint(s, deadline); CKWaitForImages(s, 4, deadline); }
            rect.size.height = targetH;
        }
    } else {
        CKWaitReadyToPaint(s, deadline);
    }
    if (!error) {
        NSString *imgErr = nil;
        CGImageRef cg = NULL;
        double capturedH = rect.size.height;
        NSString *tileTruncReason = nil;
        if (tiledClip) {
            cg = CKTiledClipCGImage(s, clipDocX, clipDocY, clipDocW, clipDocH, clipScale, s.web.bounds.size.height, deadline, &imgErr);
        } else if (tiled) {
            capturedH = tileH;
            cg = CKTiledFullPageCGImage(s, fullH, tileH, &capturedH, &tileTruncReason, deadline, &imgErr);
        } else {
            cg = CKCaptureCGImageScaled(s, rect, clipScale, deadline, &imgErr);
        }
        if (full) {
            BOOL trunc = (capturedH + 0.5 < fullH);
            resp[@"full_height"] = @(llround(fullH));
            resp[@"captured_height"] = @(llround(capturedH));
            resp[@"truncated"] = trunc ? @YES : @NO;
            if (trunc) {
                resp[@"truncation_reason"] = tileTruncReason ?: ((maxFullH < CKMaxTiledPagePoints) ? @"max_pixel_budget" : @"max_page_height");
            }
        }
        if (cg) {
            error = CKDeliverCGImage(cg, path, b64, jpeg, quality, resp);
            CGImageRelease(cg);
        } else {
            error = [@"screenshot: " stringByAppendingString:imgErr ?: @"encode failed"];
        }
    }
    if (grown) CKResize(s, s.width, s.height);
    if ([scroll isKindOfClass:[NSDictionary class]])
        CKEval(s, [NSString stringWithFormat:@"scrollTo({left: %f, top: %f, behavior: 'instant'})", CKNum(scroll, @"x", 0), CKNum(scroll, @"y", 0)], deadline, NULL);
    return error;
}

static NSString *CKPDF(CKSession *s, NSDictionary *req, NSDate *deadline, NSMutableDictionary *resp) {
    NSString *path = CKStr(req, @"pdf");
    BOOL b64 = CKFlag(req, @"pdf_base64", NO);
    if (!path.length && !b64) return nil;
    BOOL landscape = CKFlag(req, @"landscape", NO);
    double paperWIn = CKNum(req, @"paper_width", 0.0);
    double paperHIn = CKNum(req, @"paper_height", 0.0);
    WKPDFConfiguration *cfg = [WKPDFConfiguration new];
    BOOL swapped = NO;
    if (paperWIn > 0.0 || paperHIn > 0.0) {
        double pw = paperWIn > 0.0 ? MIN(MAX(paperWIn * 72.0, 72.0), 4096.0) : s.width;
        double ph = paperHIn > 0.0 ? MIN(MAX(paperHIn * 72.0, 72.0), 4096.0) : s.height;
        if (landscape && ph > pw) { double tmp = pw; pw = ph; ph = tmp; }
        if (fabs(pw - s.width) > 0.5) {
            CKResize(s, pw, s.height);
            swapped = YES;
            CKSleep(80);
        }
        // Leave cfg.rect as CGRectNull so WebKit captures the full document height instead of cropping.
    } else if (landscape) {
        double landW = MAX(s.width, s.height);
        double landH = MIN(s.width, s.height);
        if (landW <= landH) landW = ceil(landH * 11.0 / 8.5);
        if (landW != s.width || landH != s.height) {
            CKResize(s, landW, landH);
            swapped = YES;
            CKSleep(80);
        }
    }
    __block BOOL done = NO;
    __block NSData *data = nil;
    __block NSString *failure = nil;
    [s.web createPDFWithConfiguration:cfg completionHandler:^(NSData *d, NSError *e) {
        data = d;
        failure = e.localizedDescription;
        done = YES;
        CKWake();
    }];
    if (!CKPump(deadline, ^BOOL { return done; })) failure = @"timeout";
    if (swapped) CKResize(s, s.width, s.height);
    if (!data) return [@"pdf: " stringByAppendingString:failure ?: @"no data"];
    return CKDeliver(data, path, b64, @"pdf", resp);
}

#pragma mark - Request

static NSDictionary *CKRun(CKSession *s, NSDictionary *req) {
    NSDate *start = [NSDate date];
    NSString *invalid = CKValidateRequest(req) ?: CKApplyViewport(s, req);
    if (invalid) return @{@"ok": @NO, @"error": invalid};
    double budget = MAX(CKNum(req, @"timeout_ms", s.timeoutMs), 1);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:budget / 1000.0];
    NSMutableDictionary *resp = [NSMutableDictionary new];
    resp[@"viewport"] = @{@"width": @(s.width), @"height": @(s.height), @"dpr": @(s.dpr)};
    NSMutableArray *results = [NSMutableArray new];

    if ([req[@"document_script"] isKindOfClass:NSDictionary.class]) {
        NSString *why = CKDocumentScript(s, req[@"document_script"], CKFlag(req, @"install_script", NO), resp);
        if (why) return @{@"ok": @NO, @"error": why};
    }
    if (req[@"emulated_media"] && [req[@"emulated_media"] isKindOfClass:[NSString class]]) {
        NSString *m = CKStr(req, @"emulated_media");
        if (@available(macOS 11.0, *)) {
            s.web.mediaType = m.length ? m : nil;
        }
    }
    if (req[@"emulated_color_scheme"] && [req[@"emulated_color_scheme"] isKindOfClass:[NSString class]]) {
        NSString *cs = CKStr(req, @"emulated_color_scheme").lowercaseString;
        if ([cs isEqualToString:@"dark"]) {
            s.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        } else if ([cs isEqualToString:@"light"]) {
            s.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        } else {
            s.window.appearance = nil;
        }
    }
    if ([req[@"delete_cookies"] isKindOfClass:NSArray.class]) {
        if (!CKDeleteCookies(s, req[@"delete_cookies"], deadline)) return @{@"ok": @NO, @"error": @"timeout: cookie deletion"};
        resp[@"cookies_deleted"] = @YES;
    }
    if (req[@"adblock"]) {
        NSString *shieldError = CKSetShield(s, CKFlag(req, @"adblock", NO));
        if (shieldError) return @{@"ok": @NO, @"error": shieldError};
    }
    if (s.shield && (req[@"navigation"] || req[@"url"] || req[@"html"])) s.shieldHits = 0;
    if (req[@"navigation"]) resp[@"navigation_handled"] = @YES;
    CKSetCookies(s, req[@"cookies"], deadline);
    NSUInteger document = s.documentGeneration;
    NSString *error = CKNavigate(s, req, deadline);
    if (req[@"navigation"] || req[@"url"]) resp[@"same_document"] = document == s.documentGeneration ? @YES : @NO;
    BOOL navFailed = error != nil;
    /* A salvaged load used up the deadline; leave time for waits, actions and eval. */
    if (s.navSalvaged) {
        resp[@"timed_out"] = @YES;
        resp[@"partial"] = @YES;
        deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    }
    if (!error) {
        if ([CKStr(req, @"wait_until") isEqualToString:@"networkidle"] && !CKWaitIdle(s, deadline)) error = @"timeout: networkidle";
        NSString *want = CKStr(req, @"wait_selector");
        if (!error && want.length) {
            NSString *why = CKWaitSelector(s, want, deadline);
            if (why) error = [NSString stringWithFormat:@"%@: wait_selector %@", why, want];
        }
        double pause = MIN(MAX(CKNum(req, @"wait_ms", 0), 0), 600000);
        if (!error && pause > 0) {
            CKSleep(pause);
            /* The explicit pause does not eat into the time left for the rest. */
            deadline = [deadline dateByAddingTimeInterval:pause / 1000.0];
        }
    }
    if (!error) error = CKActions(s, req[@"actions"], deadline, results);

    /* Outputs are still collected after a failure, to show what the page looked like. */
    NSDate *out = [deadline laterDate:[NSDate dateWithTimeIntervalSinceNow:5]];
    NSString *script = CKStr(req, @"eval");
    if (!error && script.length) {
        NSString *jsErr = nil;
        WKContentWorld *world = CKWorld(s, CKStr(req, @"eval_world"));
        id v = CKEvalInWorld(s, script, world, deadline, &jsErr);
        if ([jsErr isEqual:@"timeout"]) return @{@"ok": @NO, @"error": @"eval: timeout"};
        if (jsErr) error = [@"eval: " stringByAppendingString:jsErr];
        resp[@"eval_result"] = v ?: [NSNull null];
    }
    /* One bridge call. Read HTML before snapshot marks the DOM. Keep sibling
     * outputs and a per-read diagnostic even when one helper throws. */
    NSMutableArray *keys = [NSMutableArray new];
    if (CKFlag(req, @"want_html", YES)) [keys addObject:@"html"];
    if (CKFlag(req, @"want_snapshot", NO)) [keys addObject:@"snapshot"];
    if (CKFlag(req, @"want_audit", NO)) [keys addObject:@"audit"];
    if (CKFlag(req, @"want_network", NO)) [keys addObject:@"resources"];
    [keys addObject:@"state"];
    NSString *reads = @"(() => { const page = {errors:{}}; for (const k of keys) {"
                      @"try { page[k] = __h[composed && k === 'html' ? 'composedHTML' : k](); } catch (e) { page.errors[k] = String(e); }"
                      @"} return page; })()";
    NSString *bridgeError = nil;
    NSDictionary *page = CKWithHelpers(s, reads, @{@"keys": keys, @"composed": @(CKFlag(req, @"composed_html", NO))}, out, &bridgeError);
    if (![page isKindOfClass:[NSDictionary class]]) page = @{};
    NSMutableDictionary *readErrors = [NSMutableDictionary new];
    for (NSString *key in keys) {
        id v = page[key];
        BOOL valid = [v isKindOfClass:[NSDictionary class]];
        if ([key isEqualToString:@"html"]) valid = [v isKindOfClass:[NSString class]] && [v length];
        else if ([key isEqualToString:@"snapshot"]) valid = valid && [v[@"nodes"] isKindOfClass:[NSArray class]];
        else if ([key isEqualToString:@"audit"]) valid = valid && [v[@"violations"] isKindOfClass:[NSArray class]];
        else if ([key isEqualToString:@"resources"]) valid = [v isKindOfClass:[NSArray class]];
        if (!valid) {
            NSString *why = bridgeError ?: page[@"errors"][key] ?: @"missing or invalid output";
            readErrors[key] = why;
            if (!error) error = [NSString stringWithFormat:@"%@: %@", key, why];
        } else if (![key isEqualToString:@"state"] && ![key isEqualToString:@"resources"]) {
            resp[key] = v;
        }
    }
    if (readErrors.count) resp[@"read_errors"] = readErrors;
    NSDictionary *audit = resp[@"audit"];
    /* No capture files for a page that never loaded. */
    if (!navFailed) {
        NSString *capture = CKScreenshot(s, req, out, resp);
        if (!error) error = capture;
        capture = CKPDF(s, req, out, resp);
        if (!error) error = capture;
    }
    if ([audit isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *a = [audit mutableCopy];
        NSMutableArray *violations = [a[@"violations"] mutableCopy] ?: [NSMutableArray new];
        for (NSDictionary *c in s.console)
            if ([CKStr(c, @"level") isEqualToString:@"error"])
                [violations addObject:@{@"rule": @"console-error", @"severity": @"serious", @"message": CKStr(c, @"text"), @"selector": @""}];
        a[@"violations"] = violations;
        a[@"passed"] = violations.count ? @NO : @YES;
        resp[@"audit"] = a;
    }
    if (CKFlag(req, @"want_console", NO)) resp[@"console"] = [s.console copy];
    if (CKFlag(req, @"want_network", NO)) {
        NSMutableArray *net = [NSMutableArray new];
        NSArray *res = page[@"resources"];
        if ([res isKindOfClass:[NSArray class]]) [net addObjectsFromArray:res];
        [net addObjectsFromArray:s.network];
        for (NSUInteger i = 0; i < net.count; i++) {
            NSString *url = CKStr(net[i], @"url");
            if ([url containsString:@"?"] || [url containsString:@"#"]) {
                NSMutableDictionary *entry = [net[i] mutableCopy];
                entry[@"url"] = CKLogURL([NSURL URLWithString:url]);
                net[i] = entry;
            }
        }
        resp[@"network"] = net;
    }
    if (CKFlag(req, @"want_history", NO)) resp[@"history"] = CKHistory(s, 0, NULL);
    if (CKFlag(req, @"want_cookies", NO)) {
        NSArray *cookies = CKAllCookies(s, out);
        resp[@"cookies_complete"] = cookies ? @YES : @NO;
        if (cookies) resp[@"cookies"] = CKCookieJSON(cookies);
    }

    NSDictionary *state = page[@"state"];
    resp[@"title"] = [state isKindOfClass:[NSDictionary class]] ? CKStr(state, @"title") : (s.web.title ?: @"");
    resp[@"url"] = s.web.URL.absoluteString ?: @"";
    resp[@"status"] = @(s.status);
    resp[@"action_results"] = results;
    if (s.shield) resp[@"ads_removed"] = @(s.shieldHits);
    resp[@"elapsed_ms"] = @((long long)(-start.timeIntervalSinceNow * 1000));
    resp[@"ok"] = error ? @NO : @YES;
    resp[@"error"] = error ?: @"";
    return resp;
}

#pragma mark - C API

void ck_session_idle(int64_t ms) { @autoreleasepool { CKSleep(ms); } }

int ck_render_is_available(void) { return 1; }

char *ck_render_exec_json(const char *req_json) {
    if (![NSThread isMainThread]) return CKError(@"render_requires_main_thread");
    @autoreleasepool {
        NSDictionary *req = CKDecodeObject(req_json);
        if (!req) return CKError(@"invalid_request_json");
        CKSession *s = CKCreate();
        if (!s) return CKError(@"cannot_mute_page");
        char *out = CKEncode(CKRun(s, req));
        CKDestroy(s);
        return out;
    }
}

int64_t ck_session_open(const char *opts_json) {
    if (![NSThread isMainThread]) return -1;
    @autoreleasepool {
        NSDictionary *opts = CKDecodeObject(opts_json && *opts_json ? opts_json : "{}");
        if (!opts) return -1;
        CKSession *s = CKCreate();
        if (!s) return -1;
        if (CKValidateRequest(opts) || CKApplyViewport(s, opts)) {
            CKDestroy(s);
            return -1;
        }
        s.timeoutMs = MAX(CKNum(opts, @"timeout_ms", s.timeoutMs), 1);
        s.persistent = YES;
        NSMutableDictionary *first = [opts mutableCopy];
        if (!CKStr(first, @"url").length && ![first[@"html"] isKindOfClass:[NSString class]]) first[@"html"] = @"";
        first[@"want_html"] = @NO;
        first[@"want_cookies"] = @NO;
        /* A failed first load leaves a usable session; the next command reports the page. */
        CKRun(s, first);
        CKParkSession(s);
        if (!CKSessions) CKSessions = [NSMutableDictionary new];
        int64_t sid = CKNextId++;
        CKSessions[@(sid)] = s;
        return sid;
    }
}

char *ck_session_cmd(int64_t sid, const char *cmd_json) {
    if (![NSThread isMainThread]) return CKError(@"render_requires_main_thread");
    @autoreleasepool {
        CKSession *s = CKSessions[@(sid)];
        if (!s) return CKError(@"unknown_session");
        NSDictionary *req = CKDecodeObject(cmd_json);
        if (!req) return CKError(@"invalid_request_json");
        if (req[@"op"] && !req[@"actions"]) {
            NSMutableDictionary *wrapped = [req mutableCopy];
            wrapped[@"actions"] = @[req];
            req = wrapped;
        }
        CKUnparkSession(s, req);
        char *out = CKEncode(CKRun(s, req));
        CKParkSession(s);
        return out;
    }
}

void ck_session_close(int64_t sid) {
    if (![NSThread isMainThread]) return;
    @autoreleasepool {
        CKSession *s = CKSessions[@(sid)];
        if (!s) return;
        CKDestroy(s);
        [CKSessions removeObjectForKey:@(sid)];
    }
}

#pragma mark - Bare JavaScript

static NSString *CKJSString(JSStringRef s) {
    return s ? CFBridgingRelease(JSStringCopyCFString(kCFAllocatorDefault, s)) : @"";
}

char *ck_jsc_eval_json(const char *script) {
    if (!script) return CKError(@"no_script");
    @autoreleasepool {
        /* The VM is kept; every call still gets fresh globals. */
        static JSContextGroupRef group;
        if (!group) group = JSContextGroupCreate();
        JSGlobalContextRef ctx = JSGlobalContextCreateInGroup(group, NULL);
        JSStringRef source = JSStringCreateWithUTF8CString(script);
        JSValueRef thrown = NULL;
        JSValueRef value = JSEvaluateScript(ctx, source, NULL, NULL, 1, &thrown);
        JSStringRelease(source);
        id result = [NSNull null];
        if (!thrown && value) {
            JSStringRef json = JSValueCreateJSONString(ctx, value, 0, &thrown);
            if (json) {
                result = CKDecode(CKJSString(json)) ?: [NSNull null];
                JSStringRelease(json);
            }
        }
        char *out;
        if (thrown) {
            JSStringRef msg = JSValueToStringCopy(ctx, thrown, NULL);
            out = CKError(msg ? CKJSString(msg) : @"javascript exception");
            if (msg) JSStringRelease(msg);
        } else {
            out = CKEncode(@{@"ok": @YES, @"error": @"", @"result": result});
        }
        JSGlobalContextRelease(ctx);
        return out;
    }
}
