// Build like desktop_compat_and_perf_test.m. No window is ordered in.
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

extern NSString *CKFaviconCachedExactForHost(NSString *host);
extern NSString *CKFaviconCachedForHost(NSString *host);
extern void CKFaviconResolveForHost(NSString *host, NSString *origin, NSArray *links, BOOL force, void (^done)(NSString *));

@protocol AuditController <WKNavigationDelegate>
@property NSView *pageContainer;
@property WKWebsiteDataStore *store;
@property BOOL privateMode;
@property (weak) NSWindow *bezelWindow;
@property NSDictionary *selfWebApp;
@property NSString *darkModeSetting;
@property (readonly) NSArray *tabs;
@property (readonly) NSArray<NSWindow *> *popupWindows;
@property (readonly) BOOL canvasVisible;
- (id)createTabWithURL:(NSString *)url select:(BOOL)select;
- (void)selectTab:(NSString *)tabId;
- (NSDictionary *)tabSnapshot:(id)tab;
@end

@interface AuditResponse : NSObject
@property NSHTTPURLResponse *response;
@property BOOL canShowMIMEType;
@end
@implementation AuditResponse
@end

static int failures;
static void check(BOOL ok, const char *name) {
    printf("%s %s\n", ok ? "PASS" : "FAIL", name);
    if (!ok) failures++;
}

static BOOL waitFor(BOOL (^ready)(void)) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!ready() && limit.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return ready();
}

static BOOL eval(WKWebView *view, NSString *script) {
    __block BOOL done = NO, ok = NO;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        if (error) NSLog(@"%@", error);
        ok = [result boolValue];
        done = YES;
    }];
    return waitFor(^BOOL{ return done; }) && ok;
}

static void checkDisposition(id<AuditController> ctrl, WKWebView *wv, NSString *header, BOOL displayable, WKNavigationResponsePolicy expected) {
    AuditResponse *response = [AuditResponse new];
    response.canShowMIMEType = displayable;
    response.response = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://example.test/file"]
        statusCode:200 HTTPVersion:nil headerFields:@{@"content-disposition": header}];
    __block WKNavigationResponsePolicy result = WKNavigationResponsePolicyCancel;
    [ctrl webView:wv decidePolicyForNavigationResponse:(id)response decisionHandler:^(WKNavigationResponsePolicy p) { result = p; }];
    check(result == expected, displayable ? header.UTF8String : "unsupported MIME still downloads");
}

// Intercept the resolver's ephemeral session so a miss never touches the network.
static NSUInteger requests;
@interface AuditMiss : NSURLProtocol
+ (NSURLSessionConfiguration *)fixtureConfiguration;
@end
@implementation AuditMiss
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return [request.URL.host hasSuffix:@".test"]; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    @synchronized (AuditMiss.class) { requests++; }
    NSHTTPURLResponse *r = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:[self.request.URL.host isEqual:@"busy.test"] ? 503 : 404 HTTPVersion:nil headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:r cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
+ (NSURLSessionConfiguration *)fixtureConfiguration {
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
    config.protocolClasses = @[AuditMiss.class];
    return config;
}
@end

static NSString *resolve(NSString *host, NSArray *links) {
    __block BOOL done = NO;
    __block NSString *icon;
    CKFaviconResolveForHost(host, nil, links, NO, ^(NSString *value) { icon = value; done = YES; });
    if (!waitFor(^BOOL{ return done; })) check(NO, "favicon completion");
    return icon;
}

static void checkIcons(void) {
    Method session = class_getClassMethod(NSURLSessionConfiguration.class, @selector(ephemeralSessionConfiguration));
    Method fixture = class_getClassMethod(AuditMiss.class, @selector(fixtureConfiguration));
    method_exchangeImplementations(session, fixture);
    NSString *host = @"missing.test";
    resolve(host, @[]);
    method_exchangeImplementations(session, fixture);
    NSUInteger probes = requests;
    resolve(host, @[]);
    resolve(host, @[@"https://missing.test/favicon.ico"]);
    check(probes > 0 && requests == probes, "iconless reload and default candidate honor miss cooldown");
    NSArray *links = @[@"https://missing.test/changed.png"];
    resolve(host, links);
    check(requests > probes, "new candidate bypasses cooldown");
    probes = requests;
    resolve(host, links);
    check(requests == probes, "unchanged explicit candidate honors cooldown");

    resolve(@"busy.test", @[]);
    probes = requests;
    resolve(@"busy.test", @[]);
    check(requests == probes, "transient miss honors cooldown");

    NSString *icon = @"data:image/png;base64,AA==";
    resolve(@"example.test", @[icon]);
    check([CKFaviconCachedForHost(@"www.example.test") isEqual:icon] && !CKFaviconCachedExactForHost(@"www.example.test"),
          "apex icon is provisional");
}

int main(void) {
    @autoreleasepool {
        NSString *scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        setenv("CLACKIUM_DATA_DIR", scratch.fileSystemRepresentation, 1);
        setenv("XDG_CACHE_HOME", scratch.fileSystemRepresentation, 1);
        if (![NSProcessInfo.processInfo.environment[@"XDG_CACHE_HOME"] isEqual:scratch] ||
            ![NSProcessInfo.processInfo.environment[@"CLACKIUM_DATA_DIR"] isEqual:scratch]) return 2;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        checkIcons();
        id<AuditController> ctrl = [NSClassFromString(@"CKBezelController") new];
        ctrl.privateMode = YES;
        ctrl.store = WKWebsiteDataStore.nonPersistentDataStore;
        ctrl.darkModeSetting = @"on";
        NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 800, 600)
            styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        ctrl.bezelWindow = win;
        ctrl.pageContainer = [[NSView alloc] initWithFrame:win.contentView.bounds];
        [win.contentView addSubview:ctrl.pageContainer];
        id opener = [ctrl createTabWithURL:@"about:blank" select:YES];
        WKWebView *wv = [opener valueForKey:@"webView"];
        check([[ctrl tabSnapshot:opener][@"isStartPage"] boolValue] && !ctrl.canvasVisible, "browser-created start page");
        checkDisposition(ctrl, wv, @"inline; filename=attachment.pdf", YES, WKNavigationResponsePolicyAllow);
        checkDisposition(ctrl, wv, @"attachment; filename=report.pdf", YES, WKNavigationResponsePolicyDownload);
        checkDisposition(ctrl, wv, @" Attachment  ; filename=report.pdf", YES, WKNavigationResponsePolicyDownload);
        checkDisposition(ctrl, wv, @"inline", NO, WKNavigationResponsePolicyDownload);

        [wv loadHTMLString:@"<link rel=icon href='data:image/png;base64,AQ=='>"
            "<link rel=manifest href='data:application/json,%7B%22name%22:%22Fixture%22,%22display%22:%22standalone%22%7D'>"
            "<body>Opener</body>" baseURL:[NSURL URLWithString:@"https://www.example.test/"]];
        BOOL (^detected)(void) = ^BOOL{ return [[opener valueForKey:@"installableApp"][@"installable"] boolValue]; };
        check(waitFor(detected), "manifest detected");
        check(waitFor(^BOOL{ return [CKFaviconCachedExactForHost(@"www.example.test") isEqual:@"data:image/png;base64,AQ=="]; }), "page icon supersedes apex fallback");
        [opener setValue:nil forKey:@"installableApp"];
        eval(wv, @"dispatchEvent(new PageTransitionEvent('pageshow',{persisted:true}))");
        check(waitFor(detected), "persisted pageshow resends unchanged manifest");

        // document.write inherits the opener URL, so exercise an about:blank opener.
        [wv loadHTMLString:@"<body>Opener</body>" baseURL:nil];
        check(waitFor(^BOOL{ return !wv.loading && [wv.URL.absoluteString isEqual:@"about:blank"]; }), "blank opener ready");
        NSString *open = @"(()=>{const p=window.preview=open('','_blank');if(!p)return false;"
            "p.document.open();p.document.write('<body>Preview</body>');p.document.close();return p.opener===window})()";
        check(eval(wv, open) && ctrl.tabs.count == 2, "window.open returns child with opener");
        if (ctrl.tabs.count == 2) {
            id child = ctrl.tabs.lastObject;
            WKWebView *view = [child valueForKey:@"webView"];
            waitFor(^BOOL{ return !view.loading && view.alphaValue == 1; });
            [ctrl selectTab:[opener valueForKey:@"tabId"]];
            [ctrl selectTab:[child valueForKey:@"tabId"]];
            NSDictionary *snapshot = [ctrl tabSnapshot:child];
            check([snapshot[@"url"] isEqual:@"about:blank"] && [snapshot[@"isStartPage"] isEqual:@NO] && ctrl.canvasVisible &&
                  !ctrl.pageContainer.hidden && !view.hidden && view.alphaValue == 1 && eval(view, @"document.body.textContent==='Preview'"),
                  "populated blank tab remains visible on reselect");
            [ctrl selectTab:[opener valueForKey:@"tabId"]];
        }
        ctrl.selfWebApp = @{@"host": @"www.example.test", @"name": @"Fixture"};
        check(eval(wv, open) && ctrl.popupWindows.count == 1, "standalone keeps popup context");
        NSWindow *window = ctrl.popupWindows.firstObject;
        WKWebView *popup = (id)window.contentView.subviews.lastObject;
        if ([popup isKindOfClass:WKWebView.class]) {
            check(!window.visible && popup.bounds.size.width > 100 && !popup.hidden &&
                  waitFor(^BOOL{ return popup.alphaValue == 1; }) && eval(popup, @"opener && document.body.textContent==='Preview'"),
                  "standalone child is displayable with written DOM");
            check(eval(wv, @"preview.location='about:blank#next';true") && waitFor(^BOOL{ return [popup.URL.absoluteString isEqual:@"about:blank#next"]; }) &&
                  eval(wv, @"document.body.textContent==='Opener'"), "later assignment navigates child, not opener");
            [window close];
        } else check(NO, "standalone popup has a web view");
        printf("%d failures\n", failures);
        [NSFileManager.defaultManager removeItemAtPath:scratch error:nil];
        fflush(stdout);
        _exit(failures != 0);
    }
}
