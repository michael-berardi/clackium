// Clackium Browser Ad & Tracker Shield (browser feature — never part of the Bezel framework).
// 100% private, zero telemetry, zero external filter-list phone-home: all network rules,
// cosmetic selectors, anti-adblock scriptlets, YouTube/X/Reddit/news ad strippers, and
// UI seam healers compile locally into WebKit's native C++ DFA engine + DocumentStart script.
// Requires ARC. Use on the main thread.
#ifndef CLACKIUM_SHIELD_H
#define CLACKIUM_SHIELD_H

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <CommonCrypto/CommonDigest.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *const CKShieldIdentifierPrefix = @"clackium-shield-v2-";

// Tier A: Ad networks, exchanges, header bidding, SSPs, DSPs, native chumboxes, popunders,
// anti-adblock vendors, and ad-verification/malvertising hosts. Blocked when third-party.
static NSArray<NSString *> *CKShieldAdHosts(void) {
    return @[
        // Google / Alphabet Ads
        @"doubleclick.net", @"googlesyndication.com", @"googleadservices.com", @"googletagservices.com",
        @"2mdn.net", @"adtrafficquality.google", @"fundingchoicesmessages.google.com",
        // Amazon Ads
        @"amazon-adsystem.com", @"adtago.s3.amazonaws.com", @"analyticsengine.s3.amazonaws.com",
        @"analytics.s3.amazonaws.com", @"advice-ads.s3.amazonaws.com",
        // Major Exchanges, Header Bidding, SSPs & DSPs
        @"pubmatic.com", @"rubiconproject.com", @"adnxs.com", @"appnexus.com", @"openx.net", @"openx.com",
        @"casalemedia.com", @"indexww.com", @"indexexchange.com", @"media.net", @"criteo.com", @"criteo.net",
        @"adroll.com", @"adsrvr.org", @"thetradedesk.com", @"magnite.com", @"smartadserver.com",
        @"bidswitch.net", @"yieldmo.com", @"sharethrough.com", @"triplelift.com", @"3lift.com",
        @"gumgum.com", @"lijit.com", @"sovrn.com", @"teads.tv", @"teads.com", @"33across.com",
        @"undertone.com", @"kargo.com", @"spotxchange.com", @"spotx.tv", @"springserve.com",
        @"aniview.com", @"adlightning.com", @"connatix.com", @"primis.tech", @"anyclip.com",
        @"vidazoo.com", @"vdo.ai", @"vidoomy.com", @"playwire.com", @"freestar.com", @"snigelweb.com",
        @"nitropay.com", @"adthrive.com", @"raptive.com", @"mediavine.com", @"ezoic.net", @"ezoic.com",
        @"fusetag.com", @"htlbid.com", @"deployads.com", @"setupad.com", @"optad360.io", @"onetag-sys.com",
        @"nobid.io", @"sonobi.com", @"richaudience.com", @"improvedigital.com", @"emxdgt.com",
        @"districtm.io", @"beachfront.com", @"colossusssp.com", @"yieldlab.net", @"yieldlove.com",
        @"adform.net", @"adition.com", @"adkernel.com", @"admixer.net", @"adpushup.com", @"adrecover.com",
        @"adriver.ru", @"adscale.de", @"adserver.org", @"adsymptotic.com", @"advertising.com",
        @"adzerk.net", @"ay.delivery", @"bannerflow.com", @"bidr.io", @"bidtellect.com", @"btloader.com",
        @"buysellads.com", @"carbonads.com", @"carbonads.net", @"celtra.com", @"conversantmedia.com",
        @"flashtalking.com", @"infolinks.com", @"innovid.com", @"inmobi.com", @"intentiq.com",
        @"iponweb.net", @"jivox.com", @"kueezrtb.com", @"lkqd.net", @"loopme.me", @"loopme.com",
        @"mediaplex.com", @"mintegral.com", @"mintegral.net", @"ml314.com", @"mookie1.com",
        @"nativeads.com", @"nativo.com", @"nativo.net", @"nextmillmedia.com", @"ogury.io",
        @"owneriq.net", @"pangle-global.com", @"pbxai.com", @"polarcdn.com", @"polarcdn-terrax.com",
        @"presage.io", @"pub.network", @"pubnative.net", @"pulsepoint.com", @"rhythmone.com",
        @"rtbhouse.com", @"rundsp.com", @"seedtag.com", @"serving-sys.com", @"simpli.fi",
        @"sitescout.com", @"sizmek.com", @"smaato.net", @"smartclip.net", @"smrtb.com",
        @"stackadapt.com", @"stickyadstv.com", @"synacor.com", @"tapjoy.com", @"telaria.com",
        @"themediagrid.com", @"tidaltv.com", @"tremorhub.com", @"tribalfusion.com", @"trustx.org",
        @"turn.com", @"unrulymedia.com", @"videoamp.com", @"vungle.com", @"yieldoptimizer.com",
        @"zedo.com", @"zeusadx.com", @"fwmrm.net", @"freewheel.tv", @"adcolony.com", @"applovin.com",
        @"applvn.com", @"ironsrc.com", @"unityads.unity3d.com", @"mopub.com", @"vlitag.com",
        @"visx.net", @"dianomi.com", @"postrelease.com", @"pubexchange.com", @"proper.io",
        @"protagcdn.com", @"caroda.io", @"eskimi.com", @"deepintent.com", @"ethicalads.io",
        @"monetizer101.com", @"ad-delivery.net", @"adglare.net", @"adgrx.com", @"admanmedia.com",
        @"admedo.com", @"adotmob.com", @"adplugg.com", @"adsafeprotected.com", @"doubleverify.com",
        @"confiant-integrations.net", @"geoedge.be", @"moatads.com", @"moatpixel.com", @"iasds01.com",
        @"betrad.com", @"evidon.com", @"brandmetrics.com", @"insticator.com", @"ex.co",
        // Native Recommendation / Chumbox Widgets
        @"taboola.com", @"taboolasyndication.com", @"outbrain.com", @"outbrainimg.com",
        @"revcontent.com", @"mgid.com", @"adskeeper.com", @"zemanta.com", @"zergnet.com",
        @"plista.com", @"dable.io", @"engageya.com", @"contentad.net", @"content-ad.net",
        @"lockerdome.com", @"shareaholic.com", @"trendmd.com", @"ligatus.com", @"popin.cc",
        @"logly.co.jp", @"relap.io", @"mixadvert.com",
        // Popunders, Interstitials & Push-Ad Networks
        @"popads.net", @"popcash.net", @"propellerads.com", @"propellerclick.com", @"exoclick.com",
        @"adsterra.com", @"clickadu.com", @"hilltopads.net", @"juicyads.com", @"trafficjunky.net",
        @"trafficstars.com", @"trafficfactory.biz", @"traffichunt.com", @"ero-advertising.com",
        @"adcash.com", @"admaven.com", @"adspyglass.com", @"oclasrv.com", @"rtmark.net",
        @"alwingulla.com", @"pushame.com", @"pushwhy.com", @"onclkds.com", @"onclickalgo.com",
        @"bidvertiser.com", @"revenuehits.com", @"yllix.com", @"adversal.com", @"directrev.com",
        @"doublepimp.com", @"a-ads.com", @"coinzilla.com", @"cointraffic.io", @"bitmedia.io",
        @"clickaine.com", @"monetag.com", @"richpush.co", @"galaksion.com", @"evadav.com",
        @"rollerads.com", @"mybid.io", @"acscdn.com", @"dtscout.com", @"bidgear.com", @"ymatuhin.ru",
        // Anti-Adblock Vendors
        @"getadmiral.com", @"admiral.com", @"admiralcdn.com", @"functionalclam.com", @"succeedscene.com",
        @"blockthrough.com", @"pagefair.com", @"pagefair.net", @"uponit.com", @"cheqzone.com", @"clickcease.com",
        // Social & Platform Ad Endpoints
        @"ads-twitter.com", @"ads-api.twitter.com", @"ads-api.x.com", @"ads.twitter.com", @"ads.x.com",
        @"analytics.twitter.com", @"analytics.x.com", @"ads.linkedin.com", @"px.ads.linkedin.com",
        @"snap.licdn.com", @"analytics.pointdrive.linkedin.com", @"ads.pinterest.com", @"ct.pinterest.com",
        @"log.pinterest.com", @"trk.pinterest.com", @"ads.tiktok.com", @"ads-api.tiktok.com",
        @"ads-sg.tiktok.com", @"analytics.tiktok.com", @"analytics-sg.tiktok.com", @"business-api.tiktok.com",
        @"log.byteoversea.com", @"ads.reddit.com", @"events.reddit.com", @"events.redditmedia.com",
        @"alb.reddit.com", @"pixel.redditmedia.com", @"w3-reporting.reddit.com", @"error-tracking.reddit.com",
        @"ads.youtube.com", @"pixel.facebook.com", @"an.facebook.com", @"tr.snapchat.com",
        @"ads.yahoo.com", @"analytics.yahoo.com", @"geo.yahoo.com", @"udc.yahoo.com", @"udcm.yahoo.com",
        @"analytics.query.yahoo.com", @"partnerads.ysm.yahoo.com", @"log.fc.yahoo.com", @"gemini.yahoo.com",
        @"adtech.yahooinc.com", @"ybp.yahoo.com", @"pclick.yahoo.com",
        @"an.yandex.ru", @"adfox.yandex.ru", @"adfstat.yandex.ru", @"appmetrica.yandex.ru",
        @"metrika.yandex.ru", @"mc.yandex.ru", @"mc.yandex.com", @"offerwall.yandex.net",
        @"extmaps-api.yandex.net", @"pos.baidu.com", @"cpro.baidu.com", @"hm.baidu.com",
        @"bat.bing.com", @"r.bing.com"
    ];
}

// Tier B: Analytics, session replay, fingerprinting, cross-site DMPs, error-monitoring trackers,
// cookie-consent nag SDKs, and device/OEM telemetry. Third-party only.
static NSArray<NSString *> *CKShieldTrackerHosts(void) {
    return @[
        // Analytics & Tag Managers
        @"google-analytics.com", @"analytics.google.com", @"click.googleanalytics.com",
        @"googletagmanager.com", @"scorecardresearch.com", @"quantserve.com", @"quantcount.com",
        @"chartbeat.com", @"chartbeat.net", @"parsely.com", @"omtrdc.net", @"2o7.net",
        @"adobedtm.com", @"tiqcdn.com", @"ensighten.com", @"tagcommander.com",
        @"stats.wp.com", @"pixel.wp.com", @"cloudflareinsights.com",
        @"imrworldwide.com", @"netratings.com", @"alexametrics.com", @"gemius.pl",
        @"infonline.de", @"ioam.de", @"ivwbox.de", @"xiti.com", @"atinternet.com",
        @"estat.com", @"eulerian.net", @"webtrekk.net", @"webtrends.com",
        @"siteimproveanalytics.com", @"matomo.cloud", @"getclicky.com", @"shinystat.com",
        @"tns-counter.ru", @"yadro.ru", @"clustrmaps.com", @"dotmetrics.net",
        @"effectivemeasure.net", @"freshmarketer.com", @"woopra.com", @"kissmetrics.com",
        @"go-mpulse.net", @"mpulse.net", @"speedcurve.com", @"cedexis.com",
        @"cedexis-radar.net", @"cedexis-test.com", @"histats.com", @"statcounter.com", @"amung.us",
        // Session Replay, Heatmaps & Behavioral Trackers
        @"hotjar.com", @"hotjar.io", @"fullstory.com", @"logrocket.io", @"logrocket.com",
        @"mixpanel.com", @"amplitude.com", @"segment.io", @"segment.com", @"heapanalytics.com",
        @"heap.io", @"clarity.ms", @"mouseflow.com", @"crazyegg.com", @"luckyorange.com",
        @"luckyorange.net", @"inspectlet.com", @"clicktale.net", @"contentsquare.net",
        @"quantummetric.com", @"glassboxdigital.io", @"decibelinsight.net", @"smartlook.com",
        @"sessioncam.com", @"pendo.io", @"posthog.com", @"vwo.com", @"visualwebsiteoptimizer.com",
        @"abtasty.com", @"kameleoon.eu", @"evergage.com", @"monetate.net", @"qubit.com",
        @"richrelevance.com", @"barilliance.com", @"blueconic.net", @"blueshift.com",
        @"getblueshift.com", @"sail-horizon.com", @"sail-personalize.com", @"scarabresearch.com",
        @"walkme.com", @"usabilla.com", @"survicate.com", @"userreport.com", @"siteintercept.qualtrics.com",
        // Error-Monitoring & RUM Trackers (EasyPrivacy / uBO / AdBlock Tester / Turtlecute)
        @"browser.sentry-cdn.com", @"js.sentry-cdn.com", @"sentry-cdn.com", @"sentry.io", @"getsentry.com",
        @"bugsnag.com", @"d2wy8f7a9ursnm.cloudfront.net", @"rollbar.com",
        @"nr-data.net", @"js-agent.newrelic.com", @"browser-intake-datadoghq.com", @"raygun.io",
        // Cross-Site Identity, DMPs, Fingerprinting, Attribution & Marketing Nags
        @"bluekai.com", @"demdex.net", @"krxd.net", @"tapad.com", @"id5-sync.com", @"rlcdn.com",
        @"liadm.com", @"liveramp.com", @"liveintent.com", @"crwdcntrl.net", @"lotame.com",
        @"agkn.com", @"exelator.com", @"mathtag.com", @"rfihub.com", @"rfihub.net",
        @"contextweb.com", @"dotomi.com", @"everesttech.net", @"everestjs.net", @"permutive.com",
        @"branch.io", @"app.link", @"adjust.com", @"appsflyer.com", @"singular.net", @"kochava.com",
        @"braze.com", @"onesignal.com", @"pushcrew.com", @"pushengage.com", @"pushwoosh.com",
        @"urbanairship.com", @"fingerprintjs.com", @"fpjs.io", @"skimresources.com", @"skimlinks.com",
        @"viglink.com", @"narrativ.com", @"eyeota.net", @"semasio.net", @"navegg.com", @"nuggad.net",
        @"peer39.com", @"parrable.com", @"theadex.com", @"mrf.io",
        @"bounceexchange.com", @"bouncex.net", @"bouncex.com", @"optinmonster.com", @"optmnstr.com",
        @"optnmstr.com", @"sumo.com", @"sumome.com", @"privy.com", @"mailmunch.co",
        @"sharethis.com", @"addthis.com", @"tynt.com", @"marketo.net", @"eloqua.com",
        @"demandbase.com", @"leadforensics.com", @"lfeeder.com", @"6sc.co", @"clearbit.com",
        @"bkrtx.com", @"crsspxl.com", @"ctnsnet.com", @"im-apps.net", @"intentmedia.net",
        @"ispot.tv", @"tvsquared.com", @"samba.tv", @"sojern.com", @"steelhousemedia.com",
        @"bttrack.com", @"getrockerbox.com", @"impactradius-event.com", @"dwin1.com", @"ojrq.net",
        @"linksynergy.com", @"tradedoubler.com",
        // Consent / Cookie-Nag CMP SDKs
        @"onetrust.com", @"cookielaw.org", @"optanon.blob.core.windows.net",
        @"sourcepoint.com", @"privacy-mgmt.com", @"consensu.org", @"sp-prod.net",
        @"didomi.io", @"privacy-center.org", @"quantcast.com", @"trustarc.com", @"truste.com",
        @"cookiebot.com", @"usercentrics.eu", @"osano.com", @"iubenda.com", @"transcend.io",
        @"ketchjs.com", @"cookieyes.com", @"termly.io", @"axept.io", @"complianz.io",
        // Device / OEM Telemetry
        @"iadsdk.apple.com", @"metrics.icloud.com", @"metrics.mzstatic.com", @"api-adservices.apple.com",
        @"books-analytics-events.apple.com", @"weather-analytics-events.apple.com", @"notes-analytics-events.apple.com",
        @"samsungads.com", @"smetrics.samsung.com", @"nmetrics.samsung.com", @"analytics-api.samsunghealthcn.com",
        @"iot-eu-logser.realme.com", @"iot-logser.realme.com", @"bdapi-ads.realmemobile.com", @"bdapi-in-ads.realmemobile.com",
        @"adsfs.oppomobile.com", @"adx.ads.oppomobile.com", @"ck.ads.oppomobile.com", @"data.ads.oppomobile.com",
        @"click.oneplus.cn", @"api.ad.xiaomi.com", @"data.mistat.xiaomi.com", @"data.mistat.india.xiaomi.com",
        @"data.mistat.rus.xiaomi.com", @"sdkconfig.ad.xiaomi.com", @"sdkconfig.ad.intl.xiaomi.com", @"tracking.rus.miui.com",
        @"metrics.data.hicloud.com", @"metrics2.data.hicloud.com", @"grs.hicloud.com",
        @"logservice.hicloud.com", @"logservice1.hicloud.com", @"logbak.hicloud.com",
        @"telemetry.mozilla.org", @"vortex.data.microsoft.com", @"events.data.microsoft.com", @"browser.events.data.msn.com"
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

    // 1. Third-party ad & tracker host blocklists (compiled into one C++ DFA by WebKit).
    NSMutableSet<NSString *> *seenHosts = [NSMutableSet set];
    for (NSString *host in [CKShieldAdHosts() arrayByAddingObjectsFromArray:CKShieldTrackerHosts()]) {
        if ([seenHosts containsObject:host]) continue;
        [seenHosts addObject:host];
        block(@{ @"url-filter": CKShieldHostFilter(host), @"load-type": @[ @"third-party" ] });
    }

    // 2. Third-party ad/tracker CNAME & subdomain prefix patterns (WebKit DFA forbids `|`, so emit one clean rule per prefix).
    NSArray<NSString *> *subRes = @[ @"script", @"image", @"raw", @"popup", @"media" ];
    for (NSString *pfx in @[
             @"ad", @"ads", @"adserver", @"adservice", @"adclick", @"adtrack", @"adsystem", @"adtech",
             @"adx", @"prebid", @"bidder", @"smetrics", @"omtr", @"metrics-api", @"pixel", @"trk",
             @"beacon", @"telemetry", @"analytics-api" ]) {
        block(@{
            @"url-filter": [NSString stringWithFormat:@"^[^:]+://+%@\\.[^/]+/", pfx],
            @"load-type": @[ @"third-party" ],
            @"resource-type": subRes
        });
    }

    // 3. Standard third-party path/host-prefix patterns.
    for (NSString *filter in @[
             @"^[^:]+://+adservice\\.google\\.",
             @"^[^:]+://+connect\\.facebook\\.net/signals/",
             @"^[^:]+://+([^:/]+\\.)?facebook\\.com/tr[/?]",
             @"^[^:]+://+([^:/]+\\.)?sc-static\\.net/scevent",
             @"^[^:]+://+([^:/]+\\.)?yastatic\\.net/safeframe-bundles/"]) {
        block(@{ @"url-filter": filter, @"load-type": @[ @"third-party" ] });
    }

    // 4. EasyList-grade ad script & banner filename patterns (scripts/images/raw only — never documents/CSS).
    NSArray<NSString *> *adRes = @[ @"script", @"image", @"raw", @"media" ];
    for (NSString *name in @[ @"ads", @"pagead", @"adserver", @"popunder", @"prebid", @"gpt" ]) {
        block(@{
            @"url-filter": [NSString stringWithFormat:@"^[^:]+://+[^/]+/.*/%@\\.js$", name],
            @"resource-type": adRes
        });
        block(@{
            @"url-filter": [NSString stringWithFormat:@"^[^:]+://+[^/]+/.*/%@\\.js[?#]", name],
            @"resource-type": adRes
        });
    }
    for (NSString *path in @[
             @"/ads/ads", @"/ads/pagead", @"/ads/banner",
             @"/pagead/js/", @"/pagead/html/", @"/pagead/ads", @"/pagead/interaction/", @"/pagead/viewthroughconversion/",
             @"/gampad/ads" ]) {
        block(@{
            @"url-filter": [@"^[^:]+://+[^/]+" stringByAppendingString:path],
            @"resource-type": adRes
        });
    }
    for (NSString *banner in @[
             @"pr_advertising_ads_banner", @"advertising_ads_banner", @"ads_banner", @"ad_banner",
             @"banner_ad", @"flash[_-]banner", @"gif[_-]banner", @"static[_-]banner" ]) {
        block(@{
            @"url-filter": [NSString stringWithFormat:@"^[^:]+://+[^/]+/.*%@\\.[a-z]+", banner],
            @"resource-type": adRes
        });
    }

    // 5. First-party ad & telemetry endpoints on major sites (carefully scoped so logins & playback stay 100% intact).
    for (NSString *host in @[
             @"fls-na.amazon.com", @"fls-eu.amazon.com", @"unagi-na.amazon.com", @"unagi.amazon.com",
             @"device-metrics-us.amazon.com", @"device-metrics-us-2.amazon.com",
             @"smetrics.cnn.com", @"smetrics.foxnews.com", @"smetrics.forbes.com", @"smetrics.espn.com",
             @"et.nytimes.com",
             @"ophan.theguardian.com", @"sourcepoint.theguardian.com", @"cmp.theguardian.com" ]) {
        block(@{ @"url-filter": CKShieldHostFilter(host), @"resource-type": @[ @"image", @"script", @"raw" ] });
    }
    for (NSString *path in @[ @"api/stats/ads", @"pagead/", @"ptracking", @"get_midroll_", @"youtubei/v1/log_event" ]) {
        block(@{
            @"url-filter": [@"^[^:]+://+([^:/]+\\.)?youtube\\.com/" stringByAppendingString:path],
            @"resource-type": adRes
        });
    }
    for (NSString *filter in @[
             @"^[^:]+://+([^:/]+\\.)?reddit\\.com/svc/shreddit/events",
             @"^[^:]+://+([^:/]+\\.)?x\\.com/i/api/1\\.1/jot/",
             @"^[^:]+://+([^:/]+\\.)?twitter\\.com/i/api/1\\.1/jot/",
             @"^[^:]+://+([^:/]+\\.)?developer\\.mozilla\\.org/pong/get",
             @"^[^:]+://+([^:/]+\\.)?developer\\.mozilla\\.org/pimg/"]) {
        block(@{ @"url-filter": filter, @"resource-type": adRes });
    }
    // Block third-party floating Google One Tap sign-in nag iframes (never gsi/button or gsi/client so Sign in with Google keeps working)
    block(@{ @"url-filter": @"^[^:]+://+accounts\\.google\\.com/gsi/iframe", @"load-type": @[ @"third-party" ], @"resource-type": @[ @"document", @"raw", @"script" ] });

    // 6. Universal native CSS cosmetic filtering (applied in WebKit C++ before first paint).
    NSString *selectors = [@[
        // AdSense, GPT, SafeFrame, AMP, Prebid, Exchanges
        @"ins.adsbygoogle", @"[id^=\"google_ads_iframe\"]", @"[id^=\"div-gpt-ad\"]", @"[data-google-query-id]",
        @"[data-ad-slot]", @"[data-ad-unit]", @"[data-ad-container]", @"[data-ad-region]", @"[data-ad-name]",
        @"[data-testid=\"ad-unit\"]", @"[data-testid=\"ad-slot\"]", @"[data-testid=\"ad-container\"]",
        @"[data-component=\"ad-slot\"]", @"[aria-label=\"Advertisement\"]", @"[aria-label=\"advertisement\"]",
        @"amp-ad", @"amp-auto-ads", @"amp-sticky-ad",
        @"iframe[src*=\"doubleclick.net\"]", @"iframe[src*=\"googlesyndication.com\"]",
        @"iframe[src*=\"amazon-adsystem.com\"]", @"iframe[src*=\"safeframe\"]",
        @"iframe[src*=\"taboola.com\"]", @"iframe[src*=\"outbrain.com\"]",
        @"iframe[id^=\"__clb-\"]",
        // Native chumboxes, sticky ad video players & publisher ad wrappers
        @".taboola-widget", @"[id^=\"taboola-\"]", @"#taboola-below-article-thumbnails",
        @".OUTBRAIN", @".ob-widget", @"[data-widget-id^=\"AR_\"]", @"[data-widget-id^=\"HOP_\"]",
        @".revcontent-widget", @"[id^=\"rc-widget\"]", @".mgbox",
        @".connatix", @"[id^=\"cnx-\"]", @".primis-ad", @"[id^=\"primis_\"]",
        @".adthrive-ad", @".mediavine-ad", @".ezoic-ad", @".freestar-ad", @".vm-placement",
        @".bsa-cpc", @"#carbonads", @".carbon-wrap",
        @".sponsored-ad", @".ad-banner", @".ad-slot", @".ad-unit", @".ad-container", @".ad-wrapper",
        @".ad-leaderboard", @".ad-placeholder", @".ad-stickyhero", @".advertisement",
        @".dotcom-ad", @"[class*=\"AdSlot\"]", @"[class*=\"AdWrapper\"]",
        @"[class*=\"StickyHeroAdWrapper\"]", @"[class*=\"ad-banner-wrapper\"]",
        @"[class*=\"ad-slot-container\"]", @".should-hold-space",
        // Standard EasyList banner/bait cosmetic selectors
        @".adbox", @".ad-box", @".adsbox", @".ad_box", @".banner-ad", @".banner_ad",
        @".ad-300x250", @".ad-728x90", @".text-ad", @".textAd", @"#ad-banner", @"#ad_banner",
        @"#ads-banner", @"#banner-ad", @"[data-ad=\"true\"]", @".ad-zone", @".ads-wrapper",
        @"img[src*=\"_ads_banner\"]", @"img[src*=\"/banners/pr_advertising\"]",
        // Intrusive consent, fundraiser, sign-in nag & anti-adblock overlays
        @"[data-testid=\"engagement-banner\"]", @".site-message--epic", @".contributions-banner",
        @"#sign-in-gate", @".fc-ab-root", @".fc-consent-root",
        @"#onetrust-consent-sdk", @"#onetrust-banner-sdk", @"#onetrust-pc-sdk", @".onetrust-pc-dark-filter",
        @"[id^=\"sp_message_container_\"]", @".sp_choice_type_11",
        @"#didomi-host", @"#didomi-popup", @".qc-cmp2-container",
        @"#CybotCookiebotDialog", @"#CybotCookiebotDialogBodyUnderlay",
        @"#usercentrics-root", @".osano-cm-window", @"#iubenda-cs-banner",
        @".truste_overlay", @".truste_box_overlay", @"#truste-consent-track", @"#ketch-banner",
        @"[id^=\"admiral\"]", @"[class*=\"admiral\"]"
    ] componentsJoinedByString:@", "];
    [rules addObject:@{ @"trigger": @{ @"url-filter": @".*" },
                        @"action": @{ @"type": @"css-display-none", @"selector": selectors } }];

    // 7. Site-specific surgical cosmetic rules (only run on their matching publisher/platform).
    void (^hideOn)(NSString *, NSArray<NSString *> *) = ^(NSString *host, NSArray<NSString *> *list) {
        [rules addObject:@{ @"trigger": @{ @"url-filter": @".*", @"if-top-url": @[ CKShieldHostFilter(host) ] },
                            @"action": @{ @"type": @"css-display-none",
                                          @"selector": [list componentsJoinedByString:@", "] } }];
    };
    hideOn(@"developer.mozilla.org", @[
        @"mdn-placement-top", @"mdn-placement-sidebar", @"mdn-placement-bottom", @".page-layout__banner",
        @".top-banner", @".side-placement", @".placement-container"
    ]);
    // Universal Google One Tap floating popup + legacy Flash ad banners
    [rules addObject:@{
        @"trigger": @{ @"url-filter": @".*" },
        @"action": @{ @"type": @"css-display-none", @"selector": @"#credential_picker_container, iframe[src*=\"accounts.google.com/gsi/iframe\"], object[type=\"application/x-shockwave-flash\"], embed[type=\"application/x-shockwave-flash\"]" }
    }];
    for (NSString *host in @[ @"bbc.com", @"bbc.co.uk" ]) {
        hideOn(host, @[ @"[data-testid^=\"dotcom-\"]", @"[id^=\"dotcom-\"]", @".bbccom_advert", @".bbccom_slot", @"#subliminal-banner", @"[data-testid=\"subliminal-banner\"]" ]);
    }
    hideOn(@"linkedin.com", @[
        @".google-one-tap__module", @".google-auth__tnc-container", @"#google-one-tap-container", @"#sdui-google-one-tap-consent-wrapper",
        @".contextual-sign-in-modal", @"#base-contextual-sign-in-modal", @".modal__overlay:has(.contextual-sign-in-modal)",
        @"[data-ad-banner]", @".ad-banner-container", @"section.ad-banner-container", @"iframe[title=\"advertisement\" i]", @".promoted-job-card"
    ]);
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
    for (NSString *host in @[ @"wired.com", @"newyorker.com", @"vanityfair.com", @"gq.com", @"vogue.com",
                              @"pitchfork.com", @"bonappetit.com", @"architecturaldigest.com", @"arstechnica.com" ]) {
        hideOn(host, @[
            @"[class*=\"StickyHeroAdWrapper\"]", @"[class*=\"AdWrapper\"]", @".ad-stickyhero",
            @".ad--hero", @".should-hold-space", @"[class*=\"PersistentTopAd\"]",
            @"[class*=\"ConsumerMarketingUnit\"]", @"[data-testid=\"AdWrapper\"]", @".ad-in-content"
        ]);
    }
    hideOn(@"yahoo.com", @[
        @"[class*=\"cls-ad-\"]", @"[id^=\"myads\"]", @"[id^=\"sda-\"]", @".gemini-ad",
        @"[data-test-locator=\"stream-item-ad\"]", @"[class*=\"ad-slot\"]", @".caas-da", @".darla-ad"
    ]);
    hideOn(@"forbes.com", @[
        @"#fcac", @"fbs-ad", @".fbs-ad", @"[class*=\"fbs-ad\"]", @".top-ad-container",
        @".ad-rail", @"[data-test=\"top-ad\"]", @".ntv-ad", @".brandvoice-ad"
    ]);
    hideOn(@"theguardian.com", @[
        @"gu-island[name=\"StickyBottomBanner\"]", @"aside:has(gu-island[name=\"StickyBottomBanner\"])",
        @"[data-testid=\"slot-body-end\"]", @"[data-spacefinder-type*=\"Ad\"]",
        @".top-banner-ad-container", @"[id^=\"dfp-ad--\"]", @".contributions__epic",
        @"[data-testid=\"contributions-liveblog-epic\"]", @"[data-component=\"epic\"]"
    ]);
    hideOn(@"nytimes.com", @[
        @"[data-testid=\"StandardAd\"]", @"[data-testid=\"inline-ad\"]", @".ad-top-wrapper",
        @"[id^=\"dfp-ad-\"]", @"[id^=\"story-ad-\"]", @"[data-testid=\"dock-gateway\"]"
    ]);
    hideOn(@"foxnews.com", @[
        @".ad-container", @".ad-h-250", @".ad-h-90", @".ad-leaderboard", @".ad-rail",
        @".sticky-ad", @".header-ad", @".pre-content .ad"
    ]);
    hideOn(@"espn.com", @[
        @".ad-banner-wrapper", @".ad-slot", @".ad-300", @".ad-728", @".ad-slot-overlay",
        @".espni-ad-slot", @"[class*=\"ad-slot\"]"
    ]);
    hideOn(@"washingtonpost.com", @[
        @"[data-qa=\"ad\"]", @"[data-ad-type]", @".wpds-ad", @".pb-f-ads-arc-ad"
    ]);
    hideOn(@"bloomberg.com", @[
        @"[data-ad-status]", @".leaderboard-ad", @"[id^=\"bbg-ad-\"]"
    ]);
    hideOn(@"reuters.com", @[
        @"[data-testid=\"AdSlot\"]", @"[class*=\"ad-slot__\"]", @"[class*=\"leaderboard-ad\"]"
    ]);
    hideOn(@"cnbc.com", @[
        @"[class*=\"AdUnit\"]", @"[data-module=\"Ad\"]", @".PageBuilder-ad", @".ad-container"
    ]);
    hideOn(@"usatoday.com", @[ @".gnt_x", @".gnt_ad", @"[class*=\"ad-slot\"]" ]);
    hideOn(@"dailymail.co.uk", @[ @".mol-ads", @".billboard-ad", @".top-ads-container", @".ad-wrapper" ]);
    hideOn(@"fandom.com", @[ @".fandom-sticky-header__ad", @".top-ads-container", @".gpt-ad", @".ad-slot-placeholder" ]);
    hideOn(@"reddit.com", @[
        @"shreddit-ad-post", @"shreddit-comments-page-ad", @"shreddit-async-loader[bundlename*=\"ad\"]",
        @".promotedlink", @"[data-testid=\"ad-post\"]", @"faceplate-tracker[source=\"ads\"]"
    ]);
    hideOn(@"youtube.com", @[
        @"ytd-ad-slot-renderer", @"ytd-rich-item-renderer:has(ytd-ad-slot-renderer)",
        @"ytd-promoted-sparkles-web-renderer", @"ytd-promoted-video-renderer",
        @"ytd-display-ad-renderer", @"ytd-banner-promo-renderer", @"ytd-statement-banner-renderer",
        @"ytd-in-feed-ad-layout-renderer", @"ytd-brand-video-shelf-renderer",
        @"ytd-companion-slot-renderer", @"ytd-action-companion-ad-renderer",
        @"ytd-merch-shelf-renderer", @"#masthead-ad", @"#player-ads",
        @".ytp-ad-overlay-container", @".ytp-ad-message-container",
        @"ytd-enforcement-message-view-model", @"tp-yt-paper-dialog:has(ytd-enforcement-message-view-model)"
    ]);
    hideOn(@"google.com", @[
        @"#tads", @"#tadsb", @"#rhs .commercial-unit-desktop-rhs", @"[data-text-ad]",
        @".commercial-unit-desktop-top", @".pla-unit"
    ]);
    hideOn(@"amazon.com", @[
        @"[data-component-type=\"sp-sponsored-result\"]", @".AdHolder",
        @"[cel_widget_id^=\"MAIN-TOP_BANNER_CLOUD\"]", @"[id^=\"ape_\"]", @".s-widget-sponsored-product"
    ]);
    hideOn(@"adblock-tester.com", @[
        @"img[src*=\"pr_advertising_ads_banner\"]", @".ad-banner", @".banner-ad", @"[class*=\"promo\"]"
    ]);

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
    NSString *host = CKShieldNormalizeHost(url.host ?: @"") ?: @"";
    NSSet<NSString *> *tracking = [NSSet setWithArray:@[
        @"fbclid", @"gclid", @"gbraid", @"wbraid", @"dclid", @"msclkid", @"mc_cid", @"mc_eid", @"yclid",
        @"ymclid", @"ysclid", @"_hsenc", @"_hsmi", @"igshid", @"igsh", @"twclid", @"ttclid", @"li_fat_id",
        @"vero_id", @"vero_conv", @"wickedid", @"wickedsource", @"oly_anon_id", @"oly_enc_id",
        @"ref_src", @"ref_url", @"s_kwcid", @"mkt_tok", @"rb_clickid", @"_gl", @"_ga", @"_gac",
        @"s_cid", @"icid", @"cmpid", @"ncid", @"sc_cid", @"epik", @"_kx", @"zanpid",
        @"fb_action_ids", @"fb_action_types", @"fb_source", @"fb_ref",
        @"guccounter", @"guce_referrer", @"guce_referrer_sig",
        @"trk", @"trkinfo", @"trkemail"
    ]];
    BOOL isYT = [host isEqualToString:@"youtube.com"] || [host hasSuffix:@".youtube.com"] || [host isEqualToString:@"youtu.be"];
    BOOL isSpot = [host isEqualToString:@"spotify.com"] || [host hasSuffix:@".spotify.com"];
    // Filter the encoded pairs so kept parameters stay byte-for-byte.
    NSArray<NSString *> *pairs = [query componentsSeparatedByString:@"&"];
    NSMutableArray<NSString *> *kept = [NSMutableArray arrayWithCapacity:pairs.count];
    for (NSString *pair in pairs) {
        NSString *name = [pair componentsSeparatedByString:@"="].firstObject;
        name = (name.stringByRemovingPercentEncoding ?: name).lowercaseString;
        if ([name hasPrefix:@"utm_"] || [name hasPrefix:@"hsa_"] || [tracking containsObject:name]) continue;
        if ((isYT || isSpot) && [name isEqualToString:@"si"]) continue;
        if (isYT && ([name isEqualToString:@"pp"] || [name isEqualToString:@"feature"])) continue;
        [kept addObject:pair];
    }
    if (kept.count == pairs.count) return url;
    parts.percentEncodedQuery = kept.count ? [kept componentsJoinedByString:@"&"] : nil;
    return parts.URL ?: url;
}

static NSString *CKShieldAllBlockedHostsJSON(void) {
    static NSString *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableSet<NSString *> *all = [NSMutableSet setWithArray:CKShieldAdHosts()];
        [all addObjectsFromArray:CKShieldTrackerHosts()];
        NSArray<NSString *> *sorted = [all.allObjects sortedArrayUsingSelector:@selector(compare:)];
        NSData *data = [NSJSONSerialization dataWithJSONObject:sorted options:0 error:NULL];
        cached = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[]";
    });
    return cached;
}

WKUserScript *CKShieldUserScriptWithDisabledHosts(NSSet<NSString *> * _Nullable disabledHosts) {
    NSMutableArray<NSString *> *normDisabled = [NSMutableArray array];
    for (NSString *h in disabledHosts) {
        NSString *n = CKShieldNormalizeHost(h);
        if (n.length) [normDisabled addObject:n];
    }
    [normDisabled sortUsingSelector:@selector(compare:)];
    NSData *dd = [NSJSONSerialization dataWithJSONObject:normDisabled options:0 error:NULL];
    NSString *disabledJSON = dd ? [[NSString alloc] initWithData:dd encoding:NSUTF8StringEncoding] : @"[]";

    NSString *head = [NSString stringWithFormat:
        @"(function(){'use strict';try{"
        @"if(window.__clackiumShieldDisabled===true)return;"
        @"var D=%@;"
        @"var curH=(location.hostname||'').toLowerCase().replace(/^www\\./,'');"
        @"for(var di=0;di<D.length;di++){if(curH===D[di]||curH.endsWith('.'+D[di])){window.__clackiumShieldDisabled=true;return;}}"
        @"var T=%@;",
        disabledJSON, CKShieldAllBlockedHostsJSON()];

    NSString *body = @""
        "var off=function(){return window.__clackiumShieldDisabled===true};"
        "var count=0,lastPosted=0;"
        "var post=function(){if(count===lastPosted)return;lastPosted=count;try{window.webkit?.messageHandlers?.clackiumShield?.postMessage({blocked:count})}catch(e){}};"

        // ---- 1. Anti-Adblock Defusal & Safe Scriptlet Stubs (zero breakage on blocked scripts) ----
        "try{window.canRunAds=true;window.isAdBlockActive=false;window.adblock=false;window.adBlockDetected=false;window.noBlocker=true;}catch(e){}"
        "if(window.adsbygoogle===undefined)window.adsbygoogle=[];"
        "if(window.googletag===undefined){"
            "var _s={addService:function(){return _s},setTargeting:function(){return _s},clearTargeting:function(){return _s},"
            "setCollapseEmptyDiv:function(){return _s},defineSizeMapping:function(){return _s},setClickUrl:function(){return _s},"
            "getSlotElementId:function(){return''},getAdUnitPath:function(){return''},getTargetingKeys:function(){return[]}};"
            "var _p={setTargeting:function(){return _p},clearTargeting:function(){return _p},enableSingleRequest:function(){},"
            "collapseEmptyDivs:function(){},refresh:function(){},addEventListener:function(){},removeEventListener:function(){},"
            "setPrivacySettings:function(){},disableInitialLoad:function(){},enableAsyncRendering:function(){},setCentering:function(){},"
            "getSlots:function(){return[]},isInitialLoadDisabled:function(){return false}};"
            "window.googletag={cmd:{push:function(f){try{if(typeof f==='function')f()}catch(e){}}},pubads:function(){return _p},"
            "companionAds:function(){return _p},content:function(){return _p},defineSlot:function(){return _s},"
            "defineOutOfPageSlot:function(){return _s},sizeMapping:function(){var m={addSize:function(){return m},build:function(){return[]}};return m},"
            "enableServices:function(){},display:function(){},destroySlots:function(){return true},pubadsReady:true,apiReady:true};}"
        "if(window.apstag===undefined){"
            "window.apstag={init:function(){},fetchBids:function(cfg,cb){try{if(typeof cb==='function')setTimeout(function(){cb([])},0)}catch(e){}},"
            "setDisplayBids:function(){},targetingKeys:function(){return[]},renderImp:function(){},_Q:[]};}"
        "if(window.pbjs===undefined){"
            "window.pbjs={que:{push:function(f){try{if(typeof f==='function')f()}catch(e){}}},cmd:{push:function(f){try{if(typeof f==='function')f()}catch(e){}}},"
            "addAdUnits:function(){},removeAdUnit:function(){},setConfig:function(){},setTargetingForGPTAsync:function(){},"
            "requestBids:function(o){try{if(o&&typeof o.bidsBackHandler==='function')setTimeout(function(){o.bidsBackHandler({})},0)}catch(e){}},"
            "getBidResponses:function(){return{}},getHighestCpmBids:function(){return[]},onEvent:function(){},offEvent:function(){}};}"
        // TCF v2.2 & USPrivacy safe reject-all stubs so sites waiting on blocked CMPs never hang or pop consent walls.
        "if(window.__tcfapi===undefined){"
            "window.__tcfapi=function(cmd,ver,cb){try{if(typeof cb!=='function')return;"
            "if(cmd==='ping'){cb({gdprApplies:false,cmpLoaded:true,cmpStatus:'loaded',displayStatus:'disabled',apiVersion:'2.2'},true);return;}"
            "cb({tcString:'',tcfPolicyVersion:4,cmpId:0,cmpVersion:0,gdprApplies:false,eventStatus:'tcloaded',cmpStatus:'loaded',"
            "purpose:{consents:{},legitimateInterests:{}},vendor:{consents:{},legitimateInterests:{}},listenerId:1},true);}catch(e){}};}"
        "if(window.__uspapi===undefined){"
            "window.__uspapi=function(cmd,ver,cb){try{if(typeof cb==='function')cb({version:1,uspString:'1YYN'},true)}catch(e){}};}"
        "if(window.admiral===undefined)window.admiral=function(){};"
        "if(window.gtag===undefined){window.dataLayer=window.dataLayer||[];window.gtag=function(){try{var a=arguments[2];if(a&&typeof a.event_callback==='function')setTimeout(a.event_callback,0)}catch(e){}};}"
        "if(window.ga===undefined){var _ga=function(){try{var last=arguments[arguments.length-1];if(last&&typeof last.hitCallback==='function')setTimeout(last.hitCallback,0)}catch(e){}};_ga.q=[];_ga.l=+new Date;window.ga=_ga;}"
        "if(window.fbq===undefined){var _fb=function(){};_fb.queue=[];_fb.loaded=true;_fb.version='2.0';window.fbq=_fb;}"
        "if(window.twq===undefined)window.twq=function(){};"
        "if(window.ttq===undefined)window.ttq={track:function(){},page:function(){},identify:function(){},load:function(){}};"
        "if(window.pintrk===undefined)window.pintrk=function(){};"
        "if(window.uetq===undefined)window.uetq=[];"
        "if(window.obApi===undefined)window.obApi=function(){};"
        "if(window._taboola===undefined)window._taboola=[];"
        "if(window.COMSCORE===undefined)window.COMSCORE={beacon:function(){}};"

        // ---- 2. Tracker Beacon Blocking, Link Ping Stripping & Blocked Resource Accounting ----
        "var TS=new Set(T);"
        "var matchT=function(h){var p=(h||'').toLowerCase();while(p){if(TS.has(p))return p;var i=p.indexOf('.');if(i<0)break;p=p.slice(i+1);}return '';};"
        "var under=function(h,d){return h===d||h.endsWith('.'+d)};"
        "var isBlockedHost=function(urlStr){try{var u=new URL(urlStr,document.baseURI);var h=u.hostname.toLowerCase();var d=matchT(h);"
        "if(d&&!under(location.hostname.toLowerCase(),d))return true;"
        "if(!under(h,curH)&&/^(ad|ads|adserver|adservice|adclick|adtrack|smetrics|omtr|pixel|beacon|telemetry|analytics-api)\\./.test(h))return true;}catch(e){}return false;};"
        "var send=navigator.sendBeacon;"
        "if(typeof send==='function'){navigator.sendBeacon=function(url,data){"
            "try{if(!off()&&isBlockedHost(url)){count++;post();return true}}catch(e){}"
            "return send.apply(navigator,arguments)}};"
        // Strip hyperlink auditing `ping` attributes on click (privacy protection).
        "try{document.addEventListener('click',function(ev){var a=ev.target&&ev.target.closest?ev.target.closest('a[ping]'):null;if(a)a.removeAttribute('ping');},true);}catch(e){}"
        // Count network-blocked ad/tracker script/img/iframe resources accurately for the Shield badge.
        "try{window.addEventListener('error',function(ev){var t=ev&&ev.target;if(!t||t===window)return;"
        "var u=t.src||t.href||'';if(u&&isBlockedHost(u)){count++;post();}},true);}catch(e){}"

        // ---- 3. YouTube Surgical Ad Pruning & Auto-Skip (strictly scoped to youtube.com) ----
        "var isYT=/(^|\\.)youtube\\.com$/i.test(location.hostname);"
        "if(isYT){"
            "var pruneYT=function(obj){if(!obj||typeof obj!=='object')return obj;"
                "try{if('adPlacements' in obj)delete obj.adPlacements;if('playerAds' in obj)delete obj.playerAds;"
                "if('adSlots' in obj)delete obj.adSlots;if('adBreakHeartbeatParams' in obj)delete obj.adBreakHeartbeatParams;"
                "if(Array.isArray(obj.contents)){obj.contents=obj.contents.filter(function(x){"
                    "if(!x||typeof x!=='object')return true;"
                    "if(x.adSlotRenderer||x.promotedSparklesWebRenderer||x.displayAdRenderer||x.inFeedAdLayoutRenderer||x.brandVideoShelfRenderer)return false;"
                    "var ri=x.richItemRenderer&&x.richItemRenderer.content;"
                    "if(ri&&(ri.adSlotRenderer||ri.displayAdRenderer||ri.promotedSparklesWebRenderer))return false;"
                    "return true;});}"
                "}catch(e){}return obj;};"
            "var origParse=JSON.parse;"
            "JSON.parse=function(text,reviver){var v=origParse.call(JSON,text,reviver);"
                "if(v&&typeof v==='object'&&('adPlacements' in v||'playerAds' in v||'adSlots' in v||'contents' in v)){pruneYT(v);count++;post();}"
                "return v;};"
            "if(typeof Response!=='undefined'&&Response.prototype&&Response.prototype.json){"
                "var origRJson=Response.prototype.json;"
                "Response.prototype.json=function(){return origRJson.call(this).then(function(v){"
                    "if(v&&typeof v==='object'&&('adPlacements' in v||'playerAds' in v||'adSlots' in v||'contents' in v)){pruneYT(v);count++;post();}"
                    "return v;});};}"
            "var ytPlayerObs=null,ytSkipObs=null,ytGridObs=null,ytBootObs=null,ytBoundPlayer=null,ytBoundGrid=null,ytMutedVideo=null,ytGridQueued=false,ytBootTimer=0;"
            "var ytRestoreMute=function(){try{var restoreOne=function(rv){if(!rv||rv.dataset.ckPrevMuted===undefined)return;rv.muted=(rv.dataset.ckPrevMuted==='1');delete rv.dataset.ckPrevMuted;};if(ytMutedVideo){restoreOne(ytMutedVideo);ytMutedVideo=null;}var rv=document.querySelector('video[data-ck-prev-muted]');if(rv)restoreOne(rv);}catch(e){}};"
            "var ytStopSkipObs=function(){if(ytSkipObs){try{ytSkipObs.disconnect();}catch(e){}ytSkipObs=null;}};"
            "var ytCheckPlayer=function(mp){try{"
                "if(off()){ytStopSkipObs();ytRestoreMute();return;}"
                "if(!mp||!mp.isConnected)mp=document.querySelector('#movie_player,.html5-video-player');"
                "if(!mp){ytStopSkipObs();ytRestoreMute();return;}"
                "if(mp.classList&&mp.classList.contains('ad-showing')){"
                    "var v=mp.querySelector('video');"
                    "if(v&&isFinite(v.duration)&&v.duration>0){if(v.dataset.ckPrevMuted===undefined)v.dataset.ckPrevMuted=v.muted?'1':'0';ytMutedVideo=v;v.muted=true;v.currentTime=v.duration;}"
                    "var sk=mp.querySelector('.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern');if(sk)sk.click();"
                    "count++;post();"
                    "if(!ytSkipObs){ytSkipObs=new MutationObserver(function(){if(off()||!mp.isConnected||!mp.classList.contains('ad-showing')){ytStopSkipObs();ytRestoreMute();return;}var sb=mp.querySelector('.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern');if(sb){sb.click();count++;post();}});ytSkipObs.observe(mp,{childList:true,subtree:true});}"
                "}else{ytStopSkipObs();ytRestoreMute();}"
            "}catch(e){}};"
            "var ytCleanGrid=function(gridRoot){ytGridQueued=false;try{if(off()||document.hidden)return;"
                "var scope=(gridRoot&&gridRoot.isConnected)?gridRoot:document;"
                "var adIts=scope.querySelectorAll('ytd-rich-item-renderer');var toRemove=[];"
                "for(var yi=0;yi<adIts.length;yi++){var it=adIts[yi];if(it.querySelector('ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-display-ad-renderer,ytd-promoted-sparkles-web-renderer'))toRemove.push(it);}"
                "for(var ri=0;ri<toRemove.length;ri++){toRemove[ri].remove();count++;}"
                "var f0=document.querySelector('ytd-rich-grid-renderer ytd-rich-item-renderer'),g=f0&&f0.parentElement;"
                "if(g&&!g.querySelector('ytd-rich-grid-row')){var ks=Array.from(g.children),si=ks.findIndex(function(c){return c.tagName==='YTD-RICH-SECTION-RENDERER';});"
                "if(si>0){var cols=parseInt(getComputedStyle(g).getPropertyValue('--ytd-rich-grid-items-per-row')||'3',10)||3;"
                "var pre=ks.slice(0,si).filter(function(c){return c.tagName==='YTD-RICH-ITEM-RENDERER'&&getComputedStyle(c).display!=='none';});"
                "if(cols>=2&&pre.length>0&&pre.length%cols!==0){var need=cols-(pre.length%cols);"
                "var aft=ks.slice(si+1).filter(function(c){return c.tagName==='YTD-RICH-ITEM-RENDERER'&&getComputedStyle(c).display!=='none'&&!c.querySelector('ytd-ad-slot-renderer');});"
                "for(var k=0;k<need&&k<aft.length;k++){g.insertBefore(aft[k],ks[si]);}}}}"
                "if(toRemove.length)post();"
            "}catch(e){}};"
            "var ytQueueGrid=function(g){if(ytGridQueued)return;ytGridQueued=true;setTimeout(function(){ytCleanGrid(g);},80);};"
            "var ytBind=function(){try{if(off()){ytRestoreMute();return false;}"
                "var mp=document.querySelector('#movie_player,.html5-video-player');"
                "if(ytBoundPlayer&&!ytBoundPlayer.isConnected){ytStopSkipObs();if(ytPlayerObs){try{ytPlayerObs.disconnect();}catch(e){}ytPlayerObs=null;}ytBoundPlayer=null;ytRestoreMute();}"
                "if(mp&&mp!==ytBoundPlayer){"
                    "ytStopSkipObs();if(ytPlayerObs){try{ytPlayerObs.disconnect();}catch(e){}}"
                    "ytBoundPlayer=mp;"
                    "ytPlayerObs=new MutationObserver(function(){ytCheckPlayer(mp);});"
                    "ytPlayerObs.observe(mp,{attributes:true,attributeFilter:['class']});"
                    "ytCheckPlayer(mp);"
                "}"
                "var grid=document.querySelector('ytd-rich-grid-renderer #contents, ytd-rich-grid-renderer');"
                "if(ytBoundGrid&&!ytBoundGrid.isConnected){if(ytGridObs){try{ytGridObs.disconnect();}catch(e){}ytGridObs=null;}ytBoundGrid=null;}"
                "if(grid&&grid!==ytBoundGrid){"
                    "if(ytGridObs){try{ytGridObs.disconnect();}catch(e){}}"
                    "ytBoundGrid=grid;"
                    "ytGridObs=new MutationObserver(function(){ytQueueGrid(grid);});"
                    "ytGridObs.observe(grid,{childList:true});"
                    "ytQueueGrid(grid);"
                "}"
                "return !!(ytBoundPlayer&&ytBoundPlayer.isConnected);"
            "}catch(e){return false;}};"
            "var ytStopBoot=function(){if(ytBootObs){try{ytBootObs.disconnect();}catch(e){}ytBootObs=null;}if(ytBootTimer){clearTimeout(ytBootTimer);ytBootTimer=0;}};"
            "var ytStartBoot=function(){ytStopBoot();if(ytBind())return;"
                "try{if(document.documentElement){ytBootObs=new MutationObserver(function(){if(ytBind())ytStopBoot();});ytBootObs.observe(document.documentElement,{childList:true,subtree:true});}"
                "ytBootTimer=setTimeout(function(){ytBind();ytStopBoot();},4000);}catch(e){}};"
            "var ytTeardown=function(){ytStopBoot();ytStopSkipObs();if(ytPlayerObs){try{ytPlayerObs.disconnect();}catch(e){}ytPlayerObs=null;}if(ytGridObs){try{ytGridObs.disconnect();}catch(e){}ytGridObs=null;}ytBoundPlayer=null;ytBoundGrid=null;ytRestoreMute();};"
            "document.addEventListener('yt-navigate-start',ytRestoreMute,{passive:true});"
            "document.addEventListener('yt-navigate-finish',function(){ytRestoreMute();ytStartBoot();},{passive:true});"
            "window.addEventListener('popstate',function(){ytRestoreMute();ytStartBoot();},{passive:true});"
            "window.addEventListener('pagehide',ytTeardown,{passive:true});"
            "window.addEventListener('pageshow',function(){if(!off())ytStartBoot();},{passive:true});"
            "document.addEventListener('visibilitychange',function(){if(off()){ytTeardown();return;}if(document.hidden){var mp=document.querySelector('#movie_player.ad-showing,.html5-video-player.ad-showing');if(!mp)ytRestoreMute();}else{ytCheckPlayer(ytBoundPlayer);}},{passive:true});"
            "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',ytStartBoot,{once:true});else ytStartBoot();"
        "}"

        // ---- 4. Forbes & Anti-Adblock Class Neutralization ----
        "var isForbes=/(^|\\.)forbes\\.com$/i.test(location.hostname);"
        "var isCNN=/(^|\\.)cnn\\.com$/i.test(location.hostname);"
        "var isX=/(^|\\.)(x|twitter)\\.com$/i.test(location.hostname);"
        "var isLI=/(^|\\.)linkedin\\.com$/i.test(location.hostname);"

        // ---- 5. Cosmetic Slot Removal, Container Collapse & UI Seam Healing ----
        "var S='ins.adsbygoogle,[id^=\"google_ads_iframe\"],[id^=\"div-gpt-ad\"],[data-ad-slot],[data-ad-unit],[data-testid=\"ad-unit\"],[data-testid=\"ad-slot\"],"
        ".OUTBRAIN,[id^=\"taboola-\"],.taboola-widget,[data-component=\"ad-slot\"],[class*=\"AdSlot\"],[class*=\"AdWrapper\"],[class*=\"StickyHeroAdWrapper\"],"
        "[class*=\"cls-ad-\"],.ad-slot,.ad-unit,.ad-slot-container,.ad-slot-header,.duet--ad,.m-ad,.dotcom-ad,.advertisement,.should-hold-space,"
        "shreddit-ad-post,shreddit-comments-page-ad,fbs-ad,#fcac,iframe[id^=\"__clb-\"]';"
        "var W='[data-testid=\"ad-unit\"],[data-testid=\"ad-slot\"],[class*=\"AdSlot\"],[class*=\"AdWrapper\"],[class*=\"StickyHeroAdWrapper\"],"
        "[class*=\"OneNavRowGrid\"],[class*=\"OneNavRowContent\"],[class*=\"OneNavAreaContainer\"],[class*=\"cls-ad-\"],"
        ".ad-container,.ad-wrapper,.ad-banner,.ad-unit,.ad-slot-container,.ad-slot-header,.ad-slot-header__wrapper,.adSlotHeaderContainer,"
        ".ad-slot_redesign,.ad-leaderboard,.duet--ad,[class*=\"duet--ad\"],.m-ad,.dotcom-ad,[data-ad-container],[data-ad-slot],#fcac';"
        "var M='img,picture,iframe,video,audio,canvas,svg,input,select,textarea,button,form';"
        "var gone=function(e){return getComputedStyle(e).display==='none'};"
        "var adTxt=/^(advertisement|ad feedback|sponsored|sponsored content|sponsored by\\b.*|paid content|around the web|from our partners|sponsor message|become an npr sponsor|promoted|continue reading below|article continues below|story continues below|ad)?[:\\s]*$/i;"
        "var bare=function(e){return adTxt.test((e.textContent||'').trim())&&!e.matches(M)&&!e.querySelector(M)};"
        "var hideEl=function(e){e.style.setProperty('display','none','important');e.style.setProperty('height','0','important');"
        "e.style.setProperty('min-height','0','important');e.style.setProperty('margin','0','important');e.style.setProperty('padding','0','important');e.style.setProperty('border','0','important');};"
        // Batch geometry reads ahead of DOM writes in collapse()
        "var collectCollapse=function(el){var out=[],cur=el;"
            "for(var d=0;d<6;d++){var w=cur.parentElement;"
            "if(!w||w===document.body||w===document.documentElement||w.tagName==='MAIN'||w.tagName==='ARTICLE'||w.tagName==='NAV')break;"
            "var matched=w.matches&&w.matches(W);"
            "if(!matched){if(w.closest('[role=\"dialog\"],dialog,[aria-modal=\"true\"]')||w.querySelector('article,main,nav,header,h1,h2,h3,img,video,a,button,input,textarea,[contenteditable],[role=\"textbox\"],[role=\"dialog\"]'))break;"
            "var wr=w.getBoundingClientRect();if(wr.height<40||wr.height>420)break;}"
            "var text=Array.from(w.childNodes).every(function(c){return c.nodeType!==3||adTxt.test(c.textContent.trim())});"
            "if(!text||!Array.from(w.children).every(function(c){return c===cur||gone(c)||bare(c)}))break;"
            "out.push(w);cur=w;}return out;};"
        "var collapse=function(el){var list=collectCollapse(el);for(var i=0;i<list.length;i++)hideEl(list[i]);};"
        "var seen=new WeakSet(),checkedO=new WeakSet(),checkedSp=new WeakSet(),pending=[],overflow=false,queued=false,didInit=false,lastScroll=0,lastFull=0,sweepTimer=0;"
        "var markScroll=function(){lastScroll=Date.now()};"
        "try{window.addEventListener('wheel',markScroll,{passive:true,capture:true});window.addEventListener('scroll',markScroll,{passive:true,capture:true});}catch(e){}"
        "var unlockScroll=function(){"
            "var hasOpenDlg=!!Array.from(document.querySelectorAll('dialog[open],[role=\"dialog\"][aria-modal=\"true\"]')).find(function(d){return !seen.has(d)&&getComputedStyle(d).display!=='none';});"
            "if(hasOpenDlg)return;"
            "if(document.documentElement){document.documentElement.classList.remove('sp-message-open');}"
            "if(document.body){document.body.classList.remove('sp-message-open');"
            "if(getComputedStyle(document.body).overflow==='hidden'&&document.querySelector('[id*=\"sp_message\"],#onetrust-consent-sdk,#CybotCookiebotDialog,[id*=\"admiral\"]'))document.body.style.setProperty('overflow','auto','important');}};"
        "var hideNag=function(el){el.style.setProperty('display','none','important');count++;unlockScroll();};"

        // X.com virtualizer-safe promoted tweet & promoted trend blocker (localized to mutated containers, cheap textContent before innerText)
        "var isXAdArt=function(art){if(art.closest('[data-testid=\"placementTracking\"]'))return true;"
            "var els=art.querySelectorAll('span,div');for(var si=0;si<els.length;si++){var sp=els[si];"
            "if(sp.childElementCount>0||sp.closest('[data-testid=\"tweetText\"]'))continue;"
            "var st=(sp.textContent||'').trim();"
            "if(st==='Ad'||st==='Promoted'||/^Promoted by /i.test(st))return true;}return false;};"
        "var isXAdTrend=function(el){var raw=(el.textContent||'');if(!/Promoted/i.test(raw))return false;"
            "var sp=el.querySelectorAll('span,div');for(var i=0;i<sp.length;i++){if(sp[i].childElementCount===0&&/^Promoted(?:\\s+by)?\\b/i.test((sp[i].textContent||'').trim()))return true;}"
            "return /\\bPromoted\\s+by\\b/i.test(raw);};"
        "var sweepX=function(roots,full){if(!isX)return;"
            "document.querySelectorAll('[data-ck-x-ad=\"1\"]').forEach(function(box){"
            "var art=box.matches('article[data-testid=\"tweet\"]')?box:box.querySelector('article[data-testid=\"tweet\"]');"
            "var tr=box.matches('[data-testid=\"trend\"]')?box:box.querySelector('[data-testid=\"trend\"]');"
            "if((art&&!isXAdArt(art))||(tr&&!isXAdTrend(tr))||(!art&&!tr&&!/\\bPromoted\\s+by\\b/i.test(box.textContent||''))){box.style.removeProperty('display');delete box.dataset.ckXAd;}});"
            "var artSet=new Set(),trendSet=new Set(),sideRoots=[];"
            "for(var ri=0;ri<roots.length;ri++){var rt=roots[ri];if(!rt||rt.nodeType!==1||!rt.isConnected)continue;"
            "var nearArt=rt.closest?rt.closest('article[data-testid=\"tweet\"]'):null;"
            "if(nearArt){artSet.add(nearArt);continue;}"
            "var nearTr=rt.closest?rt.closest('[data-testid=\"trend\"]'):null;"
            "if(nearTr){trendSet.add(nearTr);continue;}"
            "if(rt.querySelectorAll){"
                "var fa=rt.querySelectorAll('article[data-testid=\"tweet\"]');for(var fi=0;fi<fa.length;fi++)artSet.add(fa[fi]);"
                "var ft=rt.querySelectorAll('[data-testid=\"trend\"]');for(var ti=0;ti<ft.length;ti++)trendSet.add(ft[ti]);"
                "sideRoots.push(rt);"
            "}}"
            "artSet.forEach(function(art){if(!isXAdArt(art))return;"
            "var cell=art.closest('[data-testid=\"cellInnerDiv\"]');"
            "var tgt=(cell&&cell.firstElementChild&&cell.firstElementChild.contains(art)&&cell.querySelectorAll('article[data-testid=\"tweet\"]').length===1)?cell.firstElementChild:art;"
            "tgt.dataset.ckXAd='1';tgt.style.setProperty('display','none','important');"
            "if(!seen.has(art)){seen.add(art);count++;}});"
            "trendSet.forEach(function(tr){if(!isXAdTrend(tr))return;"
            "tr.dataset.ckXAd='1';tr.style.setProperty('display','none','important');if(!seen.has(tr)){seen.add(tr);count++;}});"
            "for(var ri2=0;ri2<sideRoots.length;ri2++){var rt2=sideRoots[ri2];"
            "var sps=rt2.querySelectorAll('[data-testid=\"sidebarColumn\"] span,aside span,aside div,section [role=\"link\"]');"
            "for(var si2=0;si2<sps.length;si2++){var sp=sps[si2];if(sp.closest('article[data-testid=\"tweet\"]'))continue;"
            "var stx=(sp.textContent||'').trim();if(!stx||stx.length>260||!/Promoted/i.test(stx))continue;"
            "if(sp.getAttribute&&sp.getAttribute('role')==='link'&&/\\bPromoted\\s+by\\b/i.test(stx)){"
            "if(sp.dataset.ckXAd!=='1'){sp.dataset.ckXAd='1';sp.style.setProperty('display','none','important');if(!seen.has(sp)){seen.add(sp);count++;}}continue;}"
            "if(sp.childElementCount>0||!/^Promoted(?:\\s+by)?\\b/i.test(stx))continue;"
            "var stgt=sp.closest('[data-testid=\"trend\"]')||sp.closest('[role=\"link\"]')||sp.closest('div[tabindex=\"0\"]');"
            "if(!stgt||stgt.dataset.ckXAd==='1'||stgt.querySelector('article'))continue;stgt.dataset.ckXAd='1';stgt.style.setProperty('display','none','important');"
            "if(!seen.has(stgt)){seen.add(stgt);count++;}}}"
            // Hide X right-rail 'Subscribe to Premium / Get rid of ads' upsell card (cheap textContent pre-check before innerText)
            "if(full){var prems=document.querySelectorAll('aside[aria-label=\"Subscribe to Premium\"],aside,section');"
            "for(var pi=0;pi<prems.length;pi++){var pm=prems[pi];if(pm.dataset.ckXAd==='1'||pm.querySelector('article,main'))continue;"
            "var rawP=(pm.textContent||'').trim();if(rawP.length<=15||rawP.length>360||!/Subscribe to Premium/i.test(rawP))continue;"
            "var ptx=(pm.innerText||rawP).trim();if(ptx.length>15&&ptx.length<260&&/Subscribe to Premium/i.test(ptx)&&/Get rid of ads|unlock/i.test(ptx)){"
            "pm.dataset.ckXAd='1';pm.style.setProperty('display','none','important');if(!seen.has(pm)){seen.add(pm);count++;}}}}};"

        // Low-cost overlay / consent / fundraiser / anti-adblock remover.
        // Cheaply scans direct body/root children + dialog/aside/known CMP containers with textContent pre-gate before layout reads.
        "var O='dialog,[role=\"dialog\"],[role=\"alertdialog\"],[aria-modal=\"true\"],body > div,body > aside,body > section,"
        "[id*=\"consent\" i],[id*=\"cookie\" i],[id*=\"sp_message\" i],[id*=\"onetrust\" i],[id*=\"admiral\" i]';"
        "var nagRe=/disabl(?:e|ing)\\s+(?:your\\s+)?ad\\s*block|powered by admiral|terms of use\\s*\\/\\s*your privacy rights|legal terms and privacy|we and our partners use cookies|your privacy choices|cookie preferences|manage privacy|year-end fundraiser|critical.*fundraiser|support the guardian/i;"
        "var hardNagRe=/disabl(?:e|ing)\\s+(?:your\\s+)?ad\\s*block|powered by admiral|year-end fundraiser|critical.*fundraiser|support the guardian/i;"
        "var checkOverlays=function(full,roots){"
            "var cands=[];"
            "if(full){var qO=document.querySelectorAll(O);for(var oi=0;oi<qO.length;oi++)cands.push(qO[oi]);}"
            "else{for(var r1=0;r1<roots.length;r1++){var rtO=roots[r1];if(!rtO||rtO.nodeType!==1||!rtO.isConnected)continue;"
            "if(rtO.matches&&rtO.matches(O))cands.push(rtO);}}"
            "var toHide=[];"
            "for(var i=0;i<cands.length;i++){var o=cands[i];if(seen.has(o)||checkedO.has(o)||o.hidden)continue;"
            "var roleAttr=(o.getAttribute('role')||'').toLowerCase();"
            "if(roleAttr==='menu'||roleAttr==='listbox'||roleAttr==='tooltip'||roleAttr==='combobox')continue;"
            "if(o.querySelector('main,article,nav,input[type=\"password\"],textarea,[contenteditable=\"true\"],[contenteditable=\"\"],[role=\"textbox\"]'))continue;"
            "var cmpMark=/onetrust|cookielaw|sp_message|didomi|cookiebot|usercentrics|osano|admiral|quantcast|qc-cmp|truste|consent-banner|privacy-banner|cookie-banner/i.test((o.id||'')+' '+(typeof o.className==='string'?o.className:''));"
            "var isDlg=(o.tagName==='DIALOG'||roleAttr==='dialog'||roleAttr==='alertdialog'||o.getAttribute('aria-modal')==='true');"
            "if(isDlg&&!cmpMark&&o.querySelector('form,input[type=\"checkbox\"],input[type=\"radio\"],input[type=\"text\"],input[type=\"email\"],select,[role=\"switch\"],button[type=\"submit\"]')){checkedO.add(o);continue;}"
            // Cheap textContent pre-gate BEFORE getComputedStyle/getBoundingClientRect/innerText
            "var rawTx=(o.textContent||'').trim();"
            "if(!rawTx||rawTx.length>4000||(!cmpMark&&!nagRe.test(rawTx))){checkedO.add(o);continue;}"
            "var cs=getComputedStyle(o);if(cs.display==='none'||cs.visibility==='hidden')continue;"
            "var isFixed=(cs.position==='fixed'||cs.position==='sticky');"
            "if(!isFixed&&!isDlg){checkedO.add(o);continue;}"
            "var r=o.getBoundingClientRect();if(r.width<240||r.height<50){continue;}"
            "var tx=(o.innerText||rawTx).trim();if(!tx||tx.length>2200){checkedO.add(o);continue;}"
            "var hardNag=hardNagRe.test(tx);"
            "if((cmpMark&&nagRe.test(tx))||(!isDlg&&(nagRe.test(tx)||hardNag))){seen.add(o);toHide.push(o);continue;}"
            "checkedO.add(o);}"
            "for(var hi=0;hi<toHide.length;hi++)hideNag(toHide[hi]);};"

        // UI Seam Healer: batches geometry reads ahead of DOM writes.
        "var healSeams=function(){"
            "if(isYT){try{"
                "var adItems=document.querySelectorAll('ytd-rich-item-renderer'),ytRm=[];"
                "for(var yi=0;yi<adItems.length;yi++){var it=adItems[yi];if(it.querySelector('ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-display-ad-renderer,ytd-promoted-sparkles-web-renderer'))ytRm.push(it);}"
                "for(var yj=0;yj<ytRm.length;yj++){ytRm[yj].remove();count++;}"
                "var firstIt=document.querySelector('ytd-rich-grid-renderer ytd-rich-item-renderer');var grid=firstIt?firstIt.parentElement:null;"
                "if(grid&&!grid.querySelector('ytd-rich-grid-row')){"
                "var kids=Array.from(grid.children),firstSec=kids.findIndex(function(c){return c.tagName==='YTD-RICH-SECTION-RENDERER';});"
                "if(firstSec>0){var cols=parseInt(getComputedStyle(grid).getPropertyValue('--ytd-rich-grid-items-per-row')||'3',10)||3;"
                "var pre=kids.slice(0,firstSec).filter(function(c){return c.tagName==='YTD-RICH-ITEM-RENDERER'&&getComputedStyle(c).display!=='none';});"
                "if(cols>=2&&pre.length>0&&pre.length%cols!==0){var need=cols-(pre.length%cols);"
                "var after=kids.slice(firstSec+1).filter(function(c){return c.tagName==='YTD-RICH-ITEM-RENDERER'&&getComputedStyle(c).display!=='none'&&!c.querySelector('ytd-ad-slot-renderer');});"
                "for(var k=0;k<need&&k<after.length;k++){grid.insertBefore(after[k],kids[firstSec]);}}}}"
                "var rows=Array.from(document.querySelectorAll('ytd-rich-grid-row'));"
                "for(var ri=0;ri<rows.length-1;ri++){var rc=rows[ri].querySelector('#contents');if(!rc)continue;"
                "var ipr=parseInt(rows[ri].style.getPropertyValue('--ytd-rich-grid-items-per-row')||'3',10)||3;"
                "while(rc.querySelectorAll(':scope > ytd-rich-item-renderer').length<ipr){var moved=false;"
                "for(var nj=ri+1;nj<rows.length;nj++){var nrc=rows[nj].querySelector('#contents');var nxt=nrc&&nrc.querySelector(':scope > ytd-rich-item-renderer');"
                "if(nxt){rc.appendChild(nxt);moved=true;break;}}if(!moved)break;}}"
            "}catch(e){}}"
            "if(isLI){sweepLI([document.documentElement],true);}"
            "if(isForbes){"
                "document.querySelectorAll('.adblock-detected,.adblock-on').forEach(function(e){e.classList.remove('adblock-detected','adblock-on');});"
                "var fCards=[];"
                "document.querySelectorAll('span,div').forEach(function(e){if(e.childElementCount===0&&/^sponsored\\s+by\\b/i.test((e.textContent||'').trim())){"
                "var card=e.closest('section,article,aside,div[class]');if(card&&!card.querySelector('article,main,nav')&&card.getBoundingClientRect().height<260)fCards.push(card);}});"
                "for(var fi=0;fi<fCards.length;fi++){hideEl(fCards[fi]);count++;}"
            "}"
            "if(isCNN){"
                "document.querySelectorAll('.header__wrapper-outer,.header__wrapper-inner').forEach(function(h){"
                "h.style.setProperty('height','auto','important');h.style.setProperty('min-height','0','important');});"
            "}"
            // Scan shallow top-of-page bands (depth 1..4 from body / #__next / #root) for empty reserved leaderboard ad slots.
            "var adEvidenceRe=/(?:^|[\\s_-])(ad|ads|advert|advertisement|adslot|adunit|adwrapper|leaderboard|billboard|gpt-ad|dfp|taboola|outbrain|sponsor|stickyhero)(?:$|[\\s_-])|AdSlot|AdWrapper|AdUnit|AdBanner|StickyHeroAd|cls-ad-/i;"
            "var hasAdHint=function(el){if(el.matches&&el.matches(W))return true;var idc=(el.id||'')+' '+(typeof el.className==='string'?el.className:'');if(adEvidenceRe.test(idc))return true;if(el.hasAttribute('data-ad-slot')||el.hasAttribute('data-ad-unit')||el.hasAttribute('data-ad-region')||el.hasAttribute('data-google-query-id'))return true;return !!(el.querySelector&&el.querySelector(S));};"
            "var topCands=document.querySelectorAll('body > div, body > section, body > div > div, body > div > div > div, #__next > div, #__next > div > div, #__next > div > div > div, header > div');"
            "var vw=window.innerWidth||1280,topHide=[];"
            // Read phase: measure all top-band candidates before mutating DOM
            "for(var j=0;j<topCands.length;j++){var ts=topCands[j];if(seen.has(ts)||checkedSp.has(ts))continue;"
            "if(ts.tagName==='NAV'||ts.tagName==='MAIN'||ts.tagName==='ARTICLE'||ts.closest('[role=\"dialog\"],dialog,[aria-modal=\"true\"]')||ts.querySelector('nav,main,article,header,h1,h2,h3,p,a,button,input,textarea,[contenteditable],[role=\"textbox\"],[role=\"dialog\"],dialog,video,canvas,img,picture,svg'))continue;"
            "var rawT=(ts.textContent||'').trim();"
            "if(rawT.length>120)continue;"
            "if(!hasAdHint(ts)&&!(rawT!==''&&adTxt.test(rawT)))continue;"
            "var cs=getComputedStyle(ts);if(cs.display==='none'||cs.visibility==='hidden'){checkedSp.add(ts);continue;}"
            "var tr=ts.getBoundingClientRect();"
            "if(tr.top<-20||tr.top>240||tr.width<vw*0.65||tr.height<70||tr.height>360)continue;"
            "if(rawT===''||adTxt.test(rawT)){topHide.push({el:ts,anc:collectCollapse(ts)});}}"
            // Read phase for orphan 'Advertisement' / 'Sponsored' labels
            "var lbls=document.querySelectorAll('span,div,p,small'),lblHide=[];"
            "for(var li=0;li<lbls.length&&li<600;li++){var lb=lbls[li];if(lb.childElementCount>0||seen.has(lb))continue;"
            "var lt=(lb.textContent||'').trim();if(!lt||lt.length>32||!/^(advertisement|ad feedback|sponsored|continue reading below|article continues below|story continues below)$/i.test(lt))continue;"
            "var lcs=getComputedStyle(lb);if(lcs.display==='none')continue;"
            "lblHide.push({el:lb,anc:collectCollapse(lb)});}"
            // Write phase: batch all DOM mutations after reads
            "for(var th=0;th<topHide.length;th++){var item=topHide[th];seen.add(item.el);hideEl(item.el);for(var ai=0;ai<item.anc.length;ai++)hideEl(item.anc[ai]);count++;}"
            "for(var lh=0;lh<lblHide.length;lh++){var litem=lblHide[lh];seen.add(litem.el);hideEl(litem.el);for(var la=0;la<litem.anc.length;la++)hideEl(litem.anc[la]);count++;}"
        "};"

        "var liPromoRe=/^Promoted(?:[\\s\\u00a0]*[\\u00b7\\u2022|][\\s\\u00a0]*(?:[\\d,.]+[KMBkmb]?[\\s\\u00a0]*followers?|Ad))?$/i;"
        "var liWatchedFr=new WeakMap(),liFrameCleanups=new Set();"
        "var stopLIFrameWatch=function(fr){var rec=liWatchedFr.get(fr);if(!rec)return;liWatchedFr.delete(fr);liFrameCleanups.delete(rec);try{if(rec.mo)rec.mo.disconnect();}catch(e){}if(rec.t1)clearTimeout(rec.t1);if(rec.t2)clearTimeout(rec.t2);if(rec.t3)clearTimeout(rec.t3);};"
        "var stopAllLIFrames=function(){liFrameCleanups.forEach(function(rec){try{if(rec.mo)rec.mo.disconnect();}catch(e){}if(rec.t1)clearTimeout(rec.t1);if(rec.t2)clearTimeout(rec.t2);if(rec.t3)clearTimeout(rec.t3);});liFrameCleanups.clear();};"
        "try{window.addEventListener('pagehide',stopAllLIFrames,{passive:true});}catch(e){}"
        "var checkLIFrame=function(fr){if(!fr||!fr.isConnected||off()){stopLIFrameWatch(fr);return;}if(seen.has(fr)||gone(fr)){stopLIFrameWatch(fr);return;}"
            "var src=String(fr.getAttribute('src')||'');var tit=String(fr.title||fr.getAttribute('aria-label')||'');"
            "var r=fr.getBoundingClientRect();if(r.width<200||r.width>420||r.height<150||r.height>650)return;"
            "var isAd=/advertisement|promoted|sponsored/i.test(tit);"
            "var blankish=(!src||src==='about:blank'||/\\/ad\\b|doubleclick|googlesyndication/i.test(src));"
            "if(!isAd&&blankish){try{var fd=fr.contentDocument;if(fd&&fd.body){"
                "var rawF=(fd.body.textContent||'').trim();"
                "if(/\\bPromoted\\b|\\bAdvertisement\\b/i.test(rawF)||fd.querySelector('a[href*=\"/ad/\"],[data-ad],[class*=\"ad-banner\"]'))isAd=true;"
                "else if(!liWatchedFr.has(fr)){"
                    "var rec={mo:null,t1:0,t2:0,t3:0};liWatchedFr.set(fr,rec);liFrameCleanups.add(rec);"
                    "fr.addEventListener('load',function(){checkLIFrame(fr);},{passive:true,once:true});"
                    "try{rec.mo=new MutationObserver(function(){checkLIFrame(fr);});rec.mo.observe(fd.body,{childList:true,subtree:true,characterData:true});}catch(e2){}"
                    "rec.t1=setTimeout(function(){checkLIFrame(fr);},1500);"
                    "rec.t2=setTimeout(function(){checkLIFrame(fr);},3200);"
                    "rec.t3=setTimeout(function(){stopLIFrameWatch(fr);},6000);"
                "}"
            "}}catch(e){}}"
            "if(isAd){stopLIFrameWatch(fr);seen.add(fr);hideEl(fr);collapse(fr);count++;post();}};"
        "var LI_CARD_SEL='.feed-shared-update-v2,.occludable-update,[data-view-name=\"feed-full-update\"],[data-urn*=\"urn:li:activity\"],[data-urn*=\"urn:li:sponsored\"]';"
        "var sweepLI=function(roots,full){try{"
            "if(full){document.querySelectorAll('iframe').forEach(checkLIFrame);}"
            "else{for(var rf=0;rf<roots.length;rf++){var rfr=roots[rf];if(!rfr||rfr.nodeType!==1||!rfr.isConnected)continue;if(rfr.tagName==='IFRAME')checkLIFrame(rfr);else if(rfr.querySelectorAll)rfr.querySelectorAll('iframe').forEach(checkLIFrame);}}"
            "if(full){document.querySelectorAll('.contextual-sign-in-modal,.modal__overlay,.google-one-tap__module,.google-auth__tnc-container,#sdui-google-one-tap-consent-wrapper,#credential_picker_container').forEach(function(m){"
                "if(m.classList.contains('modal__overlay')&&!m.querySelector('.contextual-sign-in-modal'))return;"
                "if(!gone(m)){hideNag(m);}});}"
            "var liPath=(location.pathname||'').toLowerCase();"
            "if(/^\\/(notifications|messaging|mypreferences|psettings|settings)(\\/|$)/.test(liPath))return;"
            "var main=document.querySelector('main,[role=\"main\"]');"
            "var cardSet=new Set();"
            "for(var r0=0;r0<roots.length;r0++){var root=roots[r0];if(!root||root.nodeType!==1||!root.isConnected)continue;"
            "if(root.closest&&root.closest('header,nav,[role=\"navigation\"],[role=\"menu\"],[role=\"dialog\"],dialog,[aria-modal=\"true\"]'))continue;"
            "var near=root.closest?root.closest(LI_CARD_SEL):null;"
            "if(near){cardSet.add(near);continue;}"
            "var scope=root===document.documentElement?(main||root):root;"
            "if(main&&scope!==main&&!main.contains(scope)&&!scope.contains(main))continue;"
            "if(scope.querySelectorAll){var fq=scope.querySelectorAll(LI_CARD_SEL);for(var fi=0;fi<fq.length&&cardSet.size<200;fi++)cardSet.add(fq[fi]);}}"
            "cardSet.forEach(function(card){if(card.closest('header,nav,[role=\"dialog\"],dialog,[aria-modal=\"true\"]'))return;"
            "var isPromo=false;"
            "var sub=card.querySelector('.update-components-actor__sub-description,.feed-shared-actor__sub-description');"
            "if(sub&&/\\bPromoted\\b/i.test(sub.textContent||''))isPromo=true;"
            "else{var rawC=card.textContent||'';if(/Promoted/i.test(rawC)){var nodes=card.querySelectorAll('span,p');"
            "for(var i=0;i<nodes.length&&i<80;i++){var el=nodes[i];if(el.childElementCount>2)continue;"
            "var tx=(el.textContent||'').trim();var al=(el.getAttribute('aria-label')||'').trim();"
            "if((tx.length>=8&&tx.length<=48&&liPromoRe.test(tx))||(al.length>=8&&al.length<=48&&liPromoRe.test(al))){isPromo=true;break;}}}}"
            "if(isPromo){if(card.dataset.ckLiAd!=='1'){card.dataset.ckLiAd='1';hideEl(card);collapse(card);if(!seen.has(card)){seen.add(card);count++;}}}"
            "else if(card.dataset.ckLiAd==='1'){card.style.removeProperty('display');delete card.dataset.ckLiAd;}});"
        "}catch(e){}};"
        "var sweep=function(){queued=false;sweepTimer=0;try{if(off()||document.hidden)return;var n=count;var now=Date.now();"
            "var full=!didInit||(overflow&&(now-lastFull>1200));if(full)lastFull=now;didInit=true;overflow=false;"
            "var roots=full?[document.documentElement]:pending.splice(0,pending.length);"
            "if(!roots.length)return;"
            // Active-scroll deferral BEFORE X, LinkedIn, and generic cosmetic scans
            "if(didInit&&Date.now()-lastScroll<140){if(full){overflow=true;lastFull=0;}else for(var pi=0;pi<roots.length&&pending.length<96;pi++)pending.push(roots[pi]);queue(150);return;}"
            "if(isX){sweepX(roots,full);if(count!==n)post();return;}"
            "if(isLI){sweepLI(roots,full);}"
            "for(var r0=0;r0<roots.length;r0++){var root=roots[r0];if(!root||root.nodeType!==1||!root.isConnected)continue;"
            "var slots=[];if(root.matches&&root.matches(S))slots.push(root);"
            "if(root.querySelectorAll){var q=root.querySelectorAll(S);for(var qi=0;qi<q.length;qi++)slots.push(q[qi]);}"
            "for(var si=0;si<slots.length;si++){var el=slots[si];if(seen.has(el))continue;"
            "var empty=adTxt.test((el.textContent||'').trim())&&!el.querySelector(M);"
            "var isKnownAd=el.matches('shreddit-ad-post,shreddit-comments-page-ad,fbs-ad,#fcac,iframe[id^=\"__clb-\"],ins.adsbygoogle,[id^=\"div-gpt-ad\"],[id^=\"google_ads_iframe\"],.OUTBRAIN,[id^=\"taboola-\"],[class*=\"cls-ad-\"],[class*=\"StickyHeroAdWrapper\"]');"
            "if(!empty&&!isKnownAd&&!gone(el))continue;"
            "seen.add(el);hideEl(el);collapse(el);count++;}}"
            "checkOverlays(full,roots);"
            "if(full)healSeams();"
            "if(count!==n)post();}catch(e){}};"
        "var queue=function(delay){if(queued)return;queued=true;var ms=typeof delay==='number'?delay:(isX?60:140);sweepTimer=setTimeout(sweep,ms)};"
        "var onMut=function(list){for(var mi=0;mi<list.length;mi++){var an=list[mi].addedNodes;for(var ni=0;ni<an.length;ni++){var nd=an[ni];if(nd&&nd.nodeType===1){if(pending.length<96)pending.push(nd);else overflow=true;}}}if(pending.length||overflow)queue();};"
        "var mainMutObs=null;"
        "var attachMainObs=function(){if(mainMutObs||!document.documentElement)return;try{mainMutObs=new MutationObserver(onMut);mainMutObs.observe(document.documentElement,{childList:true,subtree:true});}catch(e){}};"
        "var start=function(){try{attachMainObs();window.addEventListener('pagehide',function(){if(mainMutObs){try{mainMutObs.disconnect();}catch(e){}mainMutObs=null;}if(sweepTimer){clearTimeout(sweepTimer);sweepTimer=0;}queued=false;},{passive:true});window.addEventListener('pageshow',function(){if(!off()){attachMainObs();overflow=true;queue(40);}},{passive:true});document.addEventListener(\x27visibilitychange\x27,function(){if(!document.hidden){attachMainObs();overflow=true;queue(40);}});sweep();setTimeout(function(){overflow=true;sweep();},1350);}catch(e){}};"
        "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',start,{once:true});else start();"
        "}catch(e){}})();";

    return [[WKUserScript alloc] initWithSource:[NSString stringWithFormat:@"%@%@", head, body]
                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                               forMainFrameOnly:YES];
}

WKUserScript *CKShieldUserScript(void) {
    static WKUserScript *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cached = CKShieldUserScriptWithDisabledHosts(nil);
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
                        if (([old hasPrefix:CKShieldIdentifierPrefix] || [old hasPrefix:@"clackium-shield-"]) && ![old isEqualToString:identifier]) {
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
