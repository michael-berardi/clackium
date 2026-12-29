// Comprehensive Smart Dark Mode remediation regression suite.
// Covers:
//  1. LinkedIn Following/Followers layout (wide 1920px viewport, narrow white card <55% width,
//     #f4f2ee canvas, dark bottom-left toast, white sticky navbar & messaging dock,
//     --artdeco-* tokens, color-scheme: light dark, transition: background-color 200ms).
//  2. Anti-self-contamination: repeated classify / SPA pushState on light page with CSS
//     background-color transitions and color-scheme: light dark never reverts to white.
//  3. Sticky native-dark -> SPA light route swap (both with history.pushState AND pure DOM swap).
//  4. Eligible same-origin application iframe themed + toggled; captcha/tiny iframes skipped.
//  5. Closed Shadow DOM (attachShadow({mode:'closed'})) + slotted content themed & cleanly restored.
//  6. Slow-streaming HTML (body inserted after 400ms) + broken stylesheet never stuck in pending.
//  7. Print lifecycle (beforeprint -> setEnabled(false) -> afterprint -> setEnabled(true)) recovers.
//  8. Owned stylesheet removal automatically repaired; non-color CSS variable churn doesn't revert.
//  9. Transparent html/body canvas guaranteed dark; genuine native-dark stays native-dark.
// 10. CKDarkModeSyncJS structured response & forced refresh.
//
// Build & run:
//   clang -fobjc-arc -O2 -framework Cocoa -framework WebKit \
//     tests/darkmode_full_remediation_test.m desktop/native/clackium_darkmode.m \
//     -o "$TMPDIR/ck_dm_remediation" && "$TMPDIR/ck_dm_remediation"

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

extern WKUserScript *CKDarkModeUserScriptWithConfig(BOOL, NSSet *, NSSet *);
extern NSString *CKDarkModeToggleJS(BOOL);
extern NSString *CKDarkModeSyncJS(BOOL, BOOL);

static void spin(double seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}

static id evalJS(WKWebView *view, NSString *source) {
    __block BOOL done = NO;
    __block id value = nil;
    [view evaluateJavaScript:source completionHandler:^(id result, NSError *error) {
        if (error) fprintf(stderr, "  JS_ERR: %s\n", error.localizedDescription.UTF8String);
        value = result;
        done = YES;
    }];
    for (int i = 0; !done && i < 500; i++) spin(0.01);
    return value;
}

static int gFailures = 0;
static void check(WKWebView *view, const char *name, NSString *expr) {
    NSString *wrapped = [NSString stringWithFormat:@"(()=>{const rgbLum=s=>{const m=(s||'').match(/[\\d.]+/g);if(!m||m.length<3)return -1;const c=m.slice(0,3).map(v=>{v=+v/255;return v<=.04045?v/12.92:Math.pow((v+.055)/1.055,2.4)});return .2126*c[0]+.7152*c[1]+.0722*c[2]}; return (%@);})()", expr];
    id val = evalJS(view, wrapped);
    BOOL ok = [val boolValue];
    if (!ok) {
        gFailures++;
        fprintf(stderr, "FAIL [%s] (got %s)\n", name, [val description].UTF8String);
    } else {
        printf("PASS [%s]\n", name);
    }
}

static void loadHTML(WKWebView *view, NSString *html, NSString *baseURL, double waitSec) {
    [view loadHTMLString:html baseURL:[NSURL URLWithString:baseURL]];
    for (int i = 0; view.loading && i < 500; i++) spin(0.01);
    spin(waitSec);
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;

        WKUserScript *shim = [[WKUserScript alloc] initWithSource:
            @"window.__reports=[];"
            @"try{Object.defineProperty(document,'hidden',{get:()=>false,configurable:true});}catch(e){}"
            @"window.requestAnimationFrame=f=>setTimeout(()=>f(performance.now()),16);"
            @"window.cancelAnimationFrame=clearTimeout;"
            @"Object.defineProperty(window,'webkit',{value:{messageHandlers:{clackiumDarkMode:{postMessage:r=>window.__reports.push(r)}}},configurable:true});"
            injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
        [cfg.userContentController addUserScript:shim];
        [cfg.userContentController addUserScript:CKDarkModeUserScriptWithConfig(YES, nil, nil)];

        // Wide 1920x1000 viewport matching desktop LinkedIn screenshot
        NSRect rect = NSMakeRect(0, 0, 1920, 1000);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered defer:YES];
        window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        WKWebView *view = [[WKWebView alloc] initWithFrame:rect configuration:cfg];
        window.contentView = view;

        NSString *lumHelper =
            @"const rgbLum=s=>{const m=(s||'').match(/[\\d.]+/g);if(!m||m.length<3)return -1;"
            @"const c=m.slice(0,3).map(v=>{v=+v/255;return v<=.04045?v/12.92:Math.pow((v+.055)/1.055,2.4)});"
            @"return .2126*c[0]+.7152*c[1]+.0722*c[2]};";

        // 1 & 2. LinkedIn Following/Followers layout + CSS transitions + color-scheme: light dark + repeated SPA pushState
        loadHTML(view,
            @"<!doctype html><html><head><meta name='color-scheme' content='light dark'><style>"
            @":root{--artdeco-surface-bg:#ffffff;--color-background-canvas:#f4f2ee;--color-text:#000000;color-scheme:light dark}"
            @"html,body{margin:0;background:var(--color-background-canvas);color:var(--color-text);transition:background-color 250ms ease;min-height:100vh}"
            @"header{position:sticky;top:0;height:52px;background:var(--artdeco-surface-bg);border-bottom:1px solid #e0dfdc}"
            @".layout{display:flex;justify-content:center;padding:24px}"
            @"main.card{width:580px;min-height:700px;background:#ffffff;color:#111;border:1px solid #e0dfdc;border-radius:8px;padding:16px;transition:background-color 250ms ease}"
            @".toast{position:fixed;left:24px;bottom:24px;width:280px;height:48px;background:#1b1f23;color:#fff;border-radius:8px}"
            @".msg-dock{position:fixed;right:24px;bottom:0;width:288px;height:48px;background:#ffffff;color:#111;border:1px solid #ddd}"
            @"</style></head><body>"
            @"<header id='nav'>Home Network Jobs Messaging</header>"
            @"<div class='layout'><main class='card' id='card'><h1>Followers</h1><p id='txt'>1,799 people are following you</p></main></div>"
            @"<div class='toast' role='status' id='toast'>Invitation sent</div>"
            @"<div class='msg-dock' id='dock'>Messaging</div>"
            @"</body></html>",
            @"https://www.linkedin.com/mynetwork/network-manager/people-follow/followers/", 0.55);

        check(view, "linkedin-followers-themed-not-native",
              @"window.__clackiumDark.state==='themed'"
               @" && rgbLum(getComputedStyle(document.body).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(card).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(nav).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(dock).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(txt).color)>0.5");

        // Trigger repeated SPA pushState & forced refresh while transitions exist -> MUST NEVER self-contaminate to native-dark!
        evalJS(view, @"history.pushState({}, '', '/mynetwork/network-manager/people-follow/following/');");
        spin(0.5);
        evalJS(view, CKDarkModeSyncJS(YES, YES));
        spin(0.4);
        check(view, "no-self-contamination-on-transitions-and-spa",
              @"window.__clackiumDark.state==='themed'"
               @" && rgbLum(getComputedStyle(card).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(document.body).backgroundColor)<0.08");

        // 3. Sticky native-dark -> SPA light route swap (pure DOM replacement inside #app, NO pushState!)
        loadHTML(view,
            @"<!doctype html><html><head><style>"
            @"html,body{margin:0;background:#111318;color:#eef0f4;min-height:100vh}"
            @".light-view{width:100%;min-height:900px;background:#f4f2ee;color:#111;padding:24px}"
            @".light-card{width:640px;height:500px;background:#ffffff;color:#111;margin:0 auto;padding:16px}"
            @"</style></head><body><div id='app'><div style='height:900px;background:#111318'>Dark loading shell</div></div></body></html>",
            @"https://app.example/loading", 0.45);
        check(view, "spa-starts-native-dark-shell", @"window.__clackiumDark.state==='native-dark'");

        evalJS(view, @"document.getElementById('app').innerHTML = '<div class=\"light-view\" id=\"lv\"><main class=\"light-card\" id=\"lc\"><p id=\"lt\">Light SPA route hydrated</p></main></div>';");
        spin(0.85);
        check(view, "spa-unstick-native-dark-to-themed",
              @"window.__clackiumDark.state==='themed'"
               @" && rgbLum(getComputedStyle(lv).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(lc).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(lt).color)>0.5");

        // 4. Eligible same-origin iframe themed & toggled; captcha iframe skipped
        loadHTML(view,
            @"<!doctype html><html><head><style>body{margin:0;background:#fff;color:#111}</style></head><body>"
            @"<iframe id='appFrame' style='width:800px;height:600px;border:0' srcdoc=\"<!doctype html><html><body style='background:#ffffff;color:#111111'><div id='inner' style='background:#f4f2ee;color:#000;height:400px'>Embedded App</div></body></html>\"></iframe>"
            @"<iframe id='captchaFrame' title='Turnstile captcha' style='width:400px;height:300px;border:0' srcdoc=\"<!doctype html><html><body style='background:#ffffff;color:#111111'><div id='cap'>Verify</div></body></html>\"></iframe>"
            @"</body></html>",
            @"https://app.example/frame-host", 0.65);

        check(view, "same-origin-app-iframe-themed",
              @"(()=>{const d=appFrame.contentDocument;return !!d && !!appFrame.contentWindow.__clackiumDark"
               @" && appFrame.contentWindow.__clackiumDark.state==='themed'"
               @" && rgbLum(getComputedStyle(d.body).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(d.getElementById('inner')).backgroundColor)<0.08;})()");

        check(view, "captcha-iframe-skipped",
              @"!captchaFrame.contentWindow.__clackiumDark");

        evalJS(view, CKDarkModeToggleJS(NO));
        spin(0.25);
        check(view, "same-origin-iframe-toggle-off-restores",
              @"rgbLum(getComputedStyle(appFrame.contentDocument.body).backgroundColor)>0.9");

        // 5. Closed Shadow DOM + slotted content themed & cleanly restored
        loadHTML(view,
            @"<!doctype html><html><head><style>body{margin:0;background:#fff;color:#111}</style></head><body>"
            @"<div id='closedHost'><span id='slottedText' style='color:#111'>Slotted</span></div>"
            @"<script>"
            @"const sr = closedHost.attachShadow({mode:'closed'});"
            @"window.__closedRef = sr;"
            @"sr.innerHTML = '<div id=\"panel\" style=\"background:#ffffff;color:#111;padding:16px\"><slot></slot></div>';"
            @"</script></body></html>",
            @"https://app.example/closed-shadow", 0.55);

        check(view, "closed-shadow-dom-themed",
              @"rgbLum(getComputedStyle(window.__closedRef.getElementById('panel')).backgroundColor)<0.08"
               @" && rgbLum(getComputedStyle(slottedText).color)>0.5");

        evalJS(view, CKDarkModeToggleJS(NO));
        spin(0.25);
        check(view, "closed-shadow-dom-clean-teardown",
              @"rgbLum(getComputedStyle(window.__closedRef.getElementById('panel')).backgroundColor)>0.9"
               @" && rgbLum(getComputedStyle(slottedText).color)<0.1");

        // 6. Slow-streaming HTML (broken stylesheet + delayed body) never stuck in pending
        loadHTML(view,
            @"<!doctype html><html><head>"
            @"<link rel='stylesheet' href='https://127.0.0.1:1/broken.css'>"
            @"<style>html,body{background:#fff;color:#111;margin:0}</style>"
            @"</head><body><main id='slowMain' style='background:#fff;color:#111;height:500px'>Loaded</main></body></html>",
            @"https://app.example/slow-css", 0.8);
        check(view, "broken-stylesheet-not-stuck-pending",
              @"window.__clackiumDark.state==='themed' && rgbLum(getComputedStyle(slowMain).backgroundColor)<0.08");

        // 7. Print lifecycle: beforeprint -> disable -> afterprint -> re-enable recovers cleanly
        evalJS(view, @"window.dispatchEvent(new Event('beforeprint'));");
        evalJS(view, CKDarkModeToggleJS(NO));
        evalJS(view, @"window.dispatchEvent(new Event('afterprint'));");
        evalJS(view, CKDarkModeToggleJS(YES));
        spin(0.45);
        check(view, "print-lifecycle-disable-reenable-recovers",
              @"window.__clackiumDark.state==='themed' && rgbLum(getComputedStyle(slowMain).backgroundColor)<0.08");

        // 8. Owned stylesheet wipe repair & non-color CSS variable churn resilience
        evalJS(view, @"document.getElementById('__clackium-dm-base')?.remove();"
                     @"for(let i=0;i<12;i++) slowMain.style.setProperty('--scroll-y', i+'px');");
        spin(0.45);
        check(view, "owned-sheet-repaired-and-var-churn-ignored",
              @"!!document.getElementById('__clackium-dm-base') && rgbLum(getComputedStyle(slowMain).backgroundColor)<0.08");

        // 9. Transparent html/body canvas guaranteed dark
        loadHTML(view,
            @"<!doctype html><html><head><style>html,body{background:transparent;color:#111;margin:0;height:800px}</style></head>"
            @"<body><p id='tp'>Transparent canvas</p></body></html>",
            @"https://app.example/transparent", 0.45);
        check(view, "transparent-root-canvas-dark",
              @"window.__clackiumDark.state==='themed' && rgbLum(getComputedStyle(document.documentElement).backgroundColor)<0.08 && rgbLum(getComputedStyle(tp).color)>0.5");

        // 10. Genuine native-dark site stays native-dark with zero inline overrides
        loadHTML(view,
            @"<!doctype html><html><head><style>html,body{margin:0;background:#0d1117;color:#e6edf3;min-height:100vh}"
            @"main{width:960px;height:800px;margin:0 auto;background:#161b22;color:#e6edf3}</style></head>"
            @"<body><main id='dm'><h1>Native Dark</h1></main></body></html>",
            @"https://github.example/repo", 0.45);
        check(view, "genuine-native-dark-preserved",
              @"window.__clackiumDark.state==='native-dark' && !dm.hasAttribute('style') && !document.getElementById('__clackium-dm-base')");

        // 11. Tiny 50x30 same-origin iframe skipped
        loadHTML(view,
            @"<!doctype html><html><head><style>body{margin:0;background:#fff;color:#111}</style></head><body>"
            @"<iframe id='tinyFrame' style='width:50px;height:30px;border:0' srcdoc=\"<!doctype html><html><body style='background:#fff;color:#111'><div id='t'>x</div></body></html>\"></iframe>"
            @"</body></html>",
            @"https://app.example/tiny-frame", 0.5);
        check(view, "tiny-same-origin-iframe-skipped",
              @"!tinyFrame.contentWindow.__clackiumDark || tinyFrame.contentWindow.__clackiumDark.state!=='themed'");

        // 12. Delayed body (body genuinely absent past the 300ms boot timer, inserted at 420ms) still gets themed
        loadHTML(view,
            @"<!doctype html><html><head><style>html,body{margin:0;background:#fff;color:#111}</style>"
            @"<script>"
            @"const keepOut=new MutationObserver(()=>{if(document.body)document.body.remove();});"
            @"keepOut.observe(document.documentElement,{childList:true});"
            @"if(document.body)document.body.remove();"
            @"setTimeout(()=>{window.__bodyNullAt350=!document.body;},350);"
            @"setTimeout(()=>{keepOut.disconnect();const b=document.createElement('body');b.innerHTML='<main id=\"lateBodyMain\" style=\"background:#fff;color:#111;height:600px\">Delayed</main>';document.documentElement.appendChild(b);},440);"
            @"</script></head></html>",
            @"https://app.example/delayed-body", 1.2);
        check(view, "delayed-body-after-boot-timeout-themed",
              @"window.__bodyNullAt350===true && window.__clackiumDark.state==='themed' && !!document.getElementById('lateBodyMain') && rgbLum(getComputedStyle(lateBodyMain).backgroundColor)<0.08");

        // 13. Multi-frame non-color custom property churn (8 separate timer ticks) does NOT trip cooldown
        evalJS(view, @"(()=>{let n=0;const iv=setInterval(()=>{lateBodyMain.style.setProperty('--scroll-y',(++n)+'px');if(n>=8)clearInterval(iv);},20);})()");
        spin(0.45);
        check(view, "multiframe-noncolor-var-churn-no-cooldown",
              @"rgbLum(getComputedStyle(lateBodyMain).backgroundColor)<0.08");

        // 14. Rapid native-dark -> dark placeholder -> light hydration inside 150ms (trailing recheck!)
        loadHTML(view,
            @"<!doctype html><html><head><style>html,body{margin:0;background:#111318;color:#eee;min-height:100vh}"
            @".light-app{width:100%;min-height:900px;background:#ffffff;color:#111}</style></head>"
            @"<body><div id='host'><div style='height:900px;background:#111318'>Dark1</div></div></body></html>",
            @"https://app.example/trailing-spa", 0.45);
        evalJS(view, @"host.innerHTML='<div style=\"height:900px;background:#111318\">Dark2</div>';"
                     @"setTimeout(()=>{host.innerHTML='<div class=\"light-app\" id=\"la\">Hydrated Light</div>';},120);");
        spin(0.95);
        check(view, "rapid-native-dark-trailing-throttle-themes-light",
              @"window.__clackiumDark.state==='themed' && rgbLum(getComputedStyle(la).backgroundColor)<0.08");

        // 15. CKDarkModeSyncJS returns structured ok/token/state/enabled
        id syncRes = evalJS(view, CKDarkModeSyncJS(YES, YES));
        BOOL syncOk = [syncRes isKindOfClass:NSDictionary.class] && [syncRes[@"ok"] boolValue] &&
                      [syncRes[@"token"] isKindOfClass:NSString.class] && [syncRes[@"token"] length] > 0 &&
                      [syncRes[@"enabled"] boolValue];
        if (!syncOk) { gFailures++; fprintf(stderr, "FAIL [sync-js-structured-result] got=%s\n", [syncRes description].UTF8String); }
        else printf("PASS [sync-js-structured-result]\n");

        printf("\nTotal failures: %d\n", gFailures);
        return gFailures ? 1 : 0;
    }
}
