// Offscreen, local documents only. Loads pages with the shield script and checks what is visible.
// clang -fobjc-arc -O2 -framework Cocoa -framework WebKit -framework Security -Idesktop/native \
//   tests/adclean_test.m -o "$TMPDIR/adclean_test" && "$TMPDIR/adclean_test"
#import "clackium_shield.m"
#import <Security/Security.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static int failures, total;
static void pump(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static void check(BOOL ok, const char *name) { total++; printf("%s [%s]\n", ok ? "PASS" : "FAIL", name); if (!ok) failures++; }

static id js(WKWebView *w, NSString *src) {
    __block BOOL done = NO; __block id out = nil;
    [w evaluateJavaScript:src completionHandler:^(id v, NSError *e) {
        if (e) fprintf(stderr, "JS: %s\n", e.description.UTF8String);
        out = v; done = YES;
    }];
    for (int i = 0; i < 500 && !done; i++) pump(.01);
    return out;
}
static BOOL is(WKWebView *w, NSString *src) { return [js(w, src) isEqual:@YES]; }

static WKWebView *view(WKContentRuleList *list, NSString *early) {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    if (early) [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:early injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    if (list) [cfg.userContentController addContentRuleList:list];
    [cfg.userContentController addUserScript:CKShieldUserScript()];
    return [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 900) configuration:cfg];
}
static void load(WKWebView *w, NSString *body) {
    [w loadHTMLString:[@"<!doctype html><meta charset=utf-8><script>var vis=id=>{var e=document.getElementById(id);return !!e&&e.getClientRects().length>0}</script>" stringByAppendingString:body]
              baseURL:[NSURL URLWithString:@"https://news.example/story"]];
    for (int i = 0; i < 500 && w.loading; i++) pump(.01);
    pump(2.2);
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        SecKeychainSetUserInteractionAllowed(false); // a test build must never raise a Keychain dialog
        __block WKContentRuleList *list = nil; __block BOOL done = NO;
        NSString *json = CKShieldRulesJSON(@[]);
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        WKContentRuleListStore *store = [WKContentRuleListStore storeWithURL:[NSURL fileURLWithPath:dir]];
        [store compileContentRuleListForIdentifier:@"t" encodedContentRuleList:json completionHandler:^(WKContentRuleList *l, NSError *e) {
            if (e) fprintf(stderr, "%s\n", e.description.UTF8String);
            list = l; done = YES;
        }];
        for (int i = 0; i < 3000 && !done; i++) pump(.01);
        check(list != nil, "rules-compile");
        NSArray *seen = CKShieldAdHosts();
        check(seen.count == [NSSet setWithArray:seen].count, "no-duplicate-ad-hosts");

        WKWebView *w = view(list, nil);
        load(w, @"<main>"
            "<p id=lead>Lead paragraph of the story.</p>"
            // Empty slot, its label and two wrappers with reserved height.
            "<div id=outer style='min-height:250px'><div id=mid><span id=lab>Advertisement</span><div id=slot class=ad-slot style='height:250px'></div></div></div>"
            // Reserved box with a meaningless class; only a data attribute says what it is.
            "<div id=anon class=x91ab style='height:250px'><div data-unit='leaderboard_top'></div></div>"
            "<div id=insWrap><ins class=zz style='display:block;height:300px'></ins></div>"
            "<div id=tab class=trc_related_container><a href='https://other.example/a'>One weird trick</a><a href='https://other.example/b'>Another</a></div>"
            "<section id=chum><h3>Around the web</h3><a href='https://a.example/1'>Paid one</a><a href='https://b.example/2'>Paid two</a></section>"
            "<ul><li id=s1><a href='/one'>Real story one</a></li><li id=s2><span>Sponsored</span><a href='https://shop.example/x'>Buy this</a></li><li id=s3><a href='/three'>Real story three</a></li></ul>"
            "</main>"
            "<div id=bar style='position:fixed;bottom:0;left:0;width:100%;height:90px;background:#fff'><div class=adhesion-unit></div><button>Close</button></div>");
        check(is(w, @"vis('lead')"), "article-text-kept");
        check(is(w, @"!vis('slot')&&!vis('lab')&&!vis('mid')&&!vis('outer')"), "slot-label-and-wrappers-collapse");
        check(is(w, @"!vis('anon')"), "anonymous-reserved-box-collapses");
        check(is(w, @"!vis('insWrap')"), "empty-ins-collapses");
        check(is(w, @"!vis('tab')&&!vis('chum')"), "recommendation-widgets-removed");
        check(is(w, @"vis('s1')&&!vis('s2')&&vis('s3')"), "sponsored-card-removed-neighbours-kept");
        check(is(w, @"!vis('bar')"), "sticky-bar-removed");

        load(w, @"<header id=hd class=header-shadow><nav id=nv class='ad-nav'><a href='/'>Home</a></nav></header>"
            "<main><article id=art class='has-ads loaded'><h1 id=h>Advertising spend rises</h1>"
            "<p id=p1>Advertisement</p><p id=p2>The company said its <b id=b>sponsored</b> posts did well.</p>"
            "<figure id=fig class=lead-image><img id=im width=400 height=200 src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='400' height='200'/%3E\"></figure>"
            "<iframe id=embed width=560 height=315 srcdoc='<p>Embedded chart</p>' src='https://charts.example/1'></iframe></article>"
            "<div id=hero style=\"height:300px;background-image:url(data:image/gif;base64,R0lGODlhAQABAAAAACw=)\"></div>"
            "<form id=f class=ad-search><input id=q></form>"
            "<div id=admin class=ad-manager-panel><h2>Campaigns</h2><p>Three active</p></div>"
            "<div id=lazy style='height:400px' class=story-list></div>"
            "<div id=menu class=addon-menu style='height:80px'><ul style='display:none'><li>Hidden item</li></ul></div>"
            "<p id=code><code>Advertisement</code></p>"
            "</main><footer id=ft><a id=adv href='/advertise'>Advertise with us</a></footer>");
        check(is(w, @"vis('hd')&&vis('nv')&&vis('art')&&vis('h')"), "header-nav-article-kept");
        check(is(w, @"!vis('p1')&&vis('p2')&&vis('b')"), "label-goes-prose-stays");
        check(is(w, @"vis('fig')&&vis('im')&&vis('embed')&&vis('hero')"), "images-embeds-heroes-kept");
        check(is(w, @"vis('f')&&vis('q')&&vis('admin')"), "forms-and-ad-tools-kept");
        check(is(w, @"vis('lazy')&&vis('menu')&&vis('code')&&vis('adv')"), "lazy-menu-code-footer-kept");

        load(w, @"<main id=m><p>Story.</p><div id=late class=ad-slot style='height:250px'></div></main>");
        check(is(w, @"!vis('late')"), "slot-hidden-before-content");
        js(w, @"late.innerHTML='<h2>Members lounge</h2><p>Real content placed in this box later.</p>';true"); pump(.8);
        check(is(w, @"vis('late')"), "content-arriving-later-is-shown");
        js(w, @"m.insertAdjacentHTML('beforeend','<div id=dyn style=\"min-height:280px\"><div class=\"advert\"></div><small>Advertisement</small></div>');true"); pump(1);
        check(is(w, @"!vis('dyn')"), "injected-ad-collapses");
        js(w, @"var h=document.createElement('div');h.id='host';m.append(h);var r=h.attachShadow({mode:'open'});r.innerHTML='<p id=t>Text</p><div id=sa class=ad-unit style=\"height:200px\"></div>';true"); pump(1);
        check(is(w, @"h.shadowRoot.getElementById('t').getClientRects().length>0&&h.shadowRoot.getElementById('sa').getClientRects().length===0"), "shadow-root-cleaned");

        // Sites call ad and analytics APIs without checking; a missing method must not throw.
        check(is(w, @"(()=>{try{COMSCORE?.purge();COMSCORE.beacon({});googletag.pubads().someFutureCall(1).other();googletag.defineSlot('/a',[1,1],'x').addService(googletag.pubads()).setNewThing();pbjs.aliasBidder('a','b');apstag.debug('x');return true}catch(e){return false}})()"), "stubs-answer-unknown-methods");
        check(is(w, @"googletag.apiReady===undefined&&googletag.pubadsReady===undefined&&typeof googletag.pubads().then==='undefined'"), "stubs-do-not-claim-readiness");
        check(is(w, @"canRunAds===true&&typeof googletag.cmd.push==='function'"), "adblock-probes-answered");

        // Off means off.
        WKWebView *offView = view(nil, @"window.__clackiumShieldDisabled=true;");
        load(offView, @"<div id=slot class=ad-slot style='height:250px'></div><p id=lab>Advertisement</p>");
        check(is(offView, @"vis('slot')&&vis('lab')&&typeof googletag==='undefined'"), "disabled-site-untouched");

        // Cost of a full pass over a large page that has almost no ads.
        WKWebView *big = view(list, @"window.__cost=0;var st=window.setTimeout;window.setTimeout=function(f,ms){return st(function(){var a=performance.now();f();window.__cost=Math.max(window.__cost,performance.now()-a)},ms)};");
        load(big, @"<main id=m></main><script>var s='';for(var i=0;i<2500;i++)s+='<div class=\"card loaded shadow\"><a href=\"/s'+i+'\">Story number '+i+'</a></div>';m.innerHTML=s</script>");
        double cost = [js(big, @"window.__cost") doubleValue];
        printf("longest pass over 5,000 elements: %.1f ms\n", cost);
        check(cost > 0 && cost < 80, "large-page-cost");
        check([js(big, @"document.querySelectorAll('[data-ck-ad]').length") isEqual:@0], "large-page-nothing-removed");
        [NSFileManager.defaultManager removeItemAtPath:dir error:NULL];
        // A blocked ad script whose own error handler wipes the page, next to a site's ordinary fallback.
        NSString *pad = [@"" stringByPaddingToLength:900 withString:@"/*x*/" startingAtIndex:0];
        WKWebView *wipe = view(list, nil);
        load(wipe, [NSString stringWithFormat:@"<p id=lead>Story</p><script async src='https://html-load.com/a.js' onerror=\"document.body.remove();%@\"></script>"
            "<script async src='https://cdn.taboola.com/b.js' onerror='window.fellBack=1'></script>", pad]);
        check(is(wipe, @"!!document.body&&vis('lead')"), "page-wiping-error-handler-disarmed");
        check(is(wipe, @"window.fellBack===1"), "ordinary-error-fallback-still-runs");

        // An ad-block wall inside a wrapper that takes no space, and a sign-in dialog built the same way.
        WKWebView *walls = view(list, @"Object.defineProperty(document,'hidden',{get:()=>false})"); // no window here
        load(walls, @"<p id=lead>Story</p><div><div id=wall class=hq style='position:fixed;inset:0;background:#fff'><h3>Disable Your Adblocker</h3><p>To access our site, allow ads.</p><button>Allow ads</button></div></div>"
            "<div><div id=login style='position:fixed;inset:0;top:50%'><h3>Welcome back</h3><p>Sign in to continue.</p><button>Continue</button></div></div>");
        check(is(walls, @"!vis('wall')&&vis('lead')"), "nested-adblock-wall-removed");
        check(is(walls, @"vis('login')"), "nested-sign-in-dialog-kept");

        // The same request as a modal dialog, and as an overlay that also offers a login link.
        WKWebView *modal = view(list, @"Object.defineProperty(document,'hidden',{get:()=>false})");
        load(modal, @"<p id=lead>Story</p><dialog id=ask><p>Please disable <span>the</span><span hidden>your</span> ad blocker in your browser to continue reading.</p><button>Allow ads on Example</button></dialog>"
            "<div id=donor style='position:fixed;inset:0'><p>Please consider disabling your ad blocker.</p><button>Allow ads</button><a href='/login'>Log in here</a></div>"
            "<script>document.getElementById('ask').showModal()</script>");
        check(is(modal, @"!document.getElementById('ask').open&&!vis('ask')"), "modal-adblock-wall-closed");
        check(is(modal, @"!vis('donor')"), "adblock-wall-with-login-link-removed");
        WKWebView *fade = view(list, @"Object.defineProperty(document,'hidden',{get:()=>false})");
        load(fade, @"<style id=st>#soft{opacity:0}</style><p id=lead>Story</p>");
        js(fade, @"document.body.insertAdjacentHTML('beforeend','<div id=soft style=\"position:fixed;inset:0\"><p>Please support us by disabling your ad blocker on our site.</p><button> I\u2019ll disable my ad blocker </button></div>');setTimeout(()=>document.getElementById('st').sheet.deleteRule(0),1200);1");
        pump(5);
        check(is(fade, @"!vis('soft')"), "fading-adblock-wall-removed");
        WKWebView *keep = view(list, @"Object.defineProperty(document,'hidden',{get:()=>false})");
        load(keep, @"<dialog id=ask><p>Having trouble? Try disabling your ad blocker.</p><form><input type=email><button>Sign in</button></form></dialog><script>document.getElementById('ask').showModal()</script>");
        check(is(keep, @"document.getElementById('ask').open&&vis('ask')"), "sign-in-dialog-that-mentions-ad-blockers-kept");

        // Hundreds of changes at once: a wrapper that was empty and now holds stories must come back.
        WKWebView *late = view(list, nil);
        load(late, @"<main><p>Story</p><div id=zone><div class=ad-slot style='height:250px'></div></div></main>");
        check(is(late, @"!vis('zone')"), "empty-zone-collapsed");
        js(late, @"for(let i=0;i<400;i++){const p=document.createElement('p');p.textContent='Filler '+i;document.body.append(p)}const c=document.createElement('article');c.innerHTML='<a href=/s>A real story headline</a>';document.getElementById('zone').append(c);1");
        pump(2.5);
        check(is(late, @"vis('zone')"), "zone-filled-during-a-burst-is-shown");

        printf("%d/%d passed\n", total - failures, total);
    }
    return failures ? 1 : 0;
}
