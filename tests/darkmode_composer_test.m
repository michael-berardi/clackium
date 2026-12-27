// Regression tests for Smart Dark Mode & Ad Shield with rich-text composers:
//   1. ProseMirror / TipTap composer modal (LinkedIn ShareBox structure) with active
//      MutationObserver reconciler: zero inline style mutations, zero reconcile loops,
//      readable text/caret/placeholder, clean HTML serialization, Shield never hides composer.
//   2. Shadow-root initially empty transparent contenteditable on dark backdrop with
//      -webkit-text-fill-color: #000: crisp color/fill/caret on focus+type and clean teardown.
//   3. Non-editable style-fighting widget triggers churn circuit breaker without hanging.
//   4. LinkedIn late-populated 300x250 about:blank right-rail ad iframe is hidden while a
//      legitimate same-sized iframe is preserved.

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

extern WKUserScript *CKDarkModeUserScriptWithConfig(BOOL globalEnabled, NSSet<NSString *> * _Nullable disabledHosts, NSSet<NSString *> * _Nullable knownNativeHosts);
extern NSString *CKDarkModeToggleJS(BOOL enabled);
extern WKUserScript *CKShieldUserScript(void);

static int gFailures = 0;

static void checkCond(BOOL ok, const char *name, NSString *detail) {
    if (ok) {
        printf("PASS [%s]%s%s\n", name, detail.length ? " " : "", detail.length ? detail.UTF8String : "");
    } else {
        gFailures++;
        fprintf(stderr, "FAIL [%s] %s\n", name, detail.UTF8String);
    }
    fflush(stdout);
}

static BOOL runJS(WKWebView *wv, NSString *js, id *outVal) {
    __block BOOL done = NO;
    __block id val = nil;
    __block NSError *err = nil;
    [wv evaluateJavaScript:js completionHandler:^(id r, NSError *e) {
        val = r; err = e; done = YES;
    }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (!done && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    if (err) fprintf(stderr, "  JS_ERR: %s\n", err.localizedDescription.UTF8String);
    if (outVal) *outVal = val;
    return done && !err;
}

static void pump(double sec) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:sec];
    while ([until timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

@interface ComposerTestDelegate : NSObject <WKNavigationDelegate>
@property(nonatomic, assign) BOOL loaded;
@end
@implementation ComposerTestDelegate
- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)n {
    (void)wv; (void)n;
    self.loaded = YES;
}
@end

static WKWebView *makeTestView(NSWindow **outWin, ComposerTestDelegate *del) {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    WKUserContentController *ucc = [WKUserContentController new];
    [ucc addUserScript:[[WKUserScript alloc] initWithSource:@"try{Object.defineProperty(Document.prototype,'hidden',{get:()=>false,configurable:true});}catch(e){}" injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    [ucc addUserScript:CKShieldUserScript()];
    [ucc addUserScript:CKDarkModeUserScriptWithConfig(YES, [NSSet set], [NSSet set])];
    cfg.userContentController = ucc;
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(-3000, -3000, 1280, 820)
                                              styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered defer:NO];
    WKWebView *wv = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 820) configuration:cfg];
    wv.navigationDelegate = del;
    w.contentView = wv;
    *outWin = w;
    return wv;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *shotDir = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : nil;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        // ---- Test 1 & 2 & 3: ProseMirror/TipTap modal + Shadow contenteditable + Churn breaker ----
        ComposerTestDelegate *del1 = [ComposerTestDelegate new];
        NSWindow *win1 = nil;
        WKWebView *wv1 = makeTestView(&win1, del1);
        NSString *html1 = @"<!doctype html><html><head><style>"
            "body{background:#f4f2ee;color:#111;margin:0;font-family:-apple-system,sans-serif}"
            ".modal{position:fixed;left:240px;top:40px;width:760px;min-height:460px;background:#fff;border-radius:12px;padding:20px;box-shadow:0 8px 32px rgba(0,0,0,.2)}"
            ".hdr{font-size:18px;font-weight:600;color:#111;margin-bottom:14px}"
            ".ed-wrap{min-height:240px;border:1px solid #ddd;border-radius:8px;padding:12px;background:#fff}"
            ".tiptap.ProseMirror{min-height:200px;color:rgba(0,0,0,.9);-webkit-text-fill-color:rgba(0,0,0,.9);background:#fff;outline:none}"
            ".tiptap p.is-editor-empty:first-child::before{content:attr(data-placeholder);color:rgba(0,0,0,.55);-webkit-text-fill-color:rgba(0,0,0,.55);float:left;height:0;pointer-events:none}"
            ".tiptap p{color:rgba(0,0,0,.9);margin:0}"
            ".tiptap a{color:#0a66c2}"
            "#churn-box{width:200px;height:40px;background:#ffffff;color:#111111}"
            "</style></head><body>"
            "<main style='padding:20px'><div id='churn-box'>Widget</div><div id='sh-host'></div></main>"
            "<div class='modal' role='dialog' aria-modal='true'>"
            "  <div class='hdr'>Create a post</div>"
            "  <div class='ed-wrap' data-testid='ui-core-tiptap-text-editor-wrapper'>"
            "    <div id='pm' contenteditable='true' role='textbox' class='tiptap ProseMirror' componentkey='ShareBox_textEditor'>"
            "      <p class='is-empty is-editor-empty' data-placeholder='Share your thoughts ...'><br></p>"
            "    </div>"
            "  </div>"
            "</div>"
            "<script>"
            "window.__pmReconciles = 0;"
            "const pm = document.getElementById('pm');"
            "new MutationObserver(muts => {"
            "  for (const m of muts) {"
            "    if (m.type === 'attributes' && m.attributeName === 'style') {"
            "      window.__pmReconciles++;"
            "      m.target.removeAttribute('style');"
            "      if (m.target.tagName === 'P') {"
            "        const np = document.createElement('p');"
            "        np.className = m.target.className;"
            "        np.setAttribute('data-placeholder', m.target.getAttribute('data-placeholder')||'');"
            "        np.innerHTML = m.target.innerHTML;"
            "        m.target.replaceWith(np);"
            "      }"
            "    }"
            "  }"
            "}).observe(pm, {attributes:true, subtree:true, childList:true});"
            // Non-editable churning widget that fights inline style writes
            "window.__churnFights = 0;"
            "const cb = document.getElementById('churn-box');"
            "new MutationObserver(muts => {"
            "  for (const m of muts) {"
            "    if (m.type === 'attributes' && m.attributeName === 'style' && cb.style.backgroundColor && cb.style.backgroundColor !== 'rgb(255, 255, 255)') {"
            "      window.__churnFights++;"
            "      if (window.__churnFights < 40) cb.setAttribute('style', 'background-color: rgb(255, 255, 255); color: rgb(0, 0, 0);');"
            "    }"
            "  }"
            "}).observe(cb, {attributes:true, attributeFilter:['style']});"
            // Shadow-root initially empty transparent contenteditable on dark backdrop
            "const sh = document.getElementById('sh-host').attachShadow({mode:'open'});"
            "sh.innerHTML = '<style>.box{background:#fff;padding:12px}.ce{background:transparent;color:#000;-webkit-text-fill-color:#000;caret-color:#000;min-height:40px}</style><div class=\"box\"><div id=\"sh-ce\" class=\"ce\" contenteditable=\"true\"></div></div>';"
            "</script></body></html>";

        [wv1 loadHTMLString:html1 baseURL:[NSURL URLWithString:@"https://www.linkedin.com/feed/"]];
        NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:5.0];
        while (!del1.loaded && [dl timeIntervalSinceNow] > 0) pump(0.02);
        pump(0.6);

        // Save dark-mode visual snapshot of composer modal if requested
        if (shotDir.length) {
            __block BOOL snapDone = NO;
            [wv1 takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *img, NSError *err) {
                (void)err;
                if (img) {
                    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:[img TIFFRepresentation]];
                    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
                        writeToFile:[shotDir stringByAppendingPathComponent:@"composer-fixture-dark.png"] atomically:YES];
                }
                snapDone = YES;
            }];
            NSDate *sd = [NSDate dateWithTimeIntervalSinceNow:3.0];
            while (!snapDone && [sd timeIntervalSinceNow] > 0) pump(0.02);
        }

        // Verify ProseMirror composer before & after typing (including trigger words for Shield!)
        id res1 = nil;
        BOOL ok1 = runJS(wv1, @"(function(){\n"
            "const pm = document.getElementById('pm');\n"
            "const p = pm.querySelector('p');\n"
            "const pmCS = getComputedStyle(pm);\n"
            "const phCS = getComputedStyle(p, '::before');\n"
            "const inlineBefore = pm.getAttribute('style') || p.getAttribute('style') || '';\n"
            "pm.focus();\n"
            "const rng = document.createRange(); rng.selectNodeContents(p); rng.collapse(true);\n"
            "const sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(rng);\n"
            "document.execCommand('insertText', false, 'Hello world — your privacy choices and disable your adblock!');\n"
            "p.classList.remove('is-empty', 'is-editor-empty');\n"
            "const pCS = getComputedStyle(p);\n"
            "const modalDisp = getComputedStyle(document.querySelector('[role=dialog]')).display;\n"
            "return JSON.stringify({\n"
            "  pmReconciles: window.__pmReconciles,\n"
            "  inlineBefore,\n"
            "  inlineAfter: pm.getAttribute('style') || p.getAttribute('style') || '',\n"
            "  pmColor: pmCS.color, pmFill: pmCS.webkitTextFillColor, pmCaret: pmCS.caretColor, pmBg: pmCS.backgroundColor,\n"
            "  phColor: phCS.color, pColor: pCS.color, pFill: pCS.webkitTextFillColor,\n"
            "  text: pm.innerText, htmlHasStyle: /style=/i.test(pm.innerHTML),\n"
            "  modalDisp,\n"
            "  churnFights: window.__churnFights\n"
            "});\n"
            "})()", &res1);
        NSDictionary *d1 = ok1 ? [NSJSONSerialization JSONObjectWithData:[[NSString stringWithFormat:@"%@", res1] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
        pump(0.4); // Let any shield/darkmode timers run after typing privacy/adblock trigger words
        id modalDispAfter = nil;
        runJS(wv1, @"getComputedStyle(document.querySelector('[role=dialog]')).display", &modalDispAfter);

        checkCond([d1[@"pmReconciles"] intValue] == 0, "prosemirror-zero-reconcile-loop", [NSString stringWithFormat:@"reconciles=%@", d1[@"pmReconciles"]]);
        checkCond([d1[@"inlineBefore"] length] == 0 && [d1[@"inlineAfter"] length] == 0 && ![d1[@"htmlHasStyle"] boolValue],
                  "prosemirror-zero-inline-style-mutation", [NSString stringWithFormat:@"before=%@ after=%@ htmlHasStyle=%@", d1[@"inlineBefore"], d1[@"inlineAfter"], d1[@"htmlHasStyle"]]);
        checkCond([d1[@"pmColor"] isEqualToString:@"rgb(236, 238, 244)"] &&
                  [d1[@"pmFill"] isEqualToString:@"rgb(236, 238, 244)"] &&
                  [d1[@"pmCaret"] isEqualToString:@"rgb(236, 238, 244)"] &&
                  [d1[@"phColor"] isEqualToString:@"rgb(154, 163, 178)"] &&
                  [d1[@"pColor"] isEqualToString:@"rgb(236, 238, 244)"],
                  "prosemirror-crisp-dark-text-caret-placeholder",
                  [NSString stringWithFormat:@"pm=%@ fill=%@ caret=%@ ph=%@ p=%@", d1[@"pmColor"], d1[@"pmFill"], d1[@"pmCaret"], d1[@"phColor"], d1[@"pColor"]]);
        checkCond([d1[@"text"] containsString:@"Hello world"] && [[NSString stringWithFormat:@"%@", modalDispAfter] isEqualToString:@"block"],
                  "composer-typing-and-shield-safe",
                  [NSString stringWithFormat:@"modalDisp=%@", modalDispAfter]);
        checkCond([d1[@"churnFights"] intValue] <= 8, "churn-circuit-breaker-stops-spin", [NSString stringWithFormat:@"fights=%@", d1[@"churnFights"]]);

        // Verify Shadow DOM initially empty transparent contenteditable + teardown
        id resSh = nil;
        runJS(wv1, @"(function(){\n"
            "const sr = document.getElementById('sh-host').shadowRoot;\n"
            "const ce = sr.getElementById('sh-ce');\n"
            "ce.focus();\n"
            "ce.appendChild(document.createTextNode('Shadow typed text'));\n"
            "ce.dispatchEvent(new Event('input', {bubbles:true, composed:true}));\n"
            "const cs = getComputedStyle(ce);\n"
            "const boxBg = getComputedStyle(sr.querySelector('.box')).backgroundColor;\n"
            "return JSON.stringify({color:cs.color, fill:cs.webkitTextFillColor, caret:cs.caretColor, bg:cs.backgroundColor, boxBg, inline:ce.getAttribute('style')||'', txt:ce.textContent});\n"
            "})()", &resSh);
        NSDictionary *dSh = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithFormat:@"%@", resSh] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        checkCond([dSh[@"color"] isEqualToString:@"rgb(236, 238, 244)"] &&
                  [dSh[@"fill"] isEqualToString:@"rgb(236, 238, 244)"] &&
                  [dSh[@"caret"] isEqualToString:@"rgb(236, 238, 244)"] &&
                  [dSh[@"inline"] length] == 0 &&
                  ![dSh[@"boxBg"] isEqualToString:@"rgb(255, 255, 255)"],
                  "shadow-empty-contenteditable-contrast-and-zero-mutation",
                  [NSString stringWithFormat:@"color=%@ fill=%@ caret=%@ boxBg=%@", dSh[@"color"], dSh[@"fill"], dSh[@"caret"], dSh[@"boxBg"]]);

        // Teardown check
        runJS(wv1, CKDarkModeToggleJS(NO), nil);
        pump(0.15);
        id resTd = nil;
        runJS(wv1, @"(function(){\n"
            "const sr = document.getElementById('sh-host').shadowRoot;\n"
            "const ce = sr.getElementById('sh-ce');\n"
            "const cs = getComputedStyle(ce);\n"
            "return JSON.stringify({color:cs.color, fill:cs.webkitTextFillColor, caret:cs.caretColor});\n"
            "})()", &resTd);
        NSDictionary *dTd = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithFormat:@"%@", resTd] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        checkCond([dTd[@"color"] isEqualToString:@"rgb(0, 0, 0)"] && [dTd[@"fill"] isEqualToString:@"rgb(0, 0, 0)"],
                  "shadow-contenteditable-teardown-restores-light",
                  [NSString stringWithFormat:@"color=%@ fill=%@", dTd[@"color"], dTd[@"fill"]]);

        // ---- Test 4: Late-filled 300x250 about:blank LinkedIn right-rail ad iframe vs legitimate iframe ----
        ComposerTestDelegate *del2 = [ComposerTestDelegate new];
        wv1.navigationDelegate = del2;
        WKWebView *wv2 = wv1;
        NSString *html2 = @"<!doctype html><html><body style='background:#fff'>"
            "<aside style='width:320px'>"
            "  <div id='ad-wrap'><iframe id='late-ad' src='about:blank' style='width:300px;height:250px;border:0'></iframe></div>"
            "  <div id='ok-wrap'><iframe id='legit-fr' src='about:blank' style='width:300px;height:250px;border:0'></iframe></div>"
            "</aside>"
            "<script>"
            "setTimeout(() => {"
            "  const ad = document.getElementById('late-ad').contentDocument;"
            "  ad.body.innerHTML = '<div><span>Promoted</span><a href=\"/ad/123\">Buy now</a></div>';"
            "  const ok = document.getElementById('legit-fr').contentDocument;"
            "  ok.body.innerHTML = '<div><h3>LinkedIn Learning</h3><p>Course preview</p></div>';"
            "}, 500);"
            "</script></body></html>";
        [wv2 loadHTMLString:html2 baseURL:[NSURL URLWithString:@"https://www.linkedin.com/feed/"]];
        NSDate *dl2 = [NSDate dateWithTimeIntervalSinceNow:5.0];
        while (!del2.loaded && [dl2 timeIntervalSinceNow] > 0) pump(0.02);
        pump(1.8); // wait past late fill + shield observer/follow-up
        id resFr = nil;
        runJS(wv2, @"JSON.stringify({adDisp:getComputedStyle(document.getElementById('late-ad')).display, legitDisp:getComputedStyle(document.getElementById('legit-fr')).display, adBody:document.getElementById('late-ad').contentDocument?.body?.innerText, hidden:document.hidden, host:location.hostname, rect:document.getElementById('late-ad').getBoundingClientRect().width})", &resFr);
        NSDictionary *dFr = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithFormat:@"%@", resFr] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        checkCond([dFr[@"adDisp"] isEqualToString:@"none"] && ![dFr[@"legitDisp"] isEqualToString:@"none"],
                  "linkedin-late-blank-ad-iframe-hidden-legit-preserved",
                  [NSString stringWithFormat:@"ad=%@ legit=%@ body=%@ hidden=%@ host=%@ w=%@", dFr[@"adDisp"], dFr[@"legitDisp"], dFr[@"adBody"], dFr[@"hidden"], dFr[@"host"], dFr[@"rect"]]);

        return gFailures ? 1 : 0;
    }
}
