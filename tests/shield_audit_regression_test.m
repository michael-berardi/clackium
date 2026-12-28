// Offscreen, local documents only. Compile the actual rule JSON in a private store.
// clang -fobjc-arc -O2 -framework Cocoa -framework WebKit -Idesktop/native \
//   tests/shield_audit_regression_test.m -o "$TMPDIR/shield_audit_test"
#import "clackium_shield.m"

static void pump(double seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static id js(WKWebView *view, NSString *source) {
    __block BOOL done = NO;
    __block id result;
    [view evaluateJavaScript:source completionHandler:^(id value, NSError *error) {
        if (error) fprintf(stderr, "JS: %s\n", error.description.UTF8String);
        result = value;
        done = YES;
    }];
    for (int i = 0; i < 500 && !done; i++) pump(.01);
    return result;
}

static int failures;
static void check(BOOL ok, const char *name) {
    printf("%s [%s]\n", ok ? "PASS" : "FAIL", name);
    if (!ok) failures++;
}

static void step(WKWebView *view, const char *name, NSString *mutation, NSString *predicate) {
    if (mutation && ![js(view, [mutation stringByAppendingString:@";true"]) boolValue]) {
        check(NO, name);
        return;
    }
    // Allow feed (50 ms), overlay (100 ms) and frame (60 ms) batches to settle.
    pump(.25);
    check([js(view, predicate) boolValue], name);
}

static WKWebView *makeView(WKUserScript *script, WKContentRuleList *list, BOOL fallback) {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
    NSString *shim = @"Object.defineProperty(Document.prototype,'hidden',{get:()=>false,configurable:true});";
    if (fallback) shim = [shim stringByAppendingString:@"Object.defineProperty(window,'navigation',{value:undefined});"];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:shim
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    if (list) [cfg.userContentController addContentRuleList:list];
    [cfg.userContentController addUserScript:script];
    return [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 800) configuration:cfg];
}

static void load(WKWebView *view, NSString *html) {
    [view loadHTMLString:[@"<!doctype html><meta charset=utf-8>" stringByAppendingString:html]
                 baseURL:[NSURL URLWithString:@"https://www.linkedin.com/feed/"]];
    for (int i = 0; i < 500 && view.loading; i++) pump(.01);
    pump(.25);
}

// Replay the Windows document-start script (empty exceptions array) in WebKit.
// Each of its adjacent C string literals is also a JSON string.
static WKUserScript *windowsScript(void) {
    NSString *path = [@(__FILE__).stringByDeletingLastPathComponent stringByAppendingPathComponent:
        @"../desktop/native/windows/clackium_shield_win.c"];
    NSString *file = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    NSRange start = [file rangeOfString:@"WCHAR *ck_shield_build_user_script_w("];
    if (!file || start.location == NSNotFound) return nil;
    NSMutableString *script = [NSMutableString string];
    for (NSString *line in [[file substringFromIndex:start.location] componentsSeparatedByString:@"\n"]) {
        NSString *str = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (![str hasPrefix:@"\""]) continue;
        if ([str hasSuffix:@");"]) str = [str substringToIndex:str.length - 2];
        NSString *part = [NSJSONSerialization JSONObjectWithData:[str dataUsingEncoding:NSUTF8StringEncoding]
            options:NSJSONReadingFragmentsAllowed error:NULL];
        if (!part) return nil;
        [script appendString:part];
    }
    return [[WKUserScript alloc] initWithSource:script injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
}

static void feedCases(WKWebView *view) {
    load(view, @"<main><div id=scope><div role=listitem id=paid><div componentkey=actor id=actor>"
        "<span id=label class=update-components-actor__sub-description>Promoted</span></div>Offer<button>Apply</button></div></div>"
        "<div id=job><span id=footer>Promoted</span></div>"
        "<div id=fallback><span data-view-name=feed-promotion-label aria-label=Sponsored></span></div>"
        "<article class=feed-shared-update-v2 id=outer>Organic commentary<article class=feed-shared-update-v2 id=quote>"
        "<div componentkey=actor id=meta><span id=sponsor data-urn='urn:li:sponsored:1'>Ad</span></div></article></article>"
        "<div role=listitem id=organic><div class=update-components-text><span data-view-name=feed-promotion-label>Promoted</span></div>"
        "<div role=menu><span data-urn='urn:li:sponsored:2'>Sponsored</span></div></div>"
        "<div role=listitem id=dormant><span hidden id=inactive><span data-view-name=feed-promotion-label>Promoted</span></span>"
        "<template><span data-view-name=feed-promotion-label>Sponsored</span></template></div>"
        "<style>.inactive{display:none}.concealed{visibility:hidden}</style>"
        "<div role=listitem id=cssPost><button>Like</button><span class=inactive data-view-name=feed-promotion-label>Promoted</span></div>"
        "<div role=listitem id=cssParent><div class=concealed><span data-view-name=feed-promotion-label>Sponsored</span></div></div>"
        "<div role=listitem id=jp><span data-view-name=feed-promotion-label> プロモーション </span></div>"
        "<div role=listitem id=ar><span class=update-components-actor__sub-description>مُروَّج</span></div>"
        "<div role=listitem id=plain><span class=job-card-container__footer-item>مروج</span></div>"
        "<div role=listitem id=prose><span data-view-name=feed-promotion-label>プロモーションの事例</span>"
        "<span class=update-components-actor__sub-description>هذا مُروَّج</span><p>مروج</p><p>プロモーション</p></div>"
        "<div id=host></div><iframe id=child srcdoc='<div class=ad-slot>Content</div>'></iframe></main>"
        "<script>const hidden=e=>getComputedStyle(e).display==='none', marked=e=>e.hasAttribute('data-ck-shield-feed');"
        "const root=host.attachShadow({mode:'open'});root.innerHTML=`<div role=listitem id=card><span data-view-name=feed-promotion-label>Sponsored</span></div>"
        "<div role=listitem>Sponsored</div><div role=listitem contenteditable><span data-view-name=feed-promotion-label>Promoted</span></div>`;"
        "const card=root.getElementById('card');</script>");
    step(view, "semantic-owner-and-scoped-sponsorship", nil,
        @"hidden(paid)&&!marked(actor)&&!hidden(outer)&&hidden(quote)&&!hidden(organic)&&!hidden(job)&&!hidden(fallback)");
    step(view, "inactive-label-and-shadow-controls", nil,
        @"!hidden(dormant)&&hidden(card)&&!hidden(card.nextElementSibling)&&!hidden(card.nextElementSibling.nextElementSibling)");
    step(view, "localized-disclosures-not-prose", nil, @"hidden(jp)&&hidden(ar)&&hidden(plain)&&!hidden(prose)");
    step(view, "css-inactive-disclosures", nil, @"!hidden(cssPost)&&!hidden(cssParent)");
    step(view, "css-reactivate-disclosures", @"cssPost.lastChild.className='';cssParent.firstChild.className=''",
        @"hidden(cssPost)&&hidden(cssParent)");
    step(view, "css-hide-active-disclosures", @"cssPost.lastChild.style.display='none';cssParent.firstChild.className='concealed'",
        @"!hidden(cssPost)&&!hidden(cssParent)");
    step(view, "reclassify-remove-add", @"label.className='headline';sponsor.remove();job.setAttribute('data-occludable-job-id','1');"
        "footer.className='job-card-list__promotion-label';fallback.setAttribute('componentkey','ad');inactive.hidden=false",
        @"!hidden(paid)&&!hidden(quote)&&hidden(job)&&hidden(fallback)&&hidden(dormant)");
    step(view, "restore-label-and-mutate-metadata", @"label.className='update-components-actor__sub-description';"
        "meta.setAttribute('data-urn','urn:li:sponsored:3');job.removeAttribute('data-occludable-job-id');"
        "fallback.firstChild.removeAttribute('aria-label');inactive.inert=true;host.setAttribute('role','dialog')",
        @"hidden(paid)&&hidden(quote)&&!hidden(outer)&&!hidden(job)&&!hidden(fallback)&&!hidden(dormant)&&!hidden(card)");
    step(view, "protected-ancestor-and-release", @"scope.setAttribute('role','menu');meta.removeAttribute('data-urn');"
        "host.removeAttribute('role');fallback.firstChild.setAttribute('aria-label','Sponsored');inactive.inert=false",
        @"!marked(paid)&&!marked(quote)&&hidden(card)&&hidden(fallback)&&hidden(dormant)");
    step(view, "protected-editor-and-modal", @"scope.removeAttribute('role');fallback.contentEditable='true';dormant.setAttribute('aria-modal','true')",
        @"hidden(paid)&&!hidden(fallback)&&!hidden(dormant)");
    step(view, "direct-text-and-role-change", @"label.firstChild.data='Posted';fallback.removeAttribute('contenteditable');"
        "dormant.removeAttribute('aria-modal');dormant.setAttribute('role','dialog')", @"!hidden(paid)&&hidden(fallback)&&!hidden(dormant)");
    step(view, "new-boundary-and-detach", @"label.textContent='Sponsored';dormant.setAttribute('role','listitem');host.remove()",
        @"hidden(paid)&&hidden(dormant)");
    step(view, "reattach-and-reclassify", @"card.firstChild.textContent='Organic';document.body.append(root.host);fallback.removeAttribute('componentkey')",
        @"!hidden(card)&&!hidden(fallback)");
    step(view, "shadow-reuse", @"card.firstChild.textContent='Sponsored'", @"hidden(card)");
    step(view, "excluded-route", @"history.pushState({},'', '/notifications/')", @"!hidden(paid)&&!hidden(card)&&!hidden(dormant)");
    step(view, "feed-route", @"history.replaceState({},'', '/feed/')", @"hidden(paid)&&hidden(card)&&hidden(dormant)");
}

static void frameCases(WKWebView *view) {
    load(view, @"<style>iframe{width:300px;height:250px}</style>"
        "<iframe id=learn srcdoc='<article>Promoted to manager? <a href=/learning/>Take a course</a></article>'></iframe>"
        "<iframe id=news srcdoc='<h2>Promoted to Senior Engineer</h2><button>Congratulate</button>'></iframe>"
        "<iframe id=company srcdoc='<div>Sponsored</div><a href=/company/>Apply</a>'></iframe>"
        "<div id=wrap class=ad-wrapper style='display:flex!important'><iframe id=paid style='display:block!important' "
        "srcdoc='<div>Promoted</div><a href=/ad/1>Buy</a>'></iframe></div>"
        "<iframe id=late src=about:blank></iframe><iframe id=steady srcdoc='<p>Puzzle</p>'></iframe>"
        "<script>const hidden=e=>getComputedStyle(e).display==='none',ad='<div>Promoted</div><a href=/ad/2>Offer</a>';"
        "late.contentDocument.body.innerHTML='Loading…';</script>");
    step(view, "rail-prose-and-paid-control", nil, @"!hidden(learn)&&!hidden(news)&&!hidden(company)&&hidden(paid)&&hidden(wrap)");
    step(view, "rail-skeleton-and-author-restore", @"paid.srcdoc='<p>Puzzle</p>';late.contentDocument.body.innerHTML=ad;steady.contentDocument.body.innerHTML=ad",
        @"hidden(late)&&!hidden(steady)&&paid.style.display==='block'&&paid.style.getPropertyPriority('display')==='important'&&"
        "wrap.style.display==='flex'&&wrap.style.getPropertyPriority('display')==='important'");
    step(view, "rail-terminal-until-navigation", @"document.dispatchEvent(new Event('visibilitychange'));late.srcdoc='Puzzle';paid.srcdoc=ad",
        @"!hidden(steady)&&hidden(paid)&&!hidden(late)");
    step(view, "rail-release-wrapper-for-sibling", @"wrap.insertAdjacentHTML('beforeend','<button id=showItem>View</button>')",
        @"hidden(paid)&&!hidden(wrap)&&!!showItem.getClientRects().length");
    step(view, "rail-reuse-without-navigation", @"paid.contentDocument.body.innerHTML='<article>Learning</article>'",
        @"!hidden(paid)&&paid.style.display==='block'&&paid.style.getPropertyPriority('display')==='important'");
    step(view, "rail-recollapse-after-navigation", @"showItem.remove();paid.srcdoc=ad+'!'", @"hidden(paid)&&hidden(wrap)");
    step(view, "rail-reuse-restores-wrapper", @"paid.contentDocument.body.innerHTML='<article>Learning</article>'",
        @"!hidden(paid)&&wrap.style.display==='flex'&&wrap.style.getPropertyPriority('display')==='important'");
    step(view, "rail-hide-before-author-edit", @"paid.srcdoc=ad", @"hidden(paid)&&hidden(wrap)");
    step(view, "rail-preserve-author-edit", @"paid.style.display='inline-flex';paid.srcdoc='Other content'", @"paid.style.display==='inline-flex'&&!hidden(wrap)");
}

static void overlayCases(WKWebView *view) {
    load(view, @"<style>body{height:3000px;overflow:hidden}dialog,[role=dialog],aside{position:fixed;width:480px;height:250px}</style>"
        "<div class=ad-wrapper><div id=cookie-preferences role=dialog><button>Choose</button></div></div>"
        "<div class=ad-container><article id=classified><a href=#>Used bikes</a><button>Contact seller</button></article></div>"
        "<div class=ad-wrapper id=empty></div><div class=ad-slot id=slot>Advertisement</div>"
        "<div class=ad-wrapper id=group><div id=unit class=ad-unit></div></div><div class=ad-wrapper id=recycled></div>"
        "<div role=dialog id=choices>We use cookies. Allow cookies and disable your ad blocker.<button>Accept all</button><button>Reject all</button></div>"
        "<aside class=fc-ab-root id=container><dialog id=native>Please disable your ad blocker<button>Reload</button></dialog></aside>"
        "<div id=host></div><script>const visible=e=>!!e.getClientRects().length,locked=()=>getComputedStyle(document.body).overflowY==='hidden';"
        "native.showModal();</script>");
    step(view, "guarded-wrappers-and-consent", nil, @"visible(document.getElementById('cookie-preferences'))&&visible(classified)&&visible(choices)&&!visible(slot)&&!visible(empty)");
    step(view, "top-layer-and-container-safe", nil, @"native.matches(':modal')&&visible(native)&&visible(container)&&locked()");
    step(view, "nested-slots-marked", nil, @"[group,unit,recycled].every(el=>el.hasAttribute('data-ck-shield-slot'))");
    step(view, "recycled-slot-and-ancestors", @"recycled.className='content';unit.innerHTML='<button>View</button>'",
        @"[group,unit,recycled].every(el=>!el.hasAttribute('data-ck-shield-slot'))&&visible(unit.firstChild)");
    step(view, "wall-unlock-and-late-controls", @"native.close();container.remove();choices.remove();document.getElementById('cookie-preferences').parentElement.remove();"
        "empty.className='content';empty.innerHTML='<article>New listing</article>';document.body.insertAdjacentHTML('beforeend',`<aside id=wall class=fc-ab-root>Please disable your ad blocker</aside>"
        "<div role=dialog style='opacity:0'>Stale</div><div role=dialog style='pointer-events:none'>Stale</div><div role=dialog inert>Stale</div>`)",
        @"visible(empty)&&!empty.hasAttribute('data-ck-shield-slot')&&!visible(wall)&&!locked()");
    step(view, "open-shadow-modal-relocks", @"const sr=host.attachShadow({mode:'open'});sr.innerHTML='<div role=dialog aria-modal=true>Message</div>'",
        @"locked()&&!visible(wall)");
    step(view, "shadow-modal-visibility", @"sr.firstChild.style.opacity='0'", @"!locked()");
    step(view, "shadow-modal-active", @"sr.firstChild.style.opacity='1'", @"locked()");
    step(view, "removed-shadow-releases-lock", @"host.remove()", @"!locked()");
    step(view, "restore-original-lock", @"wall.remove()", @"locked()");
}

static void run(NSURL *dir) {
    NSString *json = CKShieldRulesJSON(@[]);
    NSArray *rules = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    NSMutableArray *selectors = [NSMutableArray array];
    for (NSDictionary *rule in rules) if (rule[@"action"][@"selector"]) [selectors addObject:rule[@"action"][@"selector"]];
    WKContentRuleListStore *store = [WKContentRuleListStore storeWithURL:dir];
    __block BOOL done = NO;
    __block WKContentRuleList *list;
    [store compileContentRuleListForIdentifier:@"audit" encodedContentRuleList:json completionHandler:^(WKContentRuleList *result, NSError *error) {
        if (error) fprintf(stderr, "%s\n", error.description.UTF8String);
        list = result;
        done = YES;
    }];
    for (int i = 0; !done && i < 2000; i++) pump(.01);
    check(list && selectors.count, "native-rule-compilation");
    if (!list) return;
    WKWebView *view = makeView(CKShieldUserScript(), list, NO);
    puts("macOS");
    feedCases(view);
    NSString *groups = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:selectors options:0 error:NULL] encoding:NSUTF8StringEncoding];
    id invalid = js(view, [groups stringByAppendingString:@".filter(s=>{try{document.querySelector(s);return false}catch{return true}}).length"]);
    printf("%lu rules, %lu CSS groups, invalid: %s\n", rules.count, selectors.count, [invalid description].UTF8String);
    check([invalid isEqual:@0], "zero-invalid-css-groups");
    frameCases(view);
    overlayCases(view);
    [view stopLoading];
    puts("Windows script / fallback navigation");
    WKUserScript *script = windowsScript();
    check(script != nil, "windows-script-source");
    if (!script) return;
    view = makeView(script, nil, YES);
    feedCases(view);
    step(view, "top-page-only", nil, @"!child.contentWindow.__ckShieldInstalled&&!hidden(child.contentDocument.querySelector('.ad-slot'))");
    step(view, "disable-clears-shadow-marks", @"window.__ckShieldDisable()", @"!hidden(paid)&&!hidden(card)");
    [view stopLoading];
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *dir = [fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        if (![fm createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:nil error:NULL]) return 1;
        @try { run(dir); } @finally { [fm removeItemAtURL:dir error:NULL]; }
        return failures ? 1 : 0;
    }
}
