// Offscreen Smart Dark Mode regressions. Build with:
// clang -fobjc-arc -O2 -framework Cocoa -framework WebKit tests/darkmode_audit_regression_test.m \
//   desktop/native/clackium_darkmode.m -o "$TMPDIR/ck_dm_audit"
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

extern WKUserScript *CKDarkModeUserScriptWithConfig(BOOL, NSSet *, NSSet *);
extern NSString *CKDarkModeToggleJS(BOOL);

static void spin(double seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
}

static id js(WKWebView *view, NSString *source) {
    __block BOOL done = NO;
    __block id value;
    [view evaluateJavaScript:source completionHandler:^(id result, NSError *error) {
        if (error) fprintf(stderr, "JS error: %s\n", error.description.UTF8String);
        value = result;
        done = YES;
    }];
    for (int i = 0; !done && i < 400; i++) spin(.01);
    return value;
}

static int failures;
static void check(WKWebView *view, const char *name, NSString *condition) {
    BOOL ok = [js(view, condition) boolValue];
    if (!ok) failures++;
    printf("%s [%s]\n", ok ? "PASS" : "FAIL", name);
}

static void load(WKWebView *view, NSString *html) {
    [view loadHTMLString:html baseURL:[NSURL URLWithString:@"https://fixture.example/"]];
    for (int i = 0; view.loading && i < 500; i++) spin(.01);
    spin(.45);
}

// Replay the Windows document-start script in WebKit. Its C string literals
// are JSON strings; supply the same enabled flag and exception as on macOS.
static WKUserScript *windowsScript(void) {
    NSString *path = [@(__FILE__).stringByDeletingLastPathComponent stringByAppendingPathComponent:
        @"../desktop/native/windows/clackium_darkmode_win.c"];
    NSString *file = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    NSMutableString *script = [NSMutableString string];
    for (NSString *line in [file componentsSeparatedByString:@"\n"]) {
        NSString *str = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([str hasPrefix:@"WCHAR *ck_darkmode_toggle_script_w"]) break;
        if (![str hasPrefix:@"\""]) continue;
        if ([str hasSuffix:@");"]) str = [str substringToIndex:str.length - 2];
        if ([str hasSuffix:@","]) str = [str substringToIndex:str.length - 1];
        NSString *part = [NSJSONSerialization JSONObjectWithData:[str dataUsingEncoding:NSUTF8StringEncoding]
            options:NSJSONReadingFragmentsAllowed error:NULL];
        if (!part) return nil;
        [script appendString:part];
    }
    [script replaceOccurrencesOfString:@"enabled=%s;var D=[]" withString:@"enabled=true;var D=['example.test']"
                              options:0 range:NSMakeRange(0, script.length)];
    return [[WKUserScript alloc] initWithSource:script injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
}

static void editorAndHostCases(WKWebView *view, BOOL windows) {
    load(view, @"<!doctype html><style>body{background:white;color:#111}</style>"
         "<div class=ProseMirror contenteditable=true id=pm><p style='color:#111'>Text</p>"
         "<span style='background-color:white'>Highlight</span><span contenteditable=false>@Reader</span>"
         "<span id=pair style='background:#123;color:#def'>Paired</span></div>"
         "<div contenteditable=true style='background:white' id=box>Text</div><div id=host></div>"
         "<script>const sr=host.attachShadow({mode:'open'});sr.innerHTML=`<div contenteditable=true style='color:#111'>Text</div>`;"
         "const ce=sr.firstElementChild,editors=[pm,box,ce],markup=()=>editors.map(e=>e.outerHTML).join(''),before=markup();"
         "let mutations=0;const mo=new MutationObserver(ms=>mutations+=ms.length);"
         "editors.forEach(e=>mo.observe(e,{attributes:true,childList:true,subtree:true}));"
         "const green=c=>+c.match(/[0-9]+/g)[1],readable=e=>{const s=getComputedStyle(e);"
         "if(green(s.color)<145||green(s.webkitTextFillColor)<145)return false;"
         "for(;e;e=e.parentElement||e.getRootNode().host){const bg=getComputedStyle(e).backgroundColor;"
         "if(bg!=='rgba(0, 0, 0, 0)')return green(bg)<90}return false};</script>");
    check(view, "editor-single-paint-runs-and-mention", @"[...pm.children].every(readable)");
    check(view, "editor-author-pair-preserved", @"getComputedStyle(pair).color==='rgb(221, 238, 255)'&&getComputedStyle(pair).backgroundColor==='rgb(17, 34, 51)'");
    check(view, "editor-background-only-host", @"readable(box)");
    check(view, "shadow-editor-color-only-host", @"readable(ce)");
    js(view, windows ? @"window.__ckDarkModeSet(false)" : CKDarkModeToggleJS(NO));
    check(view, "editor-paint-clean-teardown", @"!mutations&&markup()===before&&getComputedStyle(box).backgroundColor==='rgb(255, 255, 255)'&&getComputedStyle(ce).webkitTextFillColor==='rgb(17, 17, 17)'");

    if (!windows) {
        [view loadHTMLString:@"<!doctype html><script>const hint=document.documentElement.hasAttribute('data-clackium-native-dark')</script>"
                     baseURL:[NSURL URLWithString:@"https://www.native.example../"]];
        for (int i = 0; view.loading && i < 500; i++) spin(.01);
        check(view, "trailing-dots-native-hint-at-document-start", @"hint");
    }
    [view loadHTMLString:@"<!doctype html><script>const early=window.__clackiumDark?.state,first=reports[0],pre=document.documentElement.hasAttribute('data-ck-dark')</script><body style='background:white'>Light"
                 baseURL:[NSURL URLWithString:@"https://www.example.test./feed/"]];
    for (int i = 0; view.loading && i < 500; i++) spin(.01);
    check(view, "trailing-dot-exception-at-document-start", windows ?
          @"!!window.__ckDarkModeSet&&!pre&&!document.documentElement.hasAttribute('data-ck-dark')" :
          @"early==='off'&&first?.host==='example.test'&&first.state==='off'&&!window.__clackiumDark.enabled");
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
        // Offscreen WebKit suspends animation frames and reports a hidden document.
        WKUserScript *shim = [[WKUserScript alloc] initWithSource:
            @"window.reports=[];Object.defineProperty(window,'webkit',{value:{messageHandlers:{clackiumDarkMode:{postMessage:r=>reports.push(r)}}}});"
            @"Object.defineProperty(document,'hidden',{get:()=>false});"
             "window.requestAnimationFrame=f=>setTimeout(()=>f(performance.now()),16);window.cancelAnimationFrame=clearTimeout;"
             injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
        [cfg.userContentController addUserScript:shim];
        [cfg.userContentController addUserScript:CKDarkModeUserScriptWithConfig(YES, [NSSet setWithObject:@"example.test"], [NSSet setWithObject:@"native.example"])];
        NSRect rect = NSMakeRect(0, 0, 960, 640);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered defer:YES];
        WKWebView *view = [[WKWebView alloc] initWithFrame:rect configuration:cfg];
        window.contentView = view; // Never order the window onscreen.
        load(view, @"<!doctype html><style>body{background:white;color:#111;margin:0;height:3400px}"
             "nav{position:sticky;top:0;z-index:5;background:white;height:50px}nav a{color:#111;position:relative}"
             "canvas{position:absolute;top:640px;left:0;width:360px;height:180px;background:#eef}"
             "#caption{position:absolute;top:720px;color:#111}#hiddenLabel{position:absolute;top:980px;color:#111}"
             "#brand{transition:fill .24s}#price{color:#111;-webkit-text-fill-color:#111}#field::placeholder{color:#333;-webkit-text-fill-color:#222}"
             "#chip{background:#eef3f8;color:#222}#opt,#menu,#panel{background:white}"
             "[aria-selected=true]#opt{background:#cde4ff}[aria-expanded=true]+#menu{background:#dee}"
             "[aria-expanded=true]~#panel{background:#dfe}#below{position:absolute;top:2400px;color:white}#below[data-ready]{color:#3b4045}"
             "#load b{background:white;color:#111;-webkit-text-fill-color:#111}#load.busy b{background:#eee;color:#222}"
             "</style><nav><a id=link href='#'>Navigation link</a><img alt=''></nav>"
             "<b id=price>42</b><input id=field placeholder=Search><div id=host></div>"
             "<span id=effect style='background-clip:text;-webkit-text-fill-color:transparent'>Gradient</span>"
             "<div class=ProseMirror id=edit contenteditable=true><p>Hello <span id=chip contenteditable=false>@Reader</span></p></div>"
             "<svg width=60 height=25><path id=brand fill='#061b31' d='M1 1h50v20H1z'/></svg>"
             "<svg width=60 height=25><path id=mixed fill='#061b31' d='M1 1h50v20H1z'/><circle r=8 fill='red'/></svg>"
             "<div role=option id=opt aria-selected=false>Option</div><button id=toggle aria-expanded=false aria-controls=panel>Open</button>"
             "<div id=menu role=menu>Menu</div><div id=panel>Panel</div>"
             "<canvas></canvas><span id=caption>Photo caption</span><div style='opacity:0'><canvas style='top:940px'></canvas></div>"
             "<span id=hiddenLabel>Transparent layer</span><div id=below>Newly visible</div><div id=load></div>"
             "<script>const dm=window.__clackiumDark,cs=e=>getComputedStyle(e),bg=e=>cs(e).backgroundColor,fill=e=>cs(e).webkitTextFillColor;"
             "const rgb=c=>c.match(/[0-9]+/g).map(Number),light=c=>rgb(c)[1]>145,dark=c=>rgb(c)[1]<90;"
             "const ph=e=>getComputedStyle(e,'::placeholder').webkitTextFillColor,original=edit.innerHTML;"
             "const mutations=[];new MutationObserver(ms=>mutations.push(...ms)).observe(edit,{attributes:true,childList:true,subtree:true});</script>");
        js(view, @"const sr=host.attachShadow({mode:'open'});sr.innerHTML=`<style>input::placeholder{-webkit-text-fill-color:#222}</style>"
                 "<input placeholder=Test><span style='-webkit-text-fill-color:#111'>Text</span>`;void 0");
        spin(.25);
        check(view, "document-and-shadow-fill", @"dm.state==='themed'&&light(fill(price))&&light(ph(field))&&light(ph(sr.querySelector('input')))&&light(fill(sr.querySelector('span')))&&fill(effect)==='rgba(0, 0, 0, 0)'");
        check(view, "editor-atom-no-mutations", @"light(fill(chip))&&dark(bg(chip))&&edit.innerHTML===original&&!mutations.length");
        check(view, "single-paint-hue", @"light(cs(brand).fill)&&rgb(cs(brand).fill)[2]>rgb(cs(brand).fill)[0]&&cs(mixed).fill==='rgb(6, 27, 49)'");
        js(view, @"const before=[opt,menu,panel].map(bg);opt.ariaSelected='true';toggle.ariaExpanded='true';void 0");
        spin(.25);
        check(view, "selection-expanded-sibling-controls", @"[opt,menu,panel].every((e,i)=>dark(bg(e))&&bg(e)!==before[i])");
        js(view, @"opt.ariaSelected='false';toggle.ariaExpanded='false';scrollTo(0,640);document.querySelector('nav').className='moved';caption.className=hiddenLabel.className='moved';void 0");
        spin(.25);
        check(view, "selection-collapsed", @"[opt,menu,panel].every((e,i)=>bg(e)===before[i])");
        check(view, "sticky-opaque-vs-transparent-over-media", @"scrollY===640&&light(fill(link))&&dark(fill(caption))&&light(fill(hiddenLabel))");
        // Simulate offscreen content becoming renderable without an observed class/style change.
        js(view, @"below.dataset.ready=1;scrollTo(0,2200);void 0");
        spin(.35);
        check(view, "viewport-entry", @"below.getBoundingClientRect().top===200&&light(fill(below))");
        js(view, CKDarkModeToggleJS(NO));
        spin(.15);
        check(view, "off-restores-author-paint", @"dm.state==='off'&&fill(price)==='rgb(17, 17, 17)'&&!price.hasAttribute('style')&&ph(field)==='rgb(34, 34, 34)'&&dark(fill(sr.querySelector('span')))&&cs(brand).fill==='rgb(6, 27, 49)'&&bg(chip)==='rgb(238, 243, 248)'&&!mutations.length");
        js(view, CKDarkModeToggleJS(YES));
        spin(.35);
        check(view, "on-reapplies", @"dm.state==='themed'&&light(fill(price))&&light(ph(field))&&light(fill(chip))&&light(fill(sr.querySelector('span')))&&light(cs(brand).fill)");
        js(view, @"scrollTo(0,0);const batch=document.getElementById('load');batch.innerHTML='<b>row </b>'.repeat(640);void 0");
        spin(.65);
        js(view, @"const rows=[...batch.children];let flashes=0,frames=0;function sample(){"
                 "if(rows.some(e=>!dark(bg(e))||!light(fill(e))))flashes++;if(++frames<12)requestAnimationFrame(sample)}"
                 "batch.classList.add('busy');requestAnimationFrame(sample);void 0");
        for (int i = 0; i < 30 && ![js(view, @"frames===12") boolValue]; i++) spin(.08);
        check(view, "atomic-heavy-refresh", @"frames===12&&!flashes&&bg(rows[0])!==before[0]");
        load(view, @"<!doctype html><style>body{margin:0;background:white}section{background:white}main{background:#08090a;color:#ddd;min-height:2200px}</style>"
             "<section><main>Dark content</main></section>");
        check(view, "nearest-opaque-shell", @"window.__clackiumDark.state==='native-dark'");
        js(view, @"scrollTo(0,640);document.querySelector('main').className='loaded';window.__clackiumDark.setEnabled(false);window.__clackiumDark.setEnabled(true)");
        spin(.4);
        check(view, "stable-native-after-toggle-scroll", @"window.__clackiumDark.state==='native-dark'&&!document.getElementById('__clackium-dm-base')");
        puts("macOS editor and host cases");
        editorAndHostCases(view, NO);
        puts("Windows script replay");
        [cfg.userContentController removeAllUserScripts];
        [cfg.userContentController addUserScript:shim];
        WKUserScript *win = windowsScript();
        if (!win) return 1;
        [cfg.userContentController addUserScript:win];
        editorAndHostCases(view, YES);
        [view stopLoading];
        window.contentView = nil;
        return failures ? 1 : 0;
    }
}
