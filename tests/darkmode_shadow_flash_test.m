// Regression test: Smart Dark Mode Shadow DOM theming, transition freeze
// (no white-flash oscillation on repeated class/style mutations), clean
// teardown, and LinkedIn right-rail about:blank Promoted ad iframe blocking.
// Build & run:
//   clang -fobjc-arc -O2 -framework Cocoa -framework WebKit \
//     tests/darkmode_shadow_flash_test.m \
//     desktop/native/clackium_darkmode.m \
//     desktop/native/clackium_shield.m -o "$TMPDIR/ck_shadow_flash_test"
//   "$TMPDIR/ck_shadow_flash_test"

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

extern WKUserScript *CKDarkModeUserScriptWithConfig(BOOL globalEnabled, NSSet<NSString *> * _Nullable disabledHosts, NSSet<NSString *> * _Nullable knownNativeHosts);
extern WKUserScript *CKShieldUserScript(void);

@interface CKShadowNav : NSObject <WKNavigationDelegate>
@property(nonatomic) BOOL finished;
@property(nonatomic, copy) NSString *errorText;
@end

@implementation CKShadowNav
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
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (!done && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    if (!done || err) {
        fprintf(stderr, "JS eval error: %s\n", err ? err.localizedDescription.UTF8String : "timeout");
        return nil;
    }
    return result;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        [NSApp setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];

        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
        [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@"try{Object.defineProperty(Document.prototype,'hidden',{get:()=>false,configurable:true});}catch(e){}" injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
        [cfg.userContentController addUserScript:CKShieldUserScript()];
        [cfg.userContentController addUserScript:CKDarkModeUserScriptWithConfig(YES, nil, nil)];

        NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-4000, -4000, 1280, 800)
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        WKWebView *wv = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 800) configuration:cfg];
        CKShadowNav *nav = [CKShadowNav new];
        wv.navigationDelegate = nav;
        win.contentView = wv;

        NSString *html = @"<!doctype html><html><head><meta charset='utf-8'><style>\n"
            ":root { --color-background-container: #ffffff; --color-background-canvas: #f4f2ee; --color-text: rgba(0,0,0,0.9); }\n"
            "body { background: var(--color-background-canvas); color: var(--color-text); margin: 0; }\n"
            ".light-card { width: 300px; height: 120px; background-color: #ffffff; color: #111; transition: background-color 200ms linear; }\n"
            ".ping { outline: 0px solid transparent; }\n"
            "</style></head><body>\n"
            "<main><div class='light-card' id='lightCard'>Feed card</div></main>\n"
            "<aside><div id='adWrap'><iframe id='adFrame' src='about:blank' width='300' height='250'></iframe></div>\n"
            "<div id='okWrap'><iframe id='okFrame' src='about:blank' width='300' height='250'></iframe></div></aside>\n"
            "<div id='interop-outlet' class='theme--light'></div>\n"
            "<script>\n"
            "const adDoc = document.getElementById('adFrame').contentDocument;\n"
            "adDoc.open(); adDoc.write('<html><body style=\"background:#fff\"><div>Promoted</div><a href=\"/ad/1\">Kubrick</a></body></html>'); adDoc.close();\n"
            "const okDoc = document.getElementById('okFrame').contentDocument;\n"
            "okDoc.open(); okDoc.write('<html><body><div>Interactive Puzzle</div></body></html>'); okDoc.close();\n"
            "</script></body></html>";

        [wv loadHTMLString:html baseURL:[NSURL URLWithString:@"https://www.linkedin.com/feed/"]];
        NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
        while (!nav.finished && [dl timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        if (!nav.finished || nav.errorText) {
            fprintf(stderr, "FAIL: navigation error %s\n", nav.errorText.UTF8String ?: "timeout");
            return 1;
        }
        spin(0.35);

        // 1. Dynamically attach ShadowRoot AFTER page load (just like LinkedIn #interop-outlet)
        id attachRes = evalJS(wv, @"(function() {\n"
            "const host = document.getElementById('interop-outlet');\n"
            "const sr = host.attachShadow({ mode: 'open' });\n"
            "sr.innerHTML = `<style>\n"
            "  :host, .theme--light { --color-background-container: #ffffff; --color-text: rgba(0,0,0,0.9); }\n"
            "  .msg-var { width: 288px; height: 200px; background-color: var(--color-background-container); color: var(--color-text); transition: background-color 200ms linear; }\n"
            "  .msg-hard { width: 288px; height: 100px; background-color: #ffffff; color: #111111; transition: background-color 200ms linear; }\n"
            "  .ping { outline: 0px solid transparent; }\n"
            "</style><div class='theme--light'>\n"
            "  <div class='msg-var' id='mVar'>Ameer Hamza Musht...</div>\n"
            "  <div class='msg-hard' id='mHard'>Page inboxes</div>\n"
            "</div>`;\n"
            "window.__testSR = sr;\n"
            "return 'attached';\n"
            "})();");
        if (![attachRes isEqual:@"attached"]) { fprintf(stderr, "FAIL: attach\n"); return 1; }
        spin(0.15);

        // 2. Run 10 rapid class toggles + framework style-wipe on Shadow DOM & Light DOM
        int failures = 0;
        for (int step = 0; step < 10; step++) {
            NSDictionary *r = evalJS(wv, @"(function() {\n"
                "const sr = window.__testSR;\n"
                "const mv = sr.getElementById('mVar');\n"
                "const mh = sr.getElementById('mHard');\n"
                "const lc = document.getElementById('lightCard');\n"
                "mv.classList.toggle('ping');\n"
                "mh.classList.toggle('ping');\n"
                "lc.classList.toggle('ping');\n"
                "if (Math.random() < 0.5) mv.setAttribute('style', 'min-height: 200px');\n"
                "const lum = s => { const m = (s||'').match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)/); return m ? (0.2126*+m[1]+0.7152*+m[2]+0.0722*+m[3])/255 : 1; };\n"
                "return {\n"
                "  mvBg: getComputedStyle(mv).backgroundColor, mvLum: lum(getComputedStyle(mv).backgroundColor),\n"
                "  mvColLum: lum(getComputedStyle(mv).color),\n"
                "  mhBg: getComputedStyle(mh).backgroundColor, mhLum: lum(getComputedStyle(mh).backgroundColor),\n"
                "  lcBg: getComputedStyle(lc).backgroundColor, lcLum: lum(getComputedStyle(lc).backgroundColor)\n"
                "};\n"
                "})();");
            spin(0.06);
            if (![r isKindOfClass:NSDictionary.class]) { fprintf(stderr, "FAIL step %d: nil\n", step); return 1; }
            double mvLum = [r[@"mvLum"] doubleValue];
            double mvColLum = [r[@"mvColLum"] doubleValue];
            double mhLum = [r[@"mhLum"] doubleValue];
            double lcLum = [r[@"lcLum"] doubleValue];
            if (mvLum > 0.20 || mvColLum < 0.65 || mhLum > 0.20 || lcLum > 0.20) {
                fprintf(stderr, "FAIL step %d: mvBg=%s(%.2f) mvCol=%.2f mhBg=%s(%.2f) lcBg=%s(%.2f)\n",
                        step, [r[@"mvBg"] UTF8String], mvLum, mvColLum, [r[@"mhBg"] UTF8String], mhLum, [r[@"lcBg"] UTF8String], lcLum);
                failures++;
            }
        }
        if (failures > 0) return 1;
        printf("PASS [shadow-and-light-zero-flash-10-toggles]\n");

        // 3. Dynamically append a new <style> inside ShadowRoot redefining a light var -> must stay dark synchronously
        NSDictionary *dynR = evalJS(wv, @"(function() {\n"
            "const sr = window.__testSR;\n"
            "const st = document.createElement('style');\n"
            "st.textContent = '.theme--light { --color-background-new: #f8fafd; } .late { background: var(--color-background-new); color: #111; }';\n"
            "sr.appendChild(st);\n"
            "const d = document.createElement('div'); d.className = 'late'; d.id = 'lateRow'; d.textContent = 'New message';\n"
            "sr.querySelector('.theme--light').appendChild(d);\n"
            "return 'added';\n"
            "})();");
        (void)dynR;
        spin(0.06);
        NSDictionary *lateR = evalJS(wv, @"(function() {\n"
            "const d = window.__testSR.getElementById('lateRow');\n"
            "const bg = getComputedStyle(d).backgroundColor;\n"
            "const m = bg.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)/);\n"
            "const l = m ? (0.2126*+m[1]+0.7152*+m[2]+0.0722*+m[3])/255 : 1;\n"
            "return { bg, l };\n"
            "})();");
        if (![lateR isKindOfClass:NSDictionary.class] || [lateR[@"l"] doubleValue] > 0.25) {
            fprintf(stderr, "FAIL [late-shadow-style]: bg=%s\n", [lateR[@"bg"] UTF8String]);
            return 1;
        }
        printf("PASS [late-shadow-style-dark] (%s)\n", [lateR[@"bg"] UTF8String]);

        // 4. Verify LinkedIn right-rail 300x250 Promoted about:blank iframe was hidden while okFrame stayed visible
        spin(0.25);
        NSDictionary *shR = evalJS(wv, @"({ adHidden: getComputedStyle(document.getElementById('adFrame')).display === 'none', okHidden: getComputedStyle(document.getElementById('okFrame')).display === 'none' })");
        if (![shR[@"adHidden"] boolValue] || [shR[@"okHidden"] boolValue]) {
            fprintf(stderr, "FAIL [linkedin-right-rail-iframe]: adHidden=%d okHidden=%d\n", [shR[@"adHidden"] boolValue], [shR[@"okHidden"] boolValue]);
            return 1;
        }
        printf("PASS [linkedin-right-rail-iframe-blocked]\n");

        // 5. Verify clean teardown restores BOTH Light DOM and Shadow DOM back to original white
        evalJS(wv, @"window.__clackiumDark.setEnabled(false);");
        spin(0.15);
        NSDictionary *offR = evalJS(wv, @"(function() {\n"
            "const sr = window.__testSR;\n"
            "return {\n"
            "  mvBg: getComputedStyle(sr.getElementById('mVar')).backgroundColor,\n"
            "  mhBg: getComputedStyle(sr.getElementById('mHard')).backgroundColor,\n"
            "  lcBg: getComputedStyle(document.getElementById('lightCard')).backgroundColor\n"
            "};\n"
            "})();");
        if (![offR[@"mvBg"] isEqual:@"rgb(255, 255, 255)"] ||
            ![offR[@"mhBg"] isEqual:@"rgb(255, 255, 255)"] ||
            ![offR[@"lcBg"] isEqual:@"rgb(255, 255, 255)"]) {
            fprintf(stderr, "FAIL [teardown-restore]: mv=%s mh=%s lc=%s\n",
                    [offR[@"mvBg"] UTF8String], [offR[@"mhBg"] UTF8String], [offR[@"lcBg"] UTF8String]);
            return 1;
        }
        printf("PASS [teardown-restores-shadow-and-light]\n");
        return 0;
    }
}
