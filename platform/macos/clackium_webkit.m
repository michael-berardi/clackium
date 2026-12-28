/* Headless WebKit engine: offscreen only. No window is ever ordered in, the
 * process never gets a Dock icon and never takes focus. TLS uses system defaults. */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <JavaScriptCore/JavaScriptCore.h>
#define CK_WANT_PAGE_SCRIPTS
#include "clackium_platform.h"
#include <stdlib.h>
#include <string.h>

static const NSUInteger CKMaxLog = 2000;
static const double CKMaxPagePoints = 16000;
static const double CKMaxTiledPagePoints = 48000;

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
    while (!ready()) {
        if (deadline.timeIntervalSinceNow <= 0) return NO;
        CKPumping++;
        CKSpin(0.005);
        CKPumping--;
    }
    return YES;
}
static void CKSleep(double ms) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    while (end.timeIntervalSinceNow > 0) CKSpin(MIN(0.02, MAX(0.0, end.timeIntervalSinceNow)));
}

#pragma mark - Session

@interface CKSession : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) NSMutableArray *console;
@property (nonatomic, strong) NSMutableArray *network;
@property (nonatomic, strong) WKNavigation *pending;
@property (nonatomic, copy) NSString *navError;
@property (nonatomic, assign) BOOL navDone;
@property (nonatomic, assign) BOOL navCommitted, navSalvaged, allowFileNav;
@property (nonatomic, assign) NSInteger status;
@property (nonatomic, assign) double width, height, dpr, timeoutMs;
@end

@implementation CKSession
- (void)finish:(WKNavigation *)n error:(NSError *)e {
    if (self.pending && n != self.pending) return;
    if (e && e.code == NSURLErrorCancelled) return;
    self.navError = e.localizedDescription;
    self.navDone = YES;
    CKWake();
}
- (void)webView:(WKWebView *)w didCommitNavigation:(WKNavigation *)n { if (n == self.pending) { self.navCommitted = YES; CKWake(); } }
- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n { [self finish:n error:nil]; }
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self finish:n error:e]; }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self finish:n error:e]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w {
    self.navError = @"web content process terminated";
    self.navDone = YES;
    CKWake();
}
- (void)webView:(WKWebView *)w decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
    if (r.forMainFrame && [r.response isKindOfClass:[NSHTTPURLResponse class]]) self.status = ((NSHTTPURLResponse *)r.response).statusCode;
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
        decide(WKNavigationActionPolicyCancel);
        return;
    }
    if (a.targetFrame.isMainFrame && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
        self.allowFileNav = NO;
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
    NSDictionary *d = CKDecode(m.body);
    if (![d isKindOfClass:[NSDictionary class]]) return;
    NSMutableDictionary *entry = [d mutableCopy];
    NSString *kind = CKStr(d, @"k");
    [entry removeObjectForKey:@"k"];
    NSMutableArray *log = [kind isEqualToString:@"console"] ? self.console : self.network;
    if (log.count < CKMaxLog) [log addObject:entry];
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

static void CKResize(CKSession *s, double w, double h) {
    [s.window setContentSize:NSMakeSize(w, h)];
    s.web.frame = NSMakeRect(0, 0, w, h);
}

static void CKApplyViewport(CKSession *s, NSDictionary *req) {
    double w = MIN(MAX(CKNum(req, @"width", s.width), 1), 8192);
    double h = MIN(MAX(CKNum(req, @"height", s.height), 1), 8192);
    double dpr = MIN(MAX(CKNum(req, @"dpr", s.dpr), 0.5), 4);
    if (w != s.width || h != s.height) CKResize(s, w, h);
    if (dpr != s.dpr) CKPrivateDouble(s.web, @"_setOverrideDeviceScaleFactor:", dpr);
    s.width = w; s.height = h; s.dpr = dpr;
    s.timeoutMs = MAX(CKNum(req, @"timeout_ms", s.timeoutMs), 1);
    NSString *ua = CKStr(req, @"user_agent");
    if (ua.length) s.web.customUserAgent = ua;
}

static CKSession *CKCreate(void) {
    [NSApplication sharedApplication];
    if (!NSApp.running) [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

    CKSession *s = [CKSession new];
    s.console = [NSMutableArray new];
    s.network = [NSMutableArray new];
    s.width = 1280; s.height = 720; s.dpr = 1; s.timeoutMs = 15000;

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    cfg.applicationNameForUserAgent = @"Version/18.0 Safari/605.1.15";
    if (@available(macOS 14.0, *)) cfg.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    [cfg.userContentController addScriptMessageHandler:s name:@"ck"];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@(CK_JS_HOOKS)
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];

    NSRect frame = NSMakeRect(0, 0, s.width, s.height);
    s.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, s.width, s.height)
                styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    s.window.releasedWhenClosed = NO;
    s.web = [[WKWebView alloc] initWithFrame:frame configuration:cfg];
    s.web.navigationDelegate = s;
    s.web.UIDelegate = s;
    CKPrivateDouble(s.web, @"_setOverrideDeviceScaleFactor:", s.dpr);
    if (!ck_sound_wanted() && !CKMute(s.web)) {
        fputs("clackium: this WebKit cannot mute a page; refusing to open one that could be heard (--sound allows it)\n", stderr);
        return nil;
    }
    [s.window.contentView addSubview:s.web];
    return s;
}

static void CKDestroy(CKSession *s) {
    [s.web stopLoading];
    [s.web.configuration.userContentController removeScriptMessageHandlerForName:@"ck"];
    s.web.navigationDelegate = nil;
    s.web.UIDelegate = nil;
    [s.web removeFromSuperview];
    [s.window close];
    s.web = nil;
    s.window = nil;
    CKSpin(0.001);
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
static BOOL CKWaitSelector(CKSession *s, NSString *target, NSDate *deadline) {
    for (;;) {
        id r = CKHelper(s, @"exists(t)", @{@"t": target}, deadline, NULL);
        if ([r isKindOfClass:[NSNumber class]] && [r boolValue]) return YES;
        if (deadline.timeIntervalSinceNow <= 0) return NO;
        CKSleep(25);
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

static id CKEval(CKSession *s, NSString *src, NSDate *deadline, NSString **err) {
    char *body = eval_body(src.UTF8String ?: "");
    if (!body) { if (err) *err = @"out of memory"; return nil; }
    NSString *js = [NSString stringWithFormat:
        @"const v = await (async () => {\n%@\n})(); const j = JSON.stringify(v); return j === undefined ? null : j;", @(body)];
    free(body);
    return CKCall(s, js, @{}, WKContentWorld.pageWorld, deadline, err);
}

#pragma mark - Cookies

static NSArray<NSHTTPCookie *> *CKAllCookies(CKSession *s, NSDate *deadline) {
    __block NSArray *out = nil;
    [s.web.configuration.websiteDataStore.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *c) { out = c; CKWake(); }];
    CKPump(deadline, ^BOOL { return out != nil; });
    return out ?: @[];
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
    while (deadline.timeIntervalSinceNow > 0) {
        /* The counter lives in the page world and state() in ours: ask both at once. */
        __block id busy = nil;
        [s.web callAsyncJavaScript:@"return window.__ckNet ? (window.__ckNet.activeCount ? window.__ckNet.activeCount() : window.__ckNet.inflight) : 0;" arguments:@{} inFrame:nil
                    inContentWorld:WKContentWorld.pageWorld completionHandler:^(id r, NSError *e) { busy = r ?: @0; CKWake(); }];
        NSDictionary *st = CKHelper(s, @"state()", @{}, deadline, NULL);
        CKPump(deadline, ^BOOL { return busy != nil; });
        id inflight = busy;
        double count = [st isKindOfClass:[NSDictionary class]] ? CKNum(st, @"resources", 0) : 0;
        if (count != last || [inflight doubleValue] > 0 || s.web.loading) quietSince = [NSDate date];
        last = count;
        if (-quietSince.timeIntervalSinceNow >= 0.5) return YES;
        CKSleep(25);
    }
    return NO;
}

static NSString *CKNavigate(CKSession *s, NSDictionary *req, NSDate *deadline) {
    s.navSalvaged = NO;
    NSString *url = CKStr(req, @"url");
    BOOL hasHtml = [req[@"html"] isKindOfClass:[NSString class]];
    if (!url.length && !hasHtml) return nil;
    NSURL *u = url.length ? [NSURL URLWithString:url] : [NSURL URLWithString:@"about:blank"];
    if (!u || (url.length && !u.scheme)) return [@"invalid url: " stringByAppendingString:url];

    [s.console removeAllObjects];
    [s.network removeAllObjects];
    s.navDone = NO;
    s.navCommitted = NO;
    s.navError = nil;
    s.status = 0;
    s.allowFileNav = u.fileURL;
    if (hasHtml) {
        s.status = 200;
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
    /* A fragment-only change yields no navigation object and no callbacks. */
    if (!s.pending) return nil;
    BOOL dcl = [CKStr(req, @"wait_until").lowercaseString isEqualToString:@"domcontentloaded"];
    BOOL ok = NO;
    if (dcl) {
        BOOL dclDone = NO;
        while (!s.navDone && !dclDone) {
            if (deadline.timeIntervalSinceNow <= 0) break;
            if (s.navCommitted) {
                NSDate *probe = [deadline earlierDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
                id rs = CKCallRaw(s, @"return !!(window.__ckDcl || document.readyState === 'complete');", @{}, WKContentWorld.pageWorld, probe, NULL);
                if ([rs isKindOfClass:[NSNumber class]] && [rs boolValue]) {
                    dclDone = YES;
                    break;
                }
                if (s.navDone) break;
                CKSleep(15);
            } else {
                CKPumping++;
                CKSpin(0.005);
                CKPumping--;
            }
        }
        ok = s.navDone || dclDone;
    } else {
        ok = CKPump(deadline, ^BOOL { return s.navDone; });
    }
    s.pending = nil;
    if (!ok) {
        [s.web stopLoading];
        if (!s.navCommitted) return @"timeout: navigation";
        /* The document is up; only late resources stalled didFinishNavigation. Let it paint. */
        CKSleep(120);
        s.navSalvaged = YES;
    }
    return s.navError ? [@"navigation: " stringByAppendingString:s.navError] : nil;
}

/* After an action: give handlers a turn, then wait out any load they started. */
static void CKSettle(CKSession *s, NSDate *deadline) {
    CKSleep(30);
    CKPump(deadline, ^BOOL { return !s.web.loading; });
}

static NSString *CKActions(CKSession *s, NSArray *actions, NSDate *deadline, NSMutableArray *results) {
    for (id item in actions) {
        if (![item isKindOfClass:[NSDictionary class]]) return @"action is not an object";
        NSDictionary *a = item;
        NSString *op = CKStr(a, @"op"), *target = CKStr(a, @"target"), *value = CKStr(a, @"value");
        NSString *error = nil;
        NSDate *limit = [deadline earlierDate:[NSDate dateWithTimeIntervalSinceNow:5]];
        if ([op isEqualToString:@"wait"]) {
            if (target.length) { if (!CKWaitSelector(s, target, deadline)) error = @"timeout"; }
            else CKSleep(MIN(value.doubleValue, MAX(0, deadline.timeIntervalSinceNow * 1000)));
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
            if (!error) CKSettle(s, deadline);
        }
        [results addObject:@{@"op": op, @"target": target, @"ok": error ? @NO : @YES, @"error": error ?: @""}];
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

static NSImage *CKSnapshotImage(CKSession *s, NSRect rect, NSDate *deadline, NSString **err) {
    double scale = s.window.backingScaleFactor > 0 ? s.window.backingScaleFactor : 1;
    WKSnapshotConfiguration *cfg = [WKSnapshotConfiguration new];
    cfg.rect = rect;
    cfg.snapshotWidth = @(rect.size.width * s.dpr / scale);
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

/* Snapshot `rect` (view points) at exactly rect * dpr pixels. */
static NSData *CKImage(CKSession *s, NSRect rect, BOOL jpeg, double quality, NSDate *deadline, NSString **err) {
    NSImage *image = CKSnapshotImage(s, rect, deadline, err);
    CGImageRef cg = image ? [image CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
    if (!cg) { if (err && !*err) *err = @"no image"; return nil; }

    NSInteger w = MAX(1, llround(rect.size.width * s.dpr)), h = MAX(1, llround(rect.size.height * s.dpr));
    NSBitmapImageFileType type = jpeg ? NSBitmapImageFileTypeJPEG : NSBitmapImageFileTypePNG;
    NSDictionary *props = jpeg ? @{NSImageCompressionFactor: @(quality)} : @{};
    /* A snapshot already at the asked size is encoded as it is, without a redraw. */
    if ((NSInteger)CGImageGetWidth(cg) == w && (NSInteger)CGImageGetHeight(cg) == h)
        return [[[NSBitmapImageRep alloc] initWithCGImage:cg] representationUsingType:type properties:props];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *gc = rep ? [NSGraphicsContext graphicsContextWithBitmapImageRep:rep] : nil;
    if (!gc) { *err = @"bitmap allocation failed"; return nil; }
    CGContextSetInterpolationQuality(gc.CGContext, kCGInterpolationHigh);
    CGContextDrawImage(gc.CGContext, CGRectMake(0, 0, w, h), cg);
    [gc flushGraphics];
    return [rep representationUsingType:type properties:props];
}

static NSData *CKTiledFullPage(CKSession *s, double fullHeight, double *capturedOut, BOOL jpeg, double quality, NSDate *deadline, NSString **err) {
    double viewH = CKMaxPagePoints;
    double maxPixels = 64000000.0; /* ~256 MiB RGBA ceiling */
    double maxHByMem = floor(maxPixels / MAX(1.0, s.width * s.dpr * s.dpr));
    double safeSingleH = MAX(1.0, MIN(CKMaxPagePoints, maxHByMem));
    double targetH = MIN(MIN(fullHeight, CKMaxTiledPagePoints), MAX(1.0, maxHByMem));
    if (targetH <= safeSingleH) {
        *capturedOut = targetH;
        return CKImage(s, NSMakeRect(0, 0, s.width, targetH), jpeg, quality, deadline, err);
    }
    NSInteger totalW = MAX(1, llround(s.width * s.dpr));
    NSInteger totalH = MAX(1, llround(targetH * s.dpr));
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:totalW pixelsHigh:totalH
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *gc = rep ? [NSGraphicsContext graphicsContextWithBitmapImageRep:rep] : nil;
    if (!gc) {
        *capturedOut = safeSingleH;
        return CKImage(s, NSMakeRect(0, 0, s.width, safeSingleH), jpeg, quality, deadline, err);
    }
    CGContextSetInterpolationQuality(gc.CGContext, kCGInterpolationHigh);
    double docY = 0;
    int iter = 0;
    while (docY < targetH && iter++ < 64 && deadline.timeIntervalSinceNow > 0) {
        double takeH = MIN(viewH, targetH - docY);
        if (takeH < 1.0) break;
        CKEval(s, [NSString stringWithFormat:@"scrollTo({left: 0, top: %f, behavior: 'instant'})", docY], deadline, NULL);
        CKSleep(35);
        NSNumber *syNum = CKEval(s, @"scrollY", deadline, NULL);
        double actualY = [syNum isKindOfClass:[NSNumber class]] ? [syNum doubleValue] : docY;
        if (docY > 0 && actualY + viewH <= docY + 0.5) break; /* scroll cannot reach docY */
        double viewY = MAX(0.0, docY - actualY);
        if (viewY >= viewH) break;
        if (viewY + takeH > viewH) takeH = viewH - viewY;
        if (takeH < 1.0) break;
        NSString *snapErr = nil;
        NSImage *strip = CKSnapshotImage(s, NSMakeRect(0, viewY, s.width, takeH), deadline, &snapErr);
        CGImageRef cg = strip ? [strip CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
        if (!cg) {
            if (err) *err = snapErr ?: @"tile capture failed";
            return nil;
        }
        NSInteger topPx = llround(docY * s.dpr);
        NSInteger stripPxH = MAX(1, MIN(totalH - topPx, llround(takeH * s.dpr)));
        CGContextDrawImage(gc.CGContext, CGRectMake(0, totalH - topPx - stripPxH, totalW, stripPxH), cg);
        docY += takeH;
    }
    [gc flushGraphics];
    *capturedOut = docY;
    NSBitmapImageFileType type = jpeg ? NSBitmapImageFileTypeJPEG : NSBitmapImageFileTypePNG;
    NSDictionary *props = jpeg ? @{NSImageCompressionFactor: @(quality)} : @{};
    NSInteger actualPxH = MAX(1, MIN(totalH, llround(docY * s.dpr)));
    if (actualPxH < totalH && rep.CGImage) {
        CGImageRef cropped = CGImageCreateWithImageInRect(rep.CGImage, CGRectMake(0, 0, totalW, actualPxH));
        if (cropped) {
            NSData *out = [[[NSBitmapImageRep alloc] initWithCGImage:cropped] representationUsingType:type properties:props];
            CGImageRelease(cropped);
            return out;
        }
    }
    return [rep representationUsingType:type properties:props];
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

static NSString *CKScreenshot(CKSession *s, NSDictionary *req, NSDate *deadline, NSMutableDictionary *resp) {
    NSString *path = CKStr(req, @"screenshot"), *element = CKStr(req, @"screenshot_selector");
    BOOL full = CKFlag(req, @"full_page", NO), b64 = CKFlag(req, @"screenshot_base64", NO);
    if (!path.length && !b64 && !element.length && !full) return nil;
    BOOL jpeg = [CKStr(req, @"screenshot_format").lowercaseString isEqualToString:@"jpeg"];
    double quality = MIN(MAX(CKNum(req, @"screenshot_quality", 85), 1), 100) / 100.0;

    NSRect rect = NSMakeRect(0, 0, s.width, s.height);
    BOOL grown = NO;
    BOOL tiled = NO;
    double fullH = s.height;
    NSDictionary *scroll = nil;
    NSString *error = nil;
    if (element.length) {
        scroll = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
        CKWaitReadyToPaint(s, deadline);
        NSDictionary *r = CKHelper(s, @"scrollRect(t)", @{@"t": element}, deadline, NULL);
        if (![r isKindOfClass:[NSDictionary class]]) error = [@"screenshot: element not found: " stringByAppendingString:element];
        else {
            double viewH = s.height;
            double eh = CKNum(r, @"height", 0);
            if (eh > s.height) {
                viewH = MIN(ceil(eh) + 20.0, CKMaxPagePoints);
                CKResize(s, s.width, viewH);
                grown = YES;
                CKSleep(80);
                r = CKHelper(s, @"scrollRect(t)", @{@"t": element}, deadline, NULL);
            }
            if (![r isKindOfClass:[NSDictionary class]]) error = [@"screenshot: element not found: " stringByAppendingString:element];
            else {
                NSRect er = NSMakeRect(CKNum(r, @"x", 0), CKNum(r, @"y", 0), CKNum(r, @"width", 0), CKNum(r, @"height", 0));
                rect = NSIntersectionRect(NSMakeRect(0, 0, s.width, viewH), er);
                if (NSIsEmptyRect(rect)) error = @"screenshot: element has no visible area";
                else CKSleep(30);
            }
        }
    } else if (full) {
        scroll = CKEval(s, @"({x: scrollX, y: scrollY})", deadline, NULL);
        CKEval(s, @"scrollTo(0, 0)", deadline, NULL);
        CKWaitReadyToPaint(s, deadline);
        NSDictionary *size = CKHelper(s, @"size()", @{}, deadline, NULL);
        fullH = [size isKindOfClass:[NSDictionary class]] ? MAX(CKNum(size, @"h", s.height), s.height) : s.height;
        if (fullH > CKMaxPagePoints) {
            CKResize(s, s.width, CKMaxPagePoints);
            grown = YES;
            tiled = YES;
            CKSleep(120);
            CKWaitReadyToPaint(s, deadline);
        } else {
            double capH = MIN(fullH, MAX(1.0, floor(64000000.0 / MAX(1.0, s.width * s.dpr * s.dpr))));
            if (capH > s.height) { CKResize(s, s.width, capH); grown = YES; CKSleep(120); CKWaitReadyToPaint(s, deadline); }
            rect.size.height = capH;
        }
    } else {
        CKWaitReadyToPaint(s, deadline);
    }
    if (!error) {
        NSString *imgErr = nil;
        NSData *d = nil;
        if (tiled) {
            double capturedH = CKMaxPagePoints;
            d = CKTiledFullPage(s, fullH, &capturedH, jpeg, quality, deadline, &imgErr);
            resp[@"full_height"] = @(llround(fullH));
            resp[@"captured_height"] = @(llround(capturedH));
            resp[@"truncated"] = (capturedH + 0.5 < fullH) ? @YES : @NO;
        } else {
            d = CKImage(s, rect, jpeg, quality, deadline, &imgErr);
            if (full) {
                resp[@"full_height"] = @(llround(fullH));
                resp[@"captured_height"] = @(llround(rect.size.height));
                resp[@"truncated"] = (rect.size.height + 0.5 < fullH) ? @YES : @NO;
            }
        }
        error = d ? CKDeliver(d, path, b64, @"screenshot", resp) : [@"screenshot: " stringByAppendingString:imgErr ?: @"encode failed"];
    }
    if (grown) CKResize(s, s.width, s.height);
    if ([scroll isKindOfClass:[NSDictionary class]])
        CKEval(s, [NSString stringWithFormat:@"scrollTo(%f, %f)", CKNum(scroll, @"x", 0), CKNum(scroll, @"y", 0)], deadline, NULL);
    return error;
}

static NSString *CKPDF(CKSession *s, NSDictionary *req, NSDate *deadline, NSMutableDictionary *resp) {
    NSString *path = CKStr(req, @"pdf");
    BOOL b64 = CKFlag(req, @"pdf_base64", NO);
    if (!path.length && !b64) return nil;
    BOOL landscape = CKFlag(req, @"landscape", NO);
    WKPDFConfiguration *cfg = [WKPDFConfiguration new];
    BOOL swapped = NO;
    if (landscape) {
        double landW = MAX(s.width, s.height);
        double landH = MIN(s.width, s.height);
        if (landW <= landH) landW = ceil(landH * 11.0 / 8.5);
        if (landW != s.width || landH != s.height) {
            CKResize(s, landW, landH);
            swapped = YES;
            CKSleep(80);
        }
        cfg.rect = CGRectMake(0, 0, landW, landH);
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
    CKApplyViewport(s, req);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:s.timeoutMs / 1000.0];
    NSMutableDictionary *resp = [NSMutableDictionary new];
    NSMutableArray *results = [NSMutableArray new];

    CKSetCookies(s, req[@"cookies"], deadline);
    NSString *error = CKNavigate(s, req, deadline);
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
        if (!error && want.length && !CKWaitSelector(s, want, deadline)) error = [@"timeout: wait_selector " stringByAppendingString:want];
        double pause = CKNum(req, @"wait_ms", 0);
        if (!error && pause > 0) CKSleep(MIN(pause, 600000));
        /* The explicit pause does not eat into the time left for the rest. */
        deadline = [deadline dateByAddingTimeInterval:MAX(pause, 0) / 1000.0];
    }
    NSArray *actions = req[@"actions"];
    if (!error && [actions isKindOfClass:[NSArray class]]) error = CKActions(s, actions, deadline, results);

    /* Outputs are still collected after a failure, to show what the page looked like. */
    NSDate *out = [deadline laterDate:[NSDate dateWithTimeIntervalSinceNow:5]];
    NSString *script = CKStr(req, @"eval");
    if (!error && script.length) {
        NSString *jsErr = nil;
        id v = CKEval(s, script, deadline, &jsErr);
        if (jsErr) error = [@"eval: " stringByAppendingString:jsErr];
        resp[@"eval_result"] = v ?: [NSNull null];
    }
    /* One hop for all the page reads, in this order (snapshot() marks the DOM).
     * One that throws is null without losing the others. */
    BOOL wantHtml = CKFlag(req, @"want_html", YES), wantSnapshot = CKFlag(req, @"want_snapshot", NO);
    NSString *reads = [NSString stringWithFormat:@"((t) => ({%@%@%@state: t(() => __h.state())}))((f) => { try { return f(); } catch (e) { return null; } })",
        wantHtml ? @"html: t(() => __h.html()), " : @"",
        wantSnapshot ? @"snapshot: t(() => __h.snapshot()), " : @"",
        CKFlag(req, @"want_audit", NO) ? @"audit: t(() => __h.audit()), " : @""];
    NSDictionary *page = CKWithHelpers(s, reads, @{}, out, NULL);
    if (![page isKindOfClass:[NSDictionary class]]) page = @{};
    id (^read)(NSString *) = ^id (NSString *k) { id v = page[k]; return v == [NSNull null] ? nil : v; };
    if (wantHtml) resp[@"html"] = read(@"html") ?: @"";
    if (wantSnapshot) resp[@"snapshot"] = read(@"snapshot") ?: [NSNull null];
    NSDictionary *audit = read(@"audit");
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
        if (s.web.URL) [net addObject:@{@"url": s.web.URL.absoluteString, @"type": @"document", @"method": @"GET", @"status": @(s.status), @"duration_ms": @0, @"size": @0}];
        NSArray *res = CKHelper(s, @"resources()", @{}, out, NULL);
        if ([res isKindOfClass:[NSArray class]]) [net addObjectsFromArray:res];
        [net addObjectsFromArray:s.network];
        resp[@"network"] = net;
    }
    if (CKFlag(req, @"want_cookies", YES)) resp[@"cookies"] = CKCookieJSON(CKAllCookies(s, out));

    NSDictionary *state = read(@"state");
    resp[@"title"] = [state isKindOfClass:[NSDictionary class]] ? CKStr(state, @"title") : (s.web.title ?: @"");
    resp[@"url"] = s.web.URL.absoluteString ?: @"";
    resp[@"status"] = @(s.status);
    resp[@"action_results"] = results;
    resp[@"elapsed_ms"] = @((long long)(-start.timeIntervalSinceNow * 1000));
    resp[@"ok"] = error ? @NO : @YES;
    resp[@"error"] = error ?: @"";
    return resp;
}

#pragma mark - C API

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
        NSMutableDictionary *first = [opts mutableCopy];
        if (!CKStr(first, @"url").length && ![first[@"html"] isKindOfClass:[NSString class]]) first[@"html"] = @"";
        first[@"want_html"] = @NO;
        first[@"want_cookies"] = @NO;
        /* A failed first load leaves a usable session; the next command reports the page. */
        CKRun(s, first);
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
        return CKEncode(CKRun(s, req));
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
