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
        BOOL sorted = YES;
        for (int i = 1; i < CK_ADHOST_COUNT; i++) if (strcmp(CK_ADHOSTS[i - 1], CK_ADHOSTS[i]) >= 0) { sorted = NO; printf("out of order: %s\n", CK_ADHOSTS[i]); }
        check(sorted, "generated-hosts-sorted-and-unique"); // Windows looks them up with a binary search
        // Hosts that carry players, images, comments, sign-in or paywalls. Blocking one breaks real pages.
        NSSet *all = [NSSet setWithArray:CKShieldAllHosts()];
        BOOL safe = YES;
        for (NSString *h in @[ @"twimg.com", @"jwpcdn.com", @"jwpsrv.com", @"jwplatform.com", @"viafoura.net", @"disqus.com", @"tinypass.com", @"piano.io",
                               @"privacymanager.io", @"google.com", @"yahoo.com", @"yimg.com", @"amazon.com", @"facebook.com", @"microsoft.com", @"okta.com",
                               @"force.com", @"hsforms.net", @"cloudfront.net", @"akamaihd.net", @"amazonaws.com", @"googleapis.com", @"gstatic.com", @"youtube.com" ])
            if ([all containsObject:h]) { safe = NO; printf("must not be blocked: %s\n", h.UTF8String); }
        check(safe, "content-hosts-not-blocked");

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

        // Height kept open by CSS on boxes that still hold something, a long rail runway, and a leftover AdChoices mark.
        WKWebView *space = view(list, nil);
        load(space, @"<style>.top{min-height:317px}.rail{width:300px}.run{min-height:900px}.run>div{position:sticky;top:0}</style>"
            "<header id=hd class=top><div class=ad-slot style='height:250px'></div><nav id=nv style='height:40px'><a href='/'>Home</a></nav></header>"
            "<main><p id=lead>Story</p><div id=plain style='min-height:400px'><p>Chart loads here</p></div></main>"
            "<div class=rail><div class='run ad-widget'><div class=advert></div></div><div id=covers class=run><div><a href='/c'>Browse covers</a></div></div></div>"
            "<div id=fl><svg id=adchoicesBtn width=15 height=16><path d='M0 0h9v9z'/></svg></div>"
            "<footer><a id=opt href='https://youradchoices.com/'>AdChoices</a></footer>");
        check(is(space, @"vis('nv')&&document.getElementById('hd').offsetHeight<60"), "header-height-kept-for-an-ad-is-released");
        check(is(space, @"vis('covers')&&document.getElementById('covers').offsetHeight<100"), "rail-runway-is-released");
        check(is(space, @"document.getElementById('plain').offsetHeight===400"), "ordinary-minimum-height-kept");
        check(is(space, @"!vis('fl')&&vis('opt')"), "adchoices-icon-goes-footer-link-stays");

        // A removed ad column gives its width to the column that is left, in float and grid rows alike.
        WKWebView *row = view(list, nil);
        load(row, @"<style>.r{width:940px;overflow:hidden}.g{display:grid;grid-template-columns:1fr 300px;width:940px}</style><main>"
            "<div class=r><section style='height:40px'><a href='/t'>Full-width story</a></section><div id=c1 style='float:left;width:590px'><section id=c2 style='width:590px'><p>Three stories</p></section></div><div class=rail style='float:right;width:330px'><div class=ad-slot style='height:250px'></div></div></div>"
            "<div class=g><ul id=g1><li>Feed</li></ul><aside class=ad-rail><div class=ad-slot style='height:250px'></div></aside></div>"
            "<div class=g><ul id=g2><li>Feed</li></ul><aside id=keepme><div class=ad-slot style='height:250px'></div><a href='/n'>Newsletter</a></aside></div>"
            "<div class=r><div style='float:left;width:940px'><ul id=s1 style='display:flex;margin:0;padding:0;list-style:none'><li style='width:183px'><a href='/a'>One</a></li><li id=s2 style='width:183px;margin-left:20px'><a href='/b'>Two</a></li><li style='width:183px;margin-left:20px'><a href='/c'>Three</a></li></ul></div><div style='float:right;width:330px'><div class=ad-slot style='height:250px'></div></div></div>"
            "<div class=r><ul style='display:flex;margin:0;padding:0;list-style:none'><li id=s3 style='width:183px'><a href='/a'>One</a></li><li style='width:183px'><a href='/b'>Two</a></li></ul></div></main>");
        check(is(row, @"document.getElementById('c1').offsetWidth>900&&document.getElementById('c2').offsetWidth>900&&document.getElementById('g1').offsetWidth>900"), "emptied-ad-column-is-filled");
        check(is(row, @"document.getElementById('g2').offsetWidth<700&&vis('keepme')"), "column-with-content-keeps-its-place");
        check(is(row, @"document.getElementById('s2').offsetWidth>280&&document.getElementById('s1').lastChild.getBoundingClientRect().right>930"), "card-row-takes-freed-space");
        check(is(row, @"document.getElementById('s3').offsetWidth===183"), "card-row-without-an-ad-left-alone");

        // A paid story in a list goes whole. When the story cannot be told apart, its notice stays.
        WKWebView *paid = view(list, nil);
        load(paid, @"<main><section><article id=a1><header><a href='/deals/x'><b>Pic</b></a></header><h2><a href='/deals/x'>Real story one</a></h2></article>"
            "<article id=a2><header><a href='/paid-content/lamp'><b>Pic</b></a></header><h2><a href='/paid-content/lamp'>How a lamp maker controls light</a></h2><footer><span class=entry__sponsored-badge>Paid Content</span></footer></article>"
            "<article id=a3><h2><a href='/tech/y'>Real story two</a></h2></article></section></main>");
        check(is(paid, @"vis('a1')&&!vis('a2')&&vis('a3')"), "paid-story-removed-whole");
        load(paid, @"<main><div class=cols><div class=col><ul><li><a href='/x1'><h3>Main column story</h3></a></li></ul></div>"
            "<div class=col id=side><ul><li id=q1><a href='/ad1'>Ad Feature</a><a href='/ad1'><h3>How to watch the exhibition match</h3></a></li><li id=q2><a href='/n2'><h3>A real story about football</h3></a></li><li id=q3><a href='/n3'><h3>A real story about television</h3></a></li></ul></div></div></main>");
        check(is(paid, @"!vis('q1')&&vis('q2')&&vis('q3')&&vis('side')"), "paid-item-does-not-take-its-column");
        load(paid, @"<main><div id=z1 class='zone light'><h2>Paid Partner Content</h2><div class=ad-slot style='height:200px'></div></div><div id=z2 class='zone light'><h2>Games and quizzes</h2><a href='/g1'>Sudoku</a><a href='/g2'>Crossword</a></div></main>");
        check(is(paid, @"!vis('z1')&&vis('z2')"), "emptied-paid-section-does-not-take-the-next-one");
        load(paid, @"<main><h1>How a lamp maker controls light</h1><span id=badge class=sponsored-badge>Paid Content</span><p>Text of the paid story.</p></main>");
        check(is(paid, @"vis('badge')"), "paid-notice-on-its-own-page-kept");

        // Google's own prompt goes, the page's sign-in button stays.
        WKWebView *tap = view(list, nil);
        load(tap, @"<p id=lead>Story</p><div id=credential_picker_container style='position:fixed;top:0;right:0;width:390px;height:330px'><b>Sign in with Google</b></div><div id=btn class=g_id_signin><button>Sign in with Google</button></div>");
        check(is(tap, @"!vis('credential_picker_container')&&vis('btn')"), "one-tap-prompt-removed-button-kept");
        NSUInteger prompt = 0, script = 0;
        for (NSDictionary *r in CKShieldBaseRules()) {
            if (![r[@"action"][@"type"] isEqual:@"block"]) continue;
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:r[@"trigger"][@"url-filter"] options:NSRegularExpressionCaseInsensitive error:NULL];
            NSArray *types = r[@"trigger"][@"resource-type"];
            for (NSString *u in @[ @"https://accounts.google.com/gsi/iframe/select?client_id=1", @"https://accounts.google.com/gsi/client", @"https://accounts.google.com/gsi/button?type=standard" ])
                if ([re firstMatchInString:u options:0 range:NSMakeRange(0, u.length)]) { if ([u containsString:@"select"] && [types containsObject:@"document"]) prompt++; else if (!types || [types containsObject:@"script"] || [types containsObject:@"document"]) script++; }
        }
        NSString *thumb = @"https://video.primis.tech/uploads/cn1/video/users/converted/1/video_a/v.jpg?cbuster=1"; BOOL shown = NO, player = NO;
        for (NSDictionary *r in CKShieldBaseRules()) {
            NSString *f = r[@"trigger"][@"url-filter"], *type = r[@"action"][@"type"], *hls = @"https://video.primis.tech/uploads/cn1/video/users/hls/1/a.ts";
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:f options:NSRegularExpressionCaseInsensitive error:NULL];
            if ([type isEqual:@"block"] && [f containsString:@"primis"]) { shown = NO; if ([re firstMatchInString:hls options:0 range:NSMakeRange(0, hls.length)]) player = YES; }
            if ([type isEqual:@"ignore-previous-rules"]) { if ([re firstMatchInString:thumb options:0 range:NSMakeRange(0, thumb.length)]) shown = YES; if ([re firstMatchInString:hls options:0 range:NSMakeRange(0, hls.length)]) player = NO; }
        }
        check(shown && player, "publisher-video-pictures-kept-player-blocked");
        check(prompt == 1 && script == 0, "google-prompt-blocked-sign-in-button-not");

        printf("%d/%d passed\n", total - failures, total);
    }
    return failures ? 1 : 0;
}
