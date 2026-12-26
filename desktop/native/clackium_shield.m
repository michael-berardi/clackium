// Clackium Browser Ad & Tracker Shield (browser feature — never part of the Bezel framework).
// Clackium Shield: built-in ad and tracker blocking on WebKit's compiled content rules.
// Requires ARC. Use on the main thread.
#ifndef CLACKIUM_SHIELD_H
#define CLACKIUM_SHIELD_H

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <CommonCrypto/CommonDigest.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *const CKShieldIdentifierPrefix = @"clackium-shield-";

// Blocked when loaded by a third party.
static NSArray<NSString *> *CKShieldAdHosts(void) {
    return @[
        @"doubleclick.net", @"googlesyndication.com", @"googleadservices.com", @"googletagservices.com",
        @"amazon-adsystem.com", @"taboola.com", @"outbrain.com", @"criteo.com", @"criteo.net",
        @"pubmatic.com", @"rubiconproject.com", @"adnxs.com", @"openx.net", @"casalemedia.com",
        @"indexww.com", @"media.net", @"adroll.com", @"revcontent.com", @"mgid.com", @"sharethrough.com",
        @"teads.tv", @"triplelift.com", @"gumgum.com", @"lijit.com", @"sovrn.com", @"smartadserver.com",
        @"bidswitch.net", @"yieldmo.com", @"nativo.com", @"adthrive.com", @"mediavine.com", @"ezoic.net",
        @"adsrvr.org", @"quantserve.com", @"moatads.com", @"ads-twitter.com", @"ads-api.twitter.com", @"ads-api.x.com", @"ads.twitter.com", @"ads.x.com", @"analytics.twitter.com", @"analytics.x.com", @"ads.linkedin.com",
        @"ads.pinterest.com", @"ads.tiktok.com", @"ads.reddit.com", @"popads.net", @"popcash.net",
        @"propellerads.com", @"exoclick.com", @"adsterra.com", @"zemanta.com", @"3lift.com", @"2mdn.net",
        @"getadmiral.com", @"admiral.com", @"admiralcdn.com", @"functionalclam.com", @"succeedscene.com",
        @"connatix.com", @"primis.tech", @"indexexchange.com", @"33across.com", @"undertone.com",
        @"kargo.com", @"spotxchange.com", @"springserve.com", @"aniview.com", @"adlightning.com",
        @"fundingchoicesmessages.google.com"
    ];
}

// Analytics, session replay, fingerprinting and cross-site trackers; third party only.
static NSArray<NSString *> *CKShieldTrackerHosts(void) {
    return @[
        @"google-analytics.com", @"googletagmanager.com", @"analytics.tiktok.com", @"ct.pinterest.com",
        @"px.ads.linkedin.com", @"snap.licdn.com", @"bat.bing.com", @"hotjar.com", @"hotjar.io",
        @"fullstory.com", @"logrocket.io", @"logrocket.com", @"mixpanel.com", @"amplitude.com",
        @"segment.io", @"segment.com", @"heapanalytics.com", @"clarity.ms", @"mouseflow.com",
        @"crazyegg.com", @"luckyorange.com", @"scorecardresearch.com", @"chartbeat.com", @"chartbeat.net",
        @"parsely.com", @"nr-data.net", @"js-agent.newrelic.com", @"browser-intake-datadoghq.com",
        @"bluekai.com", @"demdex.net", @"krxd.net", @"tapad.com", @"id5-sync.com", @"rlcdn.com",
        @"liadm.com", @"crwdcntrl.net", @"agkn.com", @"exelator.com", @"mathtag.com", @"rfihub.com",
        @"contextweb.com", @"dotomi.com", @"everesttech.net", @"imrworldwide.com", @"omtrdc.net",
        @"2o7.net", @"permutive.com", @"branch.io", @"app.link", @"adjust.com", @"appsflyer.com",
        @"braze.com", @"onesignal.com", @"fingerprintjs.com", @"fpjs.io",
        @"onetrust.com", @"cookielaw.org", @"optanon.blob.core.windows.net",
        @"sourcepoint.com", @"privacy-mgmt.com", @"consensu.org",
        @"didomi.io", @"privacy-center.org", @"quantcast.com",
        @"trustarc.com", @"truste.com", @"bounceexchange.com", @"bouncex.net"
    ];
}

static NSString *CKShieldHostFilter(NSString *host) {
    NSString *escaped = [NSRegularExpression escapedPatternForString:host];
    return [NSString stringWithFormat:@"^[^:]+://+([^:/]+\\.)?%@[:/]", escaped];
}

static NSArray<NSDictionary *> *CKShieldBaseRules(void) {
    NSMutableArray<NSDictionary *> *rules = [NSMutableArray array];
    void (^block)(NSDictionary *) = ^(NSDictionary *trigger) {
        [rules addObject:@{ @"trigger": trigger, @"action": @{ @"type": @"block" } }];
    };
    for (NSString *host in [CKShieldAdHosts() arrayByAddingObjectsFromArray:CKShieldTrackerHosts()]) {
        block(@{ @"url-filter": CKShieldHostFilter(host), @"load-type": @[ @"third-party" ] });
    }
    // Entries that are not a plain host: a host prefix and host + path pairs.
    for (NSString *filter in @[
             @"^[^:]+://+adservice\\.google\\.",
             @"^[^:]+://+connect\\.facebook\\.net/signals/",
             @"^[^:]+://+([^:/]+\\.)?facebook\\.com/tr[/?]",
             @"^[^:]+://+([^:/]+\\.)?sc-static\\.net/scevent"]) {
        block(@{ @"url-filter": filter, @"load-type": @[ @"third-party" ] });
    }
    // Beacon hosts that share the store's own domain, so third-party would never match.
    for (NSString *host in @[ @"fls-na.amazon.com", @"fls-eu.amazon.com" ]) {
        block(@{ @"url-filter": CKShieldHostFilter(host), @"resource-type": @[ @"image", @"script", @"raw" ] });
    }
    NSString *selectors = [@[
        @"ins.adsbygoogle", @"[id^=\"google_ads_iframe\"]", @"[id^=\"div-gpt-ad\"]", @".taboola-widget",
        @"#taboola-below-article-thumbnails", @".OUTBRAIN", @"[data-ad-slot]", @"[data-google-query-id]",
        @"iframe[src*=\"doubleclick.net\"]", @"iframe[src*=\"googlesyndication.com\"]",
        @"iframe[src*=\"amazon-adsystem.com\"]", @".sponsored-ad", @".ad-banner", @".ad-slot",
        @"amp-ad", @"amp-auto-ads",
        // Publisher ad wrappers, hidden whole so no reserved blank band remains.
        @"[data-testid=\"ad-unit\"]", @".dotcom-ad", @"[class*=\"AdSlot\"]", @"[data-component=\"ad-slot\"]",
        @".ad-container", @".ad-wrapper", @".advertisement", @"[aria-label=\"Advertisement\"]",
        @"[data-ad-container]",
        // Intrusive fundraiser, engagement and sign-in nag sheets.
        @"[data-testid=\"engagement-banner\"]", @".site-message--epic", @".contributions-banner",
        @"#sign-in-gate", @".fc-ab-root", @".fc-consent-root",
        @"#onetrust-consent-sdk", @"#onetrust-banner-sdk", @"#onetrust-pc-sdk", @".onetrust-pc-dark-filter",
        @"[id^=\"sp_message_container_\"]", @".sp_choice_type_11",
        @"#didomi-host", @"#didomi-popup", @".qc-cmp2-container",
        @"[id^=\"admiral\"]", @"[class*=\"admiral\"]"
    ] componentsJoinedByString:@", "];
    [rules addObject:@{ @"trigger": @{ @"url-filter": @".*" },
                        @"action": @{ @"type": @"css-display-none", @"selector": selectors } }];
    // Generic-sounding names, so each set applies only on the site that uses it for ads.
    void (^hideOn)(NSString *, NSArray<NSString *> *) = ^(NSString *host, NSArray<NSString *> *list) {
        [rules addObject:@{ @"trigger": @{ @"url-filter": @".*", @"if-top-url": @[ CKShieldHostFilter(host) ] },
                            @"action": @{ @"type": @"css-display-none",
                                          @"selector": [list componentsJoinedByString:@", "] } }];
    };
    hideOn(@"developer.mozilla.org", @[
        @"mdn-placement-top", @"mdn-placement-sidebar", @"mdn-placement-bottom", @".page-layout__banner",
        @".top-banner", @".side-placement", @".placement-container"
    ]);
    for (NSString *host in @[ @"bbc.com", @"bbc.co.uk" ]) {
        hideOn(host, @[ @"[data-testid^=\"dotcom-\"]", @"[id^=\"dotcom-\"]" ]);
    }
    hideOn(@"theverge.com", @[
        @".duet--ad", @"[class*=\"duet--ad\"]", @".m-ad", @"[class*=\"m-ad__\"]",
        @".c-ad", @".ad-top-banner", @".l-header-ad", @"[data-chorus-optimize-field=\"ad\"]",
        @"[class*=\"privacy-banner\"]", @"[id*=\"privacy-banner\"]"
    ]);
    hideOn(@"cnn.com", @[
        @".ad-slot-header", @".ad-slot-header__wrapper", @".ad-slot-header__container",
        @".ad-slot_redesign", @"[class*=\"ad-slot\"]", @"[data-ad-label-text]",
        @".header__ad", @".layout__ad-wrapper", @"[class*=\"ad-slot-rail\"]", @".ad-slot-rail",
        @"[data-ad-name]", @".ad-feedback", @".ad-label",
        @".cn-consent-banner", @"#privacy-banner", @".userconsent-modal", @"[class*=\"user-consent\"]"
    ]);
    hideOn(@"npr.org", @[
        @".ad-wrap", @".ad-config", @"[id^=\"ad-standard\"]", @"[id^=\"ad-backstage\"]",
        @".sponsor-message", @"[class*=\"sponsor-message\"]", @"[aria-label*=\"Sponsor\"]",
        @"[class*=\"ad-wrap\"]", @"[class*=\"sponsorship-\"]"
    ]);
    hideOn(@"techcrunch.com", @[
        @".ad-unit", @".ad-unit__ad", @".ad-slot-container",
        @".wp-block-tc-ads-ad-slot", @"[class*=\"wp-block-tc-ad\"]", @"[class*=\"ad-unit--\"]"
    ]);
    // First-party ad proxy: no load-type, it is served from the site's own host.
    for (NSString *path in @[ @"pong/get", @"pimg/" ]) {
        block(@{ @"url-filter": [@"^[^:]+://+([^:/]+\\.)?developer\\.mozilla\\.org/" stringByAppendingString:path] });
    }
    return rules;
}

// Lowercase ASCII (punycode) host without "www.", or nil if unusable.
NSString * _Nullable CKShieldNormalizeHost(NSString *host) {
    NSString *h = [host stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if (![h canBeConvertedToEncoding:NSASCIIStringEncoding]) {
        h = [NSURL URLWithString:[@"http://" stringByAppendingString:h]].host.lowercaseString;
    }
    if ([h hasPrefix:@"www."]) h = [h substringFromIndex:4];
    if (h.length == 0 || ![h canBeConvertedToEncoding:NSASCIIStringEncoding]) return nil;
    return h;
}

__attribute__((unused)) static NSString *CKShieldRulesJSON(NSArray<NSString *> *disabledHosts) {
    NSMutableArray<NSDictionary *> *rules = [CKShieldBaseRules() mutableCopy];
    NSMutableSet<NSString *> *hosts = [NSMutableSet set];
    for (NSString *host in disabledHosts) {
        NSString *h = CKShieldNormalizeHost(host);
        if (h) [hosts addObject:h];
    }
    // Must stay last: ignore-previous-rules only undoes what precedes it.
    for (NSString *host in [hosts.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        [rules addObject:@{ @"trigger": @{ @"url-filter": @".*", @"if-top-url": @[ CKShieldHostFilter(host) ] },
                            @"action": @{ @"type": @"ignore-previous-rules" } }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:rules options:NSJSONWritingSortedKeys error:NULL];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSUInteger CKShieldRuleCount(void) {
    return CKShieldBaseRules().count;
}

NSURL *CKShieldStripURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return url;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    NSString *query = parts.percentEncodedQuery;
    if (query.length == 0) return url;
    NSSet<NSString *> *tracking = [NSSet setWithArray:@[
        @"fbclid", @"gclid", @"gbraid", @"wbraid", @"dclid", @"msclkid", @"mc_cid", @"mc_eid", @"yclid",
        @"_hsenc", @"_hsmi", @"igshid", @"twclid", @"ttclid", @"li_fat_id", @"vero_id", @"wickedid",
        @"oly_anon_id", @"oly_enc_id", @"ref_src", @"ref_url", @"s_kwcid", @"mkt_tok", @"rb_clickid"
    ]];
    // Filter the encoded pairs so kept parameters stay byte-for-byte.
    NSArray<NSString *> *pairs = [query componentsSeparatedByString:@"&"];
    NSMutableArray<NSString *> *kept = [NSMutableArray arrayWithCapacity:pairs.count];
    for (NSString *pair in pairs) {
        NSString *name = [pair componentsSeparatedByString:@"="].firstObject;
        name = (name.stringByRemovingPercentEncoding ?: name).lowercaseString;
        if (![name hasPrefix:@"utm_"] && ![tracking containsObject:name]) [kept addObject:pair];
    }
    if (kept.count == pairs.count) return url;
    parts.percentEncodedQuery = kept.count ? [kept componentsJoinedByString:@"&"] : nil;
    return parts.URL ?: url;
}

// Set window.__clackiumShieldDisabled = true (ideally from an earlier document-start script)
// for allowlisted hosts. Posts { blocked: n } to the "clackiumShield" handler, if registered.
WKUserScript *CKShieldUserScript(void) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:CKShieldTrackerHosts() options:0 error:NULL];
    NSString *hosts = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSString *head = @"(function(){'use strict';try{"
        "if(window.__clackiumShieldDisabled===true)return;"
        "var T=";
    NSString *body = @";"
        "var off=function(){return window.__clackiumShieldDisabled===true};"
        "var count=0;"
        "var post=function(){try{window.webkit?.messageHandlers?.clackiumShield?.postMessage({blocked:count})}catch(e){}};"
        // Plain queues: blocked ad scripts leave them unrun, real ones adopt them.
        "if(window.adsbygoogle===undefined)window.adsbygoogle=[];"
        "if(window.googletag===undefined){var _s={addService:function(){return _s},setTargeting:function(){return _s},setCollapseEmptyDiv:function(){return _s},defineSizeMapping:function(){return _s}};"
        "var _p={setTargeting:function(){return _p},enableSingleRequest:function(){},collapseEmptyDivs:function(){},refresh:function(){},addEventListener:function(){},setPrivacySettings:function(){},disableInitialLoad:function(){}};"
        "window.googletag={cmd:{push:function(f){try{if(typeof f==='function')f()}catch(e){}}},pubads:function(){return _p},defineSlot:function(){return _s},defineOutOfPageSlot:function(){return _s},sizeMapping:function(){var m={addSize:function(){return m},build:function(){return[]}};return m},enableServices:function(){},display:function(){},pubadsReady:true};}"
        "if(window.admiral===undefined)window.admiral=function(){};"
        "var TS=new Set(T);"
        "var matchT=function(h){var p=h.toLowerCase();while(p){if(TS.has(p))return p;var i=p.indexOf('.');if(i<0)break;p=p.slice(i+1);}return '';};"
        "var under=function(h,d){return h===d||h.endsWith('.'+d)};"
        "var send=navigator.sendBeacon;"
        "if(typeof send==='function'){navigator.sendBeacon=function(url,data){"
        "try{if(!off()){var h=new URL(url,document.baseURI).hostname;var d=matchT(h);"
        "if(d&&!under(location.hostname,d)){count++;post();return true}}}catch(e){}"
        "return send.apply(navigator,arguments)}}"
        "var S='ins.adsbygoogle,[id^=\"google_ads_iframe\"],[id^=\"div-gpt-ad\"],[data-ad-slot],.OUTBRAIN,[id^=\"taboola-\"],"
        "[data-component=\"ad-slot\"],[class*=\"AdSlot\"],.ad-slot,.ad-unit,.ad-slot-container,.ad-slot-header,.duet--ad,.m-ad,.dotcom-ad,.advertisement';"
        // Ad wrappers reserve height; collapse up to 3 enclosing wrappers when nothing but the slot and its label is in them.
        "var W='[data-testid=\"ad-unit\"],[class*=\"AdSlot\"],.ad-container,.ad-wrapper,.ad-banner,.ad-unit,.ad-slot-container,.ad-slot-header,.ad-slot-header__wrapper,.adSlotHeaderContainer,.ad-slot_redesign,.ad-leaderboard,.duet--ad,[class*=\"duet--ad\"],.m-ad,.dotcom-ad,[data-ad-container],[data-ad-slot]';"
        "var M='img,picture,iframe,video,audio,canvas,svg,input,select,textarea,button,form';"
        "var gone=function(e){return getComputedStyle(e).display==='none'};"
        "var adTxt=/^(advertisement|ad feedback|sponsored|sponsor message|become an npr sponsor|promoted|ad)?[:\\s]*$/i;"
        "var bare=function(e){return adTxt.test(e.textContent.trim())&&!e.matches(M)&&!e.querySelector(M)};"
        "var collapse=function(el){var cur=el;"
        "for(var d=0;d<4;d++){var w=cur.parentElement;"
        "if(!w||w===document.body||w===document.documentElement)break;"
        "var matched=w.matches(W);"
        "if(!matched){var wr=w.getBoundingClientRect();if(wr.height<50||wr.height>380||w.querySelector('article,main,nav,header,h1,h2,img,video,a'))break;}"
        "var text=Array.from(w.childNodes).every(function(c){return c.nodeType!==3||adTxt.test(c.textContent.trim())});"
        "if(!text||!Array.from(w.children).every(function(c){return c===cur||gone(c)||bare(c)}))break;"
        "w.style.setProperty('display','none','important');"
        "w.style.setProperty('min-height','0','important');"
        "w.style.setProperty('height','0','important');cur=w}};"
        "var seen=new WeakSet(),checkedO=new WeakSet(),checkedSp=new WeakSet(),pending=[],overflow=false,queued=false,didInit=false,lastScroll=0,lastFull=0,sweepTimer=0;"
        "var isX=/(^|\\.)(x|twitter)\\.com$/i.test(location.hostname);"
        "var markScroll=function(){lastScroll=Date.now()};"
        "try{window.addEventListener('wheel',markScroll,{passive:true,capture:true});window.addEventListener('scroll',markScroll,{passive:true,capture:true});}catch(e){}"
        "var hideNag=function(el){el.style.setProperty('display','none','important');count++;"
        "if(document.documentElement){document.documentElement.classList.remove('sp-message-open');document.documentElement.style.removeProperty('overflow');}"
        "if(document.body){document.body.classList.remove('sp-message-open','modal-open');if(getComputedStyle(document.body).overflow==='hidden')document.body.style.setProperty('overflow','auto','important');}};"
        "var O='dialog,[role=\"dialog\"],[role=\"alertdialog\"],[aria-modal=\"true\"],[id*=\"consent\" i],[id*=\"cookie\" i],[id*=\"sp_message\" i],[id*=\"onetrust\" i],[id*=\"admiral\" i],[class*=\"consent\" i],[class*=\"cookie\" i],[class*=\"adblock\" i],[class*=\"modal\" i]';"
        "var isXAdArt=function(art){if(art.closest('[data-testid=\"placementTracking\"]'))return true;"
        "var els=art.querySelectorAll('span,div');for(var si=0;si<els.length;si++){var sp=els[si];"
        "if(sp.childElementCount>0||sp.closest('[data-testid=\"tweetText\"]'))continue;"
        "var st=(sp.textContent||'').trim();"
        "if(st==='Ad'||st==='Promoted'||/^Promoted by /i.test(st))return true;}return false;};"
        "var isXAdTrend=function(el){var sp=el.querySelectorAll('span,div');for(var i=0;i<sp.length;i++){if(sp[i].childElementCount===0&&/^Promoted(?:\\s+by)?\\b/i.test((sp[i].textContent||'').trim()))return true;}return /\\bPromoted\\s+by\\b/i.test(el.innerText||'');};"
        "var sweepX=function(roots){if(!isX)return;"
        "document.querySelectorAll('[data-ck-x-ad=\"1\"]').forEach(function(box){"
        "var art=box.matches('article[data-testid=\"tweet\"]')?box:box.querySelector('article[data-testid=\"tweet\"]');"
        "var tr=box.matches('[data-testid=\"trend\"]')?box:box.querySelector('[data-testid=\"trend\"]');"
        "if((art&&!isXAdArt(art))||(tr&&!isXAdTrend(tr))){box.style.removeProperty('display');delete box.dataset.ckXAd;}});"
        "var arts=[];for(var ri=0;ri<roots.length;ri++){var rt=roots[ri];if(!rt||rt.nodeType!==1||!rt.isConnected)continue;"
        "if(rt.matches&&rt.matches('article[data-testid=\"tweet\"]'))arts.push(rt);"
        "else if(rt.querySelectorAll){var fa=rt.querySelectorAll('article[data-testid=\"tweet\"]');for(var fi=0;fi<fa.length;fi++)arts.push(fa[fi]);}}"
        "for(var ai=0;ai<arts.length;ai++){var art=arts[ai];if(!isXAdArt(art))continue;"
        "var cell=art.closest('[data-testid=\"cellInnerDiv\"]');"
        "var tgt=(cell&&cell.firstElementChild&&cell.firstElementChild.contains(art)&&cell.querySelectorAll('article[data-testid=\"tweet\"]').length===1)?cell.firstElementChild:art;"
        "tgt.dataset.ckXAd='1';tgt.style.setProperty('display','none','important');"
        "if(!seen.has(art)){seen.add(art);count++;}}"
        "for(var ri2=0;ri2<roots.length;ri2++){var rt2=roots[ri2];if(!rt2||rt2.nodeType!==1||!rt2.isConnected)continue;"
        "var trs=(rt2.matches&&rt2.matches('[data-testid=\"trend\"]'))?[rt2]:(rt2.querySelectorAll?rt2.querySelectorAll('[data-testid=\"trend\"]'):[]);"
        "for(var ti=0;ti<trs.length;ti++){var tr=trs[ti];if(!isXAdTrend(tr))continue;"
        "tr.dataset.ckXAd='1';tr.style.setProperty('display','none','important');if(!seen.has(tr)){seen.add(tr);count++;}}"
        "if(rt2===document.documentElement||rt2.closest('[data-testid=\"sidebarColumn\"]')||rt2.querySelector('[data-testid=\"sidebarColumn\"]')){"
        "var sps=(rt2.querySelectorAll?rt2.querySelectorAll('[data-testid=\"sidebarColumn\"] span'):[]);"
        "for(var si2=0;si2<sps.length;si2++){var sp=sps[si2];if(sp.childElementCount>0||!/^Promoted(?:\\s+by)?\\b/i.test((sp.textContent||'').trim()))continue;"
        "var stgt=sp.closest('[data-testid=\"trend\"]')||sp.closest('div[tabindex=\"0\"]')||sp.closest('[role=\"link\"]');"
        "if(!stgt||stgt.dataset.ckXAd==='1')continue;stgt.dataset.ckXAd='1';stgt.style.setProperty('display','none','important');"
        "if(!seen.has(stgt)){seen.add(stgt);count++;}}}}};"
        "var sweep=function(){queued=false;sweepTimer=0;try{if(off()||document.hidden)return;var n=count;var now=Date.now();"
        "var full=!didInit||(overflow&&(now-lastFull>1200));if(full)lastFull=now;didInit=true;overflow=false;"
        "var roots=full?[document.documentElement]:pending.splice(0,pending.length);"
        "if(!roots.length)return;"
        "if(isX){sweepX(roots);if(count!==n)post();return;}"
        "if(!full&&Date.now()-lastScroll<140){for(var pi=0;pi<roots.length&&pending.length<64;pi++)pending.push(roots[pi]);queue(150);return;}"
        "for(var r0=0;r0<roots.length;r0++){var root=roots[r0];if(!root||root.nodeType!==1||!root.isConnected)continue;"
        "var slots=[];if(root.matches&&root.matches(S))slots.push(root);"
        "if(root.querySelectorAll){var q=root.querySelectorAll(S);for(var qi=0;qi<q.length;qi++)slots.push(q[qi]);}"
        "for(var si=0;si<slots.length;si++){var el=slots[si];if(seen.has(el))continue;"
        "var empty=adTxt.test(el.textContent.trim())&&!el.querySelector(M);"
        "if(!empty&&!gone(el))continue;"
        "seen.add(el);el.style.setProperty('display','none','important');el.style.setProperty('min-height','0','important');el.style.setProperty('height','0','important');collapse(el);count++;}}"
        "var overlays=[];if(full){var qO=document.querySelectorAll(O);for(var oi=0;oi<qO.length;oi++)overlays.push(qO[oi]);}else{for(var r1=0;r1<roots.length;r1++){var rtO=roots[r1];if(!rtO||rtO.nodeType!==1||!rtO.isConnected)continue;if(rtO.matches&&rtO.matches(O))overlays.push(rtO);if(rtO.querySelectorAll){var qO2=rtO.querySelectorAll(O);for(var oi2=0;oi2<qO2.length;oi2++)overlays.push(qO2[oi2]);}}}"
        "for(var i=0;i<overlays.length;i++){var o=overlays[i];if(seen.has(o)||checkedO.has(o))continue;"
        "checkedO.add(o);if(gone(o))continue;"
        "var cs=getComputedStyle(o);if(cs.position!=='fixed'&&o.getAttribute('role')!=='dialog'&&o.tagName!=='DIALOG')continue;"
        "var z=parseInt(cs.zIndex,10)||0;if(z<100&&o.tagName!=='DIALOG'&&o.getAttribute('role')!=='dialog')continue;"
        "var r=o.getBoundingClientRect();if(r.width<240||r.height<50)continue;"
        "var tx=(o.innerText||'').trim();if(!tx||tx.length>1400)continue;"
        "if(/disabl(?:e|ing)\\s+(?:your\\s+)?ad\\s*block|powered by admiral|terms of use\\s*\\/\\s*your privacy rights|legal terms and privacy|we and our partners use cookies|your privacy choices/i.test(tx)){"
        "if(o.querySelector('article,main,nav'))continue;"
        "seen.add(o);hideNag(o);}}"
        "if(full){var topSpacers=document.querySelectorAll('body > div > div, #__next > div > div, .header__wrapper-outer, .header__wrapper-inner');"
        "for(var j=0;j<topSpacers.length;j++){var ts=topSpacers[j];if(seen.has(ts)||checkedSp.has(ts))continue;checkedSp.add(ts);if(gone(ts))continue;"
        "var tr=ts.getBoundingClientRect();if(tr.top>20||tr.height<160||tr.height>380)continue;"
        "if(ts.classList.contains('header__wrapper-outer')||ts.classList.contains('header__wrapper-inner')){ts.style.setProperty('height','auto','important');ts.style.setProperty('min-height','0','important');continue;}"
        "if(adTxt.test((ts.innerText||'').trim())&&!ts.querySelector('img,picture,video,svg,a,button,input,nav,header,h1,h2,article,main')){seen.add(ts);ts.style.setProperty('display','none','important');ts.style.setProperty('height','0','important');ts.style.setProperty('min-height','0','important');count++;}}}"
        "if(count!==n)post()}catch(e){}};"
        "var queue=function(delay){if(queued)return;queued=true;var ms=typeof delay==='number'?delay:(isX?60:140);sweepTimer=setTimeout(sweep,ms)};"
        "var onMut=function(list){for(var mi=0;mi<list.length;mi++){var an=list[mi].addedNodes;for(var ni=0;ni<an.length;ni++){var nd=an[ni];if(nd&&nd.nodeType===1){if(pending.length<96)pending.push(nd);else overflow=true;}}}if(pending.length||overflow)queue();};"
        // Wait for the parser so slots are not judged before their children exist.
        "var start=function(){try{new MutationObserver(onMut).observe(document.documentElement,{childList:true,subtree:true});sweep()}catch(e){}};"
        "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',start,{once:true});else start();"
        "}catch(e){}})();";
    static WKUserScript *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cached = [[WKUserScript alloc] initWithSource:[NSString stringWithFormat:@"%@%@%@", head, hosts, body]
                                        injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                     forMainFrameOnly:YES];
    });
    return cached;
}

void CKShieldCompileRuleList(NSArray<NSString *> *disabledHosts,
                                    void (^ _Nullable done)(WKContentRuleList * _Nullable list, NSError * _Nullable err)) {
    NSString *json = CKShieldRulesJSON(disabledHosts);
    // Keyed on the full JSON, so rule edits and host changes both invalidate the cache.
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *identifier = [CKShieldIdentifierPrefix mutableCopy];
    for (int i = 0; i < 16; i++) [identifier appendFormat:@"%02x", digest[i]];

    // Share one pre-compiled DFA store across Clackium.app and every standalone Web App (zero per-app recompile).
    NSString *sharedDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/dev.clackium.browser/ShieldRules"];
    [NSFileManager.defaultManager createDirectoryAtPath:sharedDir withIntermediateDirectories:YES attributes:nil error:nil];
    WKContentRuleListStore *store = [WKContentRuleListStore storeWithURL:[NSURL fileURLWithPath:sharedDir]] ?: WKContentRuleListStore.defaultStore;
    // Deliver rule list immediately; clean up older rule hashes asynchronously afterwards.
    void (^finish)(WKContentRuleList * _Nullable, NSError * _Nullable) = ^(WKContentRuleList * _Nullable list, NSError * _Nullable err) {
        if (done) done(list, err);
        if (list) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [store getAvailableContentRuleListIdentifiers:^(NSArray<NSString *> *ids) {
                    for (NSString *old in ids) {
                        if ([old hasPrefix:CKShieldIdentifierPrefix] && ![old isEqualToString:identifier]) {
                            [store removeContentRuleListForIdentifier:old completionHandler:^(NSError *e) {
                                if (e) NSLog(@"Clackium Shield: could not remove stale rule list %@: %@", old, e);
                            }];
                        }
                    }
                }];
            });
        }
    };
    [store lookUpContentRuleListForIdentifier:identifier completionHandler:^(WKContentRuleList *cached, NSError *lookupErr) {
        (void)lookupErr; // A miss is expected; compile reports real failures.
        if (cached) { finish(cached, nil); return; }
        [store compileContentRuleListForIdentifier:identifier encodedContentRuleList:json completionHandler:finish];
    }];
}

NS_ASSUME_NONNULL_END

#endif
