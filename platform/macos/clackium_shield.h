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
        @"adsrvr.org", @"quantserve.com", @"moatads.com", @"ads-twitter.com", @"ads.linkedin.com",
        @"ads.pinterest.com", @"ads.tiktok.com", @"ads.reddit.com", @"popads.net", @"popcash.net",
        @"propellerads.com", @"exoclick.com", @"adsterra.com", @"zemanta.com", @"3lift.com", @"2mdn.net"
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
        @"braze.com", @"onesignal.com", @"fingerprintjs.com", @"fpjs.io"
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
        @"#sign-in-gate", @".fc-ab-root"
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
    // First-party ad proxy: no load-type, it is served from the site's own host.
    for (NSString *path in @[ @"pong/get", @"pimg/" ]) {
        block(@{ @"url-filter": [@"^[^:]+://+([^:/]+\\.)?developer\\.mozilla\\.org/" stringByAppendingString:path] });
    }
    return rules;
}

// Lowercase ASCII (punycode) host without "www.", or nil if unusable.
static NSString * _Nullable CKShieldNormalizeHost(NSString *host) {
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

__attribute__((unused)) static NSUInteger CKShieldRuleCount(void) {
    return CKShieldBaseRules().count;
}

__attribute__((unused)) static NSURL *CKShieldStripURL(NSURL *url) {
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
__attribute__((unused)) static WKUserScript *CKShieldUserScript(void) {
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
        "if(window.googletag===undefined)window.googletag={cmd:[]};"
        "var under=function(h,d){return h===d||h.endsWith('.'+d)};"
        "var send=navigator.sendBeacon;"
        "if(typeof send==='function'){navigator.sendBeacon=function(url,data){"
        "try{if(!off()){var h=new URL(url,document.baseURI).hostname;"
        "if(T.some(function(d){return under(h,d)&&!under(location.hostname,d)})){count++;post();return true}}}catch(e){}"
        "return send.apply(navigator,arguments)}}"
        "var S='ins.adsbygoogle,[id^=\"google_ads_iframe\"],[id^=\"div-gpt-ad\"],[data-ad-slot],.OUTBRAIN,[id^=\"taboola-\"],"
        "[data-component=\"ad-slot\"],[class*=\"AdSlot\"],.ad-slot,.dotcom-ad,.advertisement';"
        // Ad wrappers reserve height; collapse one only when nothing but the slot and its label is in it.
        "var W='[data-testid=\"ad-unit\"],[class*=\"AdSlot\"],.ad-container,.dotcom-ad';"
        "var M='img,picture,iframe,video,audio,canvas,svg,input,select,textarea,button,form';"
        "var gone=function(e){return getComputedStyle(e).display==='none'};"
        "var bare=function(e){return /^(advertisement)?$/i.test(e.textContent.trim())&&!e.matches(M)&&!e.querySelector(M)};"
        "var collapse=function(el){var w=el.parentElement;"
        "if(!w||w===document.body||!w.matches(W))return;"
        "var text=Array.from(w.childNodes).every(function(c){return c.nodeType!==3||/^(advertisement)?$/i.test(c.textContent.trim())});"
        "if(!text||!Array.from(w.children).every(function(c){return c===el||gone(c)||bare(c)}))return;"
        "w.style.setProperty('display','none','important');"
        "w.style.setProperty('min-height','0','important');"
        "w.style.setProperty('height','0','important')};"
        "var seen=new WeakSet(),queued=false;"
        "var sweep=function(){queued=false;try{if(off())return;var n=count;"
        "document.querySelectorAll(S).forEach(function(el){"
        "if(seen.has(el))return;"
        "var empty=!el.textContent.trim()&&!el.querySelector(M);"
        // Filled slots count only when the content rules already hid them.
        "if(!empty&&!gone(el))return;"
        "seen.add(el);el.style.setProperty('display','none','important');collapse(el);count++});"
        "if(count!==n)post()}catch(e){}};"
        "var queue=function(){if(!queued){queued=true;requestAnimationFrame(sweep)}};"
        // Wait for the parser so slots are not judged before their children exist.
        "var start=function(){try{new MutationObserver(queue).observe(document.documentElement,{childList:true,subtree:true});queue()}catch(e){}};"
        "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',start,{once:true});else start();"
        "}catch(e){}})();";
    return [[WKUserScript alloc] initWithSource:[NSString stringWithFormat:@"%@%@%@", head, hosts, body]
                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                               forMainFrameOnly:YES];
}

__attribute__((unused)) static void CKShieldCompileRuleList(NSArray<NSString *> *disabledHosts,
                                    void (^ _Nullable done)(WKContentRuleList * _Nullable list, NSError * _Nullable err)) {
    NSString *json = CKShieldRulesJSON(disabledHosts);
    // Keyed on the full JSON, so rule edits and host changes both invalidate the cache.
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *identifier = [CKShieldIdentifierPrefix mutableCopy];
    for (int i = 0; i < 16; i++) [identifier appendFormat:@"%02x", digest[i]];

    WKContentRuleListStore *store = WKContentRuleListStore.defaultStore;
    // Drop lists from earlier rule versions or host sets.
    void (^finish)(WKContentRuleList * _Nullable, NSError * _Nullable) = ^(WKContentRuleList * _Nullable list, NSError * _Nullable err) {
        if (list) {
            [store getAvailableContentRuleListIdentifiers:^(NSArray<NSString *> *ids) {
                for (NSString *old in ids) {
                    if ([old hasPrefix:CKShieldIdentifierPrefix] && ![old isEqualToString:identifier]) {
                        [store removeContentRuleListForIdentifier:old completionHandler:^(NSError *e) {
                            if (e) NSLog(@"Clackium Shield: could not remove stale rule list %@: %@", old, e);
                        }];
                    }
                }
            }];
        }
        if (done) done(list, err);
    };
    [store lookUpContentRuleListForIdentifier:identifier completionHandler:^(WKContentRuleList *cached, NSError *lookupErr) {
        (void)lookupErr; // A miss is expected; compile reports real failures.
        if (cached) { finish(cached, nil); return; }
        [store compileContentRuleListForIdentifier:identifier encodedContentRuleList:json completionHandler:finish];
    }];
}

NS_ASSUME_NONNULL_END

#endif
