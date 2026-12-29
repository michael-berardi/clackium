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
#include "clackium_adclean.h"
#include "clackium_adhosts.h"
#include "clackium_youtube_ffi.h"

NS_ASSUME_NONNULL_BEGIN

static NSString *const CKShieldIdentifierPrefix = @"clackium-shield-v2-";

// Tier A: Ad networks, exchanges, header bidding, SSPs, DSPs, native chumboxes, popunders,
// anti-adblock vendors, and ad-verification/malvertising hosts. Blocked when third-party.
static NSArray<NSString *> *CKShieldAdHosts(void) {
    return @[
        // Google / Alphabet Ads
        @"doubleclick.net", @"googlesyndication.com", @"googleadservices.com", @"googletagservices.com",
        @"2mdn.net", @"adtrafficquality.google",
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
        @"betrad.com", @"brandmetrics.com", @"insticator.com", @"ex.co",
        // Found by loading ad-heavy news sites and reading what they request
        @"yellowblue.io", @"fastclick.net", @"the-ozone-project.com", @"optidigital.com", @"opti-digital.com",
        @"optable.co", @"id5-tech.io", @"outcomes.net", @"cdnbasket.net", @"cdnwidget.com", @"p-n.io",
        @"bulkanyon.bid", @"ltmsphrcl.net", @"stay22.com", @"lightboxcdn.com", @"thecontentserver.com", @"admantx.com",
        @"p7cloud.net", @"wknd.ai", @"durationmedia.net", @"fsrv.io", @"webcontentassessor.com", @"atmtd.com",
        @"t13.io", @"ad.gt", @"ntv.io", @"cpx.to", @"nexverse.ai", @"fwpixel.com", @"bmtrcs.com", @"clean.gg",
        @"hadronid.net", @"adnami.io", @"fireworkadservices1.com", @"ingage.tech", @"360yield.com", @"concert.io",
        @"ttdcdn.org", @"dv.tech", @"rapidedge.io", @"gamoshi.io", @"minutemedia-prebid.com", @"sparteo.com",
        @"ogury.com", @"tappx.com", @"adtelligent.com", @"adhese.com", @"adocean.pl", @"adspirit.de", @"adtarget.com.tr",
        @"between.digital", @"bliink.io", @"browsi.com", @"browsiprod.com", @"cadent.tv", @"connectad.io", @"cootlogix.com",
        @"exponential.com", @"flashb.id", @"adtng.com", @"holid.io", @"impactify.media", @"insurads.com",
        @"justpremium.com", @"mantisadnetwork.com", @"mfadsrvr.com", @"missena.io", @"openxcdn.net", @"optiads.org",
        @"orbsrv.com", @"publift.com", @"pubgalaxy.com", @"pubguru.com", @"pubnation.com", @"quantumdex.io", @"r2b2.cz",
        @"relevant-digital.com", @"showheroes.com", @"smilewanted.com", @"tagdeliver.com", @"truvid.com", @"undertone.net",
        @"valueimpression.com", @"venatusmedia.com", @"viads.com", @"viralize.tv", @"waardex.com", @"yieldbird.com",
        @"yieldkit.com", @"adnuntius.com", @"adtlgc.com", @"adsninja.ca", @"nativery.com", @"tynt.net",
        @"asadcdn.com", @"clarium.io", @"srvsynd.com", @"dns-finder.com", @"deeperdive.ai", @"delivrfy.cloud",
        @"creativecdn.com", @"teads-xo.com", @"bids.ws", @"script.ac", @"pluginsforyou.com", @"nerdyflair.com",
        @"naturaloval.com", @"splendidraven.org", @"content-loader.com", @"spadsync.com", @"panxo-sys.com",
        @"lhmos.com", @"mgaru.dev", @"mygaru.com", @"pbstck.com", @"insiad.com", @"snackly.co", @"channelexco.com",
        @"monetizationos.com", @"tblcontent.com", @"newzit.com", @"pubgw.yahoo.com", @"gcprivacy.id",
        @"trackonomics.net", @"videobyte.com", @"brightline.tv", @"blismedia.com", @"npttech.com",
        @"cmngrp.com", @"scalibur.io", @"nexx360.io", @"s-onetag.com", @"rtbwise.com", @"blogherads.com", @"themobianprebid.ai", @"aditude.io", @"fleskoran.xyz", @"btmessage.com", @"shopwindow-api-prod.tm-awx.com", @"ntvcld-a.akamaihd.net", @"prepareplanes.com", @"frugalfiestas.com", @"meowcustom.com", @"saladbarrel.com",
        @"qsearch-a.akamaihd.net", @"weatherfx.com", @"protectpool.com",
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
        @"getadmiral.com", @"admiralcdn.com", @"functionalclam.com", @"succeedscene.com",
        @"html-load.com", @"html-load.cc", @"error-report.com", @"worldrealize.com", @"puritytowers.com", @"ad-shield.io",
        @"blockthrough.com", @"pagefair.com", @"pagefair.net", @"uponit.com", @"cheqzone.com", @"clickcease.com",
        // Social & Platform Ad Endpoints
        @"ads-twitter.com", @"ads-api.twitter.com", @"ads-api.x.com", @"ads.twitter.com", @"ads.x.com",
        @"analytics.twitter.com", @"analytics.x.com", @"ads.linkedin.com", @"px.ads.linkedin.com", @"tr.linkedin.com",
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
        @"pos.baidu.com", @"cpro.baidu.com", @"hm.baidu.com",
        @"bat.bing.com"
    ];
}

// Tier B: Analytics, session replay, fingerprinting, cross-site DMPs, error-monitoring trackers,
// and device/OEM telemetry. Third-party only.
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
        // Found on the same sites
        @"newsroom.bi", @"tru.am", @"trueanthem.com", @"securedvisit.com", @"researchnow.com", @"jwpltx.com",
        @"tvpixel.com", @"ccgateway.net", @"wingify.net", @"mparticle.com", @"appboycdn.com", @"cxense.com",
        @"arcspan.com", @"tiktokw.us", @"permutive.app", @"sail-track.com", @"knotch.it", @"knotch-cdn.com", @"knotch.com",
        @"beacon.viafoura.io", @"launchpad.privacymanager.io", @"launchpad-wrapper.privacymanager.io",
        @"ats-wrapper.privacymanager.io", @"ats.rlcdn.com", @"snowplowanalytics.com",
        @"optimizely.com", @"dynamicyield.com", @"rudderlabs.com", @"rudderstack.com", @"zeotap.com", @"adentifi.com",
        @"audigent.com", @"captify.co.uk", @"cintnetworks.com", @"ownpage.fr", @"piwik.pro", @"plausible.io",
        @"tealiumiq.com", @"wunderkind.co", @"zqtk.net", @"cohesionapps.com",
        @"hightouch-events.com", @"usbrowserspeed.com", @"mczbf.com", @"3gl.net", @"appsflyersdk.com",
        @"wa.onelink.me", @"conviva.com", @"mediamelon.com", @"datazoom.io", @"mxpnl.com", @"kleekr.com",
        @"plausible.k-words.io", @"direct-events-collector.spot.im", @"pix.spot.im", @"metrics-logger.spot.im",
        @"rkdms.com", @"alocdn.com", @"experianmatch.info", @"trackcmp.net", @"wywrd.com", @"iteratehq.com",
        @"anonymised.io", @"collector.yahoo.net", @"fireworkanalytics.com", @"loki-ingest.fox.com",
        @"trafficguard.ai", @"fouanalytics.com", @"rezync.com", @"affilimate.io", @"affilimatejs.com", @"ocmthood.com", @"ocmtag.com", @"zdbb.net", @"commercial-analytics-collector.news.co.uk", @"bqstreamer.com", @"feliz.data.tm-awx.com", @"analytics-ingress-global.bitmovin.com",
        @"aim-tag.hcn.health",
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

// Every host blocked when third-party.
static NSArray<NSString *> *CKShieldAllHosts(void) {
    NSMutableOrderedSet<NSString *> *all = [NSMutableOrderedSet orderedSetWithArray:CKShieldAdHosts()];
    [all addObjectsFromArray:CKShieldTrackerHosts()];
    for (int i = 0; i < CK_ADHOST_COUNT; i++) [all addObject:@(CK_ADHOSTS[i])];
    return all.array;
}

static NSString *CKShieldHostFilter(NSString *host) {
    NSString *escaped = [NSRegularExpression escapedPatternForString:host];
    if ([host hasPrefix:@"["]) return [NSString stringWithFormat:@"^[^:]+://+%@[:/]", escaped];
    return [NSString stringWithFormat:@"^[^:]+://+([^:/]+\\.)?%@\\.?[:/]", escaped];
}

static NSArray<NSDictionary *> *CKShieldBaseRules(void) {
    NSMutableArray<NSDictionary *> *rules = [NSMutableArray array];
    void (^block)(NSDictionary *) = ^(NSDictionary *trigger) {
        [rules addObject:@{ @"trigger": trigger, @"action": @{ @"type": @"block" } }];
    };

    // 1. Third-party ad & tracker host blocklists (compiled into one C++ DFA by WebKit).
    for (NSString *host in CKShieldAllHosts()) {
        block(@{ @"url-filter": CKShieldHostFilter(host), @"load-type": @[ @"third-party" ] });
    }

    // 2. Third-party ad/tracker CNAME & subdomain prefix patterns (WebKit DFA forbids `|`, so emit one clean rule per prefix).
    NSArray<NSString *> *subRes = @[ @"script", @"image", @"raw", @"popup", @"media" ];
    for (NSString *pfx in @[
             @"ads", @"adserver", @"adservice", @"adclick", @"adtrack", @"adsystem", @"adtech",
             @"adx", @"prebid", @"bidder", @"smetrics", @"omtr", @"metrics-api", @"pixel",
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
             @"^[^:]+://+connect\\.facebook\\.net/([a-z_]+/)?fbevents\\.js$",
             @"^[^:]+://+connect\\.facebook\\.net/([a-z_]+/)?fbevents\\.js[?#]",
             @"^[^:]+://+t\\.co/i/adsct$", @"^[^:]+://+t\\.co/i/adsct[?#]",
             @"^[^:]+://+r\\.bing\\.com/fd/ls/",
             @"^[^:]+://+([^:/]+\\.)?facebook\\.com/tr[/?]",
             @"^[^:]+://+([^:/]+\\.)?sc-static\\.net/scevent",
             @"^[^:]+://+([^:/]+\\.)?yastatic\\.net/safeframe-bundles/"]) {
        block(@{ @"url-filter": filter, @"load-type": @[ @"third-party" ] });
    }

    // 4. EasyList-grade ad script & banner filename patterns (scripts/images/raw only — never documents/CSS).
    NSArray<NSString *> *adRes = @[ @"script", @"image", @"raw", @"media" ];
    void (^blockAdResource)(NSString *) = ^(NSString *filter) {
        block(@{ @"url-filter": filter, @"load-type": @[ @"third-party" ], @"resource-type": adRes });
    };
    // WebKit's URL filters don't support alternation. Emit the end and query/fragment cases separately.
    void (^blockAdFilename)(NSString *) = ^(NSString *filename) {
        NSString *filter = [@"^[^:]+://+[^/?#]+/([^?#]*/)?" stringByAppendingString:filename];
        blockAdResource([filter stringByAppendingString:@"$"]);
        blockAdResource([filter stringByAppendingString:@"[?#]"]);
    };
    for (NSString *name in @[ @"ads", @"pagead", @"adserver", @"popunder", @"prebid", @"prebid\\.min", @"gpt" ]) {
        blockAdFilename([name stringByAppendingString:@"\\.js"]);
    }
    for (NSString *path in @[
             @"/ads/ads", @"/ads/pagead", @"/pagead/js/", @"/pagead/html/", @"/pagead/ads",
             @"/pagead/interaction/", @"/pagead/viewthroughconversion/", @"/gampad/ads" ]) {
        blockAdResource([@"^[^:]+://+[^/?#]+" stringByAppendingString:path]);
    }
    blockAdFilename(@"ads/banner");
    for (NSString *banner in @[
             @"ads/banner", @"pr_advertising_ads_banner", @"advertising_ads_banner", @"ads_banner", @"ad_banner",
             @"banner_ad", @"flash[_-]banner", @"gif[_-]banner", @"static[_-]banner" ]) {
        blockAdFilename([banner stringByAppendingString:@"\\.[a-z]+"]);
    }

    // 5. First-party ad & telemetry endpoints on major sites (carefully scoped so logins & playback stay 100% intact).
    for (NSString *host in @[
             @"fls-na.amazon.com", @"fls-eu.amazon.com", @"unagi-na.amazon.com", @"unagi.amazon.com",
             @"device-metrics-us.amazon.com", @"device-metrics-us-2.amazon.com",
             @"smetrics.cnn.com", @"smetrics.foxnews.com", @"smetrics.forbes.com", @"smetrics.espn.com",
             @"et.nytimes.com", @"pixiedust.buzzfeed.com", @"t.marketwatch.com", @"sac.the-sun.com", @"ads.the-sun.com",
             @"udc.yahoo.com", @"geo.yahoo.com", @"aamt.nbcnews.com", @"fpa-events.nbcnews.com", @"fpa-cdn.nbcnews.com",
             @"mparticle.weather.com", @"permutive.businessinsider.com", @"prebid-cache.ads.dailymail.com",
             @"crta.dailymail.com", @"t.dailymail.co.uk", @"ted.dailymail.co.uk", @"ads.nypost.com", @"apcdp.apnews.com",
             @"reporting-api.gannettinnovation.com", @"ophan.theguardian.com",
             @"ads-api.x.com", @"ads.x.com", @"ads-api.twitter.com", @"ads.twitter.com",
             @"px.ads.linkedin.com", @"ads.linkedin.com", @"ponf.linkedin.com" ]) {
        block(@{ @"url-filter": CKShieldHostFilter(host), @"resource-type": @[ @"image", @"script", @"raw" ] });
    }
    for (NSString *path in @[ @"api/stats/ads", @"api/stats/qoe.*adformat=", @"pagead/", @"ptracking", @"get_midroll_", @"youtubei/v1/log_event" ]) {
        block(@{
            @"url-filter": [@"^[^:]+://+([^:/]+\\.)?youtube\\.com/" stringByAppendingString:path],
            @"resource-type": adRes
        });
    }
    for (NSString *filter in @[
             @"^[^:]+://+([^:/]+\\.)?reddit\\.com/svc/shreddit/events",
             @"^[^:]+://+([^:/]+\\.)?x\\.com/i/api/1\\.1/jot/",
             @"^[^:]+://+([^:/]+\\.)?twitter\\.com/i/api/1\\.1/jot/",
             @"^[^:]+://+([^:/]+\\.)?x\\.com/i/api/1\\.1/promoted_content/",
             @"^[^:]+://+([^:/]+\\.)?twitter\\.com/i/api/1\\.1/promoted_content/",
             @"^[^:]+://+([^:/]+\\.)?x\\.com/[^?#]*/videoads/",
             @"^[^:]+://+([^:/]+\\.)?twitter\\.com/[^?#]*/videoads/",
             @"^[^:]+://+([^:/]+\\.)?linkedin\\.com/li/track",
             @"^[^:]+://+([^:/]+\\.)?developer\\.mozilla\\.org/pong/get",
             @"^[^:]+://+([^:/]+\\.)?developer\\.mozilla\\.org/pimg/"]) {
        block(@{ @"url-filter": filter, @"resource-type": adRes });
    }
    for (NSString *filter in @[
             @"^[^:]+://+([^:/]+\\.)?linkedin\\.com/tscp-serving/",
             @"^[^:]+://+([^:/]+\\.)?linkedin\\.com/ad/start"]) {
        block(@{ @"url-filter": filter, @"resource-type": @[ @"image", @"script", @"raw", @"media", @"document" ] });
    }

    // Real-time bidding, cookie syncing and analytics that a site proxies through its own domain.
    // These paths have no other use, so the host does not matter.
    for (NSString *path in @[
             @"/openrtb2?/", @"/openrtb/2", @"/cookie_sync", @"/usersync", @"/ga-audiences", @"/ccm/collect", @"/g/collect\\?",
             @"/b/ss/[^/]+/[0-9]+/", @"/pagead/1p-", @"/i/adsctp?[?#]" ]) {
        block(@{ @"url-filter": [@"^[^:]+://+[^/?#]+[^?#]*" stringByAppendingString:path], @"resource-type": adRes });
    }
    // Prebid builds carry a hash or site name, and are often served first-party.
    block(@{ @"url-filter": @"^[^:]+://+[^/?#]+/[^?#]*prebid[^/?#]*\\.js", @"resource-type": @[ @"script" ] });

    // Ad code moves between hosts faster than any host list. What it asks for stays the same, so match that.
    NSArray<NSString *> *syncRes = @[ @"image", @"script", @"raw", @"media", @"document" ];
    void (^blockThird)(NSString *, NSArray<NSString *> *) = ^(NSString *filter, NSArray<NSString *> *types) {
        block(@{ @"url-filter": filter, @"load-type": @[ @"third-party" ], @"resource-type": types });
    };
    // Subdomains named for bidding, cookie syncing or click tracking.
    for (NSString *name in @[
             @"sync", @"csync", @"usersync", @"cookiesync", @"cookie-sync", @"idsync", @"id-sync", @"adsync", @"rtb", @"dsp", @"ssp",
             @"trk", @"track", @"tracker", @"tracking", @"pxl", @"px", @"bid", @"bids", @"bidding", @"prebid-server",
             @"impression", @"impressions", @"vast" ]) {
        blockThird([NSString stringWithFormat:@"^[^:]+://+%@\\.[^/]+\\.[^/]+/", name], syncRes);
    }
    for (NSString *name in @[
             @"sync", @"usersync", @"csync", @"rtb", @"pbs", @"prebid", @"ssp", @"dsp", @"bidder", @"adserver", @"tracking", @"pixel" ]) {
        blockThird([NSString stringWithFormat:@"^[^:]+://+%@-[^./]+\\.[^/]+/", name], syncRes);
    }
    for (NSString *path in @[
             @"/usersync", @"/user-sync", @"/user_sync", @"/usync", @"/cksync", @"/cookiesync", @"/cookie-sync", @"/cookie_sync",
             @"/idsync", @"/getuid\\?", @"/setuid\\?", @"/psync", @"/bsync", @"/pixelsync", @"/usermatch", @"/openrtb", @"/ortb/",
             @"/prebid", @"/pixel\\.gif", @"/pixel\\.png", @"/pixel\\?", @"/vast\\?", @"/vpaid", @"/imp\\?", @"/impression\\?",
             @"/beacon\\.js" ]) {
        blockThird([@"^[^:]+://+[^/?#]+[^?#]*" stringByAppendingString:path], syncRes);
    }
    // Privacy strings of the ad industry. Frames are left alone: embedded players carry them too.
    blockThird(@"^[^?#]*\\?[^#]*gdpr_consent=", adRes);
    blockThird(@"^[^?#]*\\?[^#]*gpp_sid=", adRes);
    blockThird(@"^[^?#]*\\?[^#]*us_privacy=", @[ @"image" ]);
    blockThird(@"^[^?#]*\\?[^#]*\\$\\{?gdpr", syncRes);
    // Measurement that sites serve from their own domain.
    for (NSString *path in @[
             @"/com\\.snowplowanalytics\\.", @"/ee/([^/]+/)?v[0-9]+/interact", @"/DG/DEFAULT/rest/", @"/g/uids\\?", @"/prebid-event",
             @"/logevent/putrecords", @"/i/jot/", @"/pbjs/", @"/prebid/", @"/cdn-cgi/rum", @"/akam/[0-9]+/pixel_", @"/gtm\\.js\\?",
             @"/gtm\\.js$", @"/gtag/js\\?", @"/gtag/js$", @"/blaize/datalayer", @"/i/adsctp?$", @"/pagead/", @"/rmkt/collect",
             @"/youtubei/v1/log_event", @"/jsstore/a/[a-z0-9]+/ge\\.js" ]) {
        block(@{ @"url-filter": [@"^[^:]+://+[^/?#]+[^?#]*" stringByAppendingString:path], @"resource-type": adRes });
    }
    block(@{ @"url-filter": @"^[^:]+://+[^/?#]+[^?#]*/service_worker/[^?#]*/sw_iframe\\.html", @"resource-type": syncRes });
    for (NSString *filter in @[
             @"^[^:]+://+sli\\.[^/]+/baker", @"^[^:]+://+smetrics\\.[^/]+/", @"^[^:]+://+sstats\\.[^/]+/", @"^[^?#]*\\?[^#]*d_visid_ver=" ]) {
        block(@{ @"url-filter": filter, @"resource-type": adRes });
    }
    // Ad and tracking parts of hosts that are otherwise needed.
    for (NSString *part in @[
             @"redditstatic\\.com/ads/", @"pinimg\\.com/ct/", @"jwpcdn\\.com/[^?#]*/gapro\\.js", @"play\\.google\\.com/log",
             @"temu\\.com/api/adx/", @"ketchcdn\\.com/web/v[0-9]+/log", @"spot\\.im/ad/", @"choices\\.trustarc\\.com/cap",
             @"choices-or\\.trustarc\\.com/cap", @"referrer\\.disqus\\.com/" ]) {
        blockThird([@"^[^:]+://+([^/?#]+\\.)?" stringByAppendingString:part], syncRes);
    }
    // Security-policy reports only tell the site what a page tried to load.
    block(@{ @"url-filter": @".*", @"load-type": @[ @"third-party" ], @"resource-type": @[ @"csp-report" ] });
    // Google's "sign in" prompt that covers the page by itself. The button a reader clicks is a different address.
    blockThird(@"^[^:]+://+accounts\\.google\\.com/gsi/iframe/select", @[ @"document" ]);

    // Publishers keep the pictures of their own videos with this ad company. The player and its ads stay blocked.
    [rules addObject:@{ @"trigger": @{ @"url-filter": @"^https://video\\.primis\\.tech/uploads/[^?#]*\\.jpg", @"resource-type": @[ @"image" ] },
                        @"action": @{ @"type": @"ignore-previous-rules" } }];

    // 6. Universal native CSS cosmetic filtering (applied in WebKit C++ before first paint).
    // Leave consent and login UI intact. Overlay suppression needs live content and lock checks.
    NSString *selectors = [@[
        // AdSense, GPT, SafeFrame, AMP, Prebid, Exchanges
        @"ins.adsbygoogle", @"[id^=\"google_ads_iframe\"]", @"[id^=\"div-gpt-ad\"]", @"[data-google-query-id]",
        @"[data-ad-slot]", @"[data-ad-unit]", @"[data-ad-region]", @"[data-ad-name]",
        @"[data-testid=\"ad-unit\"]", @"[data-testid=\"ad-slot\"]",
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
        // Generic layout and banner classes need live checks for content and controls.
        @"[class^=\"AdSlot\"]", @".ad-300x250", @".ad-728x90", @"[data-ad=\"true\"]",
        // Google One Tap: the prompt only. A site's own sign-in button stays.
        @"#credential_picker_container", @"#credential_picker_iframe", @"iframe[src*=\"accounts.google.com/gsi/iframe/select\"]",
        @"img[src*=\"_ads_banner\"]", @"img[src*=\"/banners/pr_advertising\"]",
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
        @".side-placement", @".placement-container"
    ]);
    for (NSString *host in @[ @"bbc.com", @"bbc.co.uk" ]) {
        hideOn(host, @[ @"[data-testid^=\"dotcom-\"]", @"[id^=\"dotcom-\"]", @".bbccom_advert", @".bbccom_slot", @"#subliminal-banner", @"[data-testid=\"subliminal-banner\"]" ]);
    }
    hideOn(@"linkedin.com", @[
        @"[data-ad-banner]", @".ad-banner-container", @"section.ad-banner-container", @"iframe[title=\"advertisement\" i]", @".promoted-job-card"
    ]);
    hideOn(@"theverge.com", @[
        @".duet--ad", @"[class*=\"duet--ad\"]", @".m-ad", @"[class*=\"m-ad__\"]",
        @".c-ad", @".ad-top-banner", @".l-header-ad", @"[data-chorus-optimize-field=\"ad\"]"
    ]);
    hideOn(@"cnn.com", @[
        @".ad-slot-header", @".ad-slot-header__wrapper", @".ad-slot-header__container",
        @".ad-slot_redesign", @"[class*=\"ad-slot\"]", @"[data-ad-label-text]",
        @".header__ad", @".layout__ad-wrapper", @"[class*=\"ad-slot-rail\"]", @".ad-slot-rail",
        @"[data-ad-name]", @".ad-feedback", @".ad-label"
    ]);
    hideOn(@"npr.org", @[
        @".ad-wrap", @".ad-config", @"[id^=\"ad-standard\"]", @"[id^=\"ad-backstage\"]",
        @".sponsor-message", @"[class*=\"sponsor-message\"]", @"[aria-label=\"Sponsor Message\"]"
    ]);
    hideOn(@"techcrunch.com", @[
        @".ad-unit", @".ad-unit__ad", @".ad-slot-container",
        @".wp-block-tc-ads-ad-slot", @"[class*=\"wp-block-tc-ad\"]", @"[class*=\"ad-unit--\"]"
    ]);
    for (NSString *host in @[ @"wired.com", @"newyorker.com", @"vanityfair.com", @"gq.com", @"vogue.com",
                              @"pitchfork.com", @"bonappetit.com", @"architecturaldigest.com", @"arstechnica.com" ]) {
        hideOn(host, @[
            @".ad--hero", @".should-hold-space", @"[class*=\"PersistentTopAd\"]",
            @"[class*=\"ConsumerMarketingUnit\"]", @"[data-testid=\"AdWrapper\"]", @".ad-in-content"
        ]);
    }
    hideOn(@"yahoo.com", @[
        @"[class*=\"cls-ad-\"]", @"[id^=\"myads\"]", @"[id^=\"sda-\"]", @".gemini-ad",
        @"[data-test-locator=\"stream-item-ad\"]", @"li.list-none:not(:has(a)):has(> div > .group.inset-0:empty)", @"[class*=\"ad-slot\"]", @".caas-da", @".darla-ad"
    ]);
    hideOn(@"forbes.com", @[
        @"#fcac", @"fbs-ad", @".fbs-ad", @"[class*=\"fbs-ad\"]", @".top-ad-container",
        @".ad-rail", @"[data-test=\"top-ad\"]", @".ntv-ad", @".brandvoice-ad"
    ]);
    hideOn(@"theguardian.com", @[
        @"[data-testid=\"engagement-banner\"]", @".site-message--epic", @".contributions-banner",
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
        @".ad-h-250", @".ad-h-90", @".ad-rail",
        @".sticky-ad", @".header-ad", @".pre-content .ad"
    ]);
    hideOn(@"espn.com", @[
        @".ad-slot", @".ad-300", @".ad-728", @".ad-slot-overlay",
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
        @"[class*=\"AdUnit\"]", @"[data-module=\"Ad\"]", @".PageBuilder-ad"
    ]);
    hideOn(@"usatoday.com", @[ @".gnt_x", @".gnt_ad", @".gnt_tb", @".gnt_flp", @"[class*=\"ad-slot\"]" ]);
    hideOn(@"dailymail.co.uk", @[ @".mol-ads", @".billboard-ad", @".top-ads-container" ]);
    hideOn(@"fandom.com", @[ @".fandom-sticky-header__ad", @".top-ads-container", @".gpt-ad", @".ad-slot-placeholder" ]);
    hideOn(@"reddit.com", @[
        @"shreddit-ad-post", @"shreddit-comments-page-ad", @"shreddit-dynamic-ad-link", @"shreddit-comment-tree-ad",
        @"shreddit-async-loader[bundlename^=\"ad_\"]", @"shreddit-async-loader[bundlename*=\"_ad_\"]",
        @"shreddit-async-loader[bundlename$=\"_ad\"]", @"shreddit-async-loader[bundlename=\"ad-slot\"]",
        @"shreddit-async-loader[bundlename=\"ad_events_tracker\"]",
        @".promotedlink", @"[data-testid=\"ad-post\"]", @"faceplate-tracker[source=\"ads\"]"
    ]);
    hideOn(@"youtube.com", @[
        @"ytd-ad-slot-renderer", @"ytd-rich-item-renderer:has(ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-display-ad-renderer,ytd-promoted-sparkles-web-renderer)",
        @"ytd-promoted-sparkles-web-renderer", @"ytd-promoted-video-renderer",
        @"ytd-display-ad-renderer", @"ytd-banner-promo-renderer", @"ytd-statement-banner-renderer",
        @"ytd-in-feed-ad-layout-renderer", @"ytd-brand-video-shelf-renderer",
        @"ytd-companion-slot-renderer", @"ytd-action-companion-ad-renderer",
        @"ytd-merch-shelf-renderer", @"#masthead-ad",
        @".ytp-ad-overlay-container", @".ytp-ad-message-container"
    ]);
    hideOn(@"latimes.com", @[@".google-dfp-ad-wrapper", @"[data-ad-dynamic-height=\"true\"]"]);
    hideOn(@"webmd.com", @[@"#hp-ad-container"]);
    hideOn(@"google.com", @[
        @"#tads", @"#tadsb", @"#tvcap", @"#bottomads", @".uEierd", @"#rhs .commercial-unit-desktop-rhs", @"[data-text-ad]",
        @".commercial-unit-desktop-top", @".pla-unit"
    ]);
    hideOn(@"amazon.com", @[
        @"[data-component-type=\"sp-sponsored-result\"]", @"[data-component-type=\"sbv-video-single-product\"]", @".AdHolder",
        @"[cel_widget_id^=\"MAIN-TOP_BANNER_CLOUD\"]", @"[id^=\"ape_\"]", @".s-widget-sponsored-product"
    ]);
    hideOn(@"linkedin.com", @[
        @".ad-banner-container", @"section.ad-banner-container", @".ad-banner", @"[data-ad-banner]",
        @"[componentkey*=\"urn:li:sponsoredContentV2\"]", @"[data-sponsored-tracking-url]",
        @"article[data-is-sponsored=\"true\"]", @"li[data-is-sponsored=\"true\"]",
        @"iframe[componentkey$=\"_ad\"]", @"iframe[title=\"Advertisement\"]", @"iframe[title=\"advertisement\"]",
        @"iframe.ad-banner"
    ]);
    for (NSString *xHost in @[ @"x.com", @"twitter.com" ]) {
        hideOn(xHost, @[
            @"a[href*=\"src=promoted_trend_click\"]", @"[data-href*=\"src=promoted_trend_click\"]",
            @".promoted-account"
        ]);
    }
    hideOn(@"adblock-tester.com", @[
        @"img[src*=\"pr_advertising_ads_banner\"]", @"[class*=\"promo\"]"
    ]);

    return rules;
}

// Lowercase ASCII (punycode) host without "www.", or nil if unusable.
NSString * _Nullable CKShieldNormalizeHost(NSString *host) {
    NSString *h = [host stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if ([h hasPrefix:@"*."]) h = [h substringFromIndex:2];
    if (!h.length || [h rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*/?#@\\"]].location != NSNotFound) return nil;
    // NSURL.host can return an unbracketed IPv6 literal; location.hostname is bracketed.
    if (![h hasPrefix:@"["] && [h componentsSeparatedByString:@":"].count > 2) h = [NSString stringWithFormat:@"[%@]", h];
    NSURL *parsed = [NSURL URLWithString:[@"http://" stringByAppendingString:h]];
    h = parsed.host.lowercaseString;
    if ([h containsString:@":"] && ![h hasPrefix:@"["]) h = [NSString stringWithFormat:@"[%@]", h];
    if ([h hasPrefix:@"www."]) h = [h substringFromIndex:4];
    if ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];
    if (!h.length || ![h canBeConvertedToEncoding:NSASCIIStringEncoding]) return nil;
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
    static NSUInteger count;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ count = CKShieldBaseRules().count; });
    return count;
}

NSURL *CKShieldStripURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return url;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    NSString *query = parts.percentEncodedQuery;
    if (query.length == 0) return url;
    NSString *host = CKShieldNormalizeHost(url.host ?: @"") ?: @"";
    // This entry point also handles direct loads, outside navigation policy.
    // An auth/redirect target or signed query must be preserved as a whole.
    static NSSet<NSString *> *tracking, *protectedKeys, *protectedPaths, *protectedHosts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        protectedKeys = [NSSet setWithArray:[@"sig signature x-amz-signature x-goog-signature x-ms-signature key-pair-id policy "
                                               @"hmac hash signed token access_token id_token auth_token oauth_signature code "
                                               @"state redirect redirect_uri redirect_url return_url returnurl response_type client_id "
                                               @"samlrequest samlresponse relaystate midsig" componentsSeparatedByString:@" "]];
        protectedPaths = [NSSet setWithArray:[@"auth authenticate authentication authorize authorization oauth oauth2 oauth2.0 login log-in "
                                                @"signin sign-in sso saml callback redirect redirect_uri redirector logout signup sign-up "
                                                @"account accounts session checkout payment payments reset-password" componentsSeparatedByString:@" "]];
        protectedHosts = [NSSet setWithArray:[@"accounts.google.com appleid.apple.com login.microsoftonline.com t.co" componentsSeparatedByString:@" "]];
        tracking = [NSSet setWithArray:@[
            @"_ga", @"_gac", @"_gl", @"_hsenc", @"_hsmi", @"_kx",
            @"cmpid", @"dclid", @"epik", @"fb_action_ids", @"fb_action_types", @"fb_ref",
            @"fb_source", @"fbclid", @"gad_campaignid", @"gad_source", @"gbraid", @"gclid",
            @"gclsrc", @"guccounter", @"guce_referrer", @"guce_referrer_sig", @"icid", @"igsh",
            @"igshid", @"li_fat_id", @"mc_cid", @"mc_eid", @"mkt_tok", @"msclkid",
            @"ncid", @"oly_anon_id", @"oly_enc_id", @"rb_clickid", @"s_cid", @"s_kwcid",
            @"sc_cid", @"srsltid", @"ttclid", @"twclid", @"vero_conv", @"vero_id",
            @"wbraid", @"wickedid", @"wickedsource", @"yclid", @"ymclid", @"ysclid",
            @"zanpid",
        ]];
    });
    if (!host.length || parts.user || parts.password || [protectedHosts containsObject:host]) return url;
    for (NSString *segment in [parts.path.lowercaseString componentsSeparatedByString:@"/"]) {
        NSString *name = [segment componentsSeparatedByString:@";"].firstObject.stringByDeletingPathExtension;
        if ([protectedPaths containsObject:segment] || [protectedPaths containsObject:name]) return url;
    }
    BOOL isLI = [host isEqualToString:@"linkedin.com"] || [host hasSuffix:@".linkedin.com"];
    BOOL isX = [host isEqualToString:@"x.com"] || [host hasSuffix:@".x.com"] || [host isEqualToString:@"twitter.com"] || [host hasSuffix:@".twitter.com"];
    BOOL isYT = [host isEqualToString:@"youtube.com"] || [host hasSuffix:@".youtube.com"] || [host isEqualToString:@"youtu.be"] || [host hasSuffix:@".youtu.be"];
    BOOL isSpot = [host isEqualToString:@"spotify.com"] || [host hasSuffix:@".spotify.com"];
    // Filter the encoded pairs so kept parameters stay byte-for-byte.
    NSArray<NSString *> *pairs = [query componentsSeparatedByString:@"&"];
    NSMutableArray<NSString *> *kept = [NSMutableArray arrayWithCapacity:pairs.count];
    for (NSString *pair in pairs) {
        NSString *name = [pair componentsSeparatedByString:@"="].firstObject;
        name = (name.stringByRemovingPercentEncoding ?: name).lowercaseString;
        if ([protectedKeys containsObject:name]) return url;
        if (isLI && ([name isEqualToString:@"trk"] || [name isEqualToString:@"trkinfo"] || [name isEqualToString:@"trkemail"])) continue;
        if (isX && ([name isEqualToString:@"ref_src"] || [name isEqualToString:@"ref_url"])) continue;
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
        NSArray<NSString *> *sorted = [CKShieldAllHosts() sortedArrayUsingSelector:@selector(compare:)];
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

    char *ytBundleRaw = ck_yt_ffi_bundle_json();
    NSString *ytBundleJSON = ytBundleRaw ? [[NSString alloc] initWithBytesNoCopy:ytBundleRaw length:strlen(ytBundleRaw) encoding:NSUTF8StringEncoding freeWhenDone:YES] : @"{}";
    if (!ytBundleJSON.length) ytBundleJSON = @"{}";

    NSString *head = [NSString stringWithFormat:
        @"(function(){'use strict';try{"
        @"if(window.__clackiumShieldDisabled===true)return;"
        @"var D=%@;"
        @"var curH=(location.hostname||'').toLowerCase().replace(/^www\\./,'').replace(/\\.$/,'');"
        @"for(var di=0;di<D.length;di++){if(curH===D[di]||curH.endsWith('.'+D[di])){window.__clackiumShieldDisabled=true;return;}}"
        @"var T=%@;"
        @"var YB=%@;",
        disabledJSON, CKShieldAllBlockedHostsJSON(), ytBundleJSON];

    NSString *body = @""
        "var off=function(){return window.__clackiumShieldDisabled===true};"
        "var count=0,lastPosted=0;"
        "var post=function(){if(count===lastPosted)return;lastPosted=count;try{window.webkit?.messageHandlers?.clackiumShield?.postMessage({blocked:count})}catch(e){}};"

        // ---- 1. Anti-Adblock Defusal & Safe Scriptlet Stubs (zero breakage on blocked scripts) ----
        "try{window.canRunAds=true;window.isAdBlockActive=false;window.adblock=false;window.adBlockDetected=false;window.noBlocker=true;}catch(e){}"
        "if(window.adsbygoogle===undefined)window.adsbygoogle=[];"
        // Pages call parts of the ad API that no list keeps up with, and one missing method can take
        // a whole React page down. Unknown methods answer with the same quiet object. Readiness
        // flags stay undefined, so nothing here claims that a real ad library loaded.
        "var quiet=function(o){return new Proxy(o,{get:function(t,k,r){"
            "if(k in t||typeof k!=='string'||/^(then|toJSON|apiReady|pubadsReady|_.*|.*Ready|.*Loaded)$/.test(k))return t[k];"
            "return function(){return r;};"
        "}});};"
        "if(window.googletag===undefined){"
            "var chain=function(){return this;},empty=function(){return [];},noop=function(){},yes=function(){return true;};"
            "var targeting=function(){"
                "var t=new Map();"
                "return {setTargeting:function(k,v){t.set(k,[].concat(v).map(String));return this;},"
                    "clearTargeting:function(k){if(k===undefined)t.clear();else t.delete(k);return this;},"
                    "getTargeting:function(k){return (t.get(k)||[]).slice();},getTargetingKeys:function(){return Array.from(t.keys());},"
                    "setConfig:chain,getConfig:function(){return {};},setCategoryExclusion:chain,clearCategoryExclusions:chain,"
                    "getCategoryExclusions:empty,getAttributeKeys:empty,get:function(){return null;},set:chain};"
            "};"
            "var slot=function(path,sizes,id){return quiet(Object.assign(targeting(),{"
                "addService:chain,setCollapseEmptyDiv:chain,defineSizeMapping:chain,setClickUrl:chain,setSafeFrameConfig:chain,"
                "setForceSafeFrame:chain,getSlotElementId:function(){return id||'';},getAdUnitPath:function(){return path||'';},"
                "getSizes:empty,getServices:empty,getResponseInformation:function(){return null;}"
            "}));};"
            "var initialDisabled=false;"
            "var service=quiet(Object.assign(targeting(),{enableSingleRequest:yes,collapseEmptyDivs:yes,refresh:noop,clear:yes,"
                "addEventListener:chain,removeEventListener:chain,setPrivacySettings:chain,enableAsyncRendering:yes,setCentering:chain,"
                "setPublisherProvidedId:chain,setLocation:chain,setCookieOptions:chain,setSafeFrameConfig:chain,setForceSafeFrame:chain,"
                "getSlots:empty,disableInitialLoad:function(){initialDisabled=true;},isInitialLoadDisabled:function(){return initialDisabled;}}));"
            "var pub=function(){return service;};"
            // Drain callbacks independently without claiming that a real ad API is ready.
            "window.googletag=quiet({cmd:{push:function(...callbacks){"
                "for(var f of callbacks)if(typeof f==='function')try{f();}catch(err){console.warn('Ad callback failed',err);}"
                "return 0;"
            "}},pubads:pub,companionAds:pub,content:pub,defineSlot:slot,defineOutOfPageSlot:function(path,id){return slot(path,[],id);},"
                "sizeMapping:function(){return {addSize:chain,build:empty};},setConfig:noop,getConfig:function(){return {};},"
                "enableServices:noop,display:noop,destroySlots:yes,secureSignalProviders:{push:noop,clearAllCache:noop},"
                "enums:{OutOfPageFormat:{},TrafficSource:{}}});"
        "}"
        "if(window.apstag===undefined){"
            "window.apstag=quiet({init:function(){},fetchBids:function(cfg,cb){try{if(typeof cb==='function')setTimeout(function(){cb([])},0)}catch(e){}},"
            "setDisplayBids:function(){},targetingKeys:function(){return[]},renderImp:function(){},_Q:[]});}"
        "if(window.pbjs===undefined){"
            "window.pbjs=quiet({que:{push:function(f){try{if(typeof f==='function')f()}catch(e){}}},cmd:{push:function(f){try{if(typeof f==='function')f()}catch(e){}}},"
            "addAdUnits:function(){},removeAdUnit:function(){},setConfig:function(){},setTargetingForGPTAsync:function(){},"
            "requestBids:function(o){try{if(o&&typeof o.bidsBackHandler==='function')setTimeout(function(){o.bidsBackHandler({})},0)}catch(e){}},"
            "getBidResponses:function(){return{}},getHighestCpmBids:function(){return[]},onEvent:function(){},offEvent:function(){},adUnits:[]});}"
        // Leave consent APIs and their bootstrap queues to the page's actual CMP.
        "if(window.admiral===undefined)window.admiral=function(){};"
        "if(window.gtag===undefined){window.dataLayer=window.dataLayer||[];window.gtag=function(){try{var a=arguments[2];if(a&&typeof a.event_callback==='function')setTimeout(a.event_callback,0)}catch(e){}};}"
        "if(window.ga===undefined){var _ga=function(){try{var last=arguments[arguments.length-1];if(last&&typeof last.hitCallback==='function')setTimeout(last.hitCallback,0)}catch(e){}};_ga.q=[];_ga.l=+new Date;window.ga=_ga;}"
        "if(window.fbq===undefined){var _fb=function(){};_fb.queue=[];_fb.loaded=true;_fb.version='2.0';window.fbq=_fb;}"
        "if(window.twq===undefined)window.twq=function(){};"
        "if(window.ttq===undefined)window.ttq=quiet({track:function(){},page:function(){},identify:function(){},load:function(){}});"
        "if(window.pintrk===undefined)window.pintrk=function(){};"
        "if(window.uetq===undefined)window.uetq=[];"
        "if(window.obApi===undefined)window.obApi=function(){};"
        "if(window._taboola===undefined)window._taboola=[];"
        "if(window.COMSCORE===undefined)window.COMSCORE=quiet({beacon:function(){}});"

        // ---- 2. Tracker Beacon Blocking, Link Ping Stripping & Blocked Resource Accounting ----
        "var TS=new Set(T);"
        "var matchT=function(h){var p=(h||'').toLowerCase();while(p){if(TS.has(p))return p;var i=p.indexOf('.');if(i<0)break;p=p.slice(i+1);}return '';};"
        "var under=function(h,d){return h===d||h.endsWith('.'+d)};"
        "var isBlockedHost=function(urlStr){try{var u=new URL(urlStr,document.baseURI);var h=u.hostname.toLowerCase();var d=matchT(h);"
        "if(d&&!under(location.hostname.toLowerCase(),d))return true;"
        "if(!under(h,curH)&&/^(ads|adserver|adservice|adclick|adtrack|adsystem|adtech|adx|prebid|bidder|smetrics|omtr|metrics-api|pixel|beacon|telemetry|analytics-api)\\./.test(h))return true;}catch(e){}return false;};"
        "var send=navigator.sendBeacon;"
        "if(typeof send==='function'){navigator.sendBeacon=function(url,data){"
            "try{if(!off()&&isBlockedHost(url)){count++;post();return true}}catch(e){}"
            "return send.apply(navigator,arguments)}};"
        // Strip hyperlink auditing `ping` attributes on click (privacy protection).
        "try{document.addEventListener('click',function(ev){var a=ev.target&&ev.target.closest?ev.target.closest('a[ping]'):null;if(a&&!off())a.removeAttribute('ping');},true);}catch(e){}"
        // Count network-blocked ad/tracker script/img/iframe resources accurately for the Shield badge.
        "try{window.addEventListener('error',function(ev){var t=ev&&ev.target;if(off()||!t||t===window)return;"
        "var u=t.src||t.href||'';if(u&&isBlockedHost(u)){count++;post();}},true);}catch(e){}"

        // ---- 3. YouTube uBlock-Parity Ad Shield & SponsorBlock Bridge (strictly scoped to youtube.com) ----
        "var isYT=under(curH,'youtube.com');"
        "if(isYT){"
            // Rules & SponsorBlock config computed natively in Clack (clackium_youtube.cl) with live uAssets sync.
            "var ytR=(YB&&YB.rules)||{};"
            "var sbCfg=(YB&&YB.sponsorblock)||{enabled:true,showNotice:true};"
            "var adKeys=Array.isArray(ytR.adKeys)&&ytR.adKeys.length?ytR.adKeys:['adPlacements','playerAds','adSlots','adBreakHeartbeatParams','adBreaks','adParams','adSafetyReason','adThrottling','legacyImportant'];"
            "var repKeys=Array.isArray(ytR.replaceKeys)&&ytR.replaceKeys.length?ytR.replaceKeys:['adPlacements','adSlots','playerAds'];"
            "var adRenderers=Array.isArray(ytR.adRenderers)&&ytR.adRenderers.length?ytR.adRenderers:['adSlotRenderer','promotedSparklesWebRenderer','promotedSparklesTextSearchRenderer','promotedVideoRenderer','displayAdRenderer','inFeedAdLayoutRenderer','brandVideoShelfRenderer','brandVideoSingletonRenderer','bannerPromoRenderer','statementBannerRenderer','mealbarPromoRenderer','primetimePromoRenderer','compactPromotedItemRenderer','compactPromotedVideoRenderer','searchPyvRenderer','videoDisplayFullButtonedRenderer'];"
            "var adElems=Array.isArray(ytR.adElements)&&ytR.adElements.length?ytR.adElements:['ytd-ad-slot-renderer','ytd-in-feed-ad-layout-renderer','ytd-display-ad-renderer','ytd-promoted-sparkles-web-renderer','ytd-promoted-sparkles-text-search-renderer','ytd-promoted-video-renderer','ytd-banner-promo-renderer','ytd-statement-banner-renderer','ytd-brand-video-shelf-renderer','ytd-brand-video-singleton-renderer','ytd-companion-slot-renderer','ytd-action-companion-ad-renderer','ytd-primetime-promo-renderer','ytd-enforcement-message-view-model','ytm-ad-slot-renderer','ytm-promoted-sparkles-web-renderer','ytm-promoted-video-renderer','ytm-companion-ad-renderer'];"
            "var neverHide=new Set(Array.isArray(ytR.neverHide)?ytR.neverHide:['#player-ads']);"
            "var adItem=function(x){"
                "if(!x||typeof x!=='object')return false;"
                "if(x.command&&x.command.reelWatchEndpoint&&x.command.reelWatchEndpoint.adClientParams&&x.command.reelWatchEndpoint.adClientParams.isAd)return true;"
                "var item=x?.richItemRenderer?.content||x;"
                "if(!item||typeof item!=='object')return false;"
                "for(var i=0;i<adRenderers.length;i++)if(item[adRenderers[i]])return true;"
                "return false;"
            "};"
            "var feedKeys=['contents','entries','list','twoColumnBrowseResultsRenderer','singleColumnBrowseResultsRenderer','tabs','tabRenderer','content',"
                "'richGridRenderer','sectionListRenderer','itemSectionRenderer','shelfRenderer','horizontalListRenderer','items',"
                "'twoColumnWatchNextResults','secondaryResults','results','continuationContents','sectionListContinuation','itemSectionContinuation',"
                "'onResponseReceivedActions','onResponseReceivedEndpoints','onResponseReceivedCommands','appendContinuationItemsAction',"
                "'reloadContinuationItemsCommand','continuationItems','watchNextResponse','playerResponse'];"
            "var pruneYT=function(v){"
                "if(off()||!v||typeof v!=='object')return v;"
                "var removed=false,budget=2400;"
                "var strip=function(obj){"
                    "if(!obj||typeof obj!=='object')return;"
                    "for(var ki=0;ki<adKeys.length;ki++){var key=adKeys[ki];if(Object.prototype.hasOwnProperty.call(obj,key)){delete obj[key];removed=true;}}"
                    "if(obj.auxiliaryUi&&obj.auxiliaryUi.messageRenderers){"
                        "var mr=obj.auxiliaryUi.messageRenderers;"
                        "if(mr.bkaEnforcementMessageViewModel){delete mr.bkaEnforcementMessageViewModel;removed=true;}"
                        "if(mr.enforcementMessageViewModel){delete mr.enforcementMessageViewModel;removed=true;}"
                    "}"
                "};"
                "var visit=function(obj,depth){"
                    "if(--budget<0||!obj||typeof obj!=='object'||depth>16)return;"
                    "if(Array.isArray(obj)){"
                        "for(var i=obj.length-1;i>=0&&budget>0;i--){"
                            "if(adItem(obj[i])){obj.splice(i,1);removed=true;budget--;}"
                            "else{strip(obj[i]);visit(obj[i],depth+1);}"
                        "}"
                    "}else{"
                        "for(var fk=0;fk<feedKeys.length;fk++){var k=feedKeys[fk];if(obj[k])visit(obj[k],depth+1);}"
                    "}"
                "};"
                "try{"
                    "if(Array.isArray(v)){visit(v,0);}"
                    "else{"
                        "var feed=v.contents||v.entries||v.continuationContents||v.onResponseReceivedActions||v.onResponseReceivedEndpoints||v.onResponseReceivedCommands||v.watchNextResponse;"
                        "if(v.videoDetails||v.playabilityStatus||v.streamingData||v.responseContext||v.auxiliaryUi||feed)strip(v);"
                        "if(v.playerResponse)strip(v.playerResponse);"
                        "if(feed)visit(v,0);"
                    "}"
                "}catch(_){}"
                "if(removed){count++;post();}return v;"
            "};"
            // Document-start traps on ytInitialPlayerResponse & ytInitialData (uBlock json-prune parity for SSR HTML)
            "var trapYTGlobal=function(name){"
                "try{"
                    "var cur=window[name];if(cur&&typeof cur==='object')cur=pruneYT(cur);"
                    "Object.defineProperty(window,name,{configurable:true,enumerable:true,"
                        "get:function(){return cur;},"
                        "set:function(val){cur=(val&&typeof val==='object')?pruneYT(val):val;}});"
                "}catch(_){}"
            "};"
            "trapYTGlobal('ytInitialPlayerResponse');trapYTGlobal('ytInitialData');"
            "var ytQuickRe=new RegExp('(?:\"(?:'+adKeys.concat(adRenderers).join('|')+'|adClientParams|bkaEnforcementMessageViewModel)\")\\\\s*:');"
            "var ytRepRe=new RegExp('\"('+repKeys.join('|')+')\"\\\\s*:','g');"
            "var ytApiPath=/^\\/youtubei\\/v\\d+\\/(player|browse|next|search|get_watch|reel\\/reel_watch_sequence)$/;"
            "var isYTApiUrl=function(u){try{var p=new URL(u,location.href);return under(p.hostname,'youtube.com')&&ytApiPath.test(p.pathname);}catch(_){return false;}};"
            "var origParse=JSON.parse;"
            "JSON.parse=function(text,reviver){"
                "var v=origParse.apply(this,arguments);"
                "if(reviver||typeof text!=='string'||!ytQuickRe.test(text))return v;"
                "return pruneYT(v);"
            "};"
            // Wrap Response.prototype.json AND Response.prototype.text (uBlock trusted-rpfr parity for /get_watch & /player)
            "if(typeof Response!=='undefined'){"
                "if(Response.prototype.json){"
                    "var origRJson=Response.prototype.json;"
                    "Response.prototype.json=function(){"
                        "var parsed=origRJson.apply(this,arguments);"
                        "if(isYTApiUrl(this.url))return parsed.then(pruneYT);"
                        "return parsed;"
                    "};"
                "}"
                "if(Response.prototype.text){"
                    "var origRText=Response.prototype.text;"
                    "Response.prototype.text=function(){"
                        "var p=origRText.apply(this,arguments);"
                        "if(isYTApiUrl(this.url))return p.then(function(txt){"
                            "if(off()||typeof txt!=='string'||!ytRepRe.test(txt))return txt;"
                            "ytRepRe.lastIndex=0;count++;post();return txt.replace(ytRepRe,'\"no_$1\":');"
                        "});"
                        "return p;"
                    "};"
                "}"
            "}"
            // Wrap XMLHttpRequest for /youtubei/v1/(player|get_watch|browse|next|search|reel) (uBlock trusted-replace-xhr-response parity)
            "if(typeof XMLHttpRequest!=='undefined'){"
                "try{"
                    "var origOpen=XMLHttpRequest.prototype.open;"
                    "XMLHttpRequest.prototype.open=function(m,u){this.__ckYtUrl=typeof u==='string'?u:'';return origOpen.apply(this,arguments);};"
                    "var rtDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'responseText');"
                    "if(rtDesc&&rtDesc.get){"
                        "Object.defineProperty(XMLHttpRequest.prototype,'responseText',{configurable:true,get:function(){"
                            "var txt=rtDesc.get.call(this);"
                            "if(!off()&&this.__ckYtUrl&&isYTApiUrl(this.__ckYtUrl)&&typeof txt==='string'&&ytRepRe.test(txt)){"
                                "ytRepRe.lastIndex=0;count++;post();return txt.replace(ytRepRe,'\"no_$1\":');"
                            "}"
                            "return txt;"
                        "}});"
                    "}"
                "}catch(_){}"
            "}"
            // Neutralize YouTube anti-adblock onAbnormalityDetected probe (uAssets quick-fixes parity)
            "try{"
                "var origThen=Promise.prototype.then;"
                "Promise.prototype.then=function(onF,onR){"
                    "if(!off()&&typeof onF==='function'&&Function.prototype.toString.call(onF).indexOf('onAbnormalityDetected')!==-1){onF=function(){};}"
                    "return origThen.call(this,onF,onR);"
                "};"
            "}catch(_){}"
            // Scoped YouTube cosmetic ad CSS (honors #player-ads bait exception from uAssets)
            "var ytCssEl=null;"
            "var injectYtCss=function(){"
                "if(ytCssEl&&ytCssEl.isConnected)return;"
                "var hideList=adElems.filter(function(e){return !neverHide.has(e);});"
                "var rules=hideList.join(',')+',#masthead-ad,ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer),ytd-rich-section-renderer:has(ytd-statement-banner-renderer),.ytp-ad-overlay-container,.ytp-ad-message-container,.ytp-ad-action-interstitial{display:none!important}';"
                "rules+='.ck-sb-previewbar{position:absolute;left:0;right:0;top:0;bottom:0;width:100%;height:100%;margin:0;padding:0;pointer-events:none;z-index:42;transform:scaleY(0.6);transition:transform .1s cubic-bezier(.4,0,1,1);overflow:visible}'+"
                    "'.ytp-delhi-modern .ck-sb-previewbar{transform:scaleY(0.667);transition:transform .2s cubic-bezier(.05,0,0,1)}'+"
                    "'.ytp-big-mode .ck-sb-previewbar{transform:translateY(-0.5px) scaleY(0.625)}'+"
                    "'.ytp-progress-bar-container:hover .ck-sb-previewbar,.ytp-progress-bar:hover .ck-sb-previewbar,.ytp-progress-bar-hover .ck-sb-previewbar,.ytp-drag .ck-sb-previewbar,.ytp-scrubbing-active .ck-sb-previewbar,.ytp-touch-mode .ck-sb-previewbar{transform:scaleY(1)!important}'+"
                    "'.ytChapteredProgressBarHost .ck-sb-previewbar,.ytProgressBarLineHost .ck-sb-previewbar,.YtChapteredProgressBarHost .ck-sb-previewbar,.YtProgressBarLineHost .ck-sb-previewbar,.YtmProgressBarProgressBarLine .ck-sb-previewbar{transform:none!important}'+"
                    "'.ck-sb-bar{position:absolute;top:0;height:100%;min-width:3px;pointer-events:none;opacity:1;border-radius:1px;box-shadow:0 0 1px rgba(0,0,0,.35)}'+"
                    "'.ck-sb-poi{position:absolute;top:-3px;width:6px;height:calc(100% + 6px);margin-left:-3px;border-radius:3px;pointer-events:none;z-index:43;box-shadow:0 0 0 1px rgba(0,0,0,.45)}'+"
                    "'.ck-sb-tip{position:absolute;bottom:calc(100% + 14px);transform:translateX(-50%);z-index:72;display:none;align-items:center;gap:6px;padding:4px 9px;border-radius:7px;background:rgba(15,15,18,.92);color:#fff;font:600 11.5px/1.15 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;white-space:nowrap;pointer-events:none;box-shadow:0 4px 14px rgba(0,0,0,.45);border:1px solid rgba(255,255,255,.16)}'+"
                    "'.ck-sb-toast{position:absolute;left:16px;bottom:68px;z-index:70;display:flex;align-items:center;gap:10px;padding:7px 12px;border-radius:10px;background:rgba(18,18,22,.88);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);color:#fff;font:500 12.5px/1.2 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;box-shadow:0 6px 20px rgba(0,0,0,.38);border:1px solid rgba(255,255,255,.14)}'+"
                    "'.ck-sb-dot{width:8px;height:8px;border-radius:50%;flex:none}'+"
                    "'.ck-sb-btn{border:0;border-radius:6px;padding:4px 9px;background:rgba(255,255,255,.16);color:#fff;font:600 12px/1 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;cursor:pointer}'+"
                    "'.ck-sb-btn:hover{background:rgba(255,255,255,.28)}'+"
                    "'.ck-sb-badge{position:absolute;top:14px;right:14px;z-index:65;display:flex;align-items:center;gap:6px;padding:5px 10px;border-radius:999px;background:rgba(18,18,22,.82);backdrop-filter:blur(10px);-webkit-backdrop-filter:blur(10px);color:#fff;font:600 11.5px/1.1 -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;border:1px solid rgba(255,255,255,.14)}';"
                "ytCssEl=document.createElement('style');ytCssEl.setAttribute('data-ck-yt','1');ytCssEl.textContent=rules;"
                "(document.head||document.documentElement).appendChild(ytCssEl);"
            "};"
            "if(document.documentElement)injectYtCss();else document.addEventListener('DOMContentLoaded',injectYtCss,{once:true});"
            // Player ad-skip, SSAP (server-stitched ad) bypass, and SponsorBlock engine
            "var playerSel='#movie_player,.html5-video-player';"
            "var skipSel='.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-skip-ad-button-modern';"
            "var adOverlaySel='.ytp-ad-player-overlay,.ytp-ad-player-overlay-layout,.ytp-ad-simple-ad-badge,.ytp-ad-duration-remaining,.ytp-ad-visit-advertiser-button,.ytp-ad-text,.ytp-ad-preview-container';"
            "var adVideoSel='video.ytp-ad-video,video.ad-video,video[data-ad=\"true\"],video[data-ad-video=\"true\"],.video-ads video,.ytp-ad-video-container video';"
            "var player=null,ownedMute=null,ownedRate=null,savedRate=1,clicked=new WeakSet(),adActive=false,paused=false;"
            "var restoreMute=function(){"
                "var v=ownedMute;if(v){ownedMute=null;v.removeEventListener('volumechange',releaseMute);if(v.muted)v.muted=false;}"
                "var vr=ownedRate;if(vr){ownedRate=null;try{vr.playbackRate=savedRate||1;}catch(_){}}"
            "};"
            "var releaseMute=function(){if(ownedMute&&!ownedMute.muted)restoreMute();};"
            "var endAd=function(){var was=adActive;restoreMute();adActive=false;clicked=new WeakSet();if(was&&typeof sbEnsureMarkers==='function')sbEnsureMarkers();};"
            "var visible=function(el){"
                "return !el.closest('[hidden],[aria-hidden=\"true\"]')&&el.getClientRects().length&&getComputedStyle(el).visibility!=='hidden';"
            "};"
            "var checkAd=function(){"
                "if(off()||paused||!player?.isConnected){endAd();return;}"
                // SSAP (server-stitched ad placement) check from uAssets quick-fixes
                "try{"
                    "var st=player.getStatsForNerds?.(),pr=player.getProgressState?.();"
                    "if(st&&typeof st.debug_info==='string'&&st.debug_info.indexOf('SSAP, AD')===0&&pr&&pr.duration>0){"
                        "if(!adActive){adActive=true;count++;post();}"
                        "player.seekTo?.(pr.duration);return;"
                    "}"
                "}catch(_){}"
                "if(!player.matches('.ad-showing,.ad-interrupting')){endAd();return;}"
                "if(!adActive){adActive=true;count++;post();}"
                "var skip=Array.from(player.querySelectorAll(skipSel)).find(function(b){"
                    "return !b.matches(':disabled,[disabled],[aria-disabled=\"true\"],.ytp-ad-skip-button-disabled')&&visible(b);"
                "});"
                "if(skip){"
                    "restoreMute();"
                    "if(!clicked.has(skip)){clicked.add(skip);skip.click();}"
                    "return;"
                "}"
                "var media=Array.from(player.querySelectorAll(adVideoSel)).filter(function(v){"
                    "return !v.matches('.html5-main-video,[data-main-video]')&&!v.ended&&(!v.paused||!v.readyState)&&visible(v);"
                "});"
                "var v=media.length===1?media[0]:null;"
                // Modern YouTube plays pre/mid-roll ads directly in .html5-main-video; only touch it when ad overlay confirms ad state.
                "if(!v&&player.querySelector(adOverlaySel)){"
                    "var mv=player.querySelector('video.html5-main-video');"
                    "if(mv&&!mv.ended&&visible(mv))v=mv;"
                "}"
                "if(v!==ownedMute)restoreMute();"
                "if(!v)return;"
                "if(!v.muted){ownedMute=v;v.addEventListener('volumechange',releaseMute);v.muted=true;}"
                "if(!ownedRate){savedRate=v.playbackRate||1;ownedRate=v;try{v.playbackRate=16;}catch(_){}}"
                "if(!v.paused&&!v.seeking&&v.readyState>=1&&isFinite(v.duration)&&v.duration>0.5&&v.currentTime<v.duration-0.05){"
                    "try{v.currentTime=v.duration-0.05;}catch(_){}"
                "}"
            "};"
            // ---- SponsorBlock In-Page Player Bridge (data & k-anonymity API live in native Clack) ----
            "var sbVid='',sbAppliedVid='',sbReqAt=0,sbSegs=[],sbSkipped=new Set(),sbUnskipped=new Set(),sbMutedSeg=null,sbWasMuted=false;"
            "var sbToastEl=null,sbToastTimer=0,sbBadgeEl=null,sbManualUuid='',sbBarEl=null,sbBarHost=null,sbLastDur=0,sbTipEl=null,sbTipHost=null;"
            "var sbBarSel='.ytp-progress-bar,.ytChapteredProgressBarHost,.ytProgressBarLineHost,.YtChapteredProgressBarHost,.YtProgressBarLineHost,.YtmProgressBarProgressBarLine,.progress-bar-line,#progress-bar-line';"
            "var sbFindBar=function(p){"
                "var pickVis=function(root){"
                    "if(!root||!root.querySelectorAll)return null;"
                    "var list=Array.from(root.querySelectorAll(sbBarSel));"
                    "for(var i=0;i<list.length;i++){var el=list[i];if(!el.isConnected||el.closest('[hidden]'))continue;var r=el.getBoundingClientRect();if(r.width>10)return el;}"
                    "return null;"
                "};"
                "return pickVis(p)||pickVis(document)||(p&&p.querySelector(sbBarSel))||document.querySelector(sbBarSel);"
            "};"
            "var getYTVideoId=function(){"
                "try{"
                    "var p=location.pathname||'',sp=new URLSearchParams(location.search||'');"
                    "var id=sp.get('v')||'';"
                    "if(!id){var m=p.match(/^\\/(?:shorts|embed|live)\\/([A-Za-z0-9_-]{11})(?:[/?#]|$)/);if(m)id=m[1];}"
                    "if(!id&&player&&typeof player.getVideoData==='function'){"
                        "var pr=player.getBoundingClientRect();"
                        "if(pr.width>40&&pr.height>40){var vd=player.getVideoData();if(vd&&vd.video_id)id=vd.video_id;}"
                    "}"
                    "return /^[A-Za-z0-9_-]{11}$/.test(id)?id:'';"
                "}catch(_){return '';}"
            "};"
            "var sbGetDur=function(v,bar){"
                "if(v&&isFinite(v.duration)&&v.duration>0)return v.duration;"
                "try{if(player&&typeof player.getDuration==='function'){var d=player.getDuration();if(isFinite(d)&&d>0)return d;}}catch(_){}"
                "try{var b=bar||sbFindBar(player);var am=b&&parseFloat(b.getAttribute('aria-valuemax'));if(isFinite(am)&&am>0)return am;}catch(_){}"
                "return 0;"
            "};"
            "var sbHideTip=function(){if(sbTipEl)sbTipEl.style.display='none';};"
            "var sbClearUI=function(){"
                "clearTimeout(sbToastTimer);sbToastTimer=0;sbManualUuid='';sbBarEl=null;sbBarHost=null;sbLastDur=0;"
                "if(sbToastEl){sbToastEl.remove();sbToastEl=null;}"
                "if(sbBadgeEl){sbBadgeEl.remove();sbBadgeEl=null;}"
                "sbHideTip();"
                "document.querySelectorAll('.ck-sb-previewbar,.ck-sb-bar,.ck-sb-poi').forEach(function(n){n.remove();});"
            "};"
            "var sbRestoreMute=function(v){"
                "if(!sbMutedSeg)return;sbMutedSeg=null;"
                "if(v&&!sbWasMuted&&v.muted)v.muted=false;"
            "};"
            "var sbShowToast=function(color,text,btnText,onBtn,ms){"
                "if(!player||!player.isConnected)return;"
                "clearTimeout(sbToastTimer);if(sbToastEl)sbToastEl.remove();"
                "var el=document.createElement('div');el.className='ck-sb-toast';"
                "var dot=document.createElement('span');dot.className='ck-sb-dot';dot.style.background=color||'#00d400';"
                "var sp=document.createElement('span');sp.textContent=text;"
                "el.appendChild(dot);el.appendChild(sp);"
                "if(btnText&&onBtn){"
                    "var b=document.createElement('button');b.type='button';b.className='ck-sb-btn';b.textContent=btnText;"
                    "b.addEventListener('click',function(ev){ev.stopPropagation();onBtn();if(sbToastEl){sbToastEl.remove();sbToastEl=null;}});"
                    "el.appendChild(b);"
                "}"
                "player.appendChild(el);sbToastEl=el;"
                "if(ms>0)sbToastTimer=setTimeout(function(){if(sbToastEl===el){el.remove();sbToastEl=null;}},ms);"
            "};"
            "var sbBindHoverTip=function(bar){"
                "var host=(bar&&bar.closest&&bar.closest('.ytp-progress-bar-container'))||bar;"
                "if(!host||host===sbTipHost)return;"
                "sbTipHost=host;"
                "if(!host.__ckSbTipBound){"
                    "host.__ckSbTipBound=true;"
                    "host.addEventListener('mousemove',function(ev){"
                        "if(off()||!sbCfg.enabled||!sbSegs.length||!sbLastDur||!sbBarHost){sbHideTip();return;}"
                        "var r=sbBarHost.getBoundingClientRect();if(r.width<10){sbHideTip();return;}"
                        "var ratio=Math.max(0,Math.min(1,(ev.clientX-r.left)/r.width));"
                        "var sec=ratio*sbLastDur,hit=null,bestSpan=1e9;"
                        "for(var i=0;i<sbSegs.length;i++){"
                            "var s=sbSegs[i];if(s.action==='full')continue;"
                            "if(s.action==='poi'){if(Math.abs(sec-s.start)<Math.max(1.5,sbLastDur*0.008)){hit=s;bestSpan=0;}}"
                            "else if(sec>=s.start&&sec<=s.end&&(s.end-s.start)<bestSpan){hit=s;bestSpan=s.end-s.start;}"
                        "}"
                        "if(!hit){sbHideTip();return;}"
                        "if(!sbTipEl||!sbTipEl.isConnected){"
                            "sbTipEl=document.createElement('div');sbTipEl.className='ck-sb-tip';"
                            "var d=document.createElement('span');d.className='ck-sb-dot';"
                            "var l=document.createElement('span');"
                            "sbTipEl.appendChild(d);sbTipEl.appendChild(l);host.appendChild(sbTipEl);"
                        "}else if(sbTipEl.parentElement!==host){host.appendChild(sbTipEl);}"
                        "sbTipEl.firstChild.style.background=hit.color||'#00d400';"
                        "sbTipEl.lastChild.textContent=hit.label||hit.category;"
                        "sbTipEl.style.left=Math.max(40,Math.min(r.width-40,ev.clientX-r.left))+'px';"
                        "sbTipEl.style.display='flex';"
                    "},{passive:true});"
                    "host.addEventListener('mouseleave',sbHideTip,{passive:true});"
                "}"
            "};"
            "var sbRenderMarkers=function(){"
                "injectYtCss();"
                "document.querySelectorAll('.ck-sb-previewbar,.ck-sb-bar,.ck-sb-poi').forEach(function(n){n.remove();});"
                "sbBarEl=null;sbBarHost=null;sbLastDur=0;sbHideTip();"
                "if(sbBadgeEl){sbBadgeEl.remove();sbBadgeEl=null;}"
                "if(off()||!sbCfg.enabled||!player||!player.isConnected||player.matches('.ad-showing,.ad-interrupting')||!sbSegs.length)return;"
                "var v=player.querySelector('video.html5-main-video')||player.querySelector('video');"
                "var bar=sbFindBar(player);"
                "var dur=sbGetDur(v,bar);"
                "var wrap=null;"
                "if(bar&&dur>0){"
                    "if(getComputedStyle(bar).position==='static')bar.style.position='relative';"
                    "wrap=document.createElement('div');wrap.className='ck-sb-previewbar';wrap.setAttribute('aria-hidden','true');"
                    "wrap.style.cssText='position:absolute;left:0;right:0;top:0;bottom:0;width:100%;height:100%;margin:0;padding:0;pointer-events:none;z-index:42;overflow:visible;';"
                "}"
                "var fullSeg=null,poiSeg=null;"
                "var ordered=sbSegs.slice().sort(function(a,b){"
                    "var da=(a.end||0)-(a.start||0),db=(b.end||0)-(b.start||0);"
                    "if(Math.abs(db-da)>0.2)return db-da;"
                    "return (a.category==='sponsor'?1:0)-(b.category==='sponsor'?1:0);"
                "});"
                "for(var i=0;i<ordered.length;i++){"
                    "var s=ordered[i];"
                    "if(s.action==='full'){fullSeg=s;continue;}"
                    "if(s.action==='poi'){poiSeg=s;}"
                    "if(wrap){"
                        "if(s.action==='poi'){"
                            "var pin=document.createElement('div');pin.className='ck-sb-poi';"
                            "pin.style.left=Math.max(0,Math.min(100,(s.start/dur)*100))+'%';"
                            "pin.style.background=s.color||'#ff1684';pin.title=s.label||'Highlight';"
                            "wrap.appendChild(pin);"
                        "}else if(s.end>s.start){"
                            "var seg=document.createElement('div');seg.className='ck-sb-bar';"
                            "var l=Math.max(0,Math.min(100,(s.start/dur)*100));"
                            "var r=Math.max(l,Math.min(100,(s.end/dur)*100));"
                            "seg.style.cssText='position:absolute;top:0;height:100%;min-width:3px;pointer-events:none;opacity:1;border-radius:1px;left:'+l+'%;width:'+(r-l)+'%;background:'+(s.color||'#00d400')+';';"
                            "seg.title=s.label||s.category;"
                            "wrap.appendChild(seg);"
                        "}"
                    "}"
                "}"
                "if(wrap&&wrap.childNodes.length){bar.appendChild(wrap);sbBarEl=wrap;sbBarHost=bar;sbLastDur=dur;sbBindHoverTip(bar);}"
                "if(fullSeg){"
                    "var bg=document.createElement('div');bg.className='ck-sb-badge';"
                    "var d=document.createElement('span');d.className='ck-sb-dot';d.style.background=fullSeg.color||'#00d400';"
                    "var t=document.createElement('span');t.textContent='Full-video '+(fullSeg.label||fullSeg.category);"
                    "bg.appendChild(d);bg.appendChild(t);player.appendChild(bg);sbBadgeEl=bg;"
                "}"
                "if(poiSeg&&v&&v.currentTime<poiSeg.start-1&&sbCfg.showNotice!==false&&!sbSkipped.has('poi:'+poiSeg.uuid)){"
                    "var ps=poiSeg;sbSkipped.add('poi:'+ps.uuid);"
                    "sbShowToast(ps.color,'Highlight available','Jump',function(){try{v.currentTime=ps.start;}catch(_){}},6500);"
                "}"
            "};"
            "var sbEnsureMarkers=function(){"
                "if(off()||!sbCfg.enabled||!sbSegs.length||!player||!player.isConnected||player.matches('.ad-showing,.ad-interrupting'))return;"
                "injectYtCss();"
                "var v=player.querySelector('video.html5-main-video')||player.querySelector('video');"
                "var curBar=sbFindBar(player);"
                "var dur=sbGetDur(v,curBar);"
                "var staleHost=curBar&&sbBarEl&&(sbBarEl.parentElement!==curBar);"
                "var zeroHost=curBar&&sbBarEl&&(sbBarEl.getBoundingClientRect().width<1&&curBar.getBoundingClientRect().width>10);"
                "if(dur>0&&(!sbBarEl||!sbBarEl.isConnected||staleHost||zeroHost||Math.abs(dur-sbLastDur)>0.5))sbRenderMarkers();"
            "};"
            "var sbTick=function(v){"
                "if(off()||!sbCfg.enabled||!v||!player||!player.isConnected||player.matches('.ad-showing,.ad-interrupting'))return;"
                "var curVid=getYTVideoId();"
                "if(!curVid)return;"
                "if(curVid!==sbVid){sbRequest(false);return;}"
                "if(sbAppliedVid!==curVid){sbRequest(false);return;}"
                "if(!sbSegs.length)return;"
                "sbEnsureMarkers();"
                "var t=v.currentTime;if(!isFinite(t))return;"
                "var dur=sbGetDur(v);"
                "var inMute=null,inManual=null;"
                "for(var i=0;i<sbSegs.length;i++){"
                    "var s=sbSegs[i];"
                    "if(s.action==='skip'){"
                        "if(t>=s.start&&t<s.end-0.15&&!sbUnskipped.has(s.uuid)){"
                            "if(t===0&&v.paused&&s.start===0)continue;"
                            "var target=(dur>0)?Math.min(s.end,dur-0.05):s.end;"
                            "try{v.currentTime=target;}catch(_){}"
                            "try{if(Math.abs(v.currentTime-target)>0.5&&typeof player.seekTo==='function')player.seekTo(target,true);}catch(_){}"
                            "if(!sbSkipped.has(s.uuid)){"
                                "sbSkipped.add(s.uuid);"
                                "try{window.webkit?.messageHandlers?.clackiumShield?.postMessage({op:'sbSkipped',seconds:Math.max(0,s.end-s.start),category:s.category});}catch(_){}"
                            "}"
                            "if(sbCfg.showNotice!==false){"
                                "(function(seg){"
                                    "sbShowToast(seg.color,'Skipped '+(seg.label||seg.category),'Unskip',function(){"
                                        "sbUnskipped.add(seg.uuid);try{v.currentTime=seg.start;}catch(_){}"
                                    "},4500);"
                                "})(s);"
                            "}"
                            "return;"
                        "}"
                    "}else if(s.action==='mute'){"
                        "if(t>=s.start&&t<s.end-0.1&&!sbUnskipped.has(s.uuid))inMute=s;"
                    "}else if(s.action==='manual'){"
                        "if(t>=s.start&&t<s.end-0.1&&!sbUnskipped.has(s.uuid))inManual=s;"
                    "}"
                "}"
                "if(inMute){"
                    "if(!sbMutedSeg){sbMutedSeg=inMute.uuid;sbWasMuted=!!v.muted;if(!v.muted)v.muted=true;}"
                "}else if(sbMutedSeg){sbRestoreMute(v);}"
                "if(inManual&&sbManualUuid!==inManual.uuid){"
                    "sbManualUuid=inManual.uuid;"
                    "(function(seg){"
                        "sbShowToast(seg.color,seg.label||seg.category,'Skip',function(){"
                            "sbUnskipped.add(seg.uuid);try{v.currentTime=seg.end;}catch(_){}"
                            "try{window.webkit?.messageHandlers?.clackiumShield?.postMessage({op:'sbSkipped',seconds:Math.max(0,seg.end-seg.start),category:seg.category});}catch(_){}"
                        "},0);"
                    "})(inManual);"
                "}else if(!inManual&&sbManualUuid){"
                    "sbManualUuid='';if(sbToastEl){sbToastEl.remove();sbToastEl=null;}"
                "}"
            "};"
            "var sbRequest=function(force){"
                "if(off()||!sbCfg.enabled){sbVid='';sbAppliedVid='';sbSegs=[];sbClearUI();return;}"
                "var vid=getYTVideoId();"
                "if(!vid){sbVid='';sbAppliedVid='';sbSegs=[];sbClearUI();return;}"
                "var now=Date.now();"
                "if(!force&&vid===sbVid){"
                    "if(sbAppliedVid===vid){sbEnsureMarkers();return;}"
                    "if(now-sbReqAt<1500)return;"
                "}else{"
                    "sbVid=vid;sbAppliedVid='';sbSegs=[];sbSkipped.clear();sbUnskipped.clear();sbMutedSeg=null;sbClearUI();"
                "}"
                "sbReqAt=now;"
                "try{window.webkit?.messageHandlers?.clackiumShield?.postMessage({op:'sbLookup',videoId:vid});}catch(_){}"
            "};"
            "window.__ckSBApply=function(res){"
                "if(!res||typeof res!=='object')return;"
                "if(typeof res.enabled==='boolean')sbCfg.enabled=res.enabled;"
                "if(typeof res.showNotice==='boolean')sbCfg.showNotice=res.showNotice;"
                "var cur=getYTVideoId();"
                "if(res.videoId&&cur&&res.videoId!==cur)return;"
                "sbVid=res.videoId||cur||sbVid;sbAppliedVid=sbVid;"
                "sbSegs=Array.isArray(res.segments)?res.segments:[];"
                "sbRenderMarkers();"
                "var v=player&&(player.querySelector('video.html5-main-video')||player.querySelector('video'));"
                "if(v)sbTick(v);"
            "};"
            "window.__ckSBRefresh=function(state){"
                "if(state&&state.config){sbCfg=state.config;}"
                "sbRequest(true);"
            "};"
            "var relevant=skipSel+',video,.video-ads,.ytp-ad-video-container,.ytp-progress-bar';"
            "var touches=function(n){return n.nodeType===1&&(n.matches(relevant)||n.querySelector(relevant));};"
            "var playerObs=new MutationObserver(function(records){"
                "var dirty=false;"
                "for(var m of records){"
                    "if(m.type==='attributes'){"
                        "if(m.target===player||m.target.matches(relevant)||(ownedMute&&m.target.contains(ownedMute)))dirty=true;"
                        "if(m.attributeName==='disabled'&&m.oldValue!==null&&m.target.matches(skipSel))clicked.delete(m.target);"
                        "if(m.target.matches(skipSel)&&m.target.matches('[disabled],[aria-disabled=\"true\"],.ytp-ad-skip-button-disabled'))clicked.delete(m.target);"
                    "}else if(Array.from(m.addedNodes).some(touches)||Array.from(m.removedNodes).some(touches))dirty=true;"
                "}"
                "if(dirty){checkAd();sbEnsureMarkers();}"
            "});"
            "var pickPlayer=function(){"
                "var mp=document.getElementById('movie_player');"
                "if(mp&&mp.isConnected&&!mp.closest('[hidden]')){var r=mp.getBoundingClientRect();if(r.width>40&&r.height>40)return mp;}"
                "var list=Array.from(document.querySelectorAll(playerSel));"
                "for(var i=0;i<list.length;i++){var el=list[i];if(!el.isConnected||el.closest('[hidden]'))continue;var r=el.getBoundingClientRect();if(r.width>40&&r.height>40)return el;}"
                "return mp||list[0]||null;"
            "};"
            "var bindPlayer=function(){"
                "if(paused||off())return;"
                "var next=pickPlayer();"
                "if(next!==player){"
                    "playerObs.disconnect();endAd();player=next;"
                    "if(player)playerObs.observe(player,{childList:true,subtree:true,attributes:true,attributeOldValue:true,"
                        "attributeFilter:['class','hidden','disabled','aria-disabled','aria-hidden','data-ad','data-ad-video','src']});"
                    "sbRenderMarkers();"
                "}"
                "checkAd();sbRequest(false);sbEnsureMarkers();"
            "};"
            "var rootObs=new MutationObserver(function(records){"
                "var vis=player&&player.isConnected&&player.getBoundingClientRect().width>40;"
                "if(vis)return;"
                "if(player||records.some(function(m){return Array.from(m.addedNodes).some(function(n){"
                    "return n.nodeType===1&&(n.matches(playerSel)||n.querySelector(playerSel));"
                "});}))bindPlayer();"
            "});"
            "var onMedia=function(e){"
                "var tp=e.target&&e.target.closest&&e.target.closest(playerSel);"
                "if(!player?.isConnected||(tp&&tp!==player&&tp.getBoundingClientRect().width>40))bindPlayer();"
                "if(player&&player.contains(e.target)){"
                    "checkAd();"
                    "if(e.target&&e.target.tagName==='VIDEO'){"
                        "if(e.type==='loadedmetadata'||e.type==='durationchange'||e.type==='loadeddata'||e.type==='canplay')sbRenderMarkers();"
                        "sbTick(e.target);"
                    "}"
                "}"
            "};"
            "var mediaEvents=['playing','loadedmetadata','loadeddata','canplay','durationchange','emptied','ended','pause','timeupdate','seeking'];"
            "var sbResetVideo=function(){"
                "endAd();sbVid='';sbAppliedVid='';sbSegs=[];sbSkipped.clear();sbUnskipped.clear();sbRestoreMute(null);sbClearUI();"
            "};"
            "var stopPlayer=function(){"
                "paused=true;rootObs.disconnect();playerObs.disconnect();sbResetVideo();player=null;"
                "mediaEvents.forEach(function(name){document.removeEventListener(name,onMedia,true);});"
            "};"
            "var startPlayer=function(){"
                "if(off())return;paused=false;bindPlayer();"
                "rootObs.observe(document,{childList:true,subtree:true});"
                "mediaEvents.forEach(function(name){document.addEventListener(name,onMedia,true);});"
                "sbRequest(false);"
            "};"
            "var onRoute=function(){setTimeout(function(){if(off())return;if(paused)startPlayer();else{bindPlayer();sbRequest(false);}},60);};"
            "try{"
                "var origPush=history.pushState,origRep=history.replaceState;"
                "if(typeof origPush==='function')history.pushState=function(){var r=origPush.apply(this,arguments);onRoute();return r;};"
                "if(typeof origRep==='function')history.replaceState=function(){var r=origRep.apply(this,arguments);onRoute();return r;};"
            "}catch(_){}"
            "window.addEventListener('yt-navigate-start',function(){if(!off()){sbResetVideo();}},true);"
            "window.addEventListener('yt-navigate-finish',function(){if(!off()){if(paused)startPlayer();else{bindPlayer();sbRequest(false);setTimeout(sbEnsureMarkers,300);}}},true);"
            "window.addEventListener('yt-page-data-updated',onRoute,true);"
            "window.addEventListener('popstate',onRoute);"
            "window.addEventListener('resize',function(){if(!off())sbEnsureMarkers();},{passive:true});"
            "document.addEventListener('fullscreenchange',function(){if(!off())setTimeout(sbEnsureMarkers,120);});"
            "window.addEventListener('pagehide',stopPlayer);window.addEventListener('pageshow',startPlayer);"
            "document.addEventListener('visibilitychange',function(){if(!document.hidden&&!off()){bindPlayer();sbEnsureMarkers();}});"
            "document.addEventListener('DOMContentLoaded',function(){if(!paused&&!off()){bindPlayer();sbRequest(false);}},{once:true});"
            "startPlayer();"
            // Observe the actual list (not the first renderer in document order), including
            // a later fill of an existing rich item. Rebind when the grid is replaced.
            "var grid=null,gridSel='ytd-rich-grid-renderer',gridAds=adElems.join(',');"
            "var cleanGrid=function(root){"
                "if(off()||!root?.isConnected||root.nodeType!==1)return;"
                "var remove=function(ad){"
                    "var item=ad.closest('ytd-rich-item-renderer');"
                    "if(item?.isConnected&&grid.contains(item)){item.remove();count++;}"
                "};"
                "if(root.matches(gridAds))remove(root);"
                "root.querySelectorAll(gridAds).forEach(remove);"
            "};"
            "var gridObs=new MutationObserver(function(records){"
                "if(!grid?.isConnected||off())return;"
                "if(grid.matches(gridSel)&&grid.querySelector('#contents')){bindGrid();return;}"
                "for(var m of records)m.addedNodes.forEach(cleanGrid);post();"
            "});"
            "var bindGrid=function(){"
                "var next=document.querySelector(gridSel+' #contents')||document.querySelector(gridSel);"
                "if(next===grid)return;"
                "gridObs.disconnect();grid=next;"
                "if(grid){gridObs.observe(grid,{childList:true,subtree:true});cleanGrid(grid);post();}"
            "};"
            "window.addEventListener('pagehide',function(){gridObs.disconnect();grid=null;});"
        "}"
        "var shieldCssEl=null;"
        "var injectCss=function(){"
            "if(off())return;"
            "var host=document.head||document.documentElement;if(!host)return;"
            "if(shieldCssEl&&shieldCssEl.isConnected)return;"
            "shieldCssEl=document.createElement('style');"
            "shieldCssEl.textContent='[data-ck-shield-feed],[data-ck-shield-cell],[data-ck-shield-wall],[data-ck-shield-slot]{display:none!important}';"
            "host.appendChild(shieldCssEl);"
        "};"
        "if(document.documentElement)injectCss();else document.addEventListener('DOMContentLoaded',injectCss,{once:true});"

        // Filter only disclosure UI and API-level promoted payloads. Mark cards cleanly;
        // virtualized lists can reuse nodes with organic content without replacing them.
        "var isX=under(curH,'x.com')||under(curH,'twitter.com'),isLI=under(curH,'linkedin.com');"
        "var liPromoWord='(?:Promoted|Sponsored|Sponsorisé|Post sponsorisé|Gesponsert|Anzeige|Promocionado|Patrocinado|Sponsorizzato|Post sponsorizzato|Gepromoot|Promowane|Treść promowana|Promovido|Promovat|Продвигается|Реклама|Marknadsfört|Promoveret|Promotert|Mainostettu|Sponzorováno|Propagováno|Dipromosikan|Nai-promote|Öne çıkarılan içerik|促銷內容|广告|広告|プロモーション|프로모션|ได้รับการโปรโมท|الترويج|مُروَّج|مروج)';"
        "var liPromoRe=new RegExp('^[\\\\u00b7\\\\u2022|\\\\s]*(?:'+liPromoWord+'(?:\\\\s*[\\\\u00b7\\\\u2022|\\\\u2013\\\\u2014-]\\\\s*(?:[\\\\d,.]+[KMB]?\\\\s*followers?|Ad|Edited|Sponsored|Promoted|Easy Apply|Actively recruiting|\\\\d+[mhdw]|))?|[\\\\d,.]+[KMB]?\\\\s*followers?\\\\s*[\\\\u00b7\\\\u2022|\\\\u2013\\\\u2014-]\\\\s*'+liPromoWord+'|(?:Promoted|Sponsored|Sponsorisé|Gesponsert|Promocionado|Patrocinado|Sponsorizzato|Gepromoot)\\\\s+(?:by|par|von|por|da|door)\\\\s+.{1,80})[\\\\u00b7\\\\u2022|\\\\s]*$','i');"
        "var xPromoRe=/^(?:Ad|Ads|Promoted(?:\\s+Post|\\s+by\\s+.{1,80})?|Sponsored(?:\\s+by\\s+.{1,80})?|Anzeige|Gesponsert|Sponsorisé|Promocionado|Patrocinado|Patrocinat|Sponsorizzato|Gepromoot|Promowane|Promowany\\s+Post|Promovido|Promovat|Post\\s+promovat|Реклама|Uitgelicht|Sponsorlu|Promotert|Promoveret|Sponsrad|Mainostettu|Sponzorováno|Ajánlott|Προωθημένο|Dipromosikan|Được\\s+quảng\\s+bá|推廣|推广|推薦|推荐|プロモーション|プロモポスト|프로모션|광고|ประชาสัมพันธ์|प्रचारित|বিজ্ঞাপিত|مُروَّج|مروج|إعلان|מקודם|Publicidad|Publicité)$/i;"

        // ---- 3b. X & LinkedIn API JSON Ad Strippers (pre-render scrubbing, zero blank gaps) ----
        "if(isX){"
            "var xEntryIdAd=/^(?:promoted[-_]|promotedTweet-|tweet-promoted-)|-promoted-(?:tweet|item|trend|user|account|module)/i;"
            "var xQuickRe=/promotedMetadata|promoted_content|PromotedTweet|prerollMetadata|\"preroll\"|promoted[-_](?:tweet|trend|account|user|item)|promotedTweet-/i;"
            "var isXApiUrl=function(u){try{var p=new URL(u,location.href);return (under(p.hostname,'x.com')||under(p.hostname,'twitter.com'))&&/^\\/i\\/api\\/(?:graphql|2|1\\.1)\\//i.test(p.pathname);}catch(_){return false;}};"
            "var isXCursor=function(x){"
                "if(!x||typeof x!=='object')return false;"
                "if(typeof x.entryId==='string'&&/^cursor-/i.test(x.entryId))return true;"
                "var c=x.content;return !!(c&&(c.entryType==='TimelineTimelineCursor'||c.cursorType||c.operation?.cursor));"
            "};"
            "var isXAdObj=function(x){"
                "if(!x||typeof x!=='object'||isXCursor(x))return false;"
                "if(typeof x.entryId==='string'&&xEntryIdAd.test(x.entryId))return true;"
                "if(x.promotedMetadata||x.promoted_content)return true;"
                "var c=x.content,ic=x.itemContent||(c&&c.itemContent)||(x.item&&x.item.itemContent)||(c&&c.item&&c.item.content);"
                "if(ic&&(ic.promotedMetadata||ic.tweet?.promotedMetadata||ic.user?.promotedMetadata||ic.trend?.promotedMetadata||ic.tweetDisplayType==='PromotedTweet'))return true;"
                "var cei=(c&&c.clientEventInfo)||(ic&&ic.clientEventInfo)||(x.item&&x.item.clientEventInfo);"
                "if(cei&&typeof cei.component==='string'&&/promoted/i.test(cei.component))return true;"
                "return false;"
            "};"
            "var pruneX=function(root){"
                "if(off()||!root||typeof root!=='object')return root;"
                "var seen=new WeakSet(),removed=0;"
                "var walk=function(o,d){"
                    "if(!o||typeof o!=='object'||d>24||seen.has(o))return;"
                    "seen.add(o);"
                    "if(Array.isArray(o)){"
                        "for(var i=o.length-1;i>=0;i--){"
                            "var it=o[i];"
                            "if(isXAdObj(it)){o.splice(i,1);removed++;continue;}"
                            "if(it&&typeof it==='object'){"
                                "if(it.type==='TimelineReplaceEntry'&&isXAdObj(it.entry)){o.splice(i,1);removed++;continue;}"
                                "var items=it.content&&Array.isArray(it.content.items)?it.content.items:null;"
                                "var had=items?items.length:0;"
                                "walk(it,d+1);"
                                "if(had>0&&items.length===0){o.splice(i,1);continue;}"
                            "}"
                        "}"
                        "return;"
                    "}"
                    "if(o.preroll&&typeof o.preroll==='object'){delete o.preroll;removed++;}"
                    "if(o.prerollMetadata&&typeof o.prerollMetadata==='object'){delete o.prerollMetadata;removed++;}"
                    "var keys=Object.keys(o);"
                    "for(var j=0;j<keys.length;j++){var val=o[keys[j]];if(val&&typeof val==='object')walk(val,d+1);}"
                "};"
                "walk(root,0);if(removed){count+=removed;post();}return root;"
            "};"
            "var origXParse=JSON.parse;"
            "var pruneXText=function(txt){"
                "if(off()||typeof txt!=='string'||!xQuickRe.test(txt))return txt;"
                "try{var obj=origXParse(txt);var before=count;pruneX(obj);return count>before?JSON.stringify(obj):txt;}catch(_){return txt;}"
            "};"
            "JSON.parse=function(text,reviver){"
                "var v=origXParse.apply(this,arguments);"
                "if(reviver||typeof text!=='string'||!xQuickRe.test(text))return v;"
                "try{return pruneX(v);}catch(_){return v;}"
            "};"
            "if(typeof Response!=='undefined'){"
                "if(Response.prototype.json){"
                    "var origXRJson=Response.prototype.json;"
                    "Response.prototype.json=function(){var p=origXRJson.apply(this,arguments);return isXApiUrl(this.url)?p.then(pruneX):p;};"
                "}"
                "if(Response.prototype.text){"
                    "var origXRText=Response.prototype.text;"
                    "Response.prototype.text=function(){var p=origXRText.apply(this,arguments);return isXApiUrl(this.url)?p.then(pruneXText):p;};"
                "}"
            "}"
            "if(typeof XMLHttpRequest!=='undefined')try{"
                "var origXOpen=XMLHttpRequest.prototype.open;"
                "XMLHttpRequest.prototype.open=function(m,u){this.__ckXUrl=typeof u==='string'?u:'';this.__ckXRaw=null;this.__ckXClean=null;this.__ckXObj=null;return origXOpen.apply(this,arguments);};"
                "var xRtDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'responseText');"
                "if(xRtDesc&&xRtDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'responseText',{configurable:true,get:function(){"
                        "var txt=xRtDesc.get.call(this);"
                        "if(!off()&&this.__ckXUrl&&isXApiUrl(this.__ckXUrl)&&typeof txt==='string'){"
                            "if(this.__ckXRaw===txt)return this.__ckXClean;"
                            "this.__ckXRaw=txt;this.__ckXClean=pruneXText(txt);return this.__ckXClean;"
                        "}"
                        "return txt;"
                    "}});"
                "}"
                "var xResDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'response');"
                "if(xResDesc&&xResDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'response',{configurable:true,get:function(){"
                        "var val=xResDesc.get.call(this);"
                        "if(!off()&&this.__ckXUrl&&isXApiUrl(this.__ckXUrl)){"
                            "if(typeof val==='string'){"
                                "if(this.__ckXRaw===val)return this.__ckXClean;"
                                "this.__ckXRaw=val;this.__ckXClean=pruneXText(val);return this.__ckXClean;"
                            "}"
                            "if(val&&typeof val==='object'&&this.responseType==='json'){"
                                "if(this.__ckXObj!==val){this.__ckXObj=val;try{pruneX(val);}catch(_){}}"
                            "}"
                        "}"
                        "return val;"
                    "}});"
                "}"
            "}catch(_){}"
        "}"
        "if(isLI){"
            "var liQuickRe=/urn:li:(?:sponsored|fsd_ad|fs_ad|ad[:_(])|sponsoredContent|isSponsored|adMetadata|PROMOTED|\"Promoted\"|\"Sponsored\"/i;"
            "var liUrnAdRe=/urn:li:(?:sponsored|fsd_ad|fs_ad|ad[:_(])/i;"
            "var isLIApiUrl=function(u){try{var p=new URL(u,location.href);return under(p.hostname,'linkedin.com')&&/^\\/voyager\\/api\\/(?:graphql|feed\\/|jobs\\/|search\\/)/i.test(p.pathname)&&!/messaging|notification|setting|preference/i.test(p.pathname+p.search);}catch(_){return false;}};"
            "var isLISponsoredEnt=function(e){"
                "if(!e||typeof e!=='object')return false;"
                "if(typeof e.entityUrn==='string'&&liUrnAdRe.test(e.entityUrn))return true;"
                "if(typeof e.urn==='string'&&liUrnAdRe.test(e.urn))return true;"
                "if(e.metadata&&e.metadata.isSponsored===true)return true;"
                "if(e.isSponsored===true||e.adMetadata||e.sponsoredContent)return true;"
                "var sub=e.actor&&e.actor.subDescription&&typeof e.actor.subDescription.text==='string'?e.actor.subDescription.text.trim():'';"
                "if(sub&&liPromoRe.test(sub))return true;"
                "var desc=e.actor&&e.actor.description&&typeof e.actor.description.text==='string'?e.actor.description.text.trim():'';"
                "if(desc&&liPromoRe.test(desc))return true;"
                "if(Array.isArray(e.footerItems)&&e.footerItems.some(function(fi){return fi&&(fi.type==='PROMOTED'||(fi.text&&typeof fi.text.text==='string'&&liPromoRe.test(fi.text.text.trim())));}))return true;"
                "return false;"
            "};"
            "var pruneLI=function(root){"
                "if(off()||!root||typeof root!=='object')return root;"
                "var bad=new Set(),seen=new WeakSet(),removed=0;"
                "if(Array.isArray(root.included)){"
                    "for(var i=0;i<root.included.length;i++){"
                        "var e=root.included[i];"
                        "if(isLISponsoredEnt(e)){"
                            "if(typeof e.entityUrn==='string')bad.add(e.entityUrn);"
                            "if(typeof e.urn==='string')bad.add(e.urn);"
                        "}"
                    "}"
                    "for(var i=0;i<root.included.length;i++){"
                        "var e=root.included[i];if(!e||typeof e!=='object')continue;"
                        "var ref=e['*update']||e.updateUrn||e['*jobPostingCard'];"
                        "if(typeof ref==='string'&&(bad.has(ref)||liUrnAdRe.test(ref))&&typeof e.entityUrn==='string')bad.add(e.entityUrn);"
                    "}"
                "}"
                "var isBadItem=function(it){"
                    "if(typeof it==='string')return bad.has(it)||liUrnAdRe.test(it);"
                    "if(it&&typeof it==='object'){"
                        "if(isLISponsoredEnt(it))return true;"
                        "var ref=it['*update']||it.updateUrn||it.entityUrn||it.urn||it['*jobPostingCard'];"
                        "if(typeof ref==='string'&&(bad.has(ref)||liUrnAdRe.test(ref)))return true;"
                    "}"
                    "return false;"
                "};"
                "var walk=function(o,d){"
                    "if(!o||typeof o!=='object'||d>18||seen.has(o))return;"
                    "seen.add(o);"
                    "if(Array.isArray(o)){for(var i=0;i<o.length;i++)walk(o[i],d+1);return;}"
                    "var keys=Object.keys(o);"
                    "for(var j=0;j<keys.length;j++){"
                        "var k=keys[j],val=o[k];"
                        "if(k==='included')continue;"
                        "if((k==='elements'||k==='*elements')&&Array.isArray(val)){"
                            "for(var m=val.length-1;m>=0;m--){if(isBadItem(val[m])){val.splice(m,1);removed++;}}"
                        "}"
                        "if(val&&typeof val==='object')walk(val,d+1);"
                    "}"
                "};"
                "walk(root,0);if(removed){count+=removed;post();}return root;"
            "};"
            "var origLIParse=JSON.parse;"
            "var pruneLIText=function(txt){"
                "if(off()||typeof txt!=='string'||!liQuickRe.test(txt))return txt;"
                "try{var obj=origLIParse(txt);var before=count;pruneLI(obj);return count>before?JSON.stringify(obj):txt;}catch(_){return txt;}"
            "};"
            "JSON.parse=function(text,reviver){"
                "var v=origLIParse.apply(this,arguments);"
                "if(reviver||typeof text!=='string'||!liQuickRe.test(text)||/^\\/(notifications|messaging|mypreferences|psettings|settings)(\\/|$)/i.test(location.pathname))return v;"
                "try{return pruneLI(v);}catch(_){return v;}"
            "};"
            "if(typeof Response!=='undefined'){"
                "if(Response.prototype.json){"
                    "var origLIRJson=Response.prototype.json;"
                    "Response.prototype.json=function(){var p=origLIRJson.apply(this,arguments);return isLIApiUrl(this.url)?p.then(pruneLI):p;};"
                "}"
                "if(Response.prototype.text){"
                    "var origLIRText=Response.prototype.text;"
                    "Response.prototype.text=function(){var p=origLIRText.apply(this,arguments);return isLIApiUrl(this.url)?p.then(pruneLIText):p;};"
                "}"
            "}"
            "if(typeof XMLHttpRequest!=='undefined')try{"
                "var origLIOpen=XMLHttpRequest.prototype.open;"
                "XMLHttpRequest.prototype.open=function(m,u){this.__ckLIUrl=typeof u==='string'?u:'';this.__ckLIRaw=null;this.__ckLIClean=null;this.__ckLIObj=null;return origLIOpen.apply(this,arguments);};"
                "var liRtDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'responseText');"
                "if(liRtDesc&&liRtDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'responseText',{configurable:true,get:function(){"
                        "var txt=liRtDesc.get.call(this);"
                        "if(!off()&&this.__ckLIUrl&&isLIApiUrl(this.__ckLIUrl)&&typeof txt==='string'){"
                            "if(this.__ckLIRaw===txt)return this.__ckLIClean;"
                            "this.__ckLIRaw=txt;this.__ckLIClean=pruneLIText(txt);return this.__ckLIClean;"
                        "}"
                        "return txt;"
                    "}});"
                "}"
                "var liResDesc=Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype,'response');"
                "if(liResDesc&&liResDesc.get){"
                    "Object.defineProperty(XMLHttpRequest.prototype,'response',{configurable:true,get:function(){"
                        "var val=liResDesc.get.call(this);"
                        "if(!off()&&this.__ckLIUrl&&isLIApiUrl(this.__ckLIUrl)){"
                            "if(typeof val==='string'){"
                                "if(this.__ckLIRaw===val)return this.__ckLIClean;"
                                "this.__ckLIRaw=val;this.__ckLIClean=pruneLIText(val);return this.__ckLIClean;"
                            "}"
                            "if(val&&typeof val==='object'&&this.responseType==='json'){"
                                "if(this.__ckLIObj!==val){this.__ckLIObj=val;try{pruneLI(val);}catch(_){}}"
                            "}"
                        "}"
                        "return val;"
                    "}});"
                "}"
            "}catch(_){}"
        "}"

        "var feedAttr='data-ck-shield-feed',cellAttr='data-ck-shield-cell',marked='['+feedAttr+']';"
        "var tweet='article[data-testid=\"tweet\"]',trend='[data-testid=\"trend\"]';"
        "var xCell='[data-testid=\"UserCell\"],[data-testid=\"eventHero\"],[id^=\"urt\"]>ul>li,div[role=\"article\"]';"
        "var xSide='aside,[data-testid=\"sidebarColumn\"] section,[data-testid=\"sidebarColumn\"] div[role=\"region\"]';"
        "var xCellWrap='[data-testid=\"cellInnerDiv\"]>div',placement='[data-testid=\"placementTracking\"]';"
        "var xCard=tweet+','+trend+','+xCell+','+xSide+','+xCellWrap;"
        "var liUpdates='.feed-shared-update-v2,.occludable-update,[data-view-name=\"feed-full-update\"],[data-urn^=\"urn:li:activity\"],'+"
            "'div[data-testid=\"mainFeed\"]>div[data-display-contents=\"true\"],[componentkey*=\"MAIN_FEED_\"]>div[data-display-contents=\"true\"],'+"
            "'.jobs-search-results__list-item,.scaffold-layout__list-item,.job-card-container,.job-card-list,[data-job-id],[data-occludable-job-id],[data-view-name=\"job-card\"],'+"
            "'.msg-conversation-listitem';"
        "var sponsored='[data-urn^=\"urn:li:sponsored\" i],[data-urn*=\"urn:li:sponsored\" i],[data-id*=\"urn:li:sponsored\" i],[componentkey*=\"urn:li:sponsored\" i],'+"
            "'[data-sponsored-tracking-url],[data-is-sponsored=\"true\"],article[data-is-sponsored=\"true\"],li[data-is-sponsored=\"true\"],[data-view-name*=\"feed-ad\" i],[data-ad-banner]';"
        "var liRail='aside section,.scaffold-layout__aside section,.scaffold-layout__aside .artdeco-card,[data-testid=\"rightRail\"] section';"
        "var liOwners=liUpdates+',[role=\"listitem\"]',liCard=liOwners+',[componentkey],'+sponsored+','+liRail;"
        "var feedSel=(isX?xCard:liCard)+','+marked;"
        "var liDisclosure='.update-components-actor__sub-description,.update-components-actor__sub-description--tla,.update-components-actor__description,'+"
            "'.feed-shared-actor__sub-description,.feed-shared-actor__description,.job-card-container__footer-item,'+"
            "'.job-card-container__footer-job-state,.job-card-list__promotion-label,.job-card-list__footer-wrapper li,.job-card-container__footer-wrapper li,'+"
            "'.msg-conversation-card__pill,.msg-s-message-list__sponsored-label,[data-view-name=\"feed-promotion-label\"],[data-view-name=\"job-card-promotion-label\"],[data-test-promoted-label]';"
        "var liFeedCtx='[data-testid=\"mainFeed\"],[componentkey*=\"MAIN_FEED_\"],[componentkey*=\"FeedType_\"],.scaffold-layout__main,.core-rail,.scaffold-layout__list,.jobs-search-results-list,.jobs-search-two-pane__results,.search-results-container,.reusable-search__entity-result-list,.msg-overlay-list-bubble__conversations-list,.msg-conversations-container__conversations-list';"
        "var xDisclosure='[data-testid=\"promotedIndicator\"],[data-testid=\"socialContext\"],[data-testid=\"adLabel\"],[data-testid=\"promotedLabel\"],'+"
            "'[class*=\"data-ad-disclosure\"],[id$=\"-promoted\"],[aria-label=\"Promoted\"],[aria-label=\"Ad\"]';"
        "var xAdMarks='[data-testid$=\"-impression-pixel\"],[class*=\"data-ad-disclosure\"],[id$=\"-promoted\"],a[href*=\"?twclid=\"],a[href*=\"&twclid=\"],a[href*=\"src=promoted_trend_click\"],[data-href*=\"src=promoted_trend_click\"],a[aria-label=\"Follow the action\"]';"
        "var xPromoSvg='svg path[d$=\"10H8.996V8h7v7z\"],svg path[d*=\"M19.498 3h-15c-1.381\"]';"
        // A component can be a small actor/footer inside a card. A prior hide marker
        // is never a boundary: it may belong to yesterday's contents of the node.
        "var dormant='[hidden],template,[inert],[aria-hidden=\"true\"]';"
        "var protectedBase='nav,[role=\"navigation\"],[role=\"menu\"],[role=\"menubar\"],[role=\"dialog\"],[role=\"alertdialog\"],dialog,[aria-modal=\"true\"],[contenteditable],[hidden],template,[inert]';"
        "var protectedFeed=protectedBase+',[aria-hidden=\"true\"]';"
        "var liProse='.feed-shared-update-v2__description,.update-components-text,.update-components-commentary,.feed-shared-inline-show-more-text,'+"
            "'.update-components-article__title,.comments-comment-item,.comments-comments-list,[data-view-name=\"feed-commentary\"],'+"
            "'[data-testid=\"expandable-text-box\"],[data-view-name=\"feed-update-commentary\"],.feed-shared-text,blockquote,pre,code';"
        "var liExclude='button,[role=\"button\"],'+liProse;"
        "var xExclude='[data-testid=\"User-Name\"],[data-testid=\"UserName\"],[data-testid=\"tweetText\"],[data-testid=\"UserAvatar-Container\"],'+"
            "'[data-testid=\"card.wrapper\"],[data-testid=\"cardPoll\"],[data-testid=\"tweetPhoto\"],[data-testid=\"videoPlayer\"],'+"
            "'[data-testid=\"reply\"],[data-testid=\"retweet\"],[data-testid=\"like\"],[data-testid=\"bookmark\"],time';"
        // Extract visible label text, ignoring LinkedIn's duplicated .visually-hidden/.sr-only spans.
        "var cleanText=function(el){"
            "var out='';"
            "var walk=function(n){"
                "if(n.nodeType===3){out+=n.data;return;}"
                "if(n.nodeType!==1)return;"
                "if(n!==el&&(n.hidden||n.style?.display==='none'||n.style?.visibility==='hidden'||n.style?.opacity==='0'||n.style?.fontSize==='0px'||n.matches('.visually-hidden,.sr-only,.a11y-text,script,style,noscript')))return;"
                "for(var c=n.firstChild;c;c=c.nextSibling)walk(c);"
            "};"
            "walk(el);"
            "var strip=function(v){return v.replace(/[\\u200b-\\u200f\\u2060\\ufeff\\u00ad]/g,'').replace(/\\s+/g,' ').trim().normalize();};"
            "var t=strip(out);"
            "if(t)return t;"
            "return strip(el.textContent||'');"
        "};"
        "var feedOwner=function(el){"
            "if(isX){"
                "var xo=el.closest(tweet+','+trend+','+xCell+','+xSide);"
                "if(xo)return xo;"
                "return el.closest(xCellWrap);"
            "}"
            "var owner=el.closest(liOwners+',article'),component=el.closest('[componentkey]');"
            "if(owner?.matches(liOwners))return owner;"
            "if(!owner&&el.closest(liRail))return el.closest(liRail);"
            "return !owner||owner.contains(component)?component:null;"
        "};"
        // Track only the path to a matching disclosure. The owner may already
        // be hidden by our own marker, so neither test it nor require layout.
        "var disclosurePath=new WeakSet();"
        "var disclosed=function(el,card){"
            "var active=true;"
            "for(var n=el;n&&n!==card;n=n.parentElement){"
                "disclosurePath.add(n);"
                "var cs=getComputedStyle(n);if(cs.display==='none'||cs.visibility==='hidden')active=false;"
            "}"
            "return active;"
        "};"
        "var disclosure=function(card,sel,re,exclude,allowAriaHiddenLeaf){"
            "var prot=allowAriaHiddenLeaf?protectedBase:protectedFeed;"
            "for(var el of card.querySelectorAll(sel)){"
                "if(el.closest(prot+(exclude?','+exclude:''))||feedOwner(el)!==card)continue;"
                "if(allowAriaHiddenLeaf&&el.parentElement&&el.parentElement!==card&&el.parentElement.closest('[aria-hidden=\"true\"]')&&!el.parentElement.matches(liDisclosure))continue;"
                "if(re){"
                    "var al=(el.getAttribute('aria-label')||'').trim().normalize();"
                    "var tx=cleanText(el);"
                    "if(!al&&!tx){"
                        "var ps=function(p){var c=getComputedStyle(el,p).content;return c&&c!=='none'&&c!=='normal'?c.replace(/^[\"']|[\"']$/g,'').trim().normalize():'';};"
                        "tx=ps('::before')||ps('::after');"
                    "}"
                    "if((!al||!re.test(al))&&(!tx||!re.test(tx)))continue;"
                "}"
                "if(disclosed(el,card))return true;"
            "}"
            "return false;"
        "};"
        "var excludedRoute=function(){return isLI&&/^\\/(notifications|mypreferences|psettings|settings)(\\/|$)/i.test(location.pathname);};"
        "var isMessagingRoute=function(){return isLI&&/^\\/messaging(\\/|$)/i.test(location.pathname);};"
        "var isLIRealFeedCard=function(card){return !card.matches('.msg-conversation-listitem')&&(card.matches(liUpdates)||!!card.closest(liFeedCtx));};"
        "var feedReason=function(card){"
            "for(var n=card;n;n=n.getRootNode().host)if(n.closest(protectedFeed))return '';"
            "if(card.querySelector('dialog[open]'))return '';"
            "if(isX){"
                "if(card.matches(tweet+','+trend+','+xCell)){"
                    "if(card.closest(placement)||card.querySelector(placement))return 'placement';"
                    "for(var am of card.querySelectorAll(xAdMarks))if(!am.closest(protectedBase)&&feedOwner(am)===card)return 'admark';"
                    "for(var sv of card.querySelectorAll(xPromoSvg))if(!sv.closest(protectedBase+','+xExclude)&&feedOwner(sv)===card&&disclosed(sv,card))return 'icon';"
                    "var ex=card.matches(trend+',[data-testid=\"UserCell\"],[data-testid=\"eventHero\"]')?xExclude:'a,[role=\"link\"],'+xExclude;"
                    "if(disclosure(card,xDisclosure,xPromoRe,ex,true))return 'disclosure';"
                    "for(var sp of card.querySelectorAll('span,div')){"
                        "if(sp.childElementCount>2||sp.closest(protectedBase+','+ex)||sp.querySelector(ex)||feedOwner(sp)!==card)continue;"
                        "var stx=cleanText(sp);"
                        "if(stx&&stx.length<=60&&xPromoRe.test(stx)&&disclosed(sp,card))return 'disclosure';"
                    "}"
                "}else if(card.matches(xCellWrap)){"
                    "if(card.querySelector(tweet+','+trend+','+xCell))return '';"
                    "if(card.querySelector(placement+','+xAdMarks))return 'placement';"
                    "for(var hd of card.querySelectorAll('h2,span')){"
                        "if(hd.childElementCount>2||hd.closest(protectedBase))continue;"
                        "if(/^(?:Promoted Post|Promowany Post|Post promovat|プロモポスト)$/i.test(cleanText(hd))&&disclosed(hd,card))return 'disclosure';"
                    "}"
                    "var ct=card.textContent.trim();"
                    "if(ct.length<360&&!card.querySelector('nav,[role=\"navigation\"],form,input,textarea')&&/(?:Subscribe to Premium|Upgrade to Premium|Go ad-free)/i.test(ct)&&/(?:Get rid of ads|ad-free|unlock|subscribe)/i.test(ct))return 'premium';"
                "}else if(card.matches(xSide)&&!card.querySelector('article,main')){"
                    "var txt=card.textContent.trim();"
                    "if(txt.length<420&&/(?:Subscribe to Premium|Upgrade to Premium|Try Premium|Ad-free)/i.test(txt)&&/(?:Get rid of ads|unlock|subscribe|revenue|experience)/i.test(txt))return 'premium';"
                "}"
            "}else if(isLI&&!excludedRoute()&&card.matches(liCard)){"
                "if(isMessagingRoute()&&!card.matches('.msg-conversation-listitem'))return '';"
                "if(card.matches(liRail)&&!card.matches(liOwners)){"
                    "if(card.querySelector('iframe[title=\"Advertisement\" i],iframe[componentkey$=\"_ad\"],.ad-banner,.ad-banner-container,[data-ad-banner]'))return 'rail-ad';"
                    "for(var rb of card.querySelectorAll('span,p,div')){"
                        "if(rb.childElementCount>1||rb.closest(protectedBase+','+liExclude))continue;"
                        "if(/^(?:Ad|Promoted|Sponsored)$/i.test(cleanText(rb))&&disclosed(rb,card))return 'rail-ad';"
                    "}"
                    "return '';"
                "}"
                "if(card.matches(sponsored)&&!card.closest(liExclude)&&(card.matches(liOwners)||!feedOwner(card)?.matches(liOwners)))return 'sponsored';"
                "if(card.matches(liOwners)&&disclosure(card,sponsored,null,liExclude,false))return 'sponsored';"
                "if(disclosure(card,liDisclosure,liPromoRe,liExclude,true))return 'promotion';"
                "if(isLIRealFeedCard(card)){"
                    "for(var al of card.querySelectorAll('a[href*=\"/ad/\"],a[href*=\"li_fat_id=\"]'))if(!al.closest(protectedBase+','+liProse)&&feedOwner(al)===card&&disclosed(al,card))return 'sponsored';"
                    "for(var el of card.querySelectorAll('p,span,li,div')){"
                        "if(el.childElementCount>2||el.closest(protectedBase+','+liExclude)||el.querySelector(liProse)||feedOwner(el)!==card)continue;"
                        "if(el.parentElement&&el.parentElement!==card&&el.parentElement.closest('[aria-hidden=\"true\"]')&&!el.parentElement.matches(liDisclosure))continue;"
                        "var lt=cleanText(el);"
                        "if(lt&&lt.length<=90&&liPromoRe.test(lt)&&disclosed(el,card))return 'promotion';"
                    "}"
                "}"
            "}"
            "return '';"
        "};"
        "var visitMatches=function(root,selector,fn){"
            "if(!root.isConnected||!root.querySelectorAll)return;"
            "if(root.matches?.(selector))fn(root);root.querySelectorAll(selector).forEach(fn);"
        "};"
        // Keep X's cellInnerDiv direct child synced with a hidden ad card so zero divider/padding gap remains,
        // while staying 100% reversible when virtualized cells recycle for organic posts.
        "var cellExclusive=function(w){"
            "if(!w.querySelector(marked))return false;"
            "if(isLI)return w.querySelectorAll('[role=\"listitem\"]').length<=1;"
            "var cell=w.closest('[data-testid=\"cellInnerDiv\"]');"
            "return !!cell&&!cell.querySelector('nav,[role=\"navigation\"]')&&cell.querySelectorAll(tweet+','+trend+','+xCell).length<=1;"
        "};"
        "var syncXCell=function(card,hide){"
            "if(isLI&&card.matches('[role=\"listitem\"]')){"
                "var dc=card.parentElement;"
                "if(dc&&dc.matches('div[data-display-contents=\"true\"]')){"
                    "if(hide&&cellExclusive(dc))dc.setAttribute(cellAttr,'');"
                    "else if(!cellExclusive(dc))dc.removeAttribute(cellAttr);"
                "}"
                "return;"
            "}"
            "if(!isX||!card.matches(tweet+','+trend+','+xCell))return;"
            "var cell=card.closest('[data-testid=\"cellInnerDiv\"]');if(!cell)return;"
            "var wrap=card;while(wrap.parentElement&&wrap.parentElement!==cell)wrap=wrap.parentElement;"
            "if(wrap===card||wrap.parentElement!==cell)return;"
            "if(hide&&cellExclusive(wrap))wrap.setAttribute(cellAttr,'');"
            "else if(!cellExclusive(wrap))wrap.removeAttribute(cellAttr);"
        "};"
        "var feedQueue=new Set(),feedTimer=0,routeDirty=false,excluded=excludedRoute(),lastPath=location.pathname;"
        "var feedRoots=new Map(),shadowStyles=new WeakMap(),rootsChanged=function(){};"
        "var scanFeed=function(n){if(isX||isLI)visitMatches(n,feedSel,function(card){feedQueue.add(card);});};"
        "var flushFeed=function(){"
            "feedTimer=0;injectCss();"
            "if(routeDirty){routeDirty=false;for(var root of feedRoots.keys())scanFeed(root);}"
            "if(!off()){"
                "feedQueue.forEach(function(card){"
                    "if(!card.isConnected)return;"
                    "var old=card.getAttribute(feedAttr),reason=feedReason(card);"
                    "if(reason&&old!==reason){card.setAttribute(feedAttr,reason);syncXCell(card,true);if(!old)count++;}"
                    "else if(!reason){if(old)card.removeAttribute(feedAttr);syncXCell(card,false);}"
                "});"
                "for(var root of feedRoots.keys())root.querySelectorAll('['+cellAttr+']').forEach(function(w){if(!cellExclusive(w))w.removeAttribute(cellAttr);});"
            "}"
            "feedQueue.clear();post();"
        "};"
        "var scheduleFeed=function(){if(!feedTimer&&(routeDirty||feedQueue.size))feedTimer=setTimeout(flushFeed,50);};"
        "var routeChanged=function(){"
            "var next=excludedRoute(),path=location.pathname;"
            "if(!feedRoots.size||(excluded===next&&lastPath===path))return;"
            "excluded=next;lastPath=path;routeDirty=true;scheduleFeed();"
        "};"
        "if(isLI||isX){"
            "if(window.navigation?.addEventListener)window.navigation.addEventListener('currententrychange',routeChanged);"
            // Some documents expose Navigation but emit no entry event for history writes.
            "for(let key of ['pushState','replaceState'])try{"
                "let original=History.prototype[key];"
                "History.prototype[key]=function(...args){var result=original.apply(this,args);routeChanged();return result;};"
            "}catch(_){}"
            "window.addEventListener('popstate',routeChanged);"
        "}"
        "var feedOptions={childList:true,subtree:true,characterData:true,attributes:true,attributeOldValue:true,"
            "attributeFilter:['role','aria-label','hidden','aria-hidden','inert','contenteditable','aria-modal','open','class','style'].concat("
                "isX?['data-testid','href','data-href','id']:['componentkey','data-urn','data-id','data-view-name','data-job-id','data-occludable-job-id','data-is-sponsored','data-sponsored-tracking-url','data-display-contents'])};"
        "var feedClasses=new Set((liUpdates+','+liDisclosure+','+liExclude).match(/\\.[\\w-]+/g));"
        "var relevantClass=function(m){"
            "var old=(m.oldValue||'').split(/\\s+/),now=m.target.classList;"
            "return old.some(c=>feedClasses.has('.'+c)&&!now.contains(c))||Array.from(now).some(c=>feedClasses.has('.'+c)&&!old.includes(c));"
        "};"
        "var invalidateFeed=function(m){"
            "var target=m.type==='characterData'?m.target.parentElement:m.target,attr=m.attributeName;"
            "if(!target?.closest)return;"
            "if(attr==='style'||attr==='class'&&(isX||!relevantClass(m))){"
                "if(disclosurePath.has(target)){var owner=feedOwner(target);if(owner)feedQueue.add(owner);}"
                "return;"
            "}"
            // Reclassifying a boundary may move ownership in either direction.
            "for(var card=target.closest(feedSel);card;card=card.parentElement?.closest(feedSel)){"
                "feedQueue.add(card);"
                "if((!attr||card!==target)&&card.matches(isX?tweet+','+trend+','+xCell:liOwners))break;"
            "}"
            "if(attr&&attr!=='aria-label'&&attr!=='href'){"
                "scanFeed(target);"
                "for(var root of feedRoots.keys())if(root.host&&target.contains(root.host))scanFeed(root);"
            "}"
        "};"

        // Observe open roots separately, including those built while detached. Share
        // discovery with scroll recovery; no dependency on appearance settings.
        "var discoverRoots=function(node){"
            "if(!node.isConnected||!node.querySelectorAll)return;"
            "if(node.shadowRoot)watchRoot(node.shadowRoot);"
            "for(var el of node.querySelectorAll('*'))if(el.shadowRoot)watchRoot(el.shadowRoot);"
        "};"
        "var rootMutations=function(records){"
            "var removed=false;"
            "for(var m of records){"
                "if(isX||isLI)invalidateFeed(m);"
                "for(var node of m.addedNodes)if(node.nodeType===1){scanFeed(node);discoverRoots(node);}"
                "if(m.removedNodes.length)removed=true;"
            "}"
            "if(removed)feedRoots.forEach(function(obs,root){"
                "if(!root.isConnected){obs.disconnect();feedRoots.delete(root);}"
                "else{"
                    "if(root.host&&shadowStyles.has(root)&&!shadowStyles.get(root).isConnected)root.append(shadowStyles.get(root));"
                    "root.querySelectorAll('['+cellAttr+']').forEach(function(w){if(!cellExclusive(w))w.removeAttribute(cellAttr);});"
                "}"
            "});"
            "scheduleFeed();rootsChanged();"
        "};"
        "var watchRoot=function(root){"
            "if(feedRoots.has(root)||!root.isConnected)return;"
            "var obs=new MutationObserver(rootMutations);feedRoots.set(root,obs);"
            "if(root.host&&(isX||isLI)){"
                "var style=shadowStyles.get(root)||document.createElement('style');"
                "if(!style.isConnected){style.textContent=marked+',['+cellAttr+']{display:none!important}';root.append(style);}"
                "shadowStyles.set(root,style);"
            "}"
            "obs.observe(root,isX||isLI?feedOptions:{childList:true,subtree:true});"
            "scanFeed(root);discoverRoots(root);scheduleFeed();rootsChanged();"
        "};"
        "var shadowHooked=false;"
        "var startFeed=function(){"
            "if(off())return;"
            "if(!shadowHooked)try{"
                "var attach=Element.prototype.attachShadow;"
                "Element.prototype.attachShadow=function(...args){"
                    "var root=attach.apply(this,args);"
                    "if(root.mode==='open')queueMicrotask(function(){if(feedRoots.size)watchRoot(root);});"
                    "return root;"
                "};shadowHooked=true;"
            "}catch(_){}"
            "watchRoot(document);routeChanged();"
        "};"
        "var stopFeed=function(){"
            "feedRoots.forEach(function(obs){obs.disconnect();});feedRoots.clear();"
            "clearTimeout(feedTimer);feedTimer=0;feedQueue.clear();routeDirty=false;"
        "};"
        "if(isX||isLI){startFeed();window.addEventListener('pageshow',startFeed);document.addEventListener('DOMContentLoaded',function(){if(!off()){routeDirty=true;scheduleFeed();}},{once:true});}"
        "window.addEventListener('pagehide',stopFeed);"

        // Never collapse a generic layout wrapper, dormant menu, dialog or control.
        "var wrappers='.ad-container,.ad-wrapper,.ads-wrapper,.ad-banner,.ad-banner-container,.ads-container,.ad-unit-container,.ad-unit,.ad-slot-header,.ad-slot-header__wrapper,.adSlotHeaderContainer,'+"
            "'.ad-slot_redesign,.ad-leaderboard,.duet--ad,.m-ad,.dotcom-ad,[data-ad-container],[data-ad-banner],[data-view-name=\"ad-banner\"],[data-testid=\"ad-container\"],[data-ad-slot],#fcac,'+"
            "'[class^=\"AdWrapper\"],[class*=\"StickyHeroAdWrapper\"],[class*=\"ad-banner-wrapper\"],[class*=\"ad-slot-container\"]';"
        "var slots=wrappers+',ins.adsbygoogle,[id^=\"google_ads_iframe\"],[id^=\"div-gpt-ad\"],[data-ad-unit],[data-testid=\"ad-unit\"],[data-testid=\"ad-slot\"],'+"
            "'.OUTBRAIN,[id^=\"taboola-\"],.taboola-widget,[data-component=\"ad-slot\"],.ad-slot,.advertisement,.sponsored-ad,.ad-placeholder,.ad-stickyhero,'+"
            "'.adbox,.ad-box,.adsbox,.ad_box,.banner-ad,.banner_ad,.text-ad,.textAd,#ad-banner,#ad_banner,#ads-banner,#banner-ad,.ad-zone,'+"
            "'shreddit-ad-post,shreddit-comments-page-ad,fbs-ad,iframe[id^=\"__clb-\"]';"
        "var controls='dialog,[role=\"dialog\"],[aria-modal=\"true\"],nav,header,[role=\"navigation\"],[role=\"menu\"],[role=\"menubar\"],[role=\"menuitem\"],'+"
            "'[role=\"button\"],[role=\"link\"],a,button,input,select,textarea,form,[contenteditable],[role=\"textbox\"],[tabindex]';"
        "var adTxt=/^(advertisement|ad feedback|sponsored|sponsored content|paid content|sponsor message|promoted|continue reading below|article continues below|story continues below|ad)?[:\\s]*$/i;"
        "var gone=function(e){return getComputedStyle(e).display==='none';};"
        "var slotAttr='data-ck-shield-slot',slotMark='['+slotAttr+']';"
        "var unsafe=function(el){return el.closest(controls+','+protect+',article')||el.querySelector(controls+','+protect+',main,article,[hidden],[aria-hidden=\"true\"],video,canvas,picture')||(isLI&&el.closest(liOwners));};"
        "var collapse=function(el,hide){"
            "for(var d=0;d<6;d++){"
                "var w=el.parentElement;if(!w||!w.matches(wrappers)||unsafe(w)||!adTxt.test(w.textContent.trim()))break;"
                "if(!Array.from(w.children).every(function(c){"
                    "return c===el||c.hasAttribute(slotAttr)||(!c.childElementCount&&!gone(c)&&c.matches('span,p,small')&&c.textContent.trim()&&adTxt.test(c.textContent.trim()));"
                "}))break;"
                "hide(w);el=w;"
            "}"
        "};"
        "var markSlot=function(el){el.setAttribute(slotAttr,'');};"
        "var checkSlot=function(el){"
            "var known=el.matches('shreddit-ad-post,shreddit-comments-page-ad,fbs-ad,#fcac,iframe[id^=\"__clb-\"],ins.adsbygoogle,[id^=\"div-gpt-ad\"],[id^=\"google_ads_iframe\"],.OUTBRAIN,[id^=\"taboola-\"]');"
            "if(!el.matches(slots)||unsafe(el)||!known&&(!adTxt.test(el.textContent.trim())||el.querySelector('iframe,img,audio,svg')||Array.from(el.children).some(gone))){"
                "el.removeAttribute(slotAttr);return;"
            "}"
            "if(!el.hasAttribute(slotAttr)){markSlot(el);count++;}collapse(el,markSlot);"
        "};"

        // Do not infer consent or change CMP state. Only a confirmed ad-block wall
        // can own scroll recovery. Removing our markers restores the page's styles.
        "var dialogs='dialog,[role=\"dialog\"],[role=\"alertdialog\"],[aria-modal=\"true\"],tp-yt-paper-dialog';"
        "var wallSel='.fc-ab-root'+(isYT?',ytd-enforcement-message-view-model':'');"
        "var overlaySel=dialogs+','+wallSel+',body>div,body>aside,body>section,[style*=\"fixed\" i],[class*=\"adblock\" i],[id*=\"adblock\" i]';"
        "var protect='form,input,select,textarea,object,embed,[contenteditable],[role=\"textbox\"],[role=\"switch\"],'+"
            "'[role=\"menu\"],[role=\"listbox\"],[role=\"combobox\"],button[type=\"submit\"],#onetrust-pc-sdk,[id*=\"consent\" i],[id*=\"cookie\" i],'+"
            "'[id*=\"login\" i],[id*=\"payment\" i],[id*=\"checkout\" i],[class*=\"sign-in\" i],[class*=\"payment\" i]';"
        "var wallAttr='data-ck-shield-wall',walls=new Map(),locks=new Map();"
        // A request to turn off the blocker, with its own "allow ads" control and nothing to fill in.
        // That is proof enough to override the sign-in and open-dialog guards below.
        // Some pages hold "the" and "your" side by side and show one, so the words can run together.
        "var askWall=/disabl(?:e|ing)\\s+(?:(?:your|the|an?|any)\\s*)*ad[ -]?block|powered by admiral/i;"
        "var plainWall=function(o){"
            "var t=o.textContent;"
            "return t.length<4000&&askWall.test(t)&&!o.querySelector('form,input,select,textarea,iframe,main,article,nav')&&"
                "Array.from(o.querySelectorAll('button,a,[role=\"button\"]')).some(function(b){return /^\\s*(?:allow ads|continue without (?:disabling|supporting)|i(?:'|\u2019)?(?:ve|ll| have| will) disabled?|(?:disable|turn off) (?:my |your )?ad ?block)/i.test(b.textContent);});"
        "};"
        "var reopened=0,tries=new WeakMap();"
        "var shut=function(o){if(o.localName==='dialog'&&o.open&&reopened<5&&plainWall(o)){reopened++;o.close();}};"
        "var wallEvidence=function(o){"
            "var plain=plainWall(o);"
            "if(!o.isConnected||o.hidden||o.style.display==='none'||o.getAttribute('aria-hidden')==='true')return false;"
            "var known=o.matches(wallSel)||(isYT&&o.matches(dialogs)&&o.querySelector('ytd-enforcement-message-view-model'));"
            "if(!known&&!walls.has(o)&&!o.matches(dialogs)&&!['fixed','sticky'].includes(getComputedStyle(o).position))return false;"
            "if(o.closest(protect)||o.querySelector(protect+',iframe,main,article,nav'))return false;"
            "if(!plain&&(o.closest('dialog[open]')||o.querySelector('dialog[open]')))return false;"
            "var txt=o.textContent.trim();"
            "if(txt.length>4000||!plain&&/cookie preferences|privacy (choices|settings|preferences)|manage privacy|sign[ -]?in|log[ -]?in|checkout|payment/i.test(txt))return false;"
            "if(!plain&&/cookies?|privacy|consent/i.test(txt)&&o.querySelector('button,[role=\"button\"],a[href]'))return false;"
            "if(!known&&!askWall.test(txt))return false;"
            "if(walls.has(o))return known||o.matches(dialogs)||['fixed','sticky'].includes(getComputedStyle(o).position);"
            "var cs=getComputedStyle(o);"
            "if(cs.display==='none'||cs.visibility==='hidden'||cs.opacity==='0')return false;"
            "var r=o.getBoundingClientRect();return known?r.width>0&&r.height>0:r.width>=240&&r.height>=50;"
        "};"
        "var restoreLocks=function(){"
            "locks.forEach(function(prev,el){"
                "if(el.style.getPropertyValue('overflow-y')==='auto'&&el.style.getPropertyPriority('overflow-y')==='important')"
                    "el.style.setProperty('overflow-y',prev[0],prev[1]);"
            "});"
            "locks.clear();"
        "};"
        "var lockObs=new MutationObserver(function(){syncWalls();});"
        "var syncWalls=function(){"
            "lockObs.disconnect();"
            "walls.forEach(function(backdrop,o){"
                "if(off()||!wallEvidence(o)){"
                    "o.removeAttribute(wallAttr);backdrop?.removeAttribute(wallAttr);walls.delete(o);"
                "}"
            "});"
            "if(!walls.size){restoreLocks();if(!isX&&!isLI)stopFeed();return;}"
            "if(!feedRoots.size)startFeed();"
            "var modal=false;"
            "var opts={attributes:true,attributeFilter:['class','style','hidden','aria-hidden','inert','open','role','aria-modal']};"
            "for(var root of feedRoots.keys())root.querySelectorAll(dialogs).forEach(function(el){"
                "if(el.closest('['+wallAttr+']'))return;"
                "var active=!!el.getClientRects().length;"
                "for(var n=el;n;n=n.parentElement||n.getRootNode().host){"
                    "lockObs.observe(n,opts);"
                    "if(!active)continue;"
                    "var cs=getComputedStyle(n);"
                    "if(n.matches(dormant)||cs.visibility==='hidden'||cs.opacity==='0'||cs.pointerEvents==='none')active=false;"
                "}"
                "if(active)modal=true;"
            "});"
            "if(modal)restoreLocks();"
            "for(var el of [document.documentElement,document.body]){"
                "if(!el)continue;"
                "if(!modal&&getComputedStyle(el).overflowY==='hidden'){"
                    "locks.set(el,[el.style.getPropertyValue('overflow-y'),el.style.getPropertyPriority('overflow-y')]);"
                    "el.style.setProperty('overflow-y','auto','important');"
                "}"
                "lockObs.observe(el,opts);"
            "}"
            "walls.forEach(function(_,o){lockObs.observe(o,opts);});"
        "};"
        "var checkOverlays=function(roots){"
            "var cands=new Set(overlayTargets);"
            "for(var root of roots){"
                "var near=root.closest(overlaySel);if(near)cands.add(near);"
                "visitMatches(root,overlaySel,function(o){cands.add(o);});"
            "}"
            // Some walls sit inside a plain wrapper that takes no space of its own.
            "for(var w of Array.from(cands))if(w.parentElement===document.body&&!w.offsetHeight&&w.childElementCount&&w.childElementCount<4)"
                "w.querySelectorAll(':scope>*,:scope>*>*').forEach(function(n){if(n.childElementCount<40)cands.add(n);});"
            "for(var o of cands){"
                "if(isYT&&o.matches('ytd-enforcement-message-view-model'))o=o.closest(dialogs)||o;"
                "if(walls.has(o))shut(o);"
                "if(walls.has(o)||o.closest('['+wallAttr+']'))continue;"
                // A wall can fade in with no further change to the page. Look again a few times.
                "if(!wallEvidence(o)){"
                    "var n=tries.get(o)||0;"
                    "if(n<6&&plainWall(o)){tries.set(o,n+1);setTimeout(function(o){overlayTargets.add(o);queue();},500*(n+1),o);}"
                    "continue;"
                "}"
                "var backdrop=null;"
                "if(o.matches('.fc-ab-root'))backdrop=o.parentElement?.querySelector(':scope > .fc-ab-backdrop');"
                "else if(isYT&&o.querySelector('ytd-enforcement-message-view-model'))backdrop=o.parentElement?.querySelector(':scope > tp-yt-iron-overlay-backdrop');"
                "if(backdrop?.matches('dialog[open]')||backdrop?.querySelector('dialog[open]'))backdrop=null;"
                "o.setAttribute(wallAttr,'');backdrop?.setAttribute(wallAttr,'');walls.set(o,backdrop);count++;shut(o);"
            "}"
            "if(walls.size)syncWalls();"
        "};"

        // Normal documents are terminal until navigation. Watch placeholders
        // briefly, and keep evidence for hidden frames live until reset.
        "var liWatchedFr=new Map(),liDoneFr=new WeakMap();"
        "var stopLIFrameWatch=function(fr){"
            "var rec=liWatchedFr.get(fr);if(!rec)return;"
            "liWatchedFr.delete(fr);rec.mo.disconnect();clearTimeout(rec.timer);clearTimeout(rec.deadline);"
        "};"
        "var restoreFrameStyles=function(saved){"
            "for(var [el,value,priority] of saved){"
                "if(el.style.display==='none'&&el.style.getPropertyPriority('display')==='important')el.style.setProperty('display',value,priority);"
            "}"
        "};"
        "var resetLIFrame=function(fr){"
            "var saved=liWatchedFr.get(fr)?.saved;"
            "stopLIFrameWatch(fr);liDoneFr.delete(fr);"
            "if(saved)restoreFrameStyles(saved);"
        "};"
        "var frameLabel=/^(advertisement|promoted|sponsored)$/i;"
        "var frameAd=function(body){"
            "if(!body)return false;"
            "for(var el of body.querySelectorAll('[data-ad]:not([data-ad=\"false\"]),[data-ad-slot],a[href*=\"/ad/\"]'))if(!el.closest(dormant))return true;"
            "if(!body.querySelector('.ad-banner,[data-ad-click],[aria-label=\"Ad choices\" i]'))return false;"
            "return Array.from(body.querySelectorAll('div,span,p,small,label')).some(el=>!el.closest(dormant)&&frameLabel.test(el.textContent.trim()));"
        "};"
        "var checkLIFrame=function(fr){"
            "if(!fr.isConnected||off()){resetLIFrame(fr);return;}"
            "var fd=null;try{fd=fr.contentDocument;}catch(_){}"
            "var srcAttr=fr.getAttribute('src')||'';"
            "var ad=frameLabel.test((fr.title||fr.getAttribute('aria-label')||'').trim())||/_ad$/i.test(fr.getAttribute('componentkey')||'')||"
                "fr.classList.contains('ad-banner')||/\\/(?:tscp-serving|ad\\/start|ad\\/)/i.test(srcAttr)||(!!srcAttr&&isBlockedHost(srcAttr));"
            "if(!fd&&!ad){resetLIFrame(fr);return;}"
            "if(fd&&liDoneFr.get(fr)===fd&&!ad)return;"
            "if(liDoneFr.has(fr)||liWatchedFr.has(fr)&&liWatchedFr.get(fr).doc!==fd)resetLIFrame(fr);"
            "var saved=liWatchedFr.get(fr)?.saved;"
            // Hidden frames have no layout box. Recheck evidence and keep only
            // the wrappers that are still exclusively occupied by the frame.
            "if(saved){"
                "if(ad||(fd&&frameAd(fd.body))){"
                    "var keep=1;collapse(fr,function(w){if(saved[keep]?.[0]===w)keep++;});"
                    "if(keep<saved.length){"
                        "restoreFrameStyles(saved.splice(keep));stopLIFrameWatch(fr);watchLIFrame(fr,fd,saved);"
                    "}"
                    "return;"
                "}"
                "resetLIFrame(fr);"
            "}"
            "if(ad){"
                "stopLIFrameWatch(fr);saved=[];"
                "var hide=function(el){"
                    "saved.push([el,el.style.display,el.style.getPropertyPriority('display')]);el.style.setProperty('display','none','important');"
                "};"
                "hide(fr);collapse(fr,hide);watchLIFrame(fr,fd,saved);count++;post();return;"
            "}"
            "var r=fr.getBoundingClientRect();"
            "var rail=r.width>=200&&r.width<=420&&r.height>=150&&r.height<=650;"
            "var banner=r.width>=280&&r.width<=1000&&r.height>=48&&r.height<=120;"
            "if(!rail&&!banner){stopLIFrameWatch(fr);return;}"
            // document.write into about:blank inherits the enclosing page URL in WebKit.
            "if(fd.URL!=='about:blank'&&fd.URL!=='about:srcdoc'&&!((!fr.src||fr.src==='about:blank')&&fd.URL===location.href)){stopLIFrameWatch(fr);return;}"
            "var body=fd.body,txt=body?.textContent.trim()||'';"
            "if(frameAd(body)){"
                "stopLIFrameWatch(fr);saved=[];"
                "var hide2=function(el){"
                    "saved.push([el,el.style.display,el.style.getPropertyPriority('display')]);el.style.setProperty('display','none','important');"
                "};"
                "hide2(fr);collapse(fr,hide2);watchLIFrame(fr,fd,saved);count++;post();return;"
            "}"
            "var transient=!body||/^(loading|please wait)?[.\\s…]*$/i.test(txt)&&!body.querySelector('input,form,canvas,iframe,video,button,a[href],[contenteditable]')||"
                "body.matches('[aria-busy=\"true\"]')||body.querySelector('[aria-busy=\"true\"],[role=\"progressbar\"],.skeleton');"
            "if(!transient){liDoneFr.set(fr,fd);stopLIFrameWatch(fr);return;}"
            "if(!liWatchedFr.has(fr))watchLIFrame(fr,fd);"
        "};"
        "var watchLIFrame=function(fr,fd,saved){"
            "var rec={doc:fd,saved:saved,timer:0};"
            "rec.mo=new MutationObserver(function(){"
                "if(!rec.timer)rec.timer=setTimeout(function(){rec.timer=0;checkLIFrame(fr);},60);"
            "});"
            "if(saved){"
                "rec.mo.observe(saved[saved.length-1][0],{childList:true,subtree:true,characterData:true,attributeFilter:['title','aria-label','src','componentkey','class','id','role','tabindex','contenteditable','data-ad-container','data-ad-slot','data-testid']});"
            "}else rec.deadline=setTimeout(function(){stopLIFrameWatch(fr);if(fd)liDoneFr.set(fr,fd);},5000);"
            "if(fd)rec.mo.observe(fd,{childList:true,subtree:true,characterData:true,attributeFilter:['href','class','aria-busy','data-ad','data-ad-slot','data-ad-click','aria-label','hidden','aria-hidden','inert']});"
            "liWatchedFr.set(fr,rec);"
        "};"
        "var frameLoad=function(e){if(e.target.localName==='iframe'){resetLIFrame(e.target);checkLIFrame(e.target);}};"

        "if(!isX&&!isLI&&!isYT&&typeof ckAdClean==='function')ckAdClean({off:off,host:curH,blocked:isBlockedHost,hit:function(n){count+=n;post();}});"
        "var pending=new Set(),overlayTargets=new Set(),full=false,timer=0,startupTimer=0;"
        "var sweep=function(){"
            "timer=0;if(off()||document.hidden||!document.documentElement)return;"
            "var roots=full?[document.documentElement]:Array.from(pending);"
            "if(isYT&&(full||(grid&&!grid.isConnected)||(!grid&&roots.some(function(r){return r.matches(gridSel)||r.querySelector(gridSel);}))))bindGrid();"
            "for(var root of roots){"
                "if(isLI)visitMatches(root,'iframe',checkLIFrame);"
                "if(!isX)visitMatches(root,slots+','+slotMark,checkSlot);"
            "}"
            "checkOverlays(roots);pending.clear();overlayTargets.clear();full=false;post();"
        "};"
        "var queue=function(){if(!timer)timer=setTimeout(sweep,100);};"
        "rootsChanged=function(){if(walls.size)queue();};"
        "var mainObs=new MutationObserver(function(list){"
            "if(off())return;"
            "var removed=false;"
            "for(var m of list){"
                "if(m.removedNodes.length)removed=true;"
                "if(isLI&&(m.attributeName==='src'||m.attributeName==='srcdoc'||m.attributeName==='title'||m.attributeName==='aria-label'||m.attributeName==='componentkey')&&m.target.localName==='iframe'){resetLIFrame(m.target);pending.add(m.target);}"
                "if(full)continue;"
                "var target=m.type==='characterData'?m.target.parentElement:m.target;"
                "if(target?.closest){"
                    "var slot=target.closest(slotMark);"
                    "if(slot){"
                        "var parent;while((parent=slot.parentElement?.closest(slotMark)))slot=parent;"
                        "pending.add(slot);"
                    "}"
                    "if(m.type!=='attributes'||m.attributeName==='open'){"
                        "var o=target.closest(overlaySel);"
                        "if(o&&o.childElementCount<40&&!target.closest('main,article,nav,[contenteditable]'))overlayTargets.add(o);"
                    "}"
                "}"
                "for(var node of m.addedNodes)if(node.nodeType===1)pending.add(node);"
                "if(pending.size+overlayTargets.size>96){pending.clear();overlayTargets.clear();full=true;}"
            "}"
            "if(isLI&&removed)liWatchedFr.forEach(function(_,fr){if(!fr.isConnected)resetLIFrame(fr);});"
            "if(pending.size||overlayTargets.size||full||walls.size||(isYT&&grid&&!grid.isConnected))queue();"
        "});"
        "var start=function(){"
            "if(off())return;"
            "if(isLI)document.addEventListener('load',frameLoad,true);"
            "var attrs=['open'];"
            "if(!isX)attrs.push('class','id','data-ad-container','data-ad-slot','data-ad-unit','data-testid','data-component','role','aria-modal','contenteditable','tabindex','hidden','aria-hidden');"
            "if(isLI)attrs.push('srcdoc','src','title','aria-label','componentkey');"
            "mainObs.observe(document.documentElement,{childList:true,subtree:true,characterData:true,attributeFilter:attrs});"
            "clearTimeout(timer);full=true;sweep();"
        "};"
        "window.addEventListener('pagehide',function(){"
            "mainObs.disconnect();lockObs.disconnect();restoreLocks();"
            "document.removeEventListener('load',frameLoad,true);"
            "liWatchedFr.forEach(function(_,fr){resetLIFrame(fr);});"
            "clearTimeout(timer);clearTimeout(startupTimer);timer=startupTimer=0;"
            "pending.clear();overlayTargets.clear();"
        "});"
        "window.addEventListener('pageshow',function(e){if(e.persisted)start();});"
        "document.addEventListener('visibilitychange',function(){if(!document.hidden&&!off()){full=true;queue();}});"
        "var ready=function(){start();startupTimer=setTimeout(function(){full=true;queue();},1350);};"
        "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',ready,{once:true});else ready();"
        "}catch(e){}})();";

    return [[WKUserScript alloc] initWithSource:[NSString stringWithFormat:@"%@%s%@", head, CK_ADCLEAN_JS, body]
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
    // All requests and store callbacks run on main. Count concurrent callers of the same key.
    static NSCountedSet<NSString *> *inFlight;
    if (!inFlight) inFlight = [NSCountedSet set];
    [inFlight addObject:identifier];
    // Deliver the rule list before trimming the shared cache. Other allowlists may be in use.
    void (^finish)(WKContentRuleList * _Nullable, NSError * _Nullable) = ^(WKContentRuleList * _Nullable list, NSError * _Nullable err) {
        [inFlight removeObject:identifier];
        if (done) done(list, err);
        if (!list) return;
        [store getAvailableContentRuleListIdentifiers:^(NSArray<NSString *> *ids) {
            const NSUInteger keep = 6;
            if (ids.count <= keep) return;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                // The store doesn't promise an identifier order. Skip unknown storage formats
                // and concurrent removals rather than treating missing metadata as stale.
                NSMutableDictionary<NSString *, NSDate *> *dates = [NSMutableDictionary dictionary];
                for (NSString *key in ids) {
                    if (![key hasPrefix:@"clackium-shield-"]) continue;
                    NSString *file = [@"ContentRuleList-" stringByAppendingString:key];
                    NSString *path = [sharedDir stringByAppendingPathComponent:file];
                    NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileModificationDate;
                    if (date) dates[key] = date;
                }
                if (dates.count <= keep) return;
                NSArray<NSString *> *newest = [dates keysSortedByValueUsingComparator:^NSComparisonResult(NSDate *a, NSDate *b) {
                    return [b compare:a];
                }];
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (NSUInteger i = keep; i < newest.count; i++) {
                        NSString *old = newest[i];
                        if ([old isEqualToString:identifier] || [inFlight containsObject:old]) continue;
                        // A lookup (including one in a standalone app) may have refreshed
                        // this file since the utility queue took its snapshot.
                        NSString *path = [sharedDir stringByAppendingPathComponent:[@"ContentRuleList-" stringByAppendingString:old]];
                        NSDate *mtime = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileModificationDate;
                        if (![mtime isEqualToDate:dates[old]] || mtime.timeIntervalSinceNow > -60) continue;
                        [store removeContentRuleListForIdentifier:old completionHandler:^(NSError *e) {
                            if (e) NSLog(@"Clackium Shield: could not remove stale rule list %@: %@", old, e);
                        }];
                    }
                });
            });
        }];
    };
    [store lookUpContentRuleListForIdentifier:identifier completionHandler:^(WKContentRuleList *cached, NSError *lookupErr) {
        (void)lookupErr; // A miss is expected; compile reports real failures.
        if (cached) {
            NSString *hitPath = [sharedDir stringByAppendingPathComponent:[@"ContentRuleList-" stringByAppendingString:identifier]];
            [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: [NSDate date]} ofItemAtPath:hitPath error:NULL];
            finish(cached, nil);
            return;
        }
        [store compileContentRuleListForIdentifier:identifier encodedContentRuleList:json completionHandler:finish];
    }];
}

NS_ASSUME_NONNULL_END

#endif
