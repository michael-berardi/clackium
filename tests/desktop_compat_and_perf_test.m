// Regression & performance test:
//   1. Shield false-positive guards (SPA mount shell, LinkedIn /notifications/ & generic listitem,
//      interactive button-only privacy dialog without <form>/<input>) plus positive ad-blocking controls
//      and URL param preservation (lipi/midtoken/midsig vs utm_*/fbclid).
//   2. Per-site Shield disable (`CKShieldUserScriptWithDisabledHosts`) honored on www. subdomains.
//   3. Smart Dark Mode preserves unrelated CSS transitions (opacity/transform) AFTER live mutations settle,
//      leaves Element.prototype.attachShadow untouched when disabled, and themes 5,000-node DOM quickly.
//   4. Nonmodal chrome hit-test passthrough (`chromeWantsHitAtSuperviewPoint:`), click-through Liquid Glass
//      link preview pill (`CKGlassBannerView -hitTest:`), and userinfo-stripped URL preview formatting.
// Build & run:
//   BEZEL_INC=$(dirname $(find ~/dev -maxdepth 3 -name bezel_platform.h | head -n 1))
//   clang -fobjc-arc -O2 -Iplatform -Idesktop/native -I"$BEZEL_INC" -undefined dynamic_lookup \
//     -framework Cocoa -framework WebKit -framework AuthenticationServices -framework LocalAuthentication \
//     -framework Security -framework UniformTypeIdentifiers -framework QuartzCore -framework Carbon \
//     desktop/native/*.m tests/desktop_compat_and_perf_test.m -o "$TMPDIR/ck_compat_test"
//   "$TMPDIR/ck_compat_test"

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

extern WKUserScript *CKDarkModeUserScriptWithConfig(BOOL globalEnabled, NSSet<NSString *> * _Nullable disabledHosts, NSSet<NSString *> * _Nullable knownNativeHosts);
extern WKUserScript *CKShieldUserScriptWithDisabledHosts(NSSet<NSString *> * _Nullable disabledHosts);
extern NSURL *CKShieldStripURL(NSURL *url);

@protocol CKCompatCtrlProto
@property(nonatomic, weak, nullable) NSWindow *bezelWindow;
@property(nonatomic) BOOL overlayOpen;
@property(nonatomic) BOOL overlayModal;
@property(nonatomic) BOOL compactMode;
@property(nonatomic, strong, nullable) NSDictionary *selfWebApp;
@property(nonatomic) CGRect layoutRect;
@property(nonatomic, copy) NSArray<NSValue *> *overlayRects;
@property(nonatomic) BOOL systemIsDark;
- (BOOL)chromeWantsHitAtSuperviewPoint:(NSPoint)point;
- (NSAttributedString *)formattedLinkPreviewString:(NSString *)rawURL;
@end

@interface CKCompatNav : NSObject <WKNavigationDelegate>
@property(nonatomic) BOOL finished;
@property(nonatomic, copy) NSString *errorText;
@end
@implementation CKCompatNav
- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)nav { (void)wv; (void)nav; self.finished = YES; }
- (void)webView:(WKWebView *)wv didFailNavigation:(WKNavigation *)nav withError:(NSError *)e { (void)wv; (void)nav; self.errorText = e.localizedDescription; self.finished = YES; }
- (void)webView:(WKWebView *)wv didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)e { (void)wv; (void)nav; self.errorText = e.localizedDescription; self.finished = YES; }
@end

static void spin(double sec) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:sec];
    while ([until timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static id evalJS(WKWebView *wv, NSString *js) {
    __block BOOL done = NO;
    __block id result = nil;
    __block NSError *err = nil;
    [wv evaluateJavaScript:js completionHandler:^(id r, NSError *e) { result = r; err = e; done = YES; }];
    NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (!done && [dl timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    if (!done || err) {
        fprintf(stderr, "JS eval error: %s\n", err ? err.localizedDescription.UTF8String : "timeout");
        return nil;
    }
    return result;
}

static WKWebView *makeView(NSArray<WKUserScript *> *scripts, CKCompatNav **outNav) {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@"try{Object.defineProperty(Document.prototype,'hidden',{get:()=>false,configurable:true});}catch(e){}" injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    for (WKUserScript *s in scripts) [cfg.userContentController addUserScript:s];
    WKWebView *wv = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 800) configuration:cfg];
    CKCompatNav *nav = [CKCompatNav new];
    wv.navigationDelegate = nav;
    *outNav = nav;
    return wv;
}

static BOOL waitNav(CKCompatNav *nav) {
    NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (!nav.finished && [dl timeIntervalSinceNow] > 0) spin(0.01);
    return nav.finished && !nav.errorText;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        [NSApp setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];

        // 1. URL stripping preserves LinkedIn internal params (lipi/midtoken/midsig) and strips trackers
        NSURL *liURL = [NSURL URLWithString:@"https://www.linkedin.com/notifications/?lipi=urn%3Ali%3Apage%3Ad_flagship3_feed&midtoken=abc&utm_source=test&fbclid=123"];
        NSURL *cleaned = CKShieldStripURL(liURL);
        NSString *cs = cleaned.absoluteString;
        if (![cs containsString:@"lipi="] || ![cs containsString:@"midtoken="] || [cs containsString:@"utm_source"] || [cs containsString:@"fbclid"]) {
            fprintf(stderr, "FAIL [url-strip-linkedin]: got %s\n", cs.UTF8String);
            return 1;
        }
        printf("PASS [url-strip-linkedin-preserves-functional-params]\n");

        NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-4000, -4000, 1280, 800)
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

        // 2. Native nonmodal hit-mask passthrough + click-through glass pill + userinfo-stripped link preview
        Class ctrlCls = NSClassFromString(@"CKBezelController");
        id<CKCompatCtrlProto> ctrl = (id<CKCompatCtrlProto>)[ctrlCls new];
        ctrl.bezelWindow = win;
        ctrl.overlayOpen = YES;
        ctrl.overlayModal = NO;
        ctrl.compactMode = YES;
        ctrl.layoutRect = CGRectMake(0, 0, 1280, 800);
        // Simulate floating Web App top pill centered at x=480..800, y=0..48 (CSS top-left)
        ctrl.overlayRects = @[ [NSValue valueWithRect:NSMakeRect(480, 0, 320, 48)] ];
        // In AppKit coords (bottom-left origin, H=800):
        // x=930, CSS y=28 -> AppKit y=772 (LinkedIn notifications bell outside pill) => MUST pass through (NO)!
        BOOL hitBell = [ctrl chromeWantsHitAtSuperviewPoint:NSMakePoint(930, 800 - 28)];
        // x=640, CSS y=24 -> AppKit y=776 (inside pill) => MUST hit chrome (YES)!
        BOOL hitPill = [ctrl chromeWantsHitAtSuperviewPoint:NSMakePoint(640, 800 - 24)];
        ctrl.overlayModal = YES;
        BOOL hitModal = [ctrl chromeWantsHitAtSuperviewPoint:NSMakePoint(930, 800 - 28)];
        if (hitBell || !hitPill || !hitModal) {
            fprintf(stderr, "FAIL [nonmodal-hit-mask]: bell=%d pill=%d modal=%d\n", hitBell, hitPill, hitModal);
            return 1;
        }
        printf("PASS [nonmodal-hit-mask-passes-page-clicks-through]\n");

        Class glassCls = NSClassFromString(@"CKGlassBannerView");
        NSView *pill = [[glassCls alloc] initWithFrame:NSMakeRect(0, 0, 200, 26)];
        if ([pill hitTest:NSMakePoint(50, 13)] != nil) {
            fprintf(stderr, "FAIL [link-preview-pill-clickthrough]\n");
            return 1;
        }
        ctrl.systemIsDark = YES;
        NSAttributedString *spoofed = [ctrl formattedLinkPreviewString:@"https://trusted.com:secret@evil.example/login?next=1"];
        if (![spoofed.string hasPrefix:@"evil.example/login"] || [spoofed.string containsString:@"trusted.com"] || [spoofed.string containsString:@"secret"]) {
            fprintf(stderr, "FAIL [link-preview-strips-userinfo]: got %s\n", spoofed.string.UTF8String);
            return 1;
        }
        printf("PASS [link-preview-clickthrough-and-userinfo-safe] (%s)\n", spoofed.string.UTF8String);

        // 3. Shield false-positive guards (including button-only privacy dialog with NO <form>/<input>) + positive ad controls
        CKCompatNav *nav1 = nil;
        WKWebView *wv1 = makeView(@[
            CKShieldUserScriptWithDisabledHosts(nil),
            CKDarkModeUserScriptWithConfig(YES, nil, nil)
        ], &nav1);
        win.contentView = wv1;
        NSString *html1 = @"<!doctype html><html><head><meta charset='utf-8'><style>"
            "body{margin:0;background:#fff;color:#111;}"
            "#spa-shell{width:100%;height:96px;}"
            "#real-ad-slot{width:100%;height:96px;}"
            "#bell{transition:color 150ms ease, opacity 140ms ease;opacity:1;}"
            "#bell.active{opacity:0.8;}"
            "[role='dialog']{position:fixed;top:120px;left:120px;width:360px;height:140px;background:#fff;}"
            "</style></head><body>"
            "<div id='spa-shell'></div>"
            "<div id='real-ad-slot' class='ad-slot-header' data-ad-slot='top'></div>"
            "<main>"
            "  <div role='listitem' id='legit-item'><span>Promoted</span><button id='bell'>Notifications</button></div>"
            "  <div class='feed-shared-update-v2' id='promo-feed'><span class='update-components-actor__sub-description'>Promoted</span><p>Buy now</p></div>"
            "</main>"
            "<div role='dialog' aria-modal='true' id='privacy-dlg'><p>Manage privacy</p><button type='button'>Continue</button><button type='button'>Done</button></div>"
            "<script>setTimeout(()=>{const b=document.createElement('button');b.id='nav-btn';b.textContent='Home';document.getElementById('spa-shell').appendChild(b);},450);</script>"
            "</body></html>";
        [wv1 loadHTMLString:html1 baseURL:[NSURL URLWithString:@"https://www.linkedin.com/feed/"]];
        if (!waitNav(nav1)) { fprintf(stderr, "FAIL [nav1]\n"); return 1; }
        spin(1.65);

        NSDictionary *r1 = evalJS(wv1, @"({"
            "shell: getComputedStyle(document.getElementById('spa-shell')).display,"
            "navBtn: !!document.getElementById('nav-btn'),"
            "legitItem: getComputedStyle(document.getElementById('legit-item')).display,"
            "privacyDlg: getComputedStyle(document.getElementById('privacy-dlg')).display,"
            "promoFeed: getComputedStyle(document.getElementById('promo-feed')).display,"
            "realAd: getComputedStyle(document.getElementById('real-ad-slot')).display"
            "})");
        if (![r1[@"shell"] isEqualToString:@"block"] || ![r1[@"navBtn"] boolValue] ||
            ![r1[@"legitItem"] isEqualToString:@"block"] || ![r1[@"privacyDlg"] isEqualToString:@"block"] ||
            ![r1[@"promoFeed"] isEqualToString:@"none"] || ![r1[@"realAd"] isEqualToString:@"none"]) {
            fprintf(stderr, "FAIL [shield-fp-guards]: %s\n", r1.description.UTF8String);
            return 1;
        }
        printf("PASS [shield-false-positive-guards-and-positive-ad-controls]\n");

        // 4. Dark Mode does NOT kill unrelated CSS transitions AFTER MutationObserver runs
        evalJS(wv1, @"(() => {"
            "const bell = document.getElementById('bell');"
            "bell.classList.add('active');"
            "const art = document.createElement('article');"
            "art.style.background = '#fff'; art.textContent = 'New post';"
            "document.querySelector('main').appendChild(art);"
            "return 1; })()");
        spin(0.06);
        NSString *trDur = evalJS(wv1, @"getComputedStyle(document.getElementById('bell')).transitionDuration");
        if (![trDur containsString:@"0.14s"]) {
            fprintf(stderr, "FAIL [darkmode-preserves-unrelated-transitions]: expected 0.14s, got %s\n", trDur.UTF8String);
            return 1;
        }
        printf("PASS [darkmode-preserves-unrelated-transitions-after-mutation] (%s)\n", trDur.UTF8String);

        // 5. Per-site Shield disable works on www. subdomain & Dark Mode disabled leaves attachShadow unpatched
        CKCompatNav *nav2 = nil;
        WKWebView *wv2 = makeView(@[
            CKShieldUserScriptWithDisabledHosts([NSSet setWithObject:@"linkedin.com"]),
            CKDarkModeUserScriptWithConfig(NO, nil, nil)
        ], &nav2);
        win.contentView = wv2;
        [wv2 loadHTMLString:@"<!doctype html><html><body><p>ok</p></body></html>" baseURL:[NSURL URLWithString:@"https://www.linkedin.com/notifications/"]];
        if (!waitNav(nav2)) { fprintf(stderr, "FAIL [nav2]\n"); return 1; }
        spin(0.15);
        NSDictionary *r2 = evalJS(wv2, @"({shieldOff: window.__clackiumShieldDisabled === true, nativeShadow: /\\[native code\\]/.test(Function.prototype.toString.call(Element.prototype.attachShadow))})");
        if (![r2[@"shieldOff"] boolValue] || ![r2[@"nativeShadow"] boolValue]) {
            fprintf(stderr, "FAIL [per-site-disable-and-clean-off]: %s\n", r2.description.UTF8String);
            return 1;
        }
        printf("PASS [per-site-shield-disable-and-darkmode-off-clean]\n");

        // 6. Dark Mode 5,000-element DOM theming completion timing
        CKCompatNav *nav3 = nil;
        WKWebView *wv3 = makeView(@[CKDarkModeUserScriptWithConfig(YES, nil, nil)], &nav3);
        win.contentView = wv3;
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        NSString *html3 = @"<!doctype html><html><head><meta charset='utf-8'><style>body{background:#fff;color:#111;}article{background:#fff;padding:4px;}</style></head><body><main id='m'></main><script>"
            "const m=document.getElementById('m');const f=document.createDocumentFragment();"
            "for(let i=0;i<1250;i++){const a=document.createElement('article');a.innerHTML='<span>Item '+i+'</span><p>Body text</p><button>Action</button>';f.appendChild(a);}"
            "m.appendChild(f);"
            "</script></body></html>";
        [wv3 loadHTMLString:html3 baseURL:[NSURL URLWithString:@"https://bench.example/"]];
        if (!waitNav(nav3)) { fprintf(stderr, "FAIL [nav3]\n"); return 1; }
        NSDate *dl3 = [NSDate dateWithTimeIntervalSinceNow:3.0];
        NSDictionary *r3 = nil;
        while ([dl3 timeIntervalSinceNow] > 0) {
            r3 = evalJS(wv3, @"({state: window.__clackiumDark && window.__clackiumDark.state, bg: getComputedStyle(document.body).backgroundColor, lastArtBg: getComputedStyle(document.querySelectorAll('article')[1249]).backgroundColor})");
            if ([r3[@"state"] isEqualToString:@"themed"] && ![r3[@"lastArtBg"] isEqualToString:@"rgb(255, 255, 255)"]) break;
            spin(0.01);
        }
        double elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
        printf("PASS [darkmode-5k-perf] themed_in=%.1f ms state=%s bg=%s\n", elapsedMs, [r3[@"state"] description].UTF8String, [r3[@"bg"] description].UTF8String);
        if (![r3[@"state"] isEqualToString:@"themed"] || [r3[@"lastArtBg"] isEqualToString:@"rgb(255, 255, 255)"] || elapsedMs > 1500.0) {
            fprintf(stderr, "FAIL [darkmode-5k-perf]: state=%s\n", [r3[@"state"] description].UTF8String);
            return 1;
        }
        fflush(stdout);
        _exit(0);
    }
}
