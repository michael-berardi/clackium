// Clackium Desktop Browser Host (built on Bezel window shell; Ad Shield & Dark Mode are Clackium browser features).
// Connects Bezel's translucent chrome WKWebView to real WebKit browser tabs, compiled Ad & Tracker Shield,
// Smart Contextual Dark Mode, Bi-Directional Chrome Bridge live sync, Smart Standalone Web Apps,
// Embedded Headless QA Runner, Bookmarks/History/Downloads, and Update Contract v1.

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <signal.h>
#include "bezel_platform.h"
#include "clackium_youtube_ffi.h"

NS_ASSUME_NONNULL_BEGIN

// ---- Extern functions from sibling Bezel c_sources ----
extern NSString * _Nullable CKShieldNormalizeHost(NSString *host);
extern NSUInteger CKShieldRuleCount(void);
extern NSURL *CKShieldStripURL(NSURL *url);
extern WKUserScript *CKShieldUserScript(void);
extern WKUserScript *CKShieldUserScriptWithDisabledHosts(NSSet<NSString *> * _Nullable disabledHosts);
extern void CKShieldCompileRuleList(NSArray<NSString *> *disabledHosts,
                                    void (^completion)(WKContentRuleList * _Nullable list, NSError * _Nullable err));

extern BOOL CKIsSystemDark(NSAppearance * _Nullable appearance);
extern NSString *CKDarkModeToggleJS(BOOL enabled);
extern NSString *CKDarkModeSyncJS(BOOL enabled, BOOL forceRefresh);
extern WKUserScript *CKDarkModeUserScript(BOOL systemDark, BOOL enabledForHost);
extern WKUserScript *CKDarkModeUserScriptWithHint(BOOL systemDark, BOOL enabledForHost, BOOL knownNativeDark);
extern WKUserScript *CKDarkModeUserScriptWithConfig(BOOL globalEnabled, NSSet<NSString *> * _Nullable disabledHosts, NSSet<NSString *> * _Nullable knownNativeHosts);

extern NSDictionary * _Nullable CKWebAppDetectSelfConfig(void);
extern WKUserScript *CKWebAppDetectorUserScript(void);
extern NSArray<NSDictionary *> *CKWebAppList(void);
extern NSDictionary *CKWebAppInstallSync(NSDictionary *opts);
extern BOOL CKWebAppOpen(NSString *idOrName);
extern BOOL CKWebAppReveal(NSString *idOrName);
extern NSDictionary *CKWebAppRemove(NSString *idOrName);
extern NSDictionary *CKWebAppRefreshAll(void);
extern WKUserScript *CKPasskeyUserScript(void);
extern WKContentWorld *CKAutofillContentWorld(void);
extern WKUserScript *CKAutofillUserScript(void);
extern void CKHandlePasskeyMessage(NSDictionary *msg, WKWebView *webView, WKFrameInfo * _Nullable frameInfo, NSWindow * _Nullable window);
extern void CKHandleAutofillMessage(NSDictionary *msg, WKWebView *webView, WKFrameInfo * _Nullable frameInfo);
extern NSInteger CKPasskeyCount(void);
extern NSDictionary *CKPasskeyProvisioningStatus(void);
extern void CKRequestICloudPasskeyAccess(void (^done)(NSString *authState));
extern void CKSetPasskeyOpenURLHandler(void (^ _Nullable handler)(NSString *url));
extern BOOL CKTriggerSystemICloudPasswords(WKWebView * _Nullable webView);
extern void CKUpdaterCheckLatest(NSString *repo, NSString *currentVersion, BOOL force, void (^completion)(NSDictionary *result));
extern void CKUpdaterSkipVersion(NSString *version);
extern NSString * _Nullable CKFaviconNormalizeHost(NSString * _Nullable raw);
extern NSString * _Nullable CKFaviconCachedExactForHost(NSString * _Nullable host);
extern NSString * _Nullable CKFaviconCachedForHost(NSString * _Nullable host);
extern NSString * _Nullable CKFaviconCachedForURL(NSString * _Nullable urlStr);
extern void CKFaviconResolveForHost(NSString * _Nullable rawHost, NSString * _Nullable originURL, NSArray<NSString *> * _Nullable pageCandidates, BOOL forceRefresh, void (^completion)(NSString * _Nullable dataUrl));
extern void CKFaviconPrefetchForURL(NSString *urlStr, void (^completion)(NSString * _Nullable dataUrl));
extern void CKFaviconWarmLoadAsync(void);
extern void CKFaviconPinHosts(NSArray<NSString *> * _Nullable hosts);
extern NSDictionary<NSString *, NSString *> *CKFaviconCacheSnapshot(void);
extern BOOL CKMetalIsAvailable(void);
extern void CKMetalPurgeCaches(void);
extern NSString *CKMetalDeviceName(void);
extern NSDictionary *CKHardwareDecodeCapabilities(void);
extern CGImageRef _Nullable CKMetalCompositeLayers(CGImageRef _Nullable pageImg, CGRect pageRectPx, CGImageRef _Nullable chromeImg, size_t outW, size_t outH, float cornerRadiusPx, BOOL darkBackdrop, BOOL chromeOnTop);
extern void CKUpdaterInstallAndRelaunch(NSString *repo, NSString *version, void (^onStatus)(NSString *stage, double progress, NSString *status), void (^onBeforeRelaunch)(void), void (^onError)(NSString *errMsg));

static NSString *CKSafariUserAgent(void) {
static NSString *ua = nil;
static dispatch_once_t onceToken;
dispatch_once(&onceToken, ^{
NSString *ver = @"18.4";
NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:@"/Applications/Safari.app/Contents/Info.plist"];
NSString *shortVer = [plist[@"CFBundleShortVersionString"] isKindOfClass:NSString.class] ? plist[@"CFBundleShortVersionString"] : nil;
if (shortVer.length) ver = shortVer;
ua = [NSString stringWithFormat:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/%@ Safari/605.1.15", ver];
});
return ua;
}
extern NSInteger CKPasswordTotalCount(void);
extern NSDictionary *CKImportChromeLoginsOffline(void);
extern NSDictionary *CKImportApplePasswordsCSV(NSString *csvPath);
extern NSDictionary *CKImportChromeCookiesOffline(NSString *jarPath);

static NSString *const CKFallbackVersion = @"0.7.10";
static NSString *CKCurrentVersion(void) {
    static NSString *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *v = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"];
        cached = ([v isKindOfClass:NSString.class] && v.length > 0) ? [v copy] : CKFallbackVersion;
    });
    return cached;
}
static NSString *const CKDefaultRepo = @"michael-berardi/clackium";
static NSString *const CKBridgeExtensionId = @"olmfodaelmnacdidmenfknoojoifchbl";

// ---- JSON & File Helpers ----

static char *CKDupJSON(id _Nullable obj) {
    if (!obj) {
        char *r = bezel_alloc(5);
        if (r) memcpy(r, "null", 5);
        return r;
    }
    NSError *err = nil;
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:&err];
    if (!d) return bezel_ipc_error("json encode failed");
    char *r = bezel_alloc(d.length + 1);
    if (!r) return bezel_ipc_error("out of memory");
    memcpy(r, d.bytes, d.length);
    r[d.length] = '\0';
    return r;
}

static NSDictionary *CKParsePayload(const char * _Nullable json) {
    if (!json || !*json) return @{};
    NSData *d = [NSData dataWithBytes:json length:strlen(json)];
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [obj isKindOfClass:NSDictionary.class] ? (NSDictionary *)obj : @{};
}

static NSString *CKToJSONString(id obj) {
    if (!obj || ![NSJSONSerialization isValidJSONObject:obj]) return @"{}";
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{}";
}

static id _Nullable CKReadJSONFile(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d.length) return nil;
    return [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
}

static void CKWriteJSONFile(NSString *path, id obj) {
    if (!obj || ![NSJSONSerialization isValidJSONObject:obj]) return;
    NSString *dir = [path stringByDeletingLastPathComponent];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @(0700)} error:nil];
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingPrettyPrinted error:nil];
    if (!d) return;
    NSString *tmp = [NSString stringWithFormat:@"%@.%d.tmp", path, (int)getpid()];
    if ([d writeToFile:tmp atomically:NO]) {
        chmod(tmp.fileSystemRepresentation, 0600);
        rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation);
    }
}

static NSString *CKDataDir(void) {
    NSString *env = NSProcessInfo.processInfo.environment[@"CLACKIUM_DATA_DIR"];
    if (env.length) return env;
    return [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/clackium"];
}

// Each window is a process. Lock a stable sibling (the JSON inode is replaced
// on publication), then replay just this window's edits against the latest file.
static void CKEditProfile(NSString *path, Class type, id (^edit)(id current)) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES
                   attributes:@{NSFilePosixPermissions: @(0700)} error:nil];
    int fd;
    do { fd = open([path stringByAppendingPathExtension:@"lock"].fileSystemRepresentation,
                   O_CREAT | O_RDWR | O_EXLOCK | O_CLOEXEC, 0600); } while (fd < 0 && errno == EINTR);
    if (fd < 0) { NSLog(@"Could not lock %@: %s", path, strerror(errno)); return; }
    @try {
        id current = CKReadJSONFile(path);
        if ([current isKindOfClass:type] || (!current && ![fm fileExistsAtPath:path])) {
            CKWriteJSONFile(path, edit(current ?: [type new]));
        } else {
            NSLog(@"Could not read %@; leaving it unchanged", path);
        }
    } @finally { close(fd); }
}

static NSArray *CKCanonicalHosts(id values) {
    NSMutableOrderedSet *hosts = [NSMutableOrderedSet new];
    if ([values isKindOfClass:NSArray.class]) {
        for (id value in values) {
            NSString *host = [value isKindOfClass:NSString.class] ? CKShieldNormalizeHost(value) : nil;
            if (host.length) [hosts addObject:host];
        }
    }
    return hosts.array;
}

static NSArray *CKMergeMembership(NSArray *current, NSArray *before, NSArray *after) {
    NSMutableOrderedSet *merged = [NSMutableOrderedSet orderedSetWithArray:current ?: @[]];
    for (id item in before) if (![after containsObject:item]) [merged removeObject:item];
    for (id item in after) if (![before containsObject:item]) [merged addObject:item];
    return merged.array;
}

static BOOL CKProtectedDownload(NSDictionary *row) {
    return [row[@"state"] isEqual:@"active"] || [row[@"needsSave"] boolValue];
}

static NSArray *CKRetainedDownloads(NSArray *rows) {
    NSUInteger completed = 0;
    NSMutableArray *kept = [NSMutableArray new];
    for (NSDictionary *row in rows) {
        if (CKProtectedDownload(row) || completed++ < 40) [kept addObject:row];
    }
    return kept;
}

// Bookmarks are keyed by URL, transfers by UUID. Never reinsert a stale row
// deleted by a peer, or replace a peer's fields on an unrelated edit.
static NSDictionary *CKIndexRows(NSArray *rows, NSString *key) {
    NSMutableDictionary *map = [NSMutableDictionary new];
    for (id row in rows) {
        if ([row isKindOfClass:NSDictionary.class] && [row[key] isKindOfClass:NSString.class]) map[row[key]] = row;
    }
    return map;
}

static NSArray *CKMergeRows(NSArray *current, NSArray *before, NSArray *after, NSString *key) {
    NSDictionary *old = CKIndexRows(before, key), *next = CKIndexRows(after, key);
    NSMutableArray *merged = [NSMutableArray new];
    for (NSDictionary *row in after) if (row[key] && !old[row[key]]) [merged addObject:row];
    for (NSDictionary *row in current) {
        if (![row isKindOfClass:NSDictionary.class] || !row[key]) continue;
        NSDictionary *a = old[row[key]], *b = next[row[key]];
        if (!a) { if (!b) [merged addObject:row]; continue; }
        if (!b) {
            // A stale completed row may have become protected in a peer window.
            if ([key isEqual:@"id"] && CKProtectedDownload(row) && !CKProtectedDownload(a)) [merged addObject:row];
            continue;
        }
        if ([a isEqual:b]) { [merged addObject:row]; continue; }
        NSMutableDictionary *updated = [row mutableCopy];
        for (NSString *field in a) if (!b[field]) [updated removeObjectForKey:field];
        for (NSString *field in b) if (![b[field] isEqual:a[field]]) updated[field] = b[field];
        [merged addObject:updated];
    }
    return merged;
}

static NSString *CKJarPath(void) {
    return [CKDataDir() stringByAppendingPathComponent:@"cookies.json"];
}

static NSString *CKDownloadStagingRoot(BOOL isPrivate) {
    if (isPrivate) {
        return [NSTemporaryDirectory() stringByAppendingPathComponent:@"clackium-private-downloads"];
    }
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *base = caches.firstObject.length ? caches.firstObject : NSTemporaryDirectory();
    NSString *bid = NSBundle.mainBundle.bundleIdentifier.length ? NSBundle.mainBundle.bundleIdentifier : @"dev.clackium.browser";
    return [[base stringByAppendingPathComponent:bid] stringByAppendingPathComponent:@"downloads-staging"];
}

static NSString *CKSanitizeDownloadFilename(NSString * _Nullable raw, NSString * _Nullable fallback) {
    NSString *cand = raw.length ? raw.lastPathComponent : (fallback.length ? fallback.lastPathComponent : @"download");
    cand = [cand stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/:\\"];
    cand = [[cand componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
    cand = [[cand componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@""];
    if (!cand.length || [cand isEqualToString:@"."] || [cand isEqualToString:@".."]) cand = @"download";
    if (cand.length > 200) {
        NSString *ext = cand.pathExtension;
        NSString *stem = cand.stringByDeletingPathExtension;
        NSUInteger maxStem = ext.length && ext.length < 24 ? (199 - ext.length) : 200;
        if (stem.length > maxStem) stem = [stem substringToIndex:maxStem];
        cand = ext.length && ext.length < 24 ? [NSString stringWithFormat:@"%@.%@", stem, ext] : stem;
    }
    return cand;
}

static NSString *CKUniqueDownloadPath(NSString *dir, NSString *filename) {
    NSString *safe = CKSanitizeDownloadFilename(filename, @"download");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dst = [dir stringByAppendingPathComponent:safe];
    int n = 1;
    NSString *baseName = safe.stringByDeletingPathExtension;
    NSString *ext = safe.pathExtension;
    while ([fm fileExistsAtPath:dst]) {
        NSString *cand = ext.length ? [NSString stringWithFormat:@"%@ (%d).%@", baseName, n++, ext] : [NSString stringWithFormat:@"%@ (%d)", safe, n++];
        dst = [dir stringByAppendingPathComponent:cand];
    }
    return dst;
}

static BOOL CKIsDownloadableURLString(NSString * _Nullable s) {
    if (!s.length) return NO;
    NSString *lo = s.lowercaseString;
    return [lo hasPrefix:@"http://"] || [lo hasPrefix:@"https://"] || [lo hasPrefix:@"data:"] || [lo hasPrefix:@"blob:"];
}

static NSString *CKSanitizedReferer(NSString * _Nullable referer, NSURL * _Nullable targetURL) {
    if (!referer.length || !targetURL) return @"";
    NSURLComponents *rc = [NSURLComponents componentsWithString:referer];
    if (!rc || !rc.scheme.length || !rc.host.length) return @"";
    NSString *rs = rc.scheme.lowercaseString;
    if (![rs isEqualToString:@"http"] && ![rs isEqualToString:@"https"]) return @"";
    NSString *ts = targetURL.scheme.lowercaseString ?: @"";
    if (![ts isEqualToString:@"http"] && ![ts isEqualToString:@"https"]) return @"";
    if ([rs isEqualToString:@"https"] && [ts isEqualToString:@"http"]) return @"";
    // Strip credentials, query, and fragment; cross-origin gets origin only.
    rc.user = nil; rc.password = nil; rc.fragment = nil; rc.query = nil;
    BOOL sameOrigin = ([rs isEqualToString:ts] &&
                       [rc.host.lowercaseString isEqualToString:(targetURL.host.lowercaseString ?: @"")] &&
                       (rc.port ? rc.port.integerValue : ([rs isEqualToString:@"https"] ? 443 : 80)) ==
                       (targetURL.port ? targetURL.port.integerValue : ([ts isEqualToString:@"https"] ? 443 : 80)));
    if (!sameOrigin) rc.path = @"/";
    return rc.URL.absoluteString ?: @"";
}

static void CKCleanupStaleDownloadStaging(NSSet<NSString *> *protectedDirs) {
    NSSet<NSString *> *keep = [protectedDirs copy] ?: [NSSet set];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-7.0 * 86400.0];
        for (NSString *root in @[CKDownloadStagingRoot(NO), CKDownloadStagingRoot(YES)]) {
            NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:root error:nil];
            for (NSString *name in items) {
                NSString *full = [root stringByAppendingPathComponent:name];
                if ([keep containsObject:full] || [keep containsObject:name]) continue;
                NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
                NSDate *mod = attrs.fileModificationDate;
                if (mod && [mod compare:cutoff] == NSOrderedAscending) {
                    [fm removeItemAtPath:full error:nil];
                }
            }
        }
    });
}

static NSString *CKFindClackiumCLI(void) {
    NSString *bundleMacOS = [[NSBundle mainBundle] executablePath].stringByDeletingLastPathComponent;
    NSString *sib = [bundleMacOS stringByAppendingPathComponent:@"clackium"];
    if ([NSFileManager.defaultManager isExecutableFileAtPath:sib]) return sib;
    NSString *appCli = @"/Applications/Clackium.app/Contents/MacOS/clackium";
    if ([NSFileManager.defaultManager isExecutableFileAtPath:appCli]) return appCli;
    NSString *local = [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin/clackium"];
    if ([NSFileManager.defaultManager isExecutableFileAtPath:local]) return local;
    return @"clackium";
}

static NSString *CKFindExtensionPath(void) {
    NSString *appRes = @"/Applications/Clackium.app/Contents/Resources/chrome-bridge";
    if ([NSFileManager.defaultManager fileExistsAtPath:appRes]) return appRes;
    NSString *bundleRes = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"chrome-bridge"];
    if (bundleRes.length && [NSFileManager.defaultManager fileExistsAtPath:bundleRes]) return bundleRes;
    return appRes;
}

static NSString *CKResolveInputURL(NSString *raw) {
    NSString *s = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s.length) return @"about:blank";
    NSString *low = s.lowercaseString;
    if ([low isEqualToString:@"about:blank"]) return @"about:blank";
    if ([low hasPrefix:@"http://"] || [low hasPrefix:@"https://"] || [low hasPrefix:@"file://"]) return s;
    if (![s containsString:@" "] && ([s containsString:@"."] || [low hasPrefix:@"localhost"])) {
        if ([low hasPrefix:@"localhost"] || [low hasPrefix:@"127.0.0.1"]) {
            return [@"http://" stringByAppendingString:s];
        }
        return [@"https://" stringByAppendingString:s];
    }
    static NSCharacterSet *qAllowed = nil;
    static dispatch_once_t qOnce;
    dispatch_once(&qOnce, ^{
        NSMutableCharacterSet *cs = [NSCharacterSet.URLQueryAllowedCharacterSet mutableCopy];
        [cs removeCharactersInString:@"&+=#?"];
        qAllowed = [cs copy];
    });
    NSString *q = [s stringByAddingPercentEncodingWithAllowedCharacters:qAllowed] ?: s;
    return [NSString stringWithFormat:@"https://www.google.com/search?q=%@", q];
}

static NSString *CKCookieKey(NSString *name, NSString *domain, NSString *path) {
    return [NSString stringWithFormat:@"%@\t%@\t%@", name, domain.lowercaseString ?: @"", path.length ? path : @"/"];
}

static BOOL CKCookieDictEqual(NSDictionary *a, NSDictionary *b) {
    if (![a[@"value"] isEqual:b[@"value"]]) return NO;
    if ([a[@"secure"] boolValue] != [b[@"secure"] boolValue]) return NO;
    if ([a[@"http_only"] boolValue] != [b[@"http_only"] boolValue]) return NO;
    NSString *sa = [a[@"same_site"] isKindOfClass:NSString.class] ? [a[@"same_site"] lowercaseString] : @"";
    NSString *sb = [b[@"same_site"] isKindOfClass:NSString.class] ? [b[@"same_site"] lowercaseString] : @"";
    if ([sb isEqualToString:@"no_restriction"]) sb = @"none";
    if (![sa isEqualToString:sb]) return NO;
    return YES;
}

// ---- Smooth Discrete Mouse-Wheel WKWebView ----
// Trackpads / Magic Mouse (hasPreciseScrollingDeltas == YES) and Ctrl/Cmd zoom pass straight through
// untouched to WebKit. Physical discrete scroll-wheel mice get native 120Hz cursor-targeted pixel
// interpolation with a low-speed floor so macOS HID acceleration never feels stuck or choppy.
@interface CKWebView : WKWebView
@property(nonatomic, copy, nullable) NSString *ctxLinkURL;
@property(nonatomic, copy, nullable) NSString *ctxImageURL;
@property(nonatomic, copy, nullable) NSString *ctxMediaURL;
@property(nonatomic, copy, nullable) NSString *ctxReferer;
@property(nonatomic, strong, nullable) WKFrameInfo *ctxFrameInfo;
@property(nonatomic, copy, nullable) void (^onCtxOpenNewTab)(NSString *url);
@property(nonatomic, copy, nullable) void (^onCtxOpenPrivate)(NSString *url);
@property(nonatomic, copy, nullable) void (^onCtxDownload)(CKWebView *wv, NSString *url, NSString *referer, BOOL saveAs);
- (void)stopSmoothScroll;
- (void)ckTickSmoothScroll;
@end

// The run loop retains its display link, which in turn retains its target.
@interface CKScrollTarget : NSObject
@property(nonatomic, weak) CKWebView *view;
@end

@implementation CKScrollTarget
- (void)tick:(id)sender {
    (void)sender;
    [self.view ckTickSmoothScroll];
}
@end

@implementation CKWebView {
    double _pendingY;
    double _pendingX;
    double _fracY;
    double _fracX;
    double _lastTickTime;
    NSTimer *_smoothTimer;
    id _displayLink;
    NSPoint _lastWinLoc;
    CGEventFlags _lastCGFlags;
}

- (void)stopSmoothScroll {
    _pendingY = 0; _pendingX = 0; _fracY = 0; _fracX = 0; _lastTickTime = 0;
    if (_displayLink) {
        if (@available(macOS 14.0, *)) { [(CADisplayLink *)_displayLink invalidate]; }
        _displayLink = nil;
    }
    if (_smoothTimer) {
        [_smoothTimer invalidate];
        _smoothTimer = nil;
    }
}

- (void)viewWillMoveToWindow:(NSWindow * _Nullable)newWindow {
    if (!newWindow) [self stopSmoothScroll];
    [super viewWillMoveToWindow:newWindow];
}

- (void)dealloc {
    [self stopSmoothScroll];
}

- (void)scrollWheel:(NSEvent *)event {
    BOOL isDiscrete = (!event.hasPreciseScrollingDeltas &&
                       event.phase == NSEventPhaseNone &&
                       event.momentumPhase == NSEventPhaseNone &&
                       !(event.modifierFlags & (NSEventModifierFlagControl | NSEventModifierFlagCommand)));
    CGEventRef origCG = isDiscrete ? event.CGEvent : NULL;
    if (!isDiscrete || !origCG) {
        if (event.hasPreciseScrollingDeltas) [self stopSmoothScroll];
        [super scrollWheel:event];
        return;
    }

    double dy = event.scrollingDeltaY;
    double dx = event.scrollingDeltaX;
    if (fabs(dy) < 0.0001 && fabs(dx) < 0.0001) {
        [super scrollWheel:event];
        return;
    }
    if ((dy > 0 && _pendingY < 0) || (dy < 0 && _pendingY > 0)) { _pendingY = 0; _fracY = 0; }
    if ((dx > 0 && _pendingX < 0) || (dx < 0 && _pendingX > 0)) { _pendingX = 0; _fracX = 0; }

    double absY = fabs(dy), absX = fabs(dx);
    double effY = absY > 0.0001 ? ((absY < 0.75 ? 0.75 : absY) * (dy < 0 ? -1.0 : 1.0)) : 0.0;
    double effX = absX > 0.0001 ? ((absX < 0.75 ? 0.75 : absX) * (dx < 0 ? -1.0 : 1.0)) : 0.0;
    double addY = MAX(-420.0, MIN(420.0, effY * 88.0));
    double addX = MAX(-420.0, MIN(420.0, effX * 88.0));
    _pendingY = MAX(-1200.0, MIN(1200.0, _pendingY + addY));
    _pendingX = MAX(-1200.0, MIN(1200.0, _pendingX + addX));
    // Store window-local point: synthetic NSEvent(cgEvent:) has windowNumber=0 so WebKit reads
    // CG coordinates as window-local flipped coordinates (x, primaryScreenHeight - winY).
    _lastWinLoc = event.locationInWindow;
    _lastCGFlags = CGEventGetFlags(origCG);
    if (absX > 0.0001 && absY < 0.0001) {
        _lastCGFlags &= ~kCGEventFlagMaskShift;
    }

    if (!_displayLink && !_smoothTimer) {
        _lastTickTime = CACurrentMediaTime() - (1.0 / 120.0);
        if (@available(macOS 14.0, *)) {
            CKScrollTarget *proxy = [CKScrollTarget new];
            proxy.view = self;
            CADisplayLink *dl = [self displayLinkWithTarget:proxy selector:@selector(tick:)];
            if (dl) {
                float fps = self.window.screen.maximumFramesPerSecond ?: 60;
                dl.preferredFrameRateRange = CAFrameRateRangeMake(MIN(60, fps), fps, fps);
                _displayLink = dl;
                [dl addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
                [self ckTickSmoothScroll];
                return;
            }
        }
        __weak CKWebView *wself = self;
        _smoothTimer = [NSTimer timerWithTimeInterval:(1.0 / 120.0) repeats:YES block:^(__unused NSTimer *t) {
            [wself ckTickSmoothScroll];
        }];
        [NSRunLoop.mainRunLoop addTimer:_smoothTimer forMode:NSRunLoopCommonModes];
        [self ckTickSmoothScroll];
    }
}

- (void)ckTickSmoothScroll {
    double now = CACurrentMediaTime();
    double dt = MAX(0.002, MIN(0.05, now - _lastTickTime));
    _lastTickTime = now;
    double alpha = 1.0 - exp(-dt * 26.0);
    double stepY = fabs(_pendingY) < 0.8 ? _pendingY : _pendingY * alpha;
    double stepX = fabs(_pendingX) < 0.8 ? _pendingX : _pendingX * alpha;
    _pendingY -= stepY;
    _pendingX -= stepX;
    _fracY += stepY;
    _fracX += stepX;
    int32_t iy = (int32_t)trunc(_fracY);
    int32_t ix = (int32_t)trunc(_fracX);
    _fracY -= (double)iy;
    _fracX -= (double)ix;
    if (iy != 0 || ix != 0) {
        CGEventRef cg = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, iy, ix);
        if (cg) {
            CGFloat primaryH = NSScreen.screens.firstObject ? NSScreen.screens.firstObject.frame.size.height : 1080.0;
            CGEventSetLocation(cg, CGPointMake(_lastWinLoc.x, primaryH - _lastWinLoc.y));
            CGEventSetFlags(cg, _lastCGFlags);
            NSEvent *ev = [NSEvent eventWithCGEvent:cg];
            CFRelease(cg);
            if (ev) [super scrollWheel:ev];
        }
    }
    if (fabs(_pendingY) < 0.25 && fabs(_pendingX) < 0.25) {
        [self stopSmoothScroll];
    }
}

- (NSMenuItem *)ckDownloadItem:(NSString *)title url:(NSString *)url referer:(NSString *)ref saveAs:(BOOL)saveAs {
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:title action:@selector(ckCtxDownloadItem:) keyEquivalent:@""];
    it.target = self;
    it.representedObject = @{@"url": url ?: @"", @"referer": ref ?: @"", @"saveAs": @(saveAs)};
    return it;
}

- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event {
    [super willOpenMenu:menu withEvent:event];
    NSString *link = self.ctxLinkURL ?: @"";
    NSString *img = self.ctxImageURL ?: @"";
    NSString *media = self.ctxMediaURL ?: @"";
    NSString *ref = self.ctxReferer.length ? self.ctxReferer : (self.URL.absoluteString ?: @"");
    BOOL canLink = CKIsDownloadableURLString(link);
    BOOL canImg = CKIsDownloadableURLString(img);
    BOOL canMedia = CKIsDownloadableURLString(media);

    // Strip or rewire WebKit built-in download items so every right-click download uses our staged pipeline.
    for (NSInteger i = (NSInteger)menu.numberOfItems - 1; i >= 0; i--) {
        NSMenuItem *it = [menu itemAtIndex:i];
        if (it.isSeparatorItem) continue;
        NSString *ident = it.identifier ?: @"";
        NSString *titleLow = it.title.lowercaseString ?: @"";
        BOOL isLinkDl = ([ident isEqualToString:@"WKMenuItemIdentifierDownloadLinkedFile"] || [titleLow isEqualToString:@"download linked file"]);
        BOOL isLinkDlAs = ([titleLow hasPrefix:@"download linked file as"]);
        BOOL isImgDl = ([ident isEqualToString:@"WKMenuItemIdentifierDownloadImage"] || [titleLow isEqualToString:@"save image to downloads"] || [titleLow isEqualToString:@"download image"]);
        BOOL isImgDlAs = ([titleLow hasPrefix:@"save image as"] || [titleLow hasPrefix:@"download image as"]);
        BOOL isMediaDl = ([ident isEqualToString:@"WKMenuItemIdentifierDownloadMedia"] || [titleLow hasPrefix:@"download video"] || [titleLow hasPrefix:@"download audio"]);
        if ((isLinkDl || isLinkDlAs) && canLink) {
            it.target = self;
            it.action = @selector(ckCtxDownloadItem:);
            it.representedObject = @{@"url": link, @"referer": ref, @"saveAs": @(isLinkDlAs)};
            [menu removeItemAtIndex:i];
        } else if ((isImgDl || isImgDlAs) && canImg) {
            [menu removeItemAtIndex:i];
        } else if (isMediaDl && canMedia) {
            [menu removeItemAtIndex:i];
        }
    }

    NSInteger idx = 0;
    if (link.length && ([link hasPrefix:@"http://"] || [link hasPrefix:@"https://"])) {
        NSMenuItem *openTab = [[NSMenuItem alloc] initWithTitle:@"Open Link in New Tab" action:@selector(ckCtxOpenTab:) keyEquivalent:@""];
        openTab.target = self;
        openTab.representedObject = link;
        [menu insertItem:openTab atIndex:idx++];
        NSMenuItem *openPriv = [[NSMenuItem alloc] initWithTitle:@"Open Link in Private Window" action:@selector(ckCtxOpenPrivate:) keyEquivalent:@""];
        openPriv.target = self;
        openPriv.representedObject = link;
        [menu insertItem:openPriv atIndex:idx++];
    }
    if (canLink) {
        [menu insertItem:[self ckDownloadItem:@"Download Linked File" url:link referer:ref saveAs:NO] atIndex:idx++];
        [menu insertItem:[self ckDownloadItem:@"Download Linked File As…" url:link referer:ref saveAs:YES] atIndex:idx++];
    }
    if (idx > 0 && (canImg || canMedia)) {
        [menu insertItem:[NSMenuItem separatorItem] atIndex:idx++];
    }
    if (canImg) {
        [menu insertItem:[self ckDownloadItem:@"Save Image to Downloads" url:img referer:ref saveAs:NO] atIndex:idx++];
        [menu insertItem:[self ckDownloadItem:@"Save Image As…" url:img referer:ref saveAs:YES] atIndex:idx++];
    }
    if (canMedia) {
        [menu insertItem:[self ckDownloadItem:@"Download Media to Downloads" url:media referer:ref saveAs:NO] atIndex:idx++];
        [menu insertItem:[self ckDownloadItem:@"Save Media As…" url:media referer:ref saveAs:YES] atIndex:idx++];
    }
    if (idx > 0 && menu.numberOfItems > idx && ![menu itemAtIndex:idx].isSeparatorItem) {
        [menu insertItem:[NSMenuItem separatorItem] atIndex:idx++];
    }
}

- (void)ckCtxOpenTab:(NSMenuItem *)sender {
    NSString *u = [sender.representedObject isKindOfClass:NSString.class] ? sender.representedObject : nil;
    if (u.length && self.onCtxOpenNewTab) self.onCtxOpenNewTab(u);
}

- (void)ckCtxOpenPrivate:(NSMenuItem *)sender {
    NSString *u = [sender.representedObject isKindOfClass:NSString.class] ? sender.representedObject : nil;
    if (u.length && self.onCtxOpenPrivate) self.onCtxOpenPrivate(u);
}

- (void)ckCtxDownloadItem:(NSMenuItem *)sender {
    NSDictionary *info = [sender.representedObject isKindOfClass:NSDictionary.class] ? sender.representedObject : nil;
    NSString *u = [info[@"url"] isKindOfClass:NSString.class] ? info[@"url"] : nil;
    NSString *ref = [info[@"referer"] isKindOfClass:NSString.class] ? info[@"referer"] : @"";
    BOOL saveAs = [info[@"saveAs"] boolValue];
    if (u.length && self.onCtxDownload) self.onCtxDownload(self, u, ref, saveAs);
}
@end

// ---- Tab Model ----

typedef NS_ENUM(NSInteger, CKTabLifecycleState) {
    CKTabStateForeground = 0,
    CKTabStateBackgroundWarm = 1,
    CKTabStateBackgroundCold = 2,
    CKTabStateDiscarded = 3
};

@interface CKBezelTab : NSObject
@property(nonatomic, copy) NSString *tabId;
@property(nonatomic, strong, nullable) WKWebView *webView;
@property(nonatomic) CKTabLifecycleState lifecycleState;
@property(nonatomic) CFAbsoluteTime lastActiveTime;
@property(nonatomic, strong, nullable) NSData *savedInteractionState;
@property(nonatomic) BOOL mediaSuspendedByBrowser;
@property(nonatomic) BOOL hasMediaCapture;
@property(nonatomic) NSUInteger lifecycleGen;
@property(nonatomic) BOOL darkModeDirty;
@property(nonatomic, strong, nullable) NSObject *pendingDarkToggle;
@property(nonatomic) BOOL kvoAttached;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *url;
@property(nonatomic, copy) NSString *favicon;
@property(nonatomic, copy, nullable) NSString *faviconHost;
@property(nonatomic) BOOL loading;
@property(nonatomic) BOOL isStartPage;
@property(nonatomic) double progress;
@property(nonatomic) NSInteger blockedCount;
@property(nonatomic) NSUInteger navGen;
@property(nonatomic) NSUInteger committedGen;
@property(nonatomic, copy, nullable) NSString *documentToken;
@property(nonatomic) BOOL edited;
@property(nonatomic) BOOL shieldNeedsReload;
@property(nonatomic) BOOL documentShield;
@property(nonatomic) NSUInteger loadingPolicy;
@property(nonatomic, strong, nullable) NSURL *waitingForShield;
@property(nonatomic) BOOL pageReady;
@property(nonatomic) BOOL darkVeiled;
@property(nonatomic, strong, nullable) NSDictionary *installableApp;
@property(nonatomic) CFAbsoluteTime lastTerminateTime;
@property(nonatomic) NSInteger terminateCount;
@end

@implementation CKBezelTab
@end

// ---- Main Native Controller ----

// Click-through native Liquid Glass pill for instant bookmark feedback over any live page or Start Page.
@interface CKGlassBannerView : NSVisualEffectView
@end
@implementation CKGlassBannerView
- (NSView * _Nullable)hitTest:(NSPoint)point { (void)point; return nil; }
@end

@interface CKBezelController : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate, WKHTTPCookieStoreObserver>
@property(nonatomic, weak, nullable) NSWindow *bezelWindow;
@property(nonatomic, weak, nullable) WKWebView *chromeWebView;
@property(nonatomic, strong, nullable) NSView *pageContainer;
@property(nonatomic, strong) WKWebsiteDataStore *store;
@property(nonatomic, strong, nullable) WKContentRuleList *shieldRuleList;

@property(nonatomic, strong) NSMutableArray<CKBezelTab *> *tabs;
@property(nonatomic, copy, nullable) NSString *activeTabId;
@property(nonatomic) NSInteger nextTabSeq;

@property(nonatomic, strong, nullable) NSDictionary *selfWebApp; // non-nil when running as standalone Web App
@property(nonatomic) BOOL overlayOpen;
@property(nonatomic) BOOL overlayModal;
@property(nonatomic) BOOL overlayFindOpen;
@property(nonatomic, copy) NSArray<NSValue *> *overlayRects;
@property(nonatomic) BOOL canvasVisible;
@property(nonatomic) CGRect layoutRect; // CSS top-left coordinates
@property(nonatomic) CGFloat layoutRadius;
@property(nonatomic) BOOL compactMode;
@property(nonatomic, strong, nullable) id mouseMonitor;
@property(nonatomic, strong, nullable) id dragMonitor;
@property(nonatomic, strong, nullable) id scrollMonitor;
@property(nonatomic, strong, nullable) id keyMonitor;
@property(nonatomic, strong) NSMapTable<WKUserContentController *, NSNumber *> *controllerUsers;
@property(nonatomic) BOOL edgePeekSent;
@property(nonatomic) BOOL edgeBarSent;
@property(nonatomic) BOOL cornerOpen;
@property(nonatomic) BOOL lightsHovered;
@property(nonatomic) BOOL inFullScreen;
@property(nonatomic, strong, nullable) NSToolbar *unifiedToolbar;
@property(nonatomic, strong) NSMutableArray<NSWindow *> *popupWindows;
@property(nonatomic, strong, nullable) NSDictionary *savedWindowFrame;
@property(nonatomic) NSTimeInterval lastImportedJarMtime;

@property(nonatomic) BOOL shieldEnabled;
@property(nonatomic, strong) NSMutableSet<NSString *> *shieldDisabledHosts;
@property(nonatomic, strong, nullable) WKUserScript *cachedShieldScript;
@property(nonatomic) NSUInteger shieldCompileGen;
@property(nonatomic) NSUInteger shieldPolicyGen;
@property(nonatomic, copy, nullable) NSSet<NSString *> *pendingShieldHosts;
@property(nonatomic) BOOL hintRefreshScheduled;
@property(nonatomic) BOOL shieldLastCompileFailed;
@property(nonatomic, copy) NSString *darkModeSetting; // "auto" | "on" | "off"
@property(nonatomic, strong) NSMutableSet<NSString *> *darkDisabledHosts;
@property(nonatomic, strong) NSMutableSet<NSString *> *nativeDarkHosts;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *nativeDarkHits;
@property(nonatomic) NSInteger darkSettingsWriteInFlight;
@property(nonatomic) BOOL systemIsDark;
@property(nonatomic) BOOL shieldLookupDone;
@property(nonatomic) BOOL earlyBootStarted;
@property(nonatomic) BOOL profileBoot;
@property(nonatomic) CFAbsoluteTime bootT0;
@property(nonatomic) BOOL bootCommitLogged;
@property(nonatomic) BOOL bootFinishLogged;
@property(nonatomic, strong, nullable) id winBecomeObserver;
@property(nonatomic, strong, nullable) id winUpdateObserver;

@property(nonatomic, strong) NSMutableArray<NSDictionary *> *bookmarks;
@property(nonatomic, strong) NSMutableArray<NSString *> *bookmarkFolders;
@property(nonatomic, strong) WKProcessPool *sharedProcessPool;
@property(nonatomic, strong, nullable) CKGlassBannerView *glassBanner;
@property(nonatomic) NSUInteger glassBannerSeq;
@property(nonatomic, strong, nullable) CKGlassBannerView *linkPreviewPill;
@property(nonatomic, strong, nullable) NSTextField *linkPreviewLabel;
@property(nonatomic, copy, nullable) NSString *linkPreviewURL;
@property(nonatomic) BOOL linkPreviewOnRight;
@property(nonatomic) NSPoint lastMouseInWindow;
@property(nonatomic) NSUInteger linkPreviewSeq;
@property(nonatomic, copy, nullable) NSString *lastTabsEmitJSON;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *history;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary *> *downloads;
@property(nonatomic, strong) NSMapTable<WKDownload *, NSMutableDictionary *> *activeDownloads;
@property(nonatomic, strong) NSMapTable<NSProgress *, WKDownload *> *downloadProgressMap;
@property(nonatomic, strong) NSMapTable<WKDownload *, NSDictionary *> *downloadMetaMap;
@property(nonatomic) CFAbsoluteTime lastDownloadEmitTime;

@property(nonatomic, strong) NSMutableDictionary *bridgeState;
@property(nonatomic, strong) NSMutableDictionary *updateState;
@property(nonatomic, strong, nullable) NSTimer *bridgeTimer;
@property(nonatomic) NSTimeInterval lastJarMtime;
@property(nonatomic) NSInteger cookieImportDepth;
@property(nonatomic, strong, nullable) NSTimer *cookieExportTimer;
@property(nonatomic) BOOL cookieExportInFlight;
@property(nonatomic) BOOL cookieExportPending;
@property(nonatomic) BOOL cookieObserverRegistered;
@property(nonatomic) BOOL initialized;
@property(nonatomic) BOOL readyForEvents;
@property(nonatomic, copy, nullable) NSString *pendingOpenURL;
@property(nonatomic) BOOL privateMode;
@property(nonatomic, copy) NSString *homepage;
@property(nonatomic, copy) NSDictionary *lastSettings;
@property(nonatomic, copy) NSArray *lastBookmarks;
@property(nonatomic, copy) NSArray *lastFolders;
@property(nonatomic, copy) NSArray *lastDownloads;
@property(nonatomic) BOOL historyCleared;
@property(nonatomic, strong) dispatch_queue_t ioQueue;
@property(nonatomic, strong, nullable) NSTimer *settingsDebounceTimer;
@property(nonatomic) BOOL tabEmitScheduled;
@property(nonatomic, strong) NSMutableSet<NSString *> *dirtyTabIds;
@property(nonatomic, strong, nullable) NSTimer *lifecycleTimer;
@property(nonatomic, strong, nullable) dispatch_source_t memoryPressureSource;
@property(nonatomic, strong) dispatch_queue_t captureQueue;
@property(nonatomic) BOOL windowOccluded;
@property(nonatomic) BOOL lowPowerMode;
@property(nonatomic) BOOL reduceTransparency;
- (BOOL)chromeWantsHitAtSuperviewPoint:(NSPoint)point;
@end

static CKBezelController * _Nullable gCtrl = nil;

static NSView * _Nullable (*gOrigWKHitTest)(id, SEL, NSPoint) = NULL;
static NSView * _Nullable CKChromeHitTest(id self, SEL _cmd, NSPoint point) {
    CKBezelController *ctrl = gCtrl;
    if (ctrl && self == ctrl.chromeWebView && ctrl.overlayOpen && !ctrl.overlayModal) {
        if (![ctrl chromeWantsHitAtSuperviewPoint:point]) return nil;
    }
    return gOrigWKHitTest ? gOrigWKHitTest(self, _cmd, point) : nil;
}
static void CKInstallChromeHitTestSwizzle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SEL sel = @selector(hitTest:);
        Method m = class_getInstanceMethod(WKWebView.class, sel);
        if (!m) return;
        gOrigWKHitTest = (NSView * _Nullable (*)(id, SEL, NSPoint))method_getImplementation(m);
        if (!class_addMethod(WKWebView.class, sel, (IMP)CKChromeHitTest, method_getTypeEncoding(m))) {
            method_setImplementation(m, (IMP)CKChromeHitTest);
        }
    });
}

static WKContentWorld *CKContextMenuContentWorld(void) {
    static WKContentWorld *world = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        world = [WKContentWorld worldWithName:@"clackium-context-menu"];
    });
    return world;
}

static WKContentWorld *CKLinkHoverContentWorld(void) {
    static WKContentWorld *world = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        world = [WKContentWorld worldWithName:@"clackium-link-hover"];
    });
    return world;
}

@implementation CKBezelController

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _tabs = [NSMutableArray new];
    _popupWindows = [NSMutableArray new];
    _controllerUsers = [NSMapTable weakToStrongObjectsMapTable];
    _nextTabSeq = 1;
    _canvasVisible = YES;
    _layoutRect = CGRectMake(256, 0, 1184, 920);
    _layoutRadius = 0.0;
    _shieldEnabled = YES;
    _shieldDisabledHosts = [NSMutableSet new];
    _overlayRects = @[];
    _darkModeSetting = @"auto";
    _darkDisabledHosts = [NSMutableSet new];
    _nativeDarkHosts = [NSMutableSet new];
    _nativeDarkHits = [NSMutableDictionary new];
    _profileBoot = (getenv("CLACKIUM_PROFILE_BOOT") != NULL);
    _bootT0 = CFAbsoluteTimeGetCurrent();
    _bookmarks = [NSMutableArray new];
    _bookmarkFolders = [NSMutableArray new];
    _sharedProcessPool = [WKProcessPool new];
    CKFaviconWarmLoadAsync();
    _history = [NSMutableArray new];
    _downloads = [NSMutableArray new];
    _activeDownloads = [NSMapTable strongToStrongObjectsMapTable];
    _downloadProgressMap = [NSMapTable strongToStrongObjectsMapTable];
    _downloadMetaMap = [NSMapTable strongToStrongObjectsMapTable];
    _homepage = @"";
    _ioQueue = dispatch_queue_create("dev.clackium.io", DISPATCH_QUEUE_SERIAL);
    _captureQueue = dispatch_queue_create("dev.clackium.capture", DISPATCH_QUEUE_SERIAL);
    _dirtyTabIds = [NSMutableSet new];
    _lowPowerMode = NSProcessInfo.processInfo.isLowPowerModeEnabled;
    _reduceTransparency = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
    [self startPerformanceGuards];
    for (NSString *arg in NSProcessInfo.processInfo.arguments) {
        if ([arg isEqualToString:@"--private"] || [arg isEqualToString:@"--incognito"]) { _privateMode = YES; break; }
    }
    _store = _privateMode ? [WKWebsiteDataStore nonPersistentDataStore] : [WKWebsiteDataStore defaultDataStore];
    if (!_privateMode) {
        [_store.httpCookieStore addObserver:self];
        _cookieObserverRegistered = YES;
    }
    _selfWebApp = CKWebAppDetectSelfConfig();
    _bridgeState = [@{
        @"connected": @NO,
        @"hostInstalled": @NO,
        @"cookieCount": @0,
        @"extensionId": CKBridgeExtensionId,
        @"extensionPath": CKFindExtensionPath(),
        @"syncing": @NO,
        @"lastError": @""
    } mutableCopy];
    _updateState = [@{
        @"available": @NO,
        @"latest": CKCurrentVersion(),
        @"notes": @"",
        @"autoUpdate": @NO,
        @"checking": @NO,
        @"installing": @NO,
        @"stage": @"",
        @"progress": @0,
        @"error": @"",
        @"status": @""
    } mutableCopy];
    _lastBookmarks = _lastFolders = _lastDownloads = @[];
    [self loadPersistedData];
    _lastSettings = [self settingsPatchSnapshot];
    return self;
}

- (NSString *)jarMtimeSettingsKey {
    return self.selfWebApp ? [NSString stringWithFormat:@"webappJarMtime_%@", self.selfWebApp[@"id"] ?: @"app"] : @"lastImportedJarMtime";
}

- (void)logBoot:(NSString *)phase {
    if (!self.profileBoot) return;
    double ms = (CFAbsoluteTimeGetCurrent() - self.bootT0) * 1000.0;
    fprintf(stderr, "[clackium-boot] %-18s %7.1f ms (%s)\n", phase.UTF8String, ms, self.selfWebApp ? [self.selfWebApp[@"id"] UTF8String] : "browser");
    fflush(stderr);
}

- (NSString *)downloadsPath {
    NSString *name = @"downloads.json";
    if (self.selfWebApp) {
        NSString *app = [self.selfWebApp[@"id"] isKindOfClass:NSString.class] ? self.selfWebApp[@"id"] : NSBundle.mainBundle.bundleIdentifier;
        name = [NSString stringWithFormat:@"downloads-%@.json", app.lastPathComponent ?: @"webapp"];
    }
    return [CKDataDir() stringByAppendingPathComponent:name];
}

- (void)loadPersistedData {
    NSString *dir = CKDataDir();
    id s = CKReadJSONFile([dir stringByAppendingPathComponent:@"settings.json"]);
    if ([s isKindOfClass:NSDictionary.class]) {
        if (s[@"compact"] != nil) self.compactMode = [s[@"compact"] boolValue];
        if (s[@"shieldEnabled"] != nil) self.shieldEnabled = [s[@"shieldEnabled"] boolValue];
        if ([s[@"shieldDisabledHosts"] isKindOfClass:NSArray.class]) {
            [self.shieldDisabledHosts addObjectsFromArray:CKCanonicalHosts(s[@"shieldDisabledHosts"])];
        }
        if ([s[@"darkMode"] isKindOfClass:NSString.class]) {
            NSString *dm = s[@"darkMode"];
            if ([dm isEqualToString:@"auto"] || [dm isEqualToString:@"on"] || [dm isEqualToString:@"off"]) {
                self.darkModeSetting = dm;
            }
        }
        if ([s[@"darkDisabledHosts"] isKindOfClass:NSArray.class]) {
            [self.darkDisabledHosts addObjectsFromArray:CKCanonicalHosts(s[@"darkDisabledHosts"])];
        }
        if ([s[@"nativeDarkHosts"] isKindOfClass:NSArray.class]) {
            [self.nativeDarkHosts addObjectsFromArray:CKCanonicalHosts(s[@"nativeDarkHosts"])];
        }
        if ([s[@"homepage"] isKindOfClass:NSString.class]) {
            self.homepage = s[@"homepage"];
        }
        if (s[@"autoUpdate"] != nil) {
            self.updateState[@"autoUpdate"] = @([s[@"autoUpdate"] boolValue]);
        }
        NSString *fKey = self.selfWebApp ? [NSString stringWithFormat:@"webappFrame_%@", self.selfWebApp[@"id"] ?: @"app"] : @"windowFrame";
        if ([s[fKey] isKindOfClass:NSDictionary.class]) self.savedWindowFrame = s[fKey];
        NSString *jmKey = [self jarMtimeSettingsKey];
        if (s[jmKey] != nil) self.lastImportedJarMtime = [s[jmKey] doubleValue];
        if ([s[@"lastCookieCount"] isKindOfClass:NSNumber.class]) {
            self.bridgeState[@"cookieCount"] = s[@"lastCookieCount"];
        }
    }
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:CKJarPath() error:nil];
    self.lastJarMtime = [attrs.fileModificationDate timeIntervalSince1970];

    // Serialize the initial read before early user edits. Web apps retain their
    // own download journal without importing browser bookmarks or history.
    if (!self.selfWebApp || !self.privateMode) {
        BOOL browser = !self.selfWebApp;
        NSString *downloadsPath = [self downloadsPath];
        __weak CKBezelController *wself = self;
        dispatch_async(self.ioQueue, ^{
            id bm = browser ? CKReadJSONFile([dir stringByAppendingPathComponent:@"bookmarks.json"]) : nil;
            id bf = browser ? CKReadJSONFile([dir stringByAppendingPathComponent:@"bookmark_folders.json"]) : nil;
            id hi = browser ? CKReadJSONFile([dir stringByAppendingPathComponent:@"history.json"]) : nil;
            id dl = CKReadJSONFile(downloadsPath);
            NSDictionary *favs = CKFaviconCacheSnapshot();
            dispatch_async(dispatch_get_main_queue(), ^{
                CKBezelController *st = wself;
                if (!st) return;
                if ([bf isKindOfClass:NSArray.class]) {
                    for (id f in bf) {
                        if ([f isKindOfClass:NSString.class] && [(NSString *)f length] && ![st.bookmarkFolders containsObject:f]) {
                            [st.bookmarkFolders addObject:f];
                        }
                    }
                }
                if ([bm isKindOfClass:NSArray.class]) {
                    NSMutableSet *seenU = [NSMutableSet new];
                    for (NSDictionary *x in st.bookmarks) if (x[@"url"]) [seenU addObject:x[@"url"]];
                    for (id it in bm) {
                        if ([it isKindOfClass:NSDictionary.class] && it[@"url"] && ![seenU containsObject:it[@"url"]]) {
                            [st.bookmarks addObject:it];
                            [seenU addObject:it[@"url"]];
                            NSString *fld = [it[@"folder"] isKindOfClass:NSString.class] ? it[@"folder"] : @"";
                            if (fld.length && ![st.bookmarkFolders containsObject:fld]) [st.bookmarkFolders addObject:fld];
                        }
                    }
                }
                if (!st.historyCleared && [hi isKindOfClass:NSArray.class]) {
                    [st.history addObjectsFromArray:hi];
                    if (st.history.count > 1000) [st.history removeObjectsInRange:NSMakeRange(1000, st.history.count - 1000)];
                }
                NSMutableSet *interrupted = [NSMutableSet new];
                if ([dl isKindOfClass:NSArray.class]) {
                    NSMutableSet *seenD = [NSMutableSet new];
                    for (NSDictionary *x in st.downloads) if (x[@"id"]) [seenD addObject:x[@"id"]];
                    for (id it in dl) {
                        if (![it isKindOfClass:NSDictionary.class]) continue;
                        if (it[@"id"] && [seenD containsObject:it[@"id"]]) continue;
                        NSMutableDictionary *d = [it mutableCopy];
                        pid_t owner = [d[@"ownerPid"] intValue];
                        if ([d[@"state"] isEqual:@"active"] && (owner <= 0 || (kill(owner, 0) && errno == ESRCH))) {
                            if (d[@"id"]) [interrupted addObject:d[@"id"]];
                            d[@"state"] = @"failed";
                            d[@"error"] = @"Interrupted when Clackium closed";
                        }
                        [st.downloads addObject:d];
                    }
                }
                st.lastBookmarks = [st.bookmarks copy];
                st.lastFolders = [st.bookmarkFolders copy];
                [st trimDownloadsHistory];
                st.lastDownloads = [[NSArray alloc] initWithArray:st.downloads copyItems:YES];
                if (interrupted.count && !st.privateMode) {
                    dispatch_async(st.ioQueue, ^{
                        CKEditProfile(downloadsPath, NSArray.class, ^id(NSArray *current) {
                            NSMutableArray *rows = [current mutableCopy];
                            for (NSUInteger i = 0; i < rows.count; i++) {
                                NSDictionary *row = rows[i];
                                if (![row isKindOfClass:NSDictionary.class] || ![row[@"state"] isEqual:@"active"] ||
                                    ![interrupted containsObject:row[@"id"]]) continue;
                                NSMutableDictionary *failed = [row mutableCopy];
                                failed[@"state"] = @"failed";
                                failed[@"error"] = @"Interrupted when Clackium closed";
                                rows[i] = failed;
                            }
                            return CKRetainedDownloads(rows);
                        });
                    });
                }
                if ([dl isKindOfClass:NSArray.class] && !st.privateMode) [st cleanupUnreferencedDownloadStaging];
                [st syncPinnedFaviconHosts];
                if (st.readyForEvents) {
                    [st emitPartialState:@{
                        @"bookmarks": [st bookmarksSnapshot],
                        @"bookmarkFolders": [st.bookmarkFolders copy],
                        @"history": [st historySnapshot],
                        @"downloads": [st.downloads copy],
                        @"favicons": favs ?: @{}
                    }];
                }
                [st prefetchBookmarkFavicons];
            });
        });
    }
}

- (NSDictionary *)settingsPatchSnapshot {
    NSMutableDictionary *patch = [NSMutableDictionary new];
    if (!self.selfWebApp) {
        patch[@"compact"] = @(self.compactMode);
        patch[@"homepage"] = self.homepage ?: @"";
    }
    patch[@"shieldEnabled"] = @(self.shieldEnabled);
    patch[@"shieldDisabledHosts"] = [self.shieldDisabledHosts.allObjects sortedArrayUsingSelector:@selector(compare:)];
    if (!self.privateMode) {
        patch[@"darkMode"] = self.darkModeSetting ?: @"auto";
        patch[@"darkDisabledHosts"] = [self.darkDisabledHosts.allObjects sortedArrayUsingSelector:@selector(compare:)];
        NSArray *nd = [self.nativeDarkHosts.allObjects sortedArrayUsingSelector:@selector(compare:)];
        if (nd.count > 256) nd = [nd subarrayWithRange:NSMakeRange(0, 256)];
        patch[@"nativeDarkHosts"] = nd;
    }
    patch[@"autoUpdate"] = self.updateState[@"autoUpdate"] ?: @NO;
    patch[[self jarMtimeSettingsKey]] = @(self.lastImportedJarMtime);
    if (self.bridgeState[@"cookieCount"]) patch[@"lastCookieCount"] = self.bridgeState[@"cookieCount"];
    if (self.savedWindowFrame) {
        NSString *fKey = self.selfWebApp ? [NSString stringWithFormat:@"webappFrame_%@", self.selfWebApp[@"id"] ?: @"app"] : @"windowFrame";
        patch[fKey] = self.savedWindowFrame;
    }
    return patch;
}

- (void)saveSettingsSync {
    [self saveSettings];
    dispatch_sync(self.ioQueue, ^{}); // drain pending edits, even if settings are unchanged
}

- (void)saveSettingsWithCompletion:(void (^ _Nullable)(void))completion {
    NSDictionary *before = self.lastSettings, *patch = [self settingsPatchSnapshot];
    if ([before isEqual:patch]) {
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    self.lastSettings = patch;
    NSString *path = [CKDataDir() stringByAppendingPathComponent:@"settings.json"];
    dispatch_async(self.ioQueue, ^{
        CKEditProfile(path, NSDictionary.class, ^id(NSDictionary *current) {
            NSMutableDictionary *settings = [current mutableCopy];
            for (NSString *key in patch) {
                if ([patch[key] isEqual:before[key]]) continue;
                if ([patch[key] isKindOfClass:NSArray.class]) {
                    NSArray *disk = CKCanonicalHosts(current[key]);
                    NSArray *merged = CKMergeMembership(disk, before[key], patch[key]);
                    if ([key isEqual:@"nativeDarkHosts"] && merged.count > 256)
                        merged = [merged subarrayWithRange:NSMakeRange(merged.count - 256, 256)];
                    settings[key] = merged;
                } else settings[key] = patch[key];
            }
            return settings;
        });
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
    });
}

- (void)saveSettings {
    [self saveSettingsWithCompletion:nil];
}

- (void)scheduleSettingsSave {
    [self.settingsDebounceTimer invalidate];
    __weak CKBezelController *wself = self;
    self.settingsDebounceTimer = [NSTimer scheduledTimerWithTimeInterval:0.45 repeats:NO block:^(__unused NSTimer *t) {
        wself.settingsDebounceTimer = nil;
        [wself saveSettings];
    }];
}

- (void)recordWindowFrame {
    NSWindow *w = self.bezelWindow;
    if (!w || self.inFullScreen || (w.styleMask & NSWindowStyleMaskFullScreen)) return;
    NSRect f = w.frame;
    if (f.size.width < 320 || f.size.height < 240) return;
    self.savedWindowFrame = @{@"x": @(f.origin.x), @"y": @(f.origin.y), @"w": @(f.size.width), @"h": @(f.size.height)};
    [self scheduleSettingsSave];
}

- (void)updateTrafficLightsTint {
    NSWindow *w = self.bezelWindow;
    if (!w) return;
    static CIFilter *grayFilter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        grayFilter = [CIFilter filterWithName:@"CIColorControls"];
        [grayFilter setDefaults];
        [grayFilter setValue:@(0.0) forKey:kCIInputSaturationKey];
        [grayFilter setValue:@(0.06) forKey:kCIInputBrightnessKey];
    });
    for (NSWindowButton b = NSWindowCloseButton; b <= NSWindowZoomButton; b++) {
        NSButton *btn = [w standardWindowButton:b];
        if (!btn) continue;
        btn.wantsLayer = YES;
        btn.contentFilters = self.lightsHovered ? @[] : (grayFilter ? @[grayFilter] : @[]);
        if (!btn.hidden) btn.alphaValue = self.lightsHovered ? 1.0 : 0.72;
    }
}

- (void)setTrafficLightsVisible:(BOOL)visible {
    NSWindow *w = self.bezelWindow;
    if (!w) return;
    for (NSWindowButton b = NSWindowCloseButton; b <= NSWindowZoomButton; b++) {
        NSButton *btn = [w standardWindowButton:b];
        if (!btn) continue;
        btn.hidden = !visible;
        btn.alphaValue = visible ? (self.lightsHovered ? 1.0 : 0.72) : 0.0;
    }
    if (visible) [self updateTrafficLightsTint];
}

- (void)syncTrafficLightVisibility {
    if (self.inFullScreen) return;
    BOOL wantsAlways = (!self.selfWebApp && !self.compactMode);
    [self setTrafficLightsVisible:(wantsAlways || self.cornerOpen || self.edgePeekSent)];
}

- (void)setCornerOpenAnimated:(BOOL)open {
    if (self.cornerOpen == open) return;
    self.cornerOpen = open;
    [self syncTrafficLightVisibility];
    if (self.readyForEvents) {
        bezel_emit_event_to("main", "edge", open ? "{\"kind\":\"corner\",\"open\":true}" : "{\"kind\":\"corner\",\"open\":false}");
    }
    if (self.bezelWindow && self.pageContainer) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.18;
            ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
            [self applyContainerLayout];
        } completionHandler:nil];
    }
}

- (void)saveBookmarks {
    if (self.selfWebApp || self.privateMode) return;
    NSArray *before = self.lastBookmarks, *after = [self.bookmarks copy];
    self.lastBookmarks = after;
    dispatch_async(self.ioQueue, ^{
        CKEditProfile([CKDataDir() stringByAppendingPathComponent:@"bookmarks.json"], NSArray.class, ^id(NSArray *current) {
            return CKMergeRows(current, before, after, @"url");
        });
    });
}

- (void)saveBookmarkFolders {
    if (self.selfWebApp || self.privateMode) return;
    NSArray *before = self.lastFolders, *after = [self.bookmarkFolders copy];
    self.lastFolders = after;
    dispatch_async(self.ioQueue, ^{
        CKEditProfile([CKDataDir() stringByAppendingPathComponent:@"bookmark_folders.json"], NSArray.class, ^id(NSArray *current) {
            return CKMergeMembership(current, before, after);
        });
    });
}

- (void)syncPinnedFaviconHosts {
    NSMutableArray<NSString *> *hosts = [NSMutableArray arrayWithCapacity:self.bookmarks.count];
    for (NSDictionary *b in self.bookmarks) {
        NSString *u = [b[@"url"] isKindOfClass:NSString.class] ? b[@"url"] : nil;
        NSURL *parsed = u.length ? [NSURL URLWithString:u] : nil;
        if (parsed.host.length) [hosts addObject:parsed.host];
    }
    CKFaviconPinHosts(hosts);
}

- (void)showGlassBannerAdded:(BOOL)added title:(NSString *)pageTitle {
    NSWindow *win = self.bezelWindow;
    NSView *cv = win.contentView;
    if (!win || !cv) return;
    self.glassBannerSeq++;
    NSUInteger seq = self.glassBannerSeq;
    if (self.glassBanner) {
        [self.glassBanner removeFromSuperview];
        self.glassBanner = nil;
    }
    NSString *heading = added ? @"Added to Bookmarks" : @"Removed from Bookmarks";
    NSString *sub = (pageTitle.length > 0 && ![pageTitle isEqualToString:@"about:blank"]) ? pageTitle : @"";
    if (sub.length > 34) sub = [[sub substringToIndex:33] stringByAppendingString:@"…"];

    CKGlassBannerView *pill = [[CKGlassBannerView alloc] initWithFrame:NSZeroRect];
    pill.material = self.systemIsDark ? NSVisualEffectMaterialHUDWindow : NSVisualEffectMaterialPopover;
    pill.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    pill.state = NSVisualEffectStateActive;
    pill.wantsLayer = YES;
    pill.layer.cornerRadius = 18.0;
    pill.layer.masksToBounds = YES;
    pill.layer.borderWidth = 1.0;
    pill.layer.borderColor = self.systemIsDark
        ? [NSColor colorWithWhite:1.0 alpha:0.20].CGColor
        : [NSColor colorWithWhite:0.0 alpha:0.12].CGColor;

    NSImageView *iv = [[NSImageView alloc] initWithFrame:NSMakeRect(13, 10, 16, 16)];
    if (@available(macOS 11.0, *)) {
        NSImage *sym = [NSImage imageWithSystemSymbolName:(added ? @"star.fill" : @"star") accessibilityDescription:heading];
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold];
        iv.image = [sym imageWithSymbolConfiguration:cfg];
        iv.contentTintColor = added
            ? [NSColor colorWithSRGBRed:1.0 green:0.78 blue:0.24 alpha:1.0]
            : (self.systemIsDark ? [NSColor colorWithWhite:0.78 alpha:1.0] : [NSColor colorWithWhite:0.35 alpha:1.0]);
    }
    [pill addSubview:iv];

    NSTextField *lbl = [NSTextField labelWithString:heading];
    lbl.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
    lbl.textColor = self.systemIsDark ? [NSColor colorWithWhite:0.97 alpha:1.0] : [NSColor colorWithWhite:0.10 alpha:1.0];
    [lbl sizeToFit];

    CGFloat w = 36 + ceil(lbl.frame.size.width) + 16;
    CGFloat h = 36;
    lbl.frame = NSMakeRect(34, floor((h - lbl.frame.size.height) * 0.5), ceil(lbl.frame.size.width) + 2, ceil(lbl.frame.size.height));
    [pill addSubview:lbl];

    if (sub.length) {
        NSTextField *subLbl = [NSTextField labelWithString:sub];
        subLbl.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
        subLbl.textColor = self.systemIsDark ? [NSColor colorWithWhite:0.72 alpha:0.9] : [NSColor colorWithWhite:0.42 alpha:0.95];
        [subLbl sizeToFit];
        CGFloat sw = MIN(ceil(subLbl.frame.size.width) + 2, 180.0);
        subLbl.lineBreakMode = NSLineBreakByTruncatingTail;
        subLbl.frame = NSMakeRect(34 + ceil(lbl.frame.size.width) + 8, floor((h - subLbl.frame.size.height) * 0.5), sw, ceil(subLbl.frame.size.height));
        [pill addSubview:subLbl];
        w += 8 + sw;
    }

    CGFloat leftBase = (!self.compactMode && !self.selfWebApp) ? 256.0 : 0.0;
    CGFloat availW = MAX(240.0, cv.bounds.size.width - leftBase);
    CGFloat px = round(leftBase + (availW - w) * 0.5);
    CGFloat pyFinal = cv.bounds.size.height - h - 16.0;
    pill.frame = NSMakeRect(px, pyFinal + 10.0, w, h);
    pill.alphaValue = 0.0;
    [cv addSubview:pill positioned:NSWindowAbove relativeTo:nil];
    self.glassBanner = pill;

    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.22;
        ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
        pill.animator.alphaValue = 1.0;
        pill.animator.frame = NSMakeRect(px, pyFinal, w, h);
    } completionHandler:nil];

    __weak CKBezelController *wself = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1850 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        CKBezelController *st = wself;
        if (!st || st.glassBannerSeq != seq || st.glassBanner != pill) return;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.20;
            ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
            pill.animator.alphaValue = 0.0;
            pill.animator.frame = NSMakeRect(px, pyFinal + 8.0, w, h);
        } completionHandler:^{
            if (st.glassBanner == pill) {
                [pill removeFromSuperview];
                st.glassBanner = nil;
            }
        }];
    });
}

- (NSAttributedString *)formattedLinkPreviewString:(NSString *)rawURL {
    NSColor *primaryCol = self.systemIsDark ? [NSColor colorWithWhite:0.95 alpha:0.98] : [NSColor colorWithWhite:0.10 alpha:0.96];
    NSColor *mutedCol = self.systemIsDark ? [NSColor colorWithWhite:0.74 alpha:0.86] : [NSColor colorWithWhite:0.36 alpha:0.90];
    NSFont *hostFont = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    NSFont *pathFont = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;

    NSURLComponents *comp = rawURL.length ? [NSURLComponents componentsWithString:rawURL] : nil;
    NSString *scheme = comp.scheme.lowercaseString ?: @"";
    if (comp && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) && comp.host.length) {
        NSString *prefix = [scheme isEqualToString:@"http"] ? @"http://" : @"";
        NSString *hostPart = comp.port ? [NSString stringWithFormat:@"%@:%@", comp.host, comp.port] : comp.host;
        NSMutableString *rest = [NSMutableString new];
        if (comp.percentEncodedPath.length && ![comp.percentEncodedPath isEqualToString:@"/"]) [rest appendString:comp.percentEncodedPath];
        if (comp.percentEncodedQuery.length) [rest appendFormat:@"?%@", comp.percentEncodedQuery];
        if (comp.percentEncodedFragment.length) [rest appendFormat:@"#%@", comp.percentEncodedFragment];
        if (rest.length > 160) {
            NSString *head = [rest substringToIndex:110];
            NSString *tail = [rest substringFromIndex:rest.length - 40];
            rest = [NSMutableString stringWithFormat:@"%@…%@", head, tail];
        }
        NSString *full = [NSString stringWithFormat:@"%@%@%@", prefix, hostPart, rest];
        NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:full attributes:@{
            NSFontAttributeName: pathFont,
            NSForegroundColorAttributeName: mutedCol,
            NSParagraphStyleAttributeName: ps
        }];
        [attr addAttributes:@{NSFontAttributeName: hostFont, NSForegroundColorAttributeName: primaryCol}
                      range:NSMakeRange(prefix.length, hostPart.length)];
        return attr;
    }
    NSString *fallback = rawURL ?: @"";
    if (fallback.length > 220) fallback = [[fallback substringToIndex:219] stringByAppendingString:@"…"];
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:fallback attributes:@{
        NSFontAttributeName: pathFont,
        NSForegroundColorAttributeName: mutedCol,
        NSParagraphStyleAttributeName: ps
    }];
    if (([scheme isEqualToString:@"mailto"] || [scheme isEqualToString:@"tel"]) && fallback.length > scheme.length + 1) {
        [attr addAttributes:@{NSFontAttributeName: hostFont, NSForegroundColorAttributeName: primaryCol}
                      range:NSMakeRange(scheme.length + 1, fallback.length - scheme.length - 1)];
    }
    return attr;
}

- (void)layoutLinkPreviewPillAnimated:(BOOL)animated {
    if (!self.linkPreviewPill || !self.pageContainer || !self.bezelWindow.contentView) return;
    NSRect pf = self.pageContainer.frame;
    if (pf.size.width < 120 || pf.size.height < 80) return;
    CGFloat maxW = MIN(430.0, MAX(180.0, pf.size.width * 0.52));
    NSSize textSz = [self.linkPreviewLabel sizeThatFits:NSMakeSize(maxW - 22.0, 20.0)];
    CGFloat w = MIN(maxW, MAX(64.0, ceil(textSz.width) + 22.0));
    CGFloat h = 26.0;
    CGFloat inset = 10.0;
    NSPoint m = self.lastMouseInWindow;
    BOOL cursorNearLeft = (m.x >= pf.origin.x - 4.0 && m.x <= pf.origin.x + inset + w + 24.0 &&
                           m.y >= pf.origin.y - 4.0 && m.y <= pf.origin.y + inset + h + 28.0);
    self.linkPreviewOnRight = cursorNearLeft;
    CGFloat px = cursorNearLeft ? round(pf.origin.x + pf.size.width - w - inset) : round(pf.origin.x + inset);
    CGFloat py = round(pf.origin.y + inset);
    NSRect targetFrame = NSMakeRect(px, py, w, h);
    self.linkPreviewLabel.frame = NSMakeRect(11.0, floor((h - 15.0) * 0.5) - 0.5, w - 22.0, 16.0);
    if (animated && self.linkPreviewPill.alphaValue > 0.05) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.14;
            ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
            self.linkPreviewPill.animator.frame = targetFrame;
        } completionHandler:nil];
    } else {
        self.linkPreviewPill.frame = targetFrame;
    }
}

- (void)hideLinkPreviewAnimated:(BOOL)animated {
    self.linkPreviewURL = nil;
    self.linkPreviewSeq++;
    CKGlassBannerView *pill = self.linkPreviewPill;
    if (!pill || pill.hidden) return;
    if (!animated) {
        pill.alphaValue = 0.0;
        pill.hidden = YES;
        return;
    }
    NSUInteger seq = self.linkPreviewSeq;
    __weak CKBezelController *wself = self;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.09;
        ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        pill.animator.alphaValue = 0.0;
    } completionHandler:^{
        CKBezelController *st = wself;
        if (st && st.linkPreviewSeq == seq && st.linkPreviewPill == pill) {
            pill.hidden = YES;
        }
    }];
}

- (void)updateLinkPreviewURL:(NSString * _Nullable)href forWebView:(WKWebView * _Nullable)wv {
    NSString *trimmed = [href isKindOfClass:NSString.class] ? [href stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    CKBezelTab *act = [self activeTab];
    if (wv && (!act || wv != act.webView)) return;
    if (!trimmed.length || !self.bezelWindow.contentView || !self.pageContainer || self.pageContainer.hidden ||
        !self.canvasVisible || self.overlayModal) {
        [self hideLinkPreviewAnimated:YES];
        return;
    }
    if ([trimmed isEqualToString:self.linkPreviewURL] && self.linkPreviewPill && !self.linkPreviewPill.hidden) return;
    self.linkPreviewURL = trimmed;
    self.linkPreviewSeq++;
    NSView *cv = self.bezelWindow.contentView;
    if (!self.linkPreviewPill) {
        CKGlassBannerView *pill = [[CKGlassBannerView alloc] initWithFrame:NSZeroRect];
        pill.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        pill.state = NSVisualEffectStateActive;
        pill.wantsLayer = YES;
        pill.layer.cornerRadius = 8.5;
        pill.layer.masksToBounds = YES;
        pill.layer.borderWidth = 1.0;
        pill.alphaValue = 0.0;
        pill.hidden = YES;
        NSTextField *lbl = [NSTextField labelWithString:@""];
        lbl.lineBreakMode = NSLineBreakByTruncatingMiddle;
        lbl.maximumNumberOfLines = 1;
        lbl.cell.truncatesLastVisibleLine = YES;
        [pill addSubview:lbl];
        [cv addSubview:pill positioned:NSWindowAbove relativeTo:self.pageContainer];
        self.linkPreviewPill = pill;
        self.linkPreviewLabel = lbl;
    } else {
        [cv addSubview:self.linkPreviewPill positioned:NSWindowAbove relativeTo:self.pageContainer];
    }
    self.linkPreviewPill.material = self.systemIsDark ? NSVisualEffectMaterialHUDWindow : NSVisualEffectMaterialPopover;
    self.linkPreviewPill.layer.borderColor = self.systemIsDark
        ? [NSColor colorWithWhite:1.0 alpha:0.18].CGColor
        : [NSColor colorWithWhite:0.0 alpha:0.11].CGColor;
    self.linkPreviewLabel.attributedStringValue = [self formattedLinkPreviewString:trimmed];
    BOOL wasHidden = self.linkPreviewPill.hidden || self.linkPreviewPill.alphaValue < 0.05;
    [self layoutLinkPreviewPillAnimated:!wasHidden];
    if (wasHidden) {
        self.linkPreviewPill.hidden = NO;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.11;
            ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
            self.linkPreviewPill.animator.alphaValue = 1.0;
        } completionHandler:nil];
    }
}

- (void)recordHistoryEntry:(NSDictionary * _Nullable)entry {
    if (!entry) self.historyCleared = YES;
    if (self.selfWebApp || self.privateMode) return;
    dispatch_async(self.ioQueue, ^{
        CKEditProfile([CKDataDir() stringByAppendingPathComponent:@"history.json"], NSArray.class, ^id(NSArray *current) {
            if (!entry) return @[]; // explicit Clear, not a snapshot of a stale window
            NSMutableArray *history = [current mutableCopy];
            [history insertObject:entry atIndex:0];
            if (history.count > 1000) [history removeObjectsInRange:NSMakeRange(1000, history.count - 1000)];
            return history;
        });
    });
}

- (void)cleanupUnreferencedDownloadStaging {
    NSMutableSet<NSString *> *keep = [NSMutableSet new];
    for (NSDictionary *d in self.downloads) {
        if ([d[@"state"] isEqualToString:@"active"] || [d[@"needsSave"] boolValue]) {
            NSString *sd = [d[@"stagingDir"] isKindOfClass:NSString.class] ? d[@"stagingDir"] : @"";
            if (sd.length) { [keep addObject:sd]; [keep addObject:sd.lastPathComponent]; }
        }
    }
    for (NSDictionary *d in self.activeDownloads.objectEnumerator.allObjects) {
        NSString *sd = [d[@"stagingDir"] isKindOfClass:NSString.class] ? d[@"stagingDir"] : @"";
        if (sd.length) { [keep addObject:sd]; [keep addObject:sd.lastPathComponent]; }
    }
    CKCleanupStaleDownloadStaging(keep);
}

- (void)trimDownloadsHistory {
    [self.downloads setArray:CKRetainedDownloads(self.downloads)];
}

- (void)saveDownloads {
    [self trimDownloadsHistory];
    if (self.privateMode) return;
    NSString *path = [self downloadsPath];
    NSArray *before = self.lastDownloads, *after = [[NSArray alloc] initWithArray:self.downloads copyItems:YES];
    self.lastDownloads = after;
    dispatch_async(self.ioQueue, ^{
        CKEditProfile(path, NSArray.class, ^id(NSArray *current) {
            return CKRetainedDownloads(CKMergeRows(current, before, after, @"id"));
        });
    });
}

- (BOOL)effectiveDarkModeGlobal {
    if ([self.darkModeSetting isEqualToString:@"on"]) return YES;
    if ([self.darkModeSetting isEqualToString:@"off"]) return NO;
    return self.systemIsDark;
}

- (BOOL)host:(NSString *)host matchesDisabledSet:(NSSet<NSString *> *)set {
    NSString *h = CKShieldNormalizeHost(host ?: @"");
    if (!h.length) return NO;
    if ([set containsObject:h]) return YES;
    for (NSString *pat in set) {
        NSString *p = [pat.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!p.length) continue;
        if ([p hasPrefix:@"*."]) {
            NSString *bare = [p substringFromIndex:2];
            NSString *suf = [p substringFromIndex:1];
            if ([h isEqualToString:bare] || [h hasSuffix:suf]) return YES;
        } else if ([h isEqualToString:p] || [h hasSuffix:[@"." stringByAppendingString:p]]) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)isDarkActiveForHost:(NSString * _Nullable)host {
    if (![self effectiveDarkModeGlobal]) return NO;
    if (host.length && [self host:host matchesDisabledSet:self.darkDisabledHosts]) return NO;
    return YES;
}

- (BOOL)isShieldPausedForHost:(NSString * _Nullable)host {
    if (!self.shieldEnabled) return YES;
    return host.length && [self host:host matchesDisabledSet:self.shieldDisabledHosts];
}

- (BOOL)chromeWantsHitAtSuperviewPoint:(NSPoint)point {
    if (!self.overlayOpen || self.overlayModal || self.overlayRects.count == 0) return YES;
    NSView *root = self.bezelWindow.contentView;
    if (!root) return YES;
    CGFloat H = root.bounds.size.height;
    CGFloat cx = point.x;
    CGFloat cy = H - point.y;
    if (!self.compactMode && !self.selfWebApp && cx < self.layoutRect.origin.x) return YES;
    for (NSValue *v in self.overlayRects) {
        CGRect r = CGRectInset(v.rectValue, -4.0, -4.0);
        if (CGRectContainsPoint(r, CGPointMake(cx, cy))) return YES;
    }
    return NO;
}

// ---- Attach to Bezel's NSWindow ----

- (WKWebView * _Nullable)resolveChromeWebView {
    NSView *root = self.bezelWindow.contentView;
    if (!root) return nil;
    if (self.chromeWebView && self.chromeWebView.superview == root && self.chromeWebView != self.pageContainer) {
        return self.chromeWebView;
    }
    for (NSView *sub in root.subviews) {
        if (sub != self.pageContainer && [sub isKindOfClass:WKWebView.class] && ![sub isKindOfClass:CKWebView.class]) {
            self.chromeWebView = (WKWebView *)sub;
            CKInstallChromeHitTestSwizzle();
            return self.chromeWebView;
        }
    }
    return nil;
}

- (void)attachToBezelWindow {
    if (self.bezelWindow && self.pageContainer) {
        [self resolveChromeWebView];
        [self updateZOrder];
        return;
    }
    NSWindow *win = NSApp.mainWindow ?: NSApp.keyWindow ?: NSApp.windows.firstObject;
    if (!win) return;
    self.bezelWindow = win;
    self.systemIsDark = CKIsSystemDark(win.effectiveAppearance ?: NSApp.effectiveAppearance);

    NSView *root = win.contentView;
    [self resolveChromeWebView];

    // Native Apple unified toolbar style: gives exact macOS Messages.app traffic-light inset (19, 19) and 23px spacing with zero bar tint.
    win.styleMask |= NSWindowStyleMaskFullSizeContentView;
    win.titlebarAppearsTransparent = YES;
    win.titleVisibility = NSWindowTitleHidden;
    if (!self.unifiedToolbar) {
        self.unifiedToolbar = [[NSToolbar alloc] initWithIdentifier:@"clackium.unified"];
    }
    if (!win.toolbar && !(win.styleMask & NSWindowStyleMaskFullScreen)) {
        win.toolbar = self.unifiedToolbar;
        win.toolbarStyle = NSWindowToolbarStyleUnified;
        win.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    }

    // Restore exact last window position, size, and monitor (clamped to connected screens)
    if (self.savedWindowFrame && !(win.styleMask & NSWindowStyleMaskFullScreen)) {
        NSRect sf = NSMakeRect([self.savedWindowFrame[@"x"] doubleValue],
                               [self.savedWindowFrame[@"y"] doubleValue],
                               [self.savedWindowFrame[@"w"] doubleValue],
                               [self.savedWindowFrame[@"h"] doubleValue]);
        BOOL onScreen = NO;
        for (NSScreen *scr in NSScreen.screens) {
            if (NSIntersectsRect(NSInsetRect(scr.visibleFrame, 20, 20), sf)) { onScreen = YES; break; }
        }
        if (onScreen && sf.size.width >= 480 && sf.size.height >= 360) {
            [win setFrame:sf display:YES];
        }
    }

    if (self.selfWebApp || self.compactMode) {
        self.layoutRect = CGRectMake(0, 0, root.bounds.size.width, root.bounds.size.height);
    } else {
        CGFloat sw = 256.0;
        self.layoutRect = CGRectMake(sw, 0, MAX(0, root.bounds.size.width - sw), root.bounds.size.height);
    }
    self.layoutRadius = 0.0;

    NSView *container = [[NSView alloc] initWithFrame:root.bounds];
    container.wantsLayer = YES;
    container.layer.masksToBounds = YES;
    container.layer.cornerRadius = 0.0;
    // Keep pageContainer clear so Bezel's native macOS gray Liquid Glass vibrancy backdrop shows during page loads/transitions (never white!).
    container.layer.backgroundColor = NSColor.clearColor.CGColor;
    [root addSubview:container positioned:NSWindowAbove relativeTo:self.chromeWebView];
    self.pageContainer = container;
    if (!self.chromeWebView) {
        __weak CKBezelController *wself = self;
        void (^fixZ)(void) = ^{
            CKBezelController *st = wself;
            if (!st) return;
            if ([st resolveChromeWebView]) [st updateZOrder];
        };
        dispatch_async(dispatch_get_main_queue(), fixZ);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(40 * NSEC_PER_MSEC)), dispatch_get_main_queue(), fixZ);
    }

    [self syncTrafficLightVisibility];

    // Observe appearance, resize, move, focus loss, and native macOS fullscreen transitions
    [NSApp addObserver:self forKeyPath:@"effectiveAppearance" options:NSKeyValueObservingOptionNew context:NULL];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(windowDidResize:) name:NSWindowDidResizeNotification object:win];
    [nc addObserver:self selector:@selector(windowDidMove:) name:NSWindowDidMoveNotification object:win];
    [nc addObserver:self selector:@selector(windowDidResignKey:) name:NSWindowDidResignKeyNotification object:win];
    [nc addObserver:self selector:@selector(windowWillEnterFullScreen:) name:NSWindowWillEnterFullScreenNotification object:win];
    [nc addObserver:self selector:@selector(windowDidExitFullScreen:) name:NSWindowDidExitFullScreenNotification object:win];
    [nc addObserver:self selector:@selector(windowOcclusionChanged:) name:NSWindowDidChangeOcclusionStateNotification object:win];
    [nc addObserver:self selector:@selector(windowDidMiniaturize:) name:NSWindowDidMiniaturizeNotification object:win];
    [nc addObserver:self selector:@selector(windowDidDeminiaturize:) name:NSWindowDidDeminiaturizeNotification object:win];
    [nc addObserver:self selector:@selector(powerStateChanged:) name:NSProcessInfoPowerStateDidChangeNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(accessibilityDisplayChanged:) name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(externalDarkModeSettingsChanged:) name:@"dev.clackium.browser.darkModeSettingsChanged" object:nil];

    // Update App menu titles for standalone Web Apps (e.g. "Quit X" instead of "Quit Clackium")
    if (self.selfWebApp) {
        NSString *appName = [self.selfWebApp[@"name"] isKindOfClass:NSString.class] ? self.selfWebApp[@"name"] : nil;
        if (appName.length && NSApp.mainMenu.numberOfItems > 0) {
            NSMenu *appMenu = [NSApp.mainMenu itemAtIndex:0].submenu;
            for (NSMenuItem *mi in appMenu.itemArray) {
                if (mi.action == @selector(terminate:)) {
                    mi.title = [NSString stringWithFormat:@"Quit %@", appName];
                } else if (mi.action == @selector(hide:)) {
                    mi.title = [NSString stringWithFormat:@"Hide %@", appName];
                }
            }
        }
    }

    // Native key monitor: ensure Cmd+W (Web Apps & popup windows) and Cmd+Q always close/quit cleanly
    // even when standard stoplight buttons are hidden (which disables NSWindow -performClose:) or a web page has focus.
    if (!self.keyMonitor) {
        __weak CKBezelController *wself = self;
        self.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent * _Nullable(NSEvent *ev) {
            CKBezelController *s = wself;
            if (!s || ev.isARepeat) return ev;
            NSEventModifierFlags mods = ev.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
            if (mods != NSEventModifierFlagCommand) return ev;
            NSString *ch = [ev.charactersIgnoringModifiers lowercaseString];
            if ([ch isEqualToString:@"q"]) {
                [s closeMainWindowAndQuit];
                return nil;
            }
            if ([ch isEqualToString:@"w"]) {
                NSWindow *kw = ev.window ?: NSApp.keyWindow;
                if (kw && kw != s.bezelWindow) {
                    [kw orderOut:nil];
                    [kw close];
                    return nil;
                }
                if (s.selfWebApp) {
                    [s closeMainWindowAndQuit];
                    return nil;
                }
            }
            return ev;
        }];
    }

    // Native mouse hover monitor: top-left Liquid Glass stoplight corner panel + Compact sidebar peek + Web App floating pill
    if (!self.mouseMonitor) {
        __weak CKBezelController *wself = self;
        self.mouseMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved handler:^NSEvent * _Nullable(NSEvent *ev) {
            CKBezelController *s = wself;
            if (!s || !s.bezelWindow || !s.readyForEvents) return ev;
            if (ev.window != s.bezelWindow) {
                if (s.cornerOpen) [s setCornerOpenAnimated:NO];
                if (s.edgePeekSent || s.edgeBarSent) {
                    s.edgePeekSent = NO; s.edgeBarSent = NO;
                    if (s.overlayOpen) { s.overlayOpen = NO; [s updateZOrder]; }
                    bezel_emit_event_to("main", "edge", "{\"kind\":\"dismiss\"}");
                }
                return ev;
            }
            NSRect bounds = s.bezelWindow.contentView.bounds;
            NSPoint pt = ev.locationInWindow;
            s.lastMouseInWindow = pt;
            if (s.linkPreviewPill && !s.linkPreviewPill.hidden) {
                BOOL wasRight = s.linkPreviewOnRight;
                NSRect pf = s.pageContainer ? s.pageContainer.frame : NSZeroRect;
                CGFloat w = s.linkPreviewPill.frame.size.width;
                CGFloat h = s.linkPreviewPill.frame.size.height;
                BOOL nearLeft = (pt.x >= pf.origin.x - 4.0 && pt.x <= pf.origin.x + 10.0 + w + 24.0 && pt.y >= pf.origin.y - 4.0 && pt.y <= pf.origin.y + 10.0 + h + 28.0);
                if (nearLeft != wasRight) [s layoutLinkPreviewPillAnimated:YES];
            }
            CGFloat mx = pt.x;
            CGFloat my = bounds.size.height - pt.y;

            BOOL overLights = (mx >= 10 && mx <= 86 && my >= 8 && my <= 38);
            if (overLights != s.lightsHovered) {
                s.lightsHovered = overLights;
                [s updateTrafficLightsTint];
            }

            if (s.selfWebApp) {
                if (!s.inFullScreen) {
                    if (!s.cornerOpen && mx >= 0 && mx <= 104 && my >= 0 && my <= 16) {
                        [s setCornerOpenAnimated:YES];
                    } else if (s.cornerOpen && (mx > 118 || my > 56 || mx < -2 || my < -2)) {
                        [s setCornerOpenAnimated:NO];
                    }
                }
                if (!s.edgeBarSent && !s.overlayOpen && my >= 0 && my <= 8 && mx >= 112 && mx <= bounds.size.width - 16) {
                    s.edgeBarSent = YES;
                    bezel_emit_event_to("main", "edge", "{\"kind\":\"appbar\",\"open\":true}");
                } else if (s.edgeBarSent && (my > 62 || my < -2 || mx < 0 || mx > bounds.size.width)) {
                    s.edgeBarSent = NO;
                    bezel_emit_event_to("main", "edge", "{\"kind\":\"appbar\",\"open\":false}");
                }
            } else if (s.compactMode) {
                if (!s.edgePeekSent && !s.overlayOpen && mx >= 0 && mx <= 12 && my >= 0 && my <= bounds.size.height) {
                    s.edgePeekSent = YES;
                    if (s.cornerOpen) [s setCornerOpenAnimated:NO];
                    [s syncTrafficLightVisibility];
                    bezel_emit_event_to("main", "edge", "{\"kind\":\"peek\",\"open\":true}");
                } else if (s.edgePeekSent && (mx > 278 || mx < -2 || my < 0 || my > bounds.size.height)) {
                    s.edgePeekSent = NO;
                    [s syncTrafficLightVisibility];
                    bezel_emit_event_to("main", "edge", "{\"kind\":\"peek\",\"open\":false}");
                }
            }
            return ev;
        }];
    }

    // Native top-of-window click-and-drag monitor (drag smoothly from top 14px edge across entire window!)
    if (!self.dragMonitor) {
        __weak CKBezelController *wself = self;
        self.dragMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^NSEvent * _Nullable(NSEvent *ev) {
            CKBezelController *s = wself;
            if (!s || !s.bezelWindow || ev.window != s.bezelWindow || s.inFullScreen) return ev;
            NSRect bounds = s.bezelWindow.contentView.bounds;
            NSPoint pt = ev.locationInWindow;
            CGFloat mx = pt.x;
            CGFloat my = bounds.size.height - pt.y;
            BOOL onLights = (mx >= 14 && mx <= 84 && my >= 12 && my <= 36 && ((!s.selfWebApp && !s.compactMode) || s.cornerOpen || s.edgePeekSent));
            if (onLights) return ev;
            if (s.overlayOpen && !s.overlayModal && !s.overlayFindOpen && (s.edgePeekSent || s.edgeBarSent)) {
                BOOL overPage = (s.edgePeekSent && mx > 268.0) || (s.edgeBarSent && my > 56.0);
                if (overPage) {
                    s.edgePeekSent = NO;
                    s.edgeBarSent = NO;
                    s.overlayOpen = NO;
                    [s updateZOrder];
                    if (s.readyForEvents) bezel_emit_event_to("main", "edge", "{\"kind\":\"dismiss\"}");
                }
            }
            BOOL inSidebarHeader = (!s.compactMode && !s.selfWebApp && mx >= 86 && mx <= 252 && my >= 0 && my <= 36);
            BOOL inTopBezel = (my >= 0 && my <= 5 && mx >= 86 && mx <= bounds.size.width - 14);
            BOOL inTopStrip = (inSidebarHeader || inTopBezel);
            if (inTopStrip) {
                if (ev.clickCount == 2) {
                    [s.bezelWindow zoom:nil];
                    return nil;
                }
                // Wait briefly for drag (>3px) vs click without stalling navbar interactions!
                NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:0.12];
                NSEvent *next = [s.bezelWindow nextEventMatchingMask:(NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
                                                           untilDate:deadline
                                                              inMode:NSEventTrackingRunLoopMode
                                                             dequeue:YES];
                if (next && next.type == NSEventTypeLeftMouseDragged) {
                    NSPoint p2 = next.locationInWindow;
                    if (hypot(p2.x - pt.x, p2.y - pt.y) >= 3.0) {
                        [s.bezelWindow performWindowDragWithEvent:ev];
                        return nil;
                    }
                }
                if (next) [NSApp postEvent:next atStart:YES];
                return ev;
            }
            return ev;
        }];
    }

    // Dismiss transient hover overlays (compact peek / Web App topbar) immediately on scroll over the page
    if (!self.scrollMonitor) {
        __weak CKBezelController *wself = self;
        self.scrollMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^NSEvent * _Nullable(NSEvent *ev) {
            CKBezelController *s = wself;
            if (!s || !s.bezelWindow || ev.window != s.bezelWindow || !s.overlayOpen) return ev;
            if (!s.edgePeekSent && !s.edgeBarSent) return ev;
            NSRect bounds = s.bezelWindow.contentView.bounds;
            NSPoint pt = ev.locationInWindow;
            CGFloat mx = pt.x;
            CGFloat my = bounds.size.height - pt.y;
            BOOL overPage = (s.edgePeekSent && mx > 264.0) || (s.edgeBarSent && my > 56.0);
            if (overPage) {
                s.edgePeekSent = NO;
                s.edgeBarSent = NO;
                s.overlayOpen = NO;
                [s updateZOrder];
                if (s.readyForEvents) {
                    bezel_emit_event_to("main", "edge", "{\"kind\":\"dismiss\"}");
                }
                return ev;
            }
            return ev;
        }];
    }

    if (self.selfWebApp) {
        NSString *name = self.selfWebApp[@"name"];
        if ([name isKindOfClass:NSString.class] && name.length) win.title = name;
    }
    [self applyContainerLayout];
}

- (void)windowDidMove:(NSNotification *)note {
    [self recordWindowFrame];
}

- (void)windowDidResignKey:(NSNotification *)note {
    [self hideLinkPreviewAnimated:NO];
    if (self.cornerOpen) [self setCornerOpenAnimated:NO];
    if (self.edgePeekSent || self.edgeBarSent) {
        self.edgePeekSent = NO;
        self.edgeBarSent = NO;
        if (self.overlayOpen) {
            self.overlayOpen = NO;
            [self updateZOrder];
        }
        if (self.readyForEvents) bezel_emit_event_to("main", "edge", "{\"kind\":\"dismiss\"}");
    }
}

- (NSDictionary *)windowLightsMetrics {
    CGFloat cy = 26.0, right = 79.0;
    NSWindow *w = self.bezelWindow;
    if (w && !self.inFullScreen && !(w.styleMask & NSWindowStyleMaskFullScreen)) {
        NSButton *closeBtn = [w standardWindowButton:NSWindowCloseButton];
        NSButton *zoomBtn = [w standardWindowButton:NSWindowZoomButton];
        CGFloat h = w.frame.size.height;
        if (closeBtn && zoomBtn && h > 0) {
            NSRect cr = [closeBtn convertRect:closeBtn.bounds toView:nil];
            NSRect zr = [zoomBtn convertRect:zoomBtn.bounds toView:nil];
            CGFloat c = h - NSMidY(cr);
            CGFloat r = NSMaxX(zr);
            if (c >= 12.0 && c <= 44.0) cy = round(c * 2.0) / 2.0;
            if (r >= 50.0 && r <= 120.0) right = round(r * 2.0) / 2.0;
        }
    }
    return @{@"cy": @(cy), @"right": @(right)};
}

- (void)windowWillEnterFullScreen:(NSNotification *)note {
    self.inFullScreen = YES;
    self.cornerOpen = NO;
    if (self.bezelWindow) {
        self.bezelWindow.toolbar = nil;
    }
    [self applyContainerLayout];
    [self emitPartialState:@{@"fullscreen": @YES}];
}

- (void)windowDidExitFullScreen:(NSNotification *)note {
    self.inFullScreen = NO;
    if (self.bezelWindow && self.unifiedToolbar) {
        self.bezelWindow.toolbar = self.unifiedToolbar;
        self.bezelWindow.toolbarStyle = NSWindowToolbarStyleUnified;
        self.bezelWindow.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    }
    [self syncTrafficLightVisibility];
    [self applyContainerLayout];
    [self emitPartialState:@{@"fullscreen": @NO, @"windowLights": [self windowLightsMetrics]}];
}

- (void)windowDidResize:(NSNotification *)note {
    if (self.bezelWindow) {
        CGSize sz = self.bezelWindow.contentView.bounds.size;
        if (self.layoutRect.origin.y <= 1.0 && (self.selfWebApp || self.compactMode)) {
            if (self.layoutRect.origin.x <= 1.0 && fabs(self.layoutRect.size.width - sz.width) < 400.0) {
                self.layoutRect = CGRectMake(0, 0, sz.width, sz.height);
            }
        }
        [self recordWindowFrame];
    }
    [self applyContainerLayout];
}

- (void)applyContainerLayout {
    if (!self.bezelWindow || !self.pageContainer) return;
    NSView *root = self.bezelWindow.contentView;
    CGFloat H = root.bounds.size.height;
    CGFloat x = MAX(0, self.layoutRect.origin.x);
    CGFloat y = MAX(0, self.layoutRect.origin.y);
    CGFloat w = MAX(0, self.layoutRect.size.width);
    CGFloat h = MAX(0, self.layoutRect.size.height);
    if (self.cornerOpen && !self.edgePeekSent && !self.inFullScreen && self.selfWebApp && y < 44.0) {
        CGFloat push = 44.0 - y;
        y = 44.0;
        h = MAX(0, h - push);
    }
    CGFloat flippedY = MAX(0, H - y - h);

    self.pageContainer.frame = NSMakeRect(x, flippedY, w, h);
    self.pageContainer.layer.cornerRadius = self.layoutRadius;
    self.pageContainer.hidden = (!self.canvasVisible || w < 10 || h < 10);

    CKBezelTab *act = [self activeTab];
    if (act && act.webView) {
        act.webView.frame = self.pageContainer.bounds;
    }
    if (self.linkPreviewPill && !self.linkPreviewPill.hidden) [self layoutLinkPreviewPillAnimated:NO];
    [self updateZOrder];
}

- (void)updateZOrder {
    WKWebView *chrome = [self resolveChromeWebView];
    if (!self.bezelWindow || !self.pageContainer || !chrome) return;
    NSView *root = self.bezelWindow.contentView;
    NSArray<NSView *> *subs = root.subviews;
    NSUInteger iPage = [subs indexOfObject:self.pageContainer];
    NSUInteger iChrome = [subs indexOfObject:chrome];
    if (iPage == NSNotFound || iChrome == NSNotFound) return;
    if (self.overlayOpen) {
        if (iChrome < iPage) {
            [root addSubview:chrome positioned:NSWindowAbove relativeTo:self.pageContainer];
            if (self.overlayModal || self.overlayFindOpen) {
                [self.bezelWindow makeFirstResponder:chrome];
            }
        }
        if (self.overlayModal) [self hideLinkPreviewAnimated:NO];
    } else {
        if (iPage < iChrome) {
            [root addSubview:self.pageContainer positioned:NSWindowAbove relativeTo:chrome];
            CKBezelTab *act = [self activeTab];
            if (self.canvasVisible && !self.pageContainer.hidden && act && act.webView && !act.webView.hidden) {
                [self.bezelWindow makeFirstResponder:act.webView];
            }
        }
    }
}

// ---- Cookie Bridge Import & Live Watcher ----

static NSString *CKRootDomain(NSString * _Nullable host) {
    NSString *h = CKShieldNormalizeHost(host ?: @"");
    NSArray<NSString *> *parts = [h componentsSeparatedByString:@"."];
    if (parts.count <= 2) return h;
    return [NSString stringWithFormat:@"%@.%@", parts[parts.count - 2], parts[parts.count - 1]];
}

static BOOL CKCookieMatchesPriorityHost(NSString *domain, NSString *rootDom) {
    NSString *d = [domain.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"."]];
    if (rootDom.length && ([d isEqualToString:rootDom] || [d hasSuffix:[@"." stringByAppendingString:rootDom]])) return YES;
    static NSArray<NSString *> *sso = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sso = @[@"google.com", @"gstatic.com", @"googleapis.com", @"youtube.com", @"youtu.be", @"x.com", @"twitter.com", @"github.com", @"apple.com", @"linkedin.com"];
    });
    for (NSString *s in sso) {
        if ([d isEqualToString:s] || [d hasSuffix:[@"." stringByAppendingString:s]]) return YES;
    }
    return NO;
}

- (void)importCookiesOverwriting:(BOOL)overwrite done:(void (^ _Nullable)(void))done {
    [self importCookiesForPriorityHost:nil overwriting:overwrite done:done];
}

- (void)importCookiesForPriorityHost:(NSString * _Nullable)priorityHost overwriting:(BOOL)overwrite done:(void (^ _Nullable)(void))done {
    NSString *jarPath = CKJarPath();
    NSString *rootDom = priorityHost.length ? CKRootDomain(priorityHost) : @"";
    __weak CKBezelController *wself = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        id raw = CKReadJSONFile(jarPath);
        NSArray *allJar = [raw isKindOfClass:NSDictionary.class] ? raw[@"cookies"] : ([raw isKindOfClass:NSArray.class] ? raw : @[]);
        NSArray *jar = allJar;
        if (rootDom.length) {
            NSMutableArray *filt = [NSMutableArray new];
            for (id item in allJar) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *dom = item[@"domain"];
                if ([dom isKindOfClass:NSString.class] && CKCookieMatchesPriorityHost(dom, rootDom)) [filt addObject:item];
            }
            jar = filt;
        }
        NSUInteger totalCount = allJar.count;
        dispatch_async(dispatch_get_main_queue(), ^{
            CKBezelController *st = wself;
            if (!st) { if (done) done(); return; }
            st.bridgeState[@"cookieCount"] = @(totalCount);
            WKHTTPCookieStore *cs = st.store.httpCookieStore;
            [cs getAllCookies:^(NSArray<NSHTTPCookie *> *have) {
        NSMutableDictionary<NSString *, NSDictionary *> *haveMap = [NSMutableDictionary new];
        for (NSHTTPCookie *c in have) {
            NSString *k = CKCookieKey(c.name, c.domain, c.path);
            NSString *ss = c.sameSitePolicy.length ? c.sameSitePolicy.lowercaseString : @"";
            haveMap[k] = @{
                @"value": c.value,
                @"expires": @(c.expiresDate ? (long long)c.expiresDate.timeIntervalSince1970 : 0),
                @"secure": @((BOOL)c.isSecure),
                @"http_only": @((BOOL)c.isHTTPOnly),
                @"same_site": ss
            };
        }
        dispatch_group_t g = dispatch_group_create();
        BOOL didBumpImportDepth = NO;
        double now = NSDate.date.timeIntervalSince1970;
        for (id item in jar) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *d = (NSDictionary *)item;
            NSString *name = d[@"name"], *value = d[@"value"], *domain = d[@"domain"], *path = d[@"path"];
            if (![name isKindOfClass:NSString.class] || ![value isKindOfClass:NSString.class] || ![domain isKindOfClass:NSString.class]) continue;
            if (![path isKindOfClass:NSString.class] || !path.length) path = @"/";
            double exp = [d[@"expires"] doubleValue];
            if (exp > 0 && exp < now) continue;
            NSString *key = CKCookieKey(name, domain, path);
            NSDictionary *existing = haveMap[key];
            if (existing && (!overwrite || CKCookieDictEqual(existing, d))) continue;

            NSMutableDictionary *p = [@{
                NSHTTPCookieName: name,
                NSHTTPCookieValue: value,
                NSHTTPCookieDomain: domain,
                NSHTTPCookiePath: path
            } mutableCopy];
            if (exp > 0) p[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:exp];
            if ([d[@"secure"] boolValue]) p[NSHTTPCookieSecure] = @"TRUE";
            if ([d[@"http_only"] boolValue]) p[@"HttpOnly"] = @"TRUE";
            NSString *ss = [d[@"same_site"] isKindOfClass:NSString.class] ? [d[@"same_site"] lowercaseString] : @"";
            if ([ss isEqualToString:@"lax"]) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteLax;
            else if ([ss isEqualToString:@"strict"]) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteStrict;
            else if ([ss isEqualToString:@"none"] || [ss isEqualToString:@"no_restriction"]) p[NSHTTPCookieSameSitePolicy] = @"None";

            NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:p];
            if (!c) continue;
            if (!didBumpImportDepth) {
                didBumpImportDepth = YES;
                st.cookieImportDepth += 1;
            }
            dispatch_group_enter(g);
            [cs setCookie:c completionHandler:^{ dispatch_group_leave(g); }];
        }
                dispatch_group_notify(g, dispatch_get_main_queue(), ^{
                    if (didBumpImportDepth && st.cookieImportDepth > 0) {
                        st.cookieImportDepth -= 1;
                    }
                    if (done) done();
                });
            }];
        });
    });
}

// Acquire the same exclusive `.lock` file protocol as src/cookies.cl::lock_jar
static BOOL CKAcquireCookieJarLock(NSString *jarPath, NSString * _Nullable *outLockPath) {
    NSString *dir = [jarPath stringByDeletingLastPathComponent];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:@{NSFilePosixPermissions: @(0700)}
                                                  error:nil];
    NSString *lockPath = [jarPath stringByAppendingString:@".lock"];
    const char *cLock = lockPath.fileSystemRepresentation;
    for (int i = 0; i < 400; i++) {
        int fd = open(cLock, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
        if (fd >= 0) {
            close(fd);
            if (outLockPath) *outLockPath = lockPath;
            return YES;
        }
        if (errno != EEXIST) {
            return NO;
        }
        struct stat sb;
        if (stat(cLock, &sb) == 0) {
            time_t now = time(NULL);
            if (now - sb.st_mtime > 10) {
                unlink(cLock);
            }
        }
        usleep(5000);
    }
    return NO;
}

static NSDictionary * _Nullable CKDictFromHTTPCookie(NSHTTPCookie *c, double now) {
    if (!c.name.length || !c.domain.length) return nil;
    long long exp = 0;
    if (c.expiresDate) {
        double t = c.expiresDate.timeIntervalSince1970;
        if (t <= now) return nil;
        exp = (long long)llround(t);
    }
    NSString *ss = @"";
    if (c.sameSitePolicy.length) {
        NSString *lower = c.sameSitePolicy.lowercaseString;
        if ([lower isEqualToString:@"lax"]) ss = @"Lax";
        else if ([lower isEqualToString:@"strict"]) ss = @"Strict";
        else if ([lower isEqualToString:@"none"]) ss = @"None";
    }
    return @{
        @"name": c.name,
        @"value": c.value ?: @"",
        @"domain": c.domain.lowercaseString,
        @"path": c.path.length ? c.path : @"/",
        @"expires": @(exp),
        @"secure": @((BOOL)c.isSecure),
        @"http_only": @((BOOL)c.isHTTPOnly),
        @"same_site": ss
    };
}

- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore *)cookieStore {
    (void)cookieStore;
    if (self.privateMode) return;
    if (self.cookieImportDepth > 0) return;
    [self scheduleCookieExportToJar];
}

- (void)scheduleCookieExportToJar {
    if (self.privateMode) return;
    [self.cookieExportTimer invalidate];
    self.cookieExportTimer = nil;
    __weak CKBezelController *wself = self;
    self.cookieExportTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:NO block:^(__unused NSTimer *timer) {
        CKBezelController *st = wself;
        if (!st) return;
        st.cookieExportTimer = nil;
        [st exportCookiesToJar];
    }];
    self.cookieExportTimer.tolerance = 0.25;
}

- (void)exportCookiesToJar {
    if (self.privateMode) return;
    if (self.cookieImportDepth > 0) {
        self.cookieExportPending = YES;
        [self scheduleCookieExportToJar];
        return;
    }
    if (self.cookieExportInFlight) {
        self.cookieExportPending = YES;
        return;
    }
    self.cookieExportInFlight = YES;
    self.cookieExportPending = NO;

    __weak CKBezelController *wself = self;
    [self.store.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *wkCookies) {
        CKBezelController *st = wself;
        if (!st || st.privateMode) {
            if (st) st.cookieExportInFlight = NO;
            return;
        }
        double now = NSDate.date.timeIntervalSince1970;
        NSMutableArray<NSDictionary *> *snapshot = [NSMutableArray arrayWithCapacity:wkCookies.count];
        for (NSHTTPCookie *c in wkCookies) {
            NSDictionary *d = CKDictFromHTTPCookie(c, now);
            if (d) [snapshot addObject:d];
        }
        NSString *jarPath = CKJarPath();
        dispatch_async(st.ioQueue, ^{
            NSString *lockPath = nil;
            BOOL didWrite = NO;
            NSTimeInterval newMtime = 0;
            NSUInteger mergedCount = 0;

            if (CKAcquireCookieJarLock(jarPath, &lockPath)) {
                @try {
                    id raw = CKReadJSONFile(jarPath);
                    NSArray *diskArr = nil;
                    if ([raw isKindOfClass:NSArray.class]) {
                        diskArr = raw;
                    } else if ([raw isKindOfClass:NSDictionary.class] && [raw[@"cookies"] isKindOfClass:NSArray.class]) {
                        diskArr = raw[@"cookies"];
                    } else if (!raw && ![NSFileManager.defaultManager fileExistsAtPath:jarPath]) {
                        diskArr = @[];
                    }
                    if (diskArr) {
                        NSMutableArray<NSDictionary *> *merged = [NSMutableArray arrayWithCapacity:diskArr.count + snapshot.count];
                        NSMutableDictionary<NSString *, NSNumber *> *indexByKey = [NSMutableDictionary dictionaryWithCapacity:diskArr.count];
                        for (id item in diskArr) {
                            if (![item isKindOfClass:NSDictionary.class]) continue;
                            NSDictionary *d = (NSDictionary *)item;
                            NSString *nm = d[@"name"], *dm = d[@"domain"], *pt = d[@"path"];
                            if (![nm isKindOfClass:NSString.class] || ![dm isKindOfClass:NSString.class]) continue;
                            NSString *k = CKCookieKey(nm, dm, [pt isKindOfClass:NSString.class] ? pt : @"/");
                            indexByKey[k] = @(merged.count);
                            [merged addObject:d];
                        }
                        BOOL changed = NO;
                        for (NSDictionary *wk in snapshot) {
                            NSString *k = CKCookieKey(wk[@"name"], wk[@"domain"], wk[@"path"]);
                            NSNumber *idxNum = indexByKey[k];
                            if (idxNum) {
                                NSUInteger idx = idxNum.unsignedIntegerValue;
                                NSDictionary *old = merged[idx];
                                long long oldExp = [old[@"expires"] longLongValue];
                                long long newExp = [wk[@"expires"] longLongValue];
                                if (CKCookieDictEqual(old, wk) && llabs(oldExp - newExp) <= 1) {
                                    continue;
                                }
                                merged[idx] = wk;
                                changed = YES;
                            } else {
                                indexByKey[k] = @(merged.count);
                                [merged addObject:wk];
                                changed = YES;
                            }
                        }
                        mergedCount = merged.count;
                        if (changed) {
                            CKWriteJSONFile(jarPath, merged);
                            NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:jarPath error:nil];
                            newMtime = [attrs.fileModificationDate timeIntervalSince1970];
                            didWrite = YES;
                        }
                    }
                } @finally {
                    if (lockPath.length) unlink(lockPath.fileSystemRepresentation);
                }
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                CKBezelController *mst = wself;
                if (!mst) return;
                if (didWrite) {
                    mst.lastJarMtime = newMtime;
                    mst.lastImportedJarMtime = newMtime;
                    mst.bridgeState[@"cookieCount"] = @(mergedCount);
                }
                mst.cookieExportInFlight = NO;
                if (mst.cookieExportPending) {
                    mst.cookieExportPending = NO;
                    [mst scheduleCookieExportToJar];
                }
            });
        });
    }];
}

- (void)pollBridgeStatusAsync:(void (^ _Nullable)(void))done {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // Check jar mtime
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:CKJarPath() error:nil];
        NSTimeInterval mtime = [attrs.fileModificationDate timeIntervalSince1970];
        BOOL jarChanged = (mtime > self.lastJarMtime + 0.1);

        NSTask *t = [NSTask new];
        t.executableURL = [NSURL fileURLWithPath:CKFindClackiumCLI()];
        t.arguments = @[@"bridge", @"status"];
        NSPipe *outPipe = [NSPipe pipe];
        t.standardOutput = outPipe;
        t.standardError = [NSPipe pipe];
        BOOL ok = [t launchAndReturnError:nil];
        NSData *outData = nil;
        if (ok) {
            outData = [outPipe.fileHandleForReading readDataToEndOfFile];
            [t waitUntilExit];
        }
        NSDictionary *st = outData.length ? [NSJSONSerialization JSONObjectWithData:outData options:0 error:nil] : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL wasConnected = [self.bridgeState[@"connected"] boolValue];
            if ([st isKindOfClass:NSDictionary.class]) {
                BOOL running = [st[@"running"] boolValue];
                BOOL extConn = [st[@"extension_connected"] boolValue];
                self.bridgeState[@"connected"] = @(running || extConn);
                self.bridgeState[@"hostInstalled"] = @([st[@"host_installed"] boolValue]);
                if ([st[@"extension_path"] isKindOfClass:NSString.class] && [st[@"extension_path"] length]) {
                    self.bridgeState[@"extensionPath"] = st[@"extension_path"];
                }
            }
            if (jarChanged && !self.cookieExportInFlight && mtime > self.lastJarMtime + 0.1) {
                self.lastJarMtime = mtime;
                [self importCookiesOverwriting:YES done:^{
                    [self emitPartialState:@{@"bridge": [self.bridgeState copy]}];
                }];
            } else if (wasConnected != [self.bridgeState[@"connected"] boolValue]) {
                [self emitPartialState:@{@"bridge": [self.bridgeState copy]}];
            }
            if (done) done();
        });
    });
}

- (void)checkJarChangeLight {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:CKJarPath() error:nil];
        NSTimeInterval mtime = [attrs.fileModificationDate timeIntervalSince1970];
        if (mtime > self.lastJarMtime + 0.1) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.cookieExportInFlight || mtime <= self.lastJarMtime + 0.1) return;
                self.lastJarMtime = mtime;
                [self importCookiesOverwriting:NO done:^{
                    self.lastImportedJarMtime = mtime;
                    [self scheduleSettingsSave];
                    [self emitPartialState:@{@"bridge": [self.bridgeState copy]}];
                }];
            });
        }
    });
}

- (void)startBridgeWatcher {
    if (self.privateMode || self.bridgeTimer) return;
    __weak CKBezelController *wself = self;
    // Lightweight stat() check only (zero subprocess spawns in steady state!)
    self.bridgeTimer = [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:YES block:^(__unused NSTimer *timer) {
        [wself checkJarChangeLight];
    }];
    self.bridgeTimer.tolerance = 0.5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [wself pollBridgeStatusAsync:nil];
    });
}

// ---- Shield & Dark Mode Compilation ----

- (void)applyShieldPolicyEnabled:(BOOL)targetEnabled disabledHosts:(NSSet<NSString *> *)targetDisabled {
    NSUInteger gen = ++self.shieldCompileGen;
    NSSet *hosts = [targetDisabled copy];
    self.pendingShieldHosts = hosts;
    void (^publish)(WKContentRuleList * _Nullable, NSError * _Nullable) = ^(WKContentRuleList *list, NSError *error) {
        if (gen != self.shieldCompileGen) return;
        BOOL ok = !targetEnabled || list != nil;
        self.pendingShieldHosts = nil;
        self.shieldLastCompileFailed = !ok;
        self.shieldLookupDone = YES;
        if (ok) {
            // Publish the complete generation together on main. Existing page
            // observers cannot be removed by changing future user scripts.
            for (CKBezelTab *tab in self.tabs) {
                NSString *host = tab.webView.URL.host;
                if (!host.length || tab.waitingForShield) continue;
                BOOL nowOn = targetEnabled && ![self host:host matchesDisabledSet:hosts];
                tab.shieldNeedsReload = tab.documentShield != nowOn;
            }
            self.shieldPolicyGen = gen;
            self.shieldEnabled = targetEnabled;
            self.shieldDisabledHosts = [hosts mutableCopy];
            self.shieldRuleList = list;
            self.cachedShieldScript = list ? CKShieldUserScriptWithDisabledHosts(hosts) : nil;
            for (WKUserContentController *ucc in self.controllerUsers.keyEnumerator.allObjects) {
                [ucc removeAllContentRuleLists];
                if (list) [ucc addContentRuleList:list];
                [self installUserScriptsOnController:ucc];
            }
            [self saveSettings];
        } else {
            NSLog(@"Clackium Shield compile error: %@", error);
            [self emitToast:self.shieldRuleList ? @"Shield change failed; previous rules retained" : @"Shield unavailable: browsing without protection" kind:@"error"];
        }
        [self logBoot:@"shield_ready"];
        for (CKBezelTab *tab in [self.tabs copy]) {
            if (tab.waitingForShield) [self loadBrowserURL:tab.waitingForShield inTab:tab];
        }
        [self emitPartialState:@{@"shield": [self shieldSnapshot], @"tabs": [self tabsSnapshot]}];
    };
    if (!targetEnabled) { publish(nil, nil); return; }
    CKShieldCompileRuleList([hosts.allObjects sortedArrayUsingSelector:@selector(compare:)], publish);
}

// Browser-originated requests are GETs. Never clean signed, authentication,
// return-target or ambiguous referral URLs, even when restored or opened directly.
static BOOL CKProtectedNavigation(NSURL *url) {
    if (url.user.length || url.password.length) return YES;
    static NSRegularExpression *sensitive;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sensitive = [NSRegularExpression regularExpressionWithPattern:
            @"(^|[./_-])(accounts?|login|log-in|sign-in|signin|auth[0-9]*|authorize|authentication|oauth[0-9]*|sso|saml|openid|callback|redirect|return|idp|session)([./_-]|$)"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSString *route = [NSString stringWithFormat:@"%@%@", url.host ?: @"", url.path ?: @""];
    if ([sensitive firstMatchInString:route options:0 range:NSMakeRange(0, route.length)]) return YES;
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
        NSString *name = item.name.lowercaseString;
        if ([name containsString:@"signature"] || [name containsString:@"token"] || [name containsString:@"redirect"] ||
            [name containsString:@"return"] || [name hasPrefix:@"oauth"] || [name hasPrefix:@"saml"] ||
            [name hasSuffix:@"_sig"] || [name hasSuffix:@"-sig"] ||
            [@[@"sig", @"sign", @"signed", @"hmac", @"hash", @"expires", @"policy", @"key-pair-id", @"auth", @"code", @"state",
               @"nonce", @"client_id", @"continue", @"next", @"callback"] containsObject:name]) return YES;
    }
    return NO;
}

- (NSURL *)cleanBrowserURL:(NSURL *)url {
    if (!self.shieldRuleList || [self isShieldPausedForHost:url.host] || !url.query.length || CKProtectedNavigation(url)) return url;
    return CKShieldStripURL(url);
}

- (void)loadBrowserURL:(NSURL *)url inTab:(CKBezelTab *)tab {
    if (tab.isStartPage && tab == [self activeTab]) {
        self.canvasVisible = YES;
        [self applyContainerLayout];
    }
    tab.isStartPage = NO;
    if (url.host.length && self.shieldEnabled && !self.shieldLookupDone) {
        tab.waitingForShield = url;
        return;
    }
    tab.waitingForShield = nil;
    [tab.webView loadRequest:[NSURLRequest requestWithURL:[self cleanBrowserURL:url]]];
}

- (void)toggleException:(NSString *)host inSet:(NSMutableSet<NSString *> *)hosts {
    BOOL matched = NO;
    for (NSString *pattern in hosts.allObjects) {
        if ([self host:host matchesDisabledSet:[NSSet setWithObject:pattern]]) {
            [hosts removeObject:pattern];
            matched = YES;
        }
    }
    if (!matched) [hosts addObject:host];
}

- (CKBezelTab * _Nullable)tabForWebView:(WKWebView * _Nullable)wv {
    if (!wv) return nil;
    for (CKBezelTab *t in self.tabs) {
        if (t.webView == wv) return t;
    }
    return nil;
}

- (void)applyDarkBackdropToWebView:(WKWebView *)wv dark:(BOOL)dark ready:(BOOL)ready {
    if (!wv) return;
    NSColor *darkBg = [NSColor colorWithSRGBRed:0.071 green:0.075 blue:0.090 alpha:1.0];
    if (@available(macOS 12.0, *)) {
        wv.underPageBackgroundColor = dark ? darkBg : NSColor.whiteColor;
    }
    // Keep drawsBackground=NO while navigating/loading so WebKit NEVER paints a white flash on link clicks or process swaps;
    // restore drawsBackground=YES only after the dark/ready frame has painted so scrolling uses the opaque fast path.
    @try {
        [wv setValue:@(ready) forKey:@"drawsBackground"];
    } @catch (NSException *ex) {}
    if (self.pageContainer) {
        self.pageContainer.layer.backgroundColor = NSColor.clearColor.CGColor;
    }
}

- (void)beginNavigationVeilForWebView:(WKWebView *)wv hideContent:(BOOL)hide scheduleSafety:(BOOL)scheduleSafety {
    if (!wv) return;
    CKBezelTab *tab = [self tabForWebView:wv];
    NSString *host = wv.URL.host ?: [NSURL URLWithString:tab.url ?: @""].host;
    BOOL dark = [self isDarkActiveForHost:host];
    hide = hide && dark && ![self.nativeDarkHosts containsObject:CKShieldNormalizeHost(host ?: @"") ?: @""];
    NSUInteger gen = 0;
    if (tab) {
        tab.navGen++;
        gen = tab.navGen;
        tab.pageReady = NO;
        tab.darkVeiled = hide;
    }
    [self applyDarkBackdropToWebView:wv dark:dark ready:NO];
    wv.alphaValue = (hide || tab.pendingDarkToggle) ? 0.0 : 1.0;
    // Normal reveal comes from the main-frame theme report or didFinishNavigation.
    // Always arm a bounded safety reveal whenever content is hidden so stalled provisional navigations never stay alpha 0.
    if (hide) {
        int64_t safetyMs = scheduleSafety ? 1500 : 2500;
        __weak CKBezelController *wself = self;
        __weak WKWebView *wwv = wv;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(safetyMs * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            CKBezelController *st = wself;
            WKWebView *cur = wwv;
            if (!st || !cur) return;
            [st revealWebView:cur expectedGen:gen force:NO];
        });
    }
}

- (void)revealWebView:(WKWebView *)wv expectedGen:(NSUInteger)gen force:(BOOL)force {
    if (!wv) return;
    CKBezelTab *tab = [self tabForWebView:wv];
    if (tab && !force && tab.navGen != gen) return;
    if (tab) {
        tab.pageReady = YES;
        tab.darkVeiled = NO;
    }
    [self applyDarkBackdropToWebView:wv dark:[self isDarkActiveForHost:wv.URL.host] ready:YES];
    if (!tab.pendingDarkToggle && wv.alphaValue < 0.99) {
        wv.alphaValue = 1.0;
    }
}

- (void)installUserScriptsOnController:(WKUserContentController *)ucc {
    if (!ucc) return;
    static WKUserScript *ctxScript = nil;
    static WKUserScript *hoverScript = nil;
    static dispatch_once_t ctxOnce;
    dispatch_once(&ctxOnce, ^{
        NSString *ctxJS = @"(function(){if(window.__ckCtx)return;window.__ckCtx=1;"
            @"var dirty=false;var edit=function(e){if(dirty||!e.isTrusted)return;dirty=true;"
            @"try{window.webkit.messageHandlers.clackiumCtx.postMessage({edited:true});}catch(_){}};"
            @"['beforeinput','input','change','paste','cut','drop'].forEach(function(k){window.addEventListener(k,edit,true)});"
            @"window.addEventListener('pageshow',function(e){if(e.persisted&&dirty){dirty=false;edit(e)}},true);"
            @"var pick=function(e){var path=(e&&e.composedPath)?e.composedPath():[];var els=path.slice();"
            @"if(e&&typeof e.clientX==='number'&&document.elementsFromPoint){try{var pt=document.elementsFromPoint(e.clientX,e.clientY)||[];for(var j=0;j<pt.length;j++){if(els.indexOf(pt[j])<0)els.push(pt[j]);}}catch(_){}}"
            @"var link='',img='',media='';"
            @"for(var i=0;i<els.length;i++){var n=els[i];if(!n||n.nodeType!==1)continue;var t=n.tagName;"
            @"if(!link&&(t==='A'||t==='AREA')&&n.hasAttribute('href')&&n.href)link=n.href;"
            @"if(!img&&t==='IMG'){var s=n.currentSrc||n.src||n.getAttribute('src')||'';if(s)img=s;}"
            @"if(!img&&t==='SOURCE'&&n.parentElement&&n.parentElement.tagName==='PICTURE'){var pi=n.parentElement.querySelector('img');if(pi)img=pi.currentSrc||pi.src||'';}"
            @"if(!media&&(t==='VIDEO'||t==='AUDIO')){var ms=n.currentSrc||n.src||'';if(ms)media=ms;}}"
            @"if(!link&&e&&e.target&&e.target.closest){var ca=e.target.closest('a[href]');if(ca&&ca.href)link=ca.href;}"
            @"try{window.webkit.messageHandlers.clackiumCtx.postMessage({link:link,img:img,media:media,referer:location.href||''});}catch(_){}};"
            @"document.addEventListener('mousedown',function(e){if(e&&e.button===2)pick(e);},true);"
            @"document.addEventListener('contextmenu',pick,true);})();";
        ctxScript = [[WKUserScript alloc] initWithSource:ctxJS injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:CKContextMenuContentWorld()];
        NSString *hoverJS = @"(function(){if(window.__ckHover)return;window.__ckHover=1;var last='';"
            @"var send=function(u){u=u||'';if(u===last)return;last=u;try{window.webkit.messageHandlers.clackiumLinkHover.postMessage({href:u});}catch(_){}};"
            @"var linkOf=function(e){var path=e&&e.composedPath?e.composedPath():null;if(path){for(var i=0;i<path.length;i++){var n=path[i];if(n&&n.nodeType===1&&(n.tagName==='A'||n.tagName==='AREA')&&n.hasAttribute('href'))return n;}}var t=e&&e.target;return(t&&t.closest)?t.closest('a[href],area[href]'):null;};"
            @"var urlOf=function(a){if(!a)return'';var raw=(a.getAttribute('href')||'').trim();if(!raw||/^javascript:/i.test(raw))return'';var h=a.href||'';if(!h||/^javascript:/i.test(h))return'';return h;};"
            @"document.addEventListener('mouseover',function(e){send(urlOf(linkOf(e)));},true);"
            @"document.addEventListener('mouseout',function(e){var r=e.relatedTarget;if(!r){send('');return;}var a=r.closest?r.closest('a[href],area[href]'):null;send(urlOf(a));},true);"
            @"document.addEventListener('focusin',function(e){var a=linkOf(e);if(a)send(urlOf(a));},true);"
            @"document.addEventListener('focusout',function(){send('');},true);"
            @"document.addEventListener('mousedown',function(){if(last)send('');},true);"
            @"window.addEventListener('blur',function(){send('');});"
            @"window.addEventListener('pagehide',function(){send('');});"
            @"})();";
        hoverScript = [[WKUserScript alloc] initWithSource:hoverJS injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:CKLinkHoverContentWorld()];
    });
    [ucc removeAllUserScripts];
    [ucc addUserScript:ctxScript];
    [ucc addUserScript:hoverScript];
    if (self.cachedShieldScript) [ucc addUserScript:self.cachedShieldScript];
    [ucc addUserScript:CKDarkModeUserScriptWithConfig([self effectiveDarkModeGlobal], self.darkDisabledHosts, self.nativeDarkHosts)];
    [ucc addUserScript:CKWebAppDetectorUserScript()];
    [ucc addUserScript:CKPasskeyUserScript()];
    [ucc addUserScript:CKAutofillUserScript()];
}

- (void)syncDarkModeOnWebView:(WKWebView *)wv tab:(CKBezelTab * _Nullable)tab forceRefresh:(BOOL)force allowRetry:(BOOL)allowRetry completion:(void (^ _Nullable)(BOOL ok))completion {
    if (!wv) { if (completion) completion(NO); return; }
    NSURL *u = wv.URL ?: [NSURL URLWithString:tab.url ?: @""];
    BOOL active = [self isDarkActiveForHost:u.host];
    NSUInteger gen = tab ? tab.navGen : 0;
    __weak CKBezelController *wself = self;
    __weak WKWebView *wwv = wv;
    __weak CKBezelTab *wtab = tab;
    [wv evaluateJavaScript:CKDarkModeSyncJS(active, force) completionHandler:^(id result, NSError *error) {
        CKBezelController *st = wself;
        WKWebView *curWV = wwv;
        CKBezelTab *curTab = wtab;
        if (!st || !curWV) { if (completion) completion(NO); return; }
        BOOL ok = (!error && [result isKindOfClass:NSDictionary.class] && [result[@"ok"] boolValue]);
        if (ok) {
            NSString *tok = [result[@"token"] isKindOfClass:NSString.class] ? result[@"token"] : nil;
            id stateVal = result[@"state"];
            if (curTab && curTab.webView == curWV && curTab.navGen == gen && tok.length) {
                if (!curTab.documentToken || curTab.committedGen != gen) {
                    curTab.committedGen = gen;
                    curTab.documentToken = tok;
                }
                [st acceptDarkReport:stateVal tab:curTab];
            } else if (!curTab && [stateVal isKindOfClass:NSString.class] && ![stateVal isEqual:@"pending"]) {
                [st revealWebView:curWV expectedGen:0 force:YES];
            }
            if (completion) completion(YES);
            return;
        }
        NSString *scheme = curWV.URL.scheme.lowercaseString ?: @"";
        BOOL isWeb = ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]);
        if (allowRetry && isWeb && (!curTab || curTab.navGen == gen)) {
            WKUserContentController *ucc = curWV.configuration.userContentController;
            if (ucc) [st installUserScriptsOnController:ucc];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                CKBezelController *st2 = wself;
                WKWebView *wv2 = wwv;
                CKBezelTab *t2 = wtab;
                if (!st2 || !wv2 || (t2 && (t2.webView != wv2 || t2.navGen != gen))) { if (completion) completion(NO); return; }
                [st2 syncDarkModeOnWebView:wv2 tab:t2 forceRefresh:force allowRetry:NO completion:completion];
            });
            return;
        }
        if (completion) completion(NO);
    }];
}

- (void)broadcastDarkModeSettingsChanged {
    NSString *pid = [NSString stringWithFormat:@"%d", NSProcessInfo.processInfo.processIdentifier];
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"dev.clackium.browser.darkModeSettingsChanged" object:pid userInfo:nil deliverImmediately:YES];
}

- (void)externalDarkModeSettingsChanged:(NSNotification *)note {
    if (self.privateMode || self.darkSettingsWriteInFlight > 0) return;
    NSString *sender = [note.object isKindOfClass:NSString.class] ? (NSString *)note.object : @"";
    NSString *myPid = [NSString stringWithFormat:@"%d", NSProcessInfo.processInfo.processIdentifier];
    if ([sender isEqualToString:myPid]) return;
    id s = CKReadJSONFile([CKDataDir() stringByAppendingPathComponent:@"settings.json"]);
    if (![s isKindOfClass:NSDictionary.class]) return;
    BOOL changed = NO;
    NSMutableDictionary *updatedLast = [self.lastSettings mutableCopy] ?: [NSMutableDictionary new];
    if ([s[@"darkMode"] isKindOfClass:NSString.class]) {
        NSString *dm = s[@"darkMode"];
        if (([dm isEqualToString:@"auto"] || [dm isEqualToString:@"on"] || [dm isEqualToString:@"off"])) {
            updatedLast[@"darkMode"] = dm;
            if (![dm isEqualToString:self.darkModeSetting]) {
                self.darkModeSetting = dm;
                changed = YES;
            }
        }
    }
    if ([s[@"darkDisabledHosts"] isKindOfClass:NSArray.class]) {
        NSArray *canon = CKCanonicalHosts(s[@"darkDisabledHosts"]);
        NSSet *diskSet = [NSSet setWithArray:canon];
        updatedLast[@"darkDisabledHosts"] = [diskSet.allObjects sortedArrayUsingSelector:@selector(compare:)];
        if (![diskSet isEqualToSet:self.darkDisabledHosts]) {
            [self.darkDisabledHosts setSet:diskSet];
            changed = YES;
        }
    }
    if (changed) {
        self.lastSettings = [updatedLast copy];
        [self refreshDarkModeAcrossTabsForce:YES];
    }
}

- (void)refreshDarkModeAcrossTabsForce:(BOOL)forceRefresh {
    NSHashTable<WKUserContentController *> *seen = [NSHashTable weakObjectsHashTable];
    for (CKBezelTab *t in self.tabs) {
        WKUserContentController *ucc = t.webView.configuration.userContentController;
        if (ucc && ![seen containsObject:ucc]) {
            [seen addObject:ucc];
            [self installUserScriptsOnController:ucc];
        }
        NSURL *u = t.webView.URL ?: [NSURL URLWithString:t.url ?: @""];
        BOOL active = [self isDarkActiveForHost:u.host];
        if (t.webView) {
            [self applyDarkBackdropToWebView:t.webView dark:active ready:t.pageReady];
            if ([t.tabId isEqualToString:self.activeTabId] && !t.webView.hidden) {
                t.darkModeDirty = YES;
                __weak CKBezelTab *wt = t;
                [self syncDarkModeOnWebView:t.webView tab:t forceRefresh:forceRefresh allowRetry:YES completion:^(BOOL ok) {
                    if (ok && wt) wt.darkModeDirty = NO;
                }];
            } else {
                t.darkModeDirty = YES;
            }
        } else {
            t.darkModeDirty = YES;
        }
    }
    // Also synchronize open popup windows (OAuth, sized popups, WebApp child windows).
    for (NSWindow *popWin in [self.popupWindows copy]) {
        for (NSView *sub in popWin.contentView.subviews) {
            if (![sub isKindOfClass:WKWebView.class]) continue;
            WKWebView *popWV = (WKWebView *)sub;
            WKUserContentController *ucc = popWV.configuration.userContentController;
            if (ucc && ![seen containsObject:ucc]) {
                [seen addObject:ucc];
                [self installUserScriptsOnController:ucc];
            }
            BOOL active = [self isDarkActiveForHost:popWV.URL.host];
            [self applyDarkBackdropToWebView:popWV dark:active ready:YES];
            [self syncDarkModeOnWebView:popWV tab:nil forceRefresh:forceRefresh allowRetry:YES completion:nil];
        }
    }
    [self emitPartialState:@{
        @"appearance": self.systemIsDark ? @"dark" : @"light",
        @"darkMode": [self darkModeSnapshot],
        @"tabs": [self tabsSnapshot]
    }];
}

- (void)refreshDarkModeAcrossTabs {
    [self refreshDarkModeAcrossTabsForce:NO];
}

// ---- Tabs Management ----

- (CKBezelTab * _Nullable)tabWithId:(NSString * _Nullable)tid {
    if (!tid.length) return nil;
    for (CKBezelTab *t in self.tabs) {
        if ([t.tabId isEqualToString:tid]) return t;
    }
    return nil;
}

- (CKBezelTab * _Nullable)activeTab {
    return [self tabWithId:self.activeTabId] ?: self.tabs.firstObject;
}

- (void)configureUserContentController:(WKUserContentController *)ucc forHost:(NSString * _Nullable)host {
    (void)host;
    if (!ucc) return;
    // WebKit can share a controller between a window.open view and its opener.
    NSUInteger users = [self.controllerUsers objectForKey:ucc].unsignedIntegerValue;
    [self.controllerUsers setObject:@(users + 1) forKey:ucc];
    if (!users) {
        [ucc addScriptMessageHandler:self name:@"clackiumShield"];
        [ucc addScriptMessageHandler:self name:@"clackiumWebApp"];
        [ucc addScriptMessageHandler:self name:@"clackiumPasskey"];
        [ucc addScriptMessageHandler:self contentWorld:CKAutofillContentWorld() name:@"clackiumAutofill"];
        [ucc addScriptMessageHandler:self name:@"clackiumDarkMode"];
        [ucc addScriptMessageHandler:self contentWorld:CKContextMenuContentWorld() name:@"clackiumCtx"];
        [ucc addScriptMessageHandler:self contentWorld:CKLinkHoverContentWorld() name:@"clackiumLinkHover"];
        if (self.shieldEnabled && self.shieldRuleList) {
            [ucc addContentRuleList:self.shieldRuleList];
        }
    }
    [self installUserScriptsOnController:ucc];
}

- (WKWebViewConfiguration *)makeTabConfigForHost:(NSString * _Nullable)host background:(BOOL)isBackground {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.processPool = self.sharedProcessPool;
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    cfg.websiteDataStore = self.store;
    cfg.allowsAirPlayForMediaPlayback = YES;
    cfg.mediaTypesRequiringUserActionForPlayback = (isBackground || self.lowPowerMode) ? WKAudiovisualMediaTypeAll : WKAudiovisualMediaTypeNone;
    cfg.preferences.elementFullscreenEnabled = YES;
    if (@available(macOS 14.0, *)) {
        cfg.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyThrottle;
    }
    [cfg.preferences setValue:@YES forKey:@"developerExtrasEnabled"];

    WKUserContentController *ucc = [WKUserContentController new];
    [self configureUserContentController:ucc forHost:host];
    cfg.userContentController = ucc;
    return cfg;
}

- (WKWebViewConfiguration *)makeTabConfigForHost:(NSString * _Nullable)host {
    return [self makeTabConfigForHost:host background:NO];
}

- (CKBezelTab *)createTabWithConfiguration:(WKWebViewConfiguration * _Nullable)existingCfg
                                initialURL:(NSString *)rawUrl
                                    select:(BOOL)select
                           loadImmediately:(BOOL)loadImmediately {
    NSString *urlStr = rawUrl.length ? (loadImmediately ? CKResolveInputURL(rawUrl) : rawUrl) : @"about:blank";
    NSURL *u = [NSURL URLWithString:urlStr];
    WKWebViewConfiguration *cfg = existingCfg ?: [self makeTabConfigForHost:u.host background:(!select && self.activeTabId.length > 0)];
    if (existingCfg) {
        if (!cfg.userContentController) {
            cfg.userContentController = [WKUserContentController new];
        }
        [self configureUserContentController:cfg.userContentController forHost:u.host];
        cfg.allowsAirPlayForMediaPlayback = YES;
        cfg.preferences.elementFullscreenEnabled = YES;
        [cfg.preferences setValue:@YES forKey:@"developerExtrasEnabled"];
    }
    CKWebView *wv = [[CKWebView alloc] initWithFrame:self.pageContainer ? self.pageContainer.bounds : NSMakeRect(0, 0, 1000, 800) configuration:cfg];
    wv.navigationDelegate = self;
    wv.UIDelegate = self;
    wv.allowsBackForwardNavigationGestures = YES;
    wv.autoresizingMask = select ? (NSViewWidthSizable | NSViewHeightSizable) : NSViewNotSizable;
    wv.customUserAgent = CKSafariUserAgent();
    if (@available(macOS 13.3, *)) wv.inspectable = YES;
    __weak CKBezelController *wCtx = self;
    wv.onCtxOpenNewTab = ^(NSString *linkUrl) {
        CKBezelController *st = wCtx;
        if (!st) return;
        if (st.selfWebApp) {
            [st openURLInMainClackium:linkUrl];
        } else {
            [st createTabWithURL:linkUrl select:YES];
            [st emitPartialState:@{@"tabs": [st tabsSnapshot], @"activeTabId": st.activeTabId ?: @""}];
        }
    };
    wv.onCtxOpenPrivate = ^(NSString *linkUrl) {
        NSString *exe = NSProcessInfo.processInfo.arguments.firstObject;
        if (exe.length) {
            NSTask *t = [NSTask new];
            t.executableURL = [NSURL fileURLWithPath:exe];
            t.arguments = @[@"--private", linkUrl];
            [t launchAndReturnError:nil];
        }
    };
    wv.onCtxDownload = ^(CKWebView *clickedWV, NSString *dlUrl, NSString *refUrl, BOOL saveAs) {
        CKBezelController *st = wCtx;
        if (!st) return;
        [st startDownloadOnWebView:clickedWV urlString:dlUrl referer:refUrl saveAs:saveAs];
    };
    CKBezelTab *tab = [CKBezelTab new];
    tab.tabId = [NSString stringWithFormat:@"t%ld", (long)self.nextTabSeq++];
    tab.webView = wv;
    tab.url = urlStr;
    BOOL empty = [urlStr isEqualToString:@"about:blank"];
    tab.isStartPage = loadImmediately && !existingCfg && empty;
    tab.title = self.selfWebApp ? (self.selfWebApp[@"name"] ?: @"Web App") : (tab.isStartPage ? @"New Tab" : (u.host ?: urlStr));
    tab.faviconHost = CKFaviconNormalizeHost(u.host);
    tab.favicon = (u.host.length ? CKFaviconCachedForHost(u.host) : nil) ?: @"";
    tab.loading = !empty;
    tab.progress = tab.loading ? 0.12 : 1.0;
    tab.pageReady = !tab.loading;

    [wv addObserver:self forKeyPath:@"title" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    [wv addObserver:self forKeyPath:@"URL" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    [wv addObserver:self forKeyPath:@"estimatedProgress" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    [wv addObserver:self forKeyPath:@"loading" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    tab.kvoAttached = YES;
    tab.lastActiveTime = CFAbsoluteTimeGetCurrent();
    tab.lifecycleState = select ? CKTabStateForeground : CKTabStateBackgroundWarm;
    if (!select && self.activeTabId.length > 0) {
        if (@available(macOS 12.0, *)) {
            tab.mediaSuspendedByBrowser = YES;
            [wv setAllMediaPlaybackSuspended:YES completionHandler:nil];
        }
    }
    [self.tabs addObject:tab];
    if (tab.loading) [self beginNavigationVeilForWebView:wv hideContent:YES scheduleSafety:NO];
    if (self.pageContainer) {
        wv.frame = self.pageContainer.bounds;
        wv.hidden = YES;
        [self.pageContainer addSubview:wv];
    }

    if (loadImmediately && u && !empty) {
        [self loadBrowserURL:u inTab:tab];
    }
    if (select || !self.activeTabId) {
        [self selectTab:tab.tabId];
    }
    return tab;
}

- (CKBezelTab *)createTabWithURL:(NSString *)rawUrl select:(BOOL)select {
    return [self createTabWithConfiguration:nil initialURL:rawUrl select:select loadImmediately:YES];
}

- (void)startPerformanceGuards {
    if (!self.memoryPressureSource) {
        __weak CKBezelController *wself = self;
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
            DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
        if (src) {
            dispatch_source_set_event_handler(src, ^{
                unsigned long flags = dispatch_source_get_data(src);
                [wself handleMemoryPressure:(flags & DISPATCH_MEMORYPRESSURE_CRITICAL) != 0];
            });
            dispatch_resume(src);
            self.memoryPressureSource = src;
        }
    }
    if (!self.lifecycleTimer) {
        __weak CKBezelController *wself = self;
        self.lifecycleTimer = [NSTimer scheduledTimerWithTimeInterval:30.0 repeats:YES block:^(__unused NSTimer *t) {
            [wself sweepTabLifecycle];
        }];
        self.lifecycleTimer.tolerance = 5.0;
    }
}

- (void)detachScriptHandlersForWebView:(WKWebView *)wv {
    WKUserContentController *ucc = wv.configuration.userContentController;
    NSUInteger users = [self.controllerUsers objectForKey:ucc].unsignedIntegerValue;
    if (users > 1) {
        [self.controllerUsers setObject:@(users - 1) forKey:ucc];
        return;
    }
    [self.controllerUsers removeObjectForKey:ucc];
    [ucc removeScriptMessageHandlerForName:@"clackiumShield"];
    [ucc removeScriptMessageHandlerForName:@"clackiumWebApp"];
    [ucc removeScriptMessageHandlerForName:@"clackiumPasskey"];
    [ucc removeScriptMessageHandlerForName:@"clackiumAutofill" contentWorld:CKAutofillContentWorld()];
    [ucc removeScriptMessageHandlerForName:@"clackiumDarkMode"];
    [ucc removeScriptMessageHandlerForName:@"clackiumCtx" contentWorld:CKContextMenuContentWorld()];
    [ucc removeScriptMessageHandlerForName:@"clackiumLinkHover" contentWorld:CKLinkHoverContentWorld()];
}

- (void)teardownWebViewForTab:(CKBezelTab *)tab {
    WKWebView *wv = tab.webView;
    if (!wv) return;
    if ([wv isKindOfClass:CKWebView.class]) [(CKWebView *)wv stopSmoothScroll];
    [self detachScriptHandlersForWebView:wv];
    tab.pendingDarkToggle = nil;
    if (tab.kvoAttached) {
        tab.kvoAttached = NO;
        @try { [wv removeObserver:self forKeyPath:@"title"]; } @catch (__unused NSException *e) {}
        @try { [wv removeObserver:self forKeyPath:@"URL"]; } @catch (__unused NSException *e) {}
        @try { [wv removeObserver:self forKeyPath:@"estimatedProgress"]; } @catch (__unused NSException *e) {}
        @try { [wv removeObserver:self forKeyPath:@"loading"]; } @catch (__unused NSException *e) {}
    }
    wv.navigationDelegate = nil;
    wv.UIDelegate = nil;
    [wv stopLoading];
    [wv removeFromSuperview];
    tab.webView = nil;
    tab.hasMediaCapture = NO;
    tab.mediaSuspendedByBrowser = NO;
    tab.lifecycleGen++;
}

- (BOOL)isTabEligibleForColdOrDiscard:(CKBezelTab *)tab {
    if (!tab || tab.edited || tab.loading || [tab.tabId isEqualToString:self.activeTabId]) return NO;
    if (self.selfWebApp) return NO;
    if (@available(macOS 12.0, *)) {
        if (tab.webView && (tab.webView.cameraCaptureState != WKMediaCaptureStateNone ||
                            tab.webView.microphoneCaptureState != WKMediaCaptureStateNone)) {
            return NO;
        }
    } else if (tab.hasMediaCapture) {
        return NO;
    }
    if (!tab.url.length || [tab.url isEqualToString:@"about:blank"]) return NO;
    return YES;
}

- (void)transitionTabToColdIfIdle:(CKBezelTab *)tab {
    if (![self isTabEligibleForColdOrDiscard:tab] || !tab.webView || tab.lifecycleState >= CKTabStateBackgroundCold) return;
    WKWebView *wv = tab.webView;
    NSUInteger gen = tab.lifecycleGen;
    __weak CKBezelController *wself = self;
    __weak CKBezelTab *wtab = tab;
    void (^doCold)(void) = ^{
        CKBezelController *st = wself;
        CKBezelTab *t = wtab;
        if (!st || !t || t.webView != wv || t.lifecycleGen != gen || ![st isTabEligibleForColdOrDiscard:t]) return;
        if ([t.webView isKindOfClass:CKWebView.class]) [(CKWebView *)t.webView stopSmoothScroll];
        t.webView.autoresizingMask = NSViewNotSizable;
        t.webView.hidden = YES;
        [t.webView removeFromSuperview];
        if (@available(macOS 12.0, *)) {
            t.mediaSuspendedByBrowser = YES;
            [t.webView setAllMediaPlaybackSuspended:YES completionHandler:nil];
        }
        t.lifecycleState = CKTabStateBackgroundCold;
    };
    if (@available(macOS 12.0, *)) {
        [wv requestMediaPlaybackStateWithCompletionHandler:^(WKMediaPlaybackState state) {
            if (state == WKMediaPlaybackStatePlaying) return;
            doCold();
        }];
    } else {
        doCold();
    }
}

- (void)discardTabIfEligible:(CKBezelTab *)tab {
    if (![self isTabEligibleForColdOrDiscard:tab] || !tab.webView || tab.lifecycleState == CKTabStateDiscarded) return;
    WKWebView *wv = tab.webView;
    NSUInteger gen = tab.lifecycleGen;
    __weak CKBezelController *wself = self;
    __weak CKBezelTab *wtab = tab;
    void (^doDiscard)(void) = ^{
        CKBezelController *st = wself;
        CKBezelTab *t = wtab;
        if (!st || !t || t.webView != wv || t.lifecycleGen != gen || ![st isTabEligibleForColdOrDiscard:t]) return;
        if (@available(macOS 12.0, *)) {
            id stateObj = t.webView.interactionState;
            if ([stateObj isKindOfClass:NSData.class]) t.savedInteractionState = (NSData *)stateObj;
        }
        [st teardownWebViewForTab:t];
        t.loading = NO;
        t.progress = 1.0;
        t.lifecycleState = CKTabStateDiscarded;
    };
    if (@available(macOS 12.0, *)) {
        [wv requestMediaPlaybackStateWithCompletionHandler:^(WKMediaPlaybackState state) {
            if (state == WKMediaPlaybackStatePlaying) return;
            doDiscard();
        }];
    } else {
        doDiscard();
    }
}

- (void)sweepTabLifecycle {
    if (self.selfWebApp || self.tabs.count <= 1) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double warmToColdSec = self.lowPowerMode ? 45.0 : 120.0;
    double coldToDiscardSec = self.lowPowerMode ? 300.0 : 900.0;
    NSMutableArray<CKBezelTab *> *liveBg = [NSMutableArray array];
    for (CKBezelTab *t in [self.tabs copy]) {
        if (![self isTabEligibleForColdOrDiscard:t] || !t.webView) continue;
        double idle = now - t.lastActiveTime;
        if (t.lifecycleState == CKTabStateBackgroundCold && idle >= coldToDiscardSec) {
            [self discardTabIfEligible:t];
        } else if (t.lifecycleState == CKTabStateBackgroundWarm && idle >= warmToColdSec) {
            [self transitionTabToColdIfIdle:t];
        } else if (t.webView) {
            [liveBg addObject:t];
        }
    }
    if (liveBg.count > 10) {
        [liveBg sortUsingComparator:^NSComparisonResult(CKBezelTab *a, CKBezelTab *b) {
            if (a.lastActiveTime < b.lastActiveTime) return NSOrderedAscending;
            if (a.lastActiveTime > b.lastActiveTime) return NSOrderedDescending;
            return NSOrderedSame;
        }];
        NSUInteger toTrim = liveBg.count - 8;
        for (NSUInteger i = 0; i < toTrim; i++) {
            [self discardTabIfEligible:liveBg[i]];
        }
    }
}

- (void)handleMemoryPressure:(BOOL)critical {
    CKMetalPurgeCaches();
    if (self.selfWebApp || self.tabs.count <= 1) return;
    NSMutableArray<CKBezelTab *> *cands = [NSMutableArray array];
    for (CKBezelTab *t in [self.tabs copy]) {
        if ([self isTabEligibleForColdOrDiscard:t] && t.webView) [cands addObject:t];
    }
    [cands sortUsingComparator:^NSComparisonResult(CKBezelTab *a, CKBezelTab *b) {
        if (a.lastActiveTime < b.lastActiveTime) return NSOrderedAscending;
        if (a.lastActiveTime > b.lastActiveTime) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    if (critical) {
        for (CKBezelTab *t in cands) [self discardTabIfEligible:t];
    } else {
        NSUInteger discarded = 0;
        for (CKBezelTab *t in cands) {
            if (t.lifecycleState == CKTabStateBackgroundCold && discarded < 2) {
                [self discardTabIfEligible:t];
                discarded++;
            } else {
                [self transitionTabToColdIfIdle:t];
            }
        }
    }
}

- (void)windowOcclusionChanged:(NSNotification *)n {
    (void)n;
    if (!self.bezelWindow) return;
    BOOL occ = ((self.bezelWindow.occlusionState & NSWindowOcclusionStateVisible) == 0);
    if (occ == self.windowOccluded) return;
    self.windowOccluded = occ;
    if (occ) {
        CKBezelTab *act = [self activeTab];
        if (act && [act.webView isKindOfClass:CKWebView.class]) [(CKWebView *)act.webView stopSmoothScroll];
        [self hideLinkPreviewAnimated:NO];
    }
    [self emitPartialState:@{@"occluded": @(occ)}];
}

- (void)windowDidMiniaturize:(NSNotification *)n {
    (void)n;
    self.windowOccluded = YES;
    CKBezelTab *act = [self activeTab];
    if (act && [act.webView isKindOfClass:CKWebView.class]) [(CKWebView *)act.webView stopSmoothScroll];
    [self hideLinkPreviewAnimated:NO];
    [self emitPartialState:@{@"occluded": @YES}];
}

- (void)windowDidDeminiaturize:(NSNotification *)n {
    (void)n;
    self.windowOccluded = NO;
    [self emitPartialState:@{@"occluded": @NO}];
}

- (void)powerStateChanged:(NSNotification *)n {
    (void)n;
    BOOL lp = NSProcessInfo.processInfo.isLowPowerModeEnabled;
    if (lp == self.lowPowerMode) return;
    self.lowPowerMode = lp;
    [self emitPartialState:@{@"lowPower": @(lp)}];
    if (lp) [self sweepTabLifecycle];
}

- (void)accessibilityDisplayChanged:(NSNotification *)n {
    (void)n;
    BOOL rt = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
    if (rt == self.reduceTransparency) return;
    self.reduceTransparency = rt;
    [self emitPartialState:@{@"reduceTransparency": @(rt)}];
}

- (void)ensureWebViewForTab:(CKBezelTab *)tab {
    if (tab.webView) return;
    NSURL *u = [NSURL URLWithString:tab.url ?: @"about:blank"];
    WKWebViewConfiguration *cfg = [self makeTabConfigForHost:u.host background:NO];
    CKWebView *wv = [[CKWebView alloc] initWithFrame:self.pageContainer ? self.pageContainer.bounds : NSMakeRect(0, 0, 1000, 800) configuration:cfg];
    wv.navigationDelegate = self;
    wv.UIDelegate = self;
    wv.allowsBackForwardNavigationGestures = YES;
    wv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    wv.customUserAgent = CKSafariUserAgent();
    if (@available(macOS 13.3, *)) wv.inspectable = YES;
    __weak CKBezelController *wCtx = self;
    wv.onCtxOpenNewTab = ^(NSString *linkUrl) {
        CKBezelController *st = wCtx;
        if (!st) return;
        if (st.selfWebApp) [st openURLInMainClackium:linkUrl];
        else {
            [st createTabWithURL:linkUrl select:YES];
            [st emitPartialState:@{@"tabs": [st tabsSnapshot], @"activeTabId": st.activeTabId ?: @""}];
        }
    };
    wv.onCtxOpenPrivate = ^(NSString *linkUrl) {
        NSString *exe = NSProcessInfo.processInfo.arguments.firstObject;
        if (exe.length) {
            NSTask *t = [NSTask new];
            t.executableURL = [NSURL fileURLWithPath:exe];
            t.arguments = @[@"--private", linkUrl];
            @try { [t launchAndReturnError:nil]; } @catch (__unused NSException *e) {}
        }
    };
    wv.onCtxDownload = ^(CKWebView *clickedWV, NSString *dlUrl, NSString *refUrl, BOOL saveAs) {
        CKBezelController *st = wCtx;
        if (!st) return;
        [st startDownloadOnWebView:clickedWV urlString:dlUrl referer:refUrl saveAs:saveAs];
    };
    tab.webView = wv;
    [self beginNavigationVeilForWebView:wv hideContent:YES scheduleSafety:YES];
    [wv addObserver:self forKeyPath:@"title" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    [wv addObserver:self forKeyPath:@"URL" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    [wv addObserver:self forKeyPath:@"estimatedProgress" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    [wv addObserver:self forKeyPath:@"loading" options:NSKeyValueObservingOptionNew context:(__bridge void *)tab];
    tab.kvoAttached = YES;
    if (self.pageContainer) [self.pageContainer addSubview:wv];
    BOOL restored = NO;
    if (@available(macOS 12.0, *)) {
        if (tab.savedInteractionState.length > 0) {
            wv.interactionState = tab.savedInteractionState;
            tab.savedInteractionState = nil;
            restored = YES;
        }
    }
    if (!restored && u && ![tab.url isEqualToString:@"about:blank"]) {
        [self loadBrowserURL:u inTab:tab];
    }
}

- (void)selectTab:(NSString *)tabId {
    CKBezelTab *target = [self tabWithId:tabId];
    if (!target) return;
    [self hideLinkPreviewAnimated:NO];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    self.activeTabId = target.tabId;
    target.lastActiveTime = now;
    target.lifecycleGen++;
    if (!target.webView) {
        [self ensureWebViewForTab:target];
    }
    for (CKBezelTab *t in self.tabs) {
        if (t != target) {
            if (t.webView) {
                if ([t.webView isKindOfClass:CKWebView.class]) [(CKWebView *)t.webView stopSmoothScroll];
                t.webView.autoresizingMask = NSViewNotSizable;
                t.webView.hidden = YES;
                if (t.lifecycleState == CKTabStateForeground) {
                    t.lifecycleState = CKTabStateBackgroundWarm;
                    t.lastActiveTime = now;
                }
            }
        }
    }
    if (target.webView) {
        if (self.pageContainer && target.webView.superview != self.pageContainer) {
            [self.pageContainer addSubview:target.webView];
        }
        target.webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        if (target.darkModeDirty) target.webView.alphaValue = 0.0;
        target.webView.hidden = NO;
        if (self.pageContainer) target.webView.frame = self.pageContainer.bounds;
        if (target.mediaSuspendedByBrowser) {
            target.mediaSuspendedByBrowser = NO;
            if (@available(macOS 12.0, *)) {
                [target.webView setAllMediaPlaybackSuspended:NO completionHandler:nil];
            }
        }
        target.lifecycleState = CKTabStateForeground;
    }
    self.canvasVisible = !target.isStartPage;
    [self applyContainerLayout];
    NSURL *tu = target.webView.URL ?: [NSURL URLWithString:target.url ?: @""];
    BOOL darkOn = [self isDarkActiveForHost:tu.host];
    if (target.webView) {
        [self applyDarkBackdropToWebView:target.webView dark:darkOn ready:target.pageReady];
        if (target.darkModeDirty) {
            // Clear darkModeDirty only once the committed document acknowledges the sync.
            NSObject *token = [NSObject new];
            target.pendingDarkToggle = token;
            __weak CKBezelTab *weakTab = target;
            void (^finishToggle)(void) = ^{
                CKBezelTab *tab = weakTab;
                if (tab.pendingDarkToggle != token) return;
                tab.pendingDarkToggle = nil;
                if (!tab.darkVeiled) tab.webView.alphaValue = 1.0;
            };
            [self syncDarkModeOnWebView:target.webView tab:target forceRefresh:YES allowRetry:YES completion:^(BOOL ok) {
                CKBezelTab *tab = weakTab;
                if (ok && tab) tab.darkModeDirty = NO;
                finishToggle();
            }];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), finishToggle);
        } else if (darkOn && target.pageReady) {
            [target.webView evaluateJavaScript:@"window.__clackiumDark?.ping?.();" completionHandler:nil];
        }
    }
    if (self.bezelWindow) {
        if (!self.selfWebApp) {
            self.bezelWindow.title = target.title.length ? [NSString stringWithFormat:@"%@ — Clackium", target.title] : @"Clackium";
        }
        if (!self.overlayOpen && !target.isStartPage && target.webView && !target.webView.hidden) {
            [self.bezelWindow makeFirstResponder:target.webView];
        }
    }
}

- (void)closeMainWindowAndQuit {
    [self saveSettings];
    NSWindow *mainWin = self.bezelWindow;
    for (NSWindow *w in [NSApp.windows copy]) {
        if (w && w != mainWin) {
            [w orderOut:nil];
            [w close];
        }
    }
    if (mainWin) {
        [mainWin orderOut:nil];
        [mainWin close];
    }
    bezel_quit(0);
}

- (void)closeTab:(NSString *)tabId {
    if (self.selfWebApp) {
        [self closeMainWindowAndQuit];
        return;
    }
    NSUInteger idx = [self.tabs indexOfObjectPassingTest:^BOOL(CKBezelTab *t, NSUInteger i, BOOL *stop) {
        return [t.tabId isEqualToString:tabId];
    }];
    if (idx == NSNotFound) return;
    CKBezelTab *tab = self.tabs[idx];
    [self teardownWebViewForTab:tab];
    [self.tabs removeObjectAtIndex:idx];

    if (self.tabs.count == 0) {
        [self createTabWithURL:self.selfWebApp ? (self.selfWebApp[@"url"] ?: @"about:blank") : @"about:blank" select:YES];
    } else if ([self.activeTabId isEqualToString:tabId]) {
        NSUInteger nextIdx = MIN(idx, self.tabs.count - 1);
        [self selectTab:self.tabs[nextIdx].tabId];
    }
}

// ---- KVO & Delegates ----

- (void)observeValueForKeyPath:(NSString * _Nullable)keyPath ofObject:(id _Nullable)object change:(NSDictionary<NSKeyValueChangeKey,id> * _Nullable)change context:(void * _Nullable)context {
    if ([object isKindOfClass:NSProgress.class] && ([keyPath isEqualToString:@"fractionCompleted"] || [keyPath isEqualToString:@"completedUnitCount"])) {
        NSProgress *prog = (NSProgress *)object;
        dispatch_async(dispatch_get_main_queue(), ^{
            WKDownload *dl = [self.downloadProgressMap objectForKey:prog];
            NSMutableDictionary *rec = dl ? [self.activeDownloads objectForKey:dl] : nil;
            if (!rec) return;
            rec[@"receivedBytes"] = @(MAX(0LL, prog.completedUnitCount));
            if (prog.totalUnitCount > 0) rec[@"totalBytes"] = @(prog.totalUnitCount);
            double frac = prog.fractionCompleted;
            if (frac >= 0.0 && frac <= 1.0) rec[@"progress"] = @(frac);
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - self.lastDownloadEmitTime >= 0.1) {
                self.lastDownloadEmitTime = now;
                [self emitPartialState:@{@"downloads": [self.downloads copy]}];
            }
        });
        return;
    }
    if (object == NSApp && [keyPath isEqualToString:@"effectiveAppearance"]) {
        BOOL dark = CKIsSystemDark(NSApp.effectiveAppearance);
        if (dark != self.systemIsDark) {
            self.systemIsDark = dark;
            [self refreshDarkModeAcrossTabsForce:YES];
        }
        return;
    }
    if ([object isKindOfClass:WKWebView.class] && context != NULL) {
        CKBezelTab *tab = (__bridge CKBezelTab *)context;
        if (![self.tabs containsObject:tab]) return;
        WKWebView *wv = (WKWebView *)object;
        if ([keyPath isEqualToString:@"title"] && wv.title.length) {
            tab.title = wv.title;
            if ([tab.tabId isEqualToString:self.activeTabId] && self.bezelWindow && !self.selfWebApp) {
                self.bezelWindow.title = [NSString stringWithFormat:@"%@ — Clackium", tab.title];
            }
        } else if ([keyPath isEqualToString:@"URL"] && wv.URL.absoluteString.length) {
            NSString *nu = wv.URL.absoluteString;
            if (![nu isEqualToString:tab.url]) {
                tab.url = nu;
                tab.installableApp = nil;
                tab.hasMediaCapture = NO;
            }
        } else if ([keyPath isEqualToString:@"estimatedProgress"]) {
            double np = wv.estimatedProgress;
            if (fabs(np - tab.progress) < 0.04 && np > 0.01 && np < 0.99) return;
            tab.progress = np;
        } else if ([keyPath isEqualToString:@"loading"]) {
            tab.loading = wv.isLoading;
            if (!wv.isLoading) tab.progress = 1.0;
        }
        [self scheduleDeltaEmitForTab:tab];
    }
}

- (void)acceptDarkReport:(id)state tab:(CKBezelTab *)tab {
    if (!tab.committedGen || tab.committedGen != tab.navGen || ![state isKindOfClass:NSString.class] || [state isEqual:@"pending"]) return;
    NSString *host = CKShieldNormalizeHost(tab.webView.URL.host ?: @"");
    BOOL native = [state isEqual:@"native-dark"];
    BOOL themed = [state isEqual:@"themed"];
    if (!self.privateMode && host.length && (native || themed)) {
        BOOL mutated = NO;
        if (themed) {
            [self.nativeDarkHits removeObjectForKey:host];
            if ([self.nativeDarkHosts containsObject:host]) {
                [self.nativeDarkHosts removeObject:host];
                mutated = YES;
            }
        } else if (native && self.systemIsDark) {
            NSInteger hits = [self.nativeDarkHits[host] integerValue] + 1;
            self.nativeDarkHits[host] = @(hits);
            if (hits >= 2 && ![self.nativeDarkHosts containsObject:host]) {
                [self.nativeDarkHosts addObject:host];
                mutated = YES;
            }
        }
        if (mutated) {
            [self scheduleSettingsSave];
            if (!self.hintRefreshScheduled) {
                self.hintRefreshScheduled = YES;
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.hintRefreshScheduled = NO;
                    for (WKUserContentController *controller in self.controllerUsers.keyEnumerator.allObjects)
                        [self installUserScriptsOnController:controller];
                });
            }
        }
    }
    [self revealWebView:tab.webView expectedGen:tab.committedGen force:NO];
}

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)message {
    // Handle Passkeys and Autofill BEFORE tab lookup so OAuth popup windows work too!
    if ([message.name isEqualToString:@"clackiumLinkHover"]) {
        if ([message.body isKindOfClass:NSDictionary.class]) {
            NSString *href = [message.body[@"href"] isKindOfClass:NSString.class] ? message.body[@"href"] : @"";
            [self updateLinkPreviewURL:href forWebView:message.webView];
        }
        return;
    }
    if ([message.name isEqualToString:@"clackiumCtx"]) {
        if ([message.body isKindOfClass:NSDictionary.class] && [message.webView isKindOfClass:CKWebView.class]) {
            CKWebView *cw = (CKWebView *)message.webView;
            NSDictionary *d = (NSDictionary *)message.body;
            if ([d[@"edited"] isEqual:@YES]) {
                CKBezelTab *tab = [self tabForWebView:cw];
                tab.edited = YES;
                if (tab) [self scheduleDeltaEmitForTab:tab];
                return;
            }
            cw.ctxLinkURL = [d[@"link"] isKindOfClass:NSString.class] ? d[@"link"] : @"";
            cw.ctxImageURL = [d[@"img"] isKindOfClass:NSString.class] ? d[@"img"] : @"";
            cw.ctxMediaURL = [d[@"media"] isKindOfClass:NSString.class] ? d[@"media"] : @"";
            cw.ctxReferer = [d[@"referer"] isKindOfClass:NSString.class] ? d[@"referer"] : @"";
            cw.ctxFrameInfo = message.frameInfo;
        }
        return;
    }
    if ([message.name isEqualToString:@"clackiumPasskey"]) {
        if ([message.body isKindOfClass:NSDictionary.class]) {
            CKHandlePasskeyMessage((NSDictionary *)message.body, message.webView, message.frameInfo, message.webView.window ?: self.bezelWindow);
        }
        return;
    }
    if ([message.name isEqualToString:@"clackiumAutofill"]) {
        if ([message.body isKindOfClass:NSDictionary.class]) {
            CKHandleAutofillMessage((NSDictionary *)message.body, message.webView, message.frameInfo);
        }
        return;
    }
    if ([message.name isEqualToString:@"clackiumDarkMode"]) {
        if (!message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSDictionary.class]) return;
        CKBezelTab *tab = [self tabForWebView:message.webView];
        NSString *host = CKShieldNormalizeHost(message.frameInfo.securityOrigin.host ?: @"");
        if (!tab) {
            id st = message.body[@"state"];
            if ([st isKindOfClass:NSString.class] && ![st isEqual:@"pending"] &&
                [host isEqual:message.body[@"host"]] && [host isEqual:CKShieldNormalizeHost(message.webView.URL.host ?: @"")]) {
                [self revealWebView:message.webView expectedGen:0 force:YES];
            }
            return;
        }
        if (!tab.documentToken || ![tab.documentToken isEqual:message.body[@"documentToken"]] ||
            ![host isEqual:message.body[@"host"]] || ![host isEqual:CKShieldNormalizeHost(tab.webView.URL.host ?: @"")]) return;
        [self acceptDarkReport:message.body[@"state"] tab:tab];
        return;
    }

    CKBezelTab *tab = [self tabForWebView:message.webView];
    if (!tab) return;

    if ([message.name isEqualToString:@"clackiumShield"]) {
        if ([message.body isKindOfClass:NSDictionary.class]) {
            NSString *op = [message.body[@"op"] isKindOfClass:NSString.class] ? message.body[@"op"] : nil;
            if ([op isEqualToString:@"sbLookup"]) {
                NSString *vid = [message.body[@"videoId"] isKindOfClass:NSString.class] ? message.body[@"videoId"] : @"";
                NSString *originHost = CKShieldNormalizeHost(message.frameInfo.securityOrigin.host ?: @"");
                if (message.frameInfo.isMainFrame && vid.length == 11 &&
                    ([originHost isEqualToString:@"youtube.com"] || [originHost hasSuffix:@".youtube.com"])) {
                    __weak CKBezelTab *wtab = tab;
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                        char *raw = ck_yt_ffi_sb_lookup(vid.UTF8String);
                        NSString *resJSON = raw ? [[NSString alloc] initWithBytesNoCopy:raw length:strlen(raw) encoding:NSUTF8StringEncoding freeWhenDone:YES] : @"{\"ok\":false,\"segments\":[]}";
                        dispatch_async(dispatch_get_main_queue(), ^{
                            CKBezelTab *st = wtab;
                            if (!st || !st.webView) return;
                            NSString *curHost = CKShieldNormalizeHost(st.webView.URL.host ?: @"");
                            BOOL ytOrTransition = ([curHost isEqualToString:@"youtube.com"] || [curHost hasSuffix:@".youtube.com"] || !curHost.length || st.loading);
                            if (!ytOrTransition) return;
                            NSString *js = [NSString stringWithFormat:@"try{window.__ckSBApply&&window.__ckSBApply(%@);}catch(_){}", resJSON];
                            [st.webView evaluateJavaScript:js completionHandler:nil];
                        });
                    });
                }
                return;
            }
            if ([op isEqualToString:@"sbSkipped"]) {
                NSString *originHost = CKShieldNormalizeHost(message.frameInfo.securityOrigin.host ?: @"");
                if (message.frameInfo.isMainFrame &&
                    ([originHost isEqualToString:@"youtube.com"] || [originHost hasSuffix:@".youtube.com"])) {
                    double secs = [message.body[@"seconds"] isKindOfClass:NSNumber.class] ? [message.body[@"seconds"] doubleValue] : 0.0;
                    tab.blockedCount += 1;
                    [self scheduleDeltaEmitForTab:tab];
                    __weak CKBezelController *wself = self;
                    NSString *upd = [NSString stringWithFormat:@"{\"op\":\"recordSkip\",\"seconds\":%.3f}", MAX(0.0, MIN(secs, 86400.0))];
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                        char *raw = ck_yt_ffi_sb_update(upd.UTF8String);
                        if (raw) free(raw);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            CKBezelController *st = wself;
                            if (st) [st emitPartialState:@{@"shield": [st shieldSnapshot]}];
                        });
                    });
                }
                return;
            }
            NSNumber *b = message.body[@"blocked"];
            NSNumber *n = message.body[@"count"];
            if ([b isKindOfClass:NSNumber.class]) tab.blockedCount = MAX(tab.blockedCount, b.integerValue);
            else if ([n isKindOfClass:NSNumber.class]) tab.blockedCount += n.integerValue;
        } else if ([message.body isKindOfClass:NSNumber.class]) {
            tab.blockedCount = MAX(tab.blockedCount, [(NSNumber *)message.body integerValue]);
        }
        [self scheduleDeltaEmitForTab:tab];
    } else if ([message.name isEqualToString:@"clackiumWebApp"]) {
        if (!message.frameInfo || !message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSDictionary.class]) return;
        WKSecurityOrigin *so = message.frameInfo.securityOrigin;
        NSString *scheme = so.protocol.lowercaseString ?: @"";
        NSString *host = so.host.lowercaseString ?: @"";
        if (!host.length || !([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])) return;
        NSDictionary *raw = (NSDictionary *)message.body;
        if (![raw[@"currentUrl"] isEqual:tab.webView.URL.absoluteString] || ![host isEqual:tab.webView.URL.host.lowercaseString]) return;
        NSMutableArray *fallbackIcons = [NSMutableArray new];
        if ([raw[@"fallbackIcons"] isKindOfClass:NSArray.class]) {
            for (id icon in raw[@"fallbackIcons"]) {
                if ([icon isKindOfClass:NSString.class] && [icon length] <= 2048 &&
                    ([icon hasPrefix:@"https://"] || [icon hasPrefix:@"http://"])) [fallbackIcons addObject:icon];
                if (fallbackIcons.count >= 6) break;
            }
        }
        NSString *orig = [NSString stringWithFormat:@"%@://%@%@", scheme, host, (so.port > 0 && so.port != ([scheme isEqualToString:@"https"] ? 443 : 80)) ? [NSString stringWithFormat:@":%ld", (long)so.port] : @""];
        NSString *candUrl = [raw[@"url"] isKindOfClass:NSString.class] ? raw[@"url"] : @"";
        NSURL *cu = candUrl.length ? [NSURL URLWithString:candUrl] : nil;
        BOOL sameOrig = (cu && [cu.scheme.lowercaseString isEqualToString:scheme] && [cu.host.lowercaseString isEqualToString:host]);
        NSString *safeUrl = sameOrig ? cu.absoluteString : (tab.webView.URL.absoluteString ?: orig);
        NSString *candScope = [raw[@"scope"] isKindOfClass:NSString.class] ? raw[@"scope"] : @"";
        NSURL *su = candScope.length ? [NSURL URLWithString:candScope] : nil;
        NSString *safeScope = (su && [su.scheme.lowercaseString isEqualToString:scheme] && [su.host.lowercaseString isEqualToString:host]) ? su.absoluteString : [orig stringByAppendingString:@"/"];
        NSString *safeName = [raw[@"name"] isKindOfClass:NSString.class] ? [(NSString *)raw[@"name"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : host;
        if (safeName.length > 64) safeName = [safeName substringToIndex:64];
        NSString *safeTheme = [raw[@"themeColor"] isKindOfClass:NSString.class] ? raw[@"themeColor"] : @"";
        if (safeTheme.length > 32) safeTheme = @"";
        NSString *iconCandidate = [raw[@"iconUrl"] isKindOfClass:NSString.class] ? raw[@"iconUrl"] : @"";
        if (iconCandidate.length > 2048 || (![iconCandidate hasPrefix:@"https://"] && ![iconCandidate hasPrefix:@"http://"] && ![iconCandidate hasPrefix:@"data:image/"])) iconCandidate = @"";
        BOOL installable = [raw[@"installable"] isKindOfClass:NSNumber.class] ? [raw[@"installable"] boolValue] : NO;
        BOOL alreadyInstalled = NO;
        for (NSDictionary *w in CKWebAppList()) {
            if ([[w[@"host"] lowercaseString] isEqualToString:host]) { alreadyInstalled = YES; break; }
        }
        NSMutableDictionary *app = [@{
            @"name": safeName.length ? safeName : host,
            @"url": safeUrl,
            @"scope": safeScope,
            @"host": host,
            @"iconUrl": iconCandidate,
            @"fallbackIcons": fallbackIcons,
            @"themeColor": safeTheme,
            @"installable": @(installable),
            @"installed": @(alreadyInstalled)
        } mutableCopy];
        NSString *cachedFav = CKFaviconCachedForHost(host);
        if (cachedFav.length) tab.favicon = cachedFav;
        if (iconCandidate.length) {
            __weak CKBezelController *wFav = self;
            CKFaviconResolveForHost(host, orig, @[iconCandidate], NO, ^(NSString * _Nullable dataUrl) {
                CKBezelController *st = wFav;
                if (!st || !dataUrl.length) return;
                [st applyFavicon:dataUrl forHost:host];
            });
        }
        tab.installableApp = app;
        [self emitPartialState:@{@"tabs": [self tabsSnapshot]}];
    }
}

- (void)openExternalURL:(NSURL *)u fromHost:(NSString *)pageHost {
    NSString *scheme = u.scheme.lowercaseString ?: @"";
    if (!scheme.length || [scheme isEqualToString:@"file"] || [scheme isEqualToString:@"javascript"] || [scheme isEqualToString:@"data"]) return;
    if ([scheme isEqualToString:@"mailto"] || [scheme isEqualToString:@"tel"]) {
        [[NSWorkspace sharedWorkspace] openURL:u];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *al = [NSAlert new];
        al.alertStyle = NSAlertStyleInformational;
        al.messageText = [NSString stringWithFormat:@"Open %@ link?", scheme];
        al.informativeText = [NSString stringWithFormat:@"%@ wants to open an external application for %@", pageHost.length ? pageHost : @"This page", u.absoluteString.length > 160 ? [[u.absoluteString substringToIndex:160] stringByAppendingString:@"…"] : u.absoluteString];
        [al addButtonWithTitle:@"Open"];
        [al addButtonWithTitle:@"Cancel"];
        NSWindow *anchor = self.bezelWindow ?: NSApp.keyWindow;
        if (anchor) {
            [al beginSheetModalForWindow:anchor completionHandler:^(NSModalResponse resp) {
                if (resp == NSAlertFirstButtonReturn) [[NSWorkspace sharedWorkspace] openURL:u];
            }];
        }
    });
}

- (BOOL)isSameWebAppFamily:(NSURL *)u {
    if (!self.selfWebApp || !u.host.length) return NO;
    NSString *appHost = [self.selfWebApp[@"host"] lowercaseString] ?: @"";
    if ([appHost hasPrefix:@"www."]) appHost = [appHost substringFromIndex:4];
    NSString *destHost = u.host.lowercaseString ?: @"";
    if ([destHost hasPrefix:@"www."]) destHost = [destHost substringFromIndex:4];
    if ([destHost isEqualToString:appHost] || [destHost hasSuffix:[@"." stringByAppendingString:appHost]]) return YES;
    if ([appHost isEqualToString:@"x.com"] && ([destHost isEqualToString:@"twitter.com"] || [destHost hasSuffix:@".twitter.com"])) return YES;
    if ([destHost isEqualToString:@"accounts.google.com"] || [destHost isEqualToString:@"appleid.apple.com"]) return YES;
    if (([appHost containsString:@"youtube.com"] || [appHost containsString:@"youtu.be"]) &&
        ([destHost containsString:@"youtube.com"] || [destHost containsString:@"youtu.be"])) return YES;
    return NO;
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *u = action.request.URL;
    if (!u) { decisionHandler(WKNavigationActionPolicyAllow); return; }

    NSString *scheme = u.scheme.lowercaseString ?: @"";
    BOOL isWebScheme = ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]);
    BOOL isInternalScheme = (isWebScheme || [scheme isEqualToString:@"about"] || [scheme isEqualToString:@"blob"] ||
                             [scheme isEqualToString:@"data"] || [scheme isEqualToString:@"file"] ||
                             [scheme isEqualToString:@"javascript"] || [scheme isEqualToString:@"bezel"] || scheme.length == 0);

    // Forward external app links ONLY on explicit user link click; confirm non-mailto/tel schemes.
    if (!isInternalScheme) {
        if (action.navigationType == WKNavigationTypeLinkActivated && ![scheme isEqualToString:@"file"]) {
            [self openExternalURL:u fromHost:webView.URL.host ?: @"this page"];
        }
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }

    if (action.shouldPerformDownload) {
        decisionHandler(WKNavigationActionPolicyDownload);
        return;
    }

    // Cmd+Click or Middle-Click on links -> open in new tab (foreground with Shift, background otherwise)
    BOOL isNewTabClick = (action.navigationType == WKNavigationTypeLinkActivated && isWebScheme &&
                          (((action.modifierFlags & NSEventModifierFlagCommand) != 0) || action.buttonNumber == 4 || action.buttonNumber == 2));
    if (isNewTabClick) {
        decisionHandler(WKNavigationActionPolicyCancel);
        if (self.selfWebApp) {
            [self openURLInMainClackium:u.absoluteString];
        } else {
            BOOL selectNew = ((action.modifierFlags & NSEventModifierFlagShift) != 0);
            [self createTabWithURL:u.absoluteString select:selectNew];
            [self emitPartialState:@{@"tabs": [self tabsSnapshot], @"activeTabId": self.activeTabId ?: @""}];
        }
        return;
    }

    // In Standalone Web App mode, route clicked non-auth external main-frame links to main Clackium;
    // let !action.targetFrame requests reach createWebViewWithConfiguration so OAuth & sized popups stay intact!
    BOOL waExternal = (self.selfWebApp && isWebScheme && ![self isSameWebAppFamily:u] &&
                       action.targetFrame != nil && action.targetFrame.isMainFrame && action.navigationType == WKNavigationTypeLinkActivated && !CKProtectedNavigation(u));
    if (waExternal) {
        decisionHandler(WKNavigationActionPolicyCancel);
        [self openURLInMainClackium:u.absoluteString];
        return;
    }

    // Strip tracking params ONLY on fresh GET main-frame navigations (never Back/Forward, Reload, POST, popups, or auth/redirect URLs)
    BOOL isPopup = (webView.window && [self.popupWindows containsObject:webView.window]);
    if (action.targetFrame.isMainFrame && isWebScheme && !isPopup && action.navigationType == WKNavigationTypeLinkActivated &&
        [action.request.HTTPMethod.uppercaseString isEqual:@"GET"]) {
        NSURL *clean = [self cleanBrowserURL:u];
        if (clean && ![clean.absoluteString isEqualToString:u.absoluteString]) {
            NSMutableURLRequest *mut = [action.request mutableCopy];
            mut.URL = clean;
            decisionHandler(WKNavigationActionPolicyCancel);
            [webView loadRequest:mut];
            return;
        }
    }

    decisionHandler(WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)response decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    BOOL isAttachment = NO;
    if ([response.response isKindOfClass:NSHTTPURLResponse.class]) {
        NSHTTPURLResponse *hr = (NSHTTPURLResponse *)response.response;
        NSString *value = [hr valueForHTTPHeaderField:@"Content-Disposition"] ?: @"";
        NSString *token = [[value componentsSeparatedByString:@";"].firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        isAttachment = [token caseInsensitiveCompare:@"attachment"] == NSOrderedSame;
    }
    if (!response.canShowMIMEType || isAttachment) {
        decisionHandler(WKNavigationResponsePolicyDownload);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)webView didStartProvisionalNavigation:(null_unspecified WKNavigation *)navigation {
    if (webView == [self activeTab].webView) [self hideLinkPreviewAnimated:NO];
    // Drop opaque white backing immediately before WebKit swaps documents/processes so only the native gray glass shows.
    CKBezelTab *tab = [self tabForWebView:webView];
    tab.loadingPolicy = self.shieldPolicyGen;
    BOOL fromBlank = !webView.URL || (tab && (tab.isStartPage || !tab.pageReady));
    [self beginNavigationVeilForWebView:webView hideContent:fromBlank scheduleSafety:NO];
}

- (void)webView:(WKWebView *)webView didCommitNavigation:(null_unspecified WKNavigation *)navigation {
    if (!self.bootCommitLogged) { self.bootCommitLogged = YES; [self logBoot:@"first_commit"]; }
    [self updateZOrder];
    if (webView.window && [self.popupWindows containsObject:webView.window] && webView.URL.host.length) {
        webView.window.title = webView.URL.host;
    }
    CKBezelTab *commitTab = [self tabForWebView:webView];
    if (commitTab) {
        if (commitTab.isStartPage && commitTab == [self activeTab]) {
            self.canvasVisible = YES;
            [self applyContainerLayout];
        }
        commitTab.isStartPage = NO;
        commitTab.edited = NO;
        commitTab.blockedCount = 0;
        commitTab.installableApp = nil;
        commitTab.shieldNeedsReload = webView.URL.host.length && commitTab.loadingPolicy != self.shieldPolicyGen;
        commitTab.documentShield = self.shieldRuleList && ![self isShieldPausedForHost:webView.URL.host];
        [self scheduleDeltaEmitForTab:commitTab];
        // URL KVO may already have replaced tab.url with the destination.
        NSString *host = CKFaviconNormalizeHost(webView.URL.host);
        NSString *cachedFav = host.length ? CKFaviconCachedForHost(host) : nil;
        if (cachedFav.length || ![host isEqualToString:commitTab.faviconHost]) {
            commitTab.favicon = cachedFav ?: @"";
        }
        commitTab.faviconHost = host;
    }
    [self beginNavigationVeilForWebView:webView hideContent:YES scheduleSafety:YES];
    // Bind only a token read from the committed top document. Reports may
    // precede the callback, so sample its current state in the same evaluation.
    if (commitTab) commitTab.documentToken = nil;
    [self syncDarkModeOnWebView:webView tab:commitTab forceRefresh:NO allowRetry:YES completion:nil];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(null_unspecified WKNavigation *)navigation {
    CKBezelTab *tab = [self tabForWebView:webView];
    NSURL *u = webView.URL;
    [self syncDarkModeOnWebView:webView tab:tab forceRefresh:NO allowRetry:YES completion:nil];
    if (!tab) {
        // Popup window finished loading
        [self revealWebView:webView expectedGen:0 force:YES];
        return;
    }
    if (u.absoluteString.length) tab.url = u.absoluteString;
    if (webView.title.length) tab.title = webView.title;
    if (!self.bootFinishLogged) { self.bootFinishLogged = YES; [self logBoot:@"first_finish"]; }
    tab.loading = NO;
    tab.progress = 1.0;
    if (!tab.pageReady) {
        NSUInteger finishGen = tab.navGen;
        __weak CKBezelController *wself = self;
        __weak WKWebView *wwv = webView;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(16 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            CKBezelController *st = wself;
            WKWebView *cur = wwv;
            if (st && cur) [st revealWebView:cur expectedGen:finishGen force:NO];
        });
    }

    // Record history
    NSDictionary *histEntry = nil;
    if (u.scheme && ([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"])) {
        histEntry = @{
            @"title": tab.title.length ? tab.title : u.absoluteString,
            @"url": u.absoluteString,
            @"ts": @((long long)NSDate.date.timeIntervalSince1970)
        };
        [self.history insertObject:histEntry atIndex:0];
        if (self.history.count > 1000) [self.history removeLastObject];
        [self recordHistoryEntry:histEntry];
    }

    if (u.host.length && ([u.scheme.lowercaseString isEqualToString:@"https"] || [u.scheme.lowercaseString isEqualToString:@"http"])) {
        NSString *hostNow = u.host;
        NSString *origNow = [NSString stringWithFormat:@"%@://%@%@", u.scheme, u.host, u.port ? [NSString stringWithFormat:@":%@", u.port] : @""];
        NSString *cachedNow = CKFaviconCachedExactForHost(hostNow);
        if (cachedNow.length) {
            tab.favicon = cachedNow;
        } else {
            __weak CKBezelController *wFav = self;
            NSString *extractJS = @"(()=>{try{const links=[...document.querySelectorAll('link[rel*=\"icon\" i]')].map(l=>{const sz=parseInt((l.getAttribute('sizes')||'').split('x')[0],10)||0;const rel=(l.rel||'').toLowerCase();const med=(l.media||'').trim();const medBonus=med?(matchMedia(med).matches?80:-120):0;if(rel.includes('mask-icon'))return{href:'',sc:-999};const sc=(rel.includes('apple-touch')?20:0)+(rel.includes('icon')?50:0)+(/svg/i.test(l.type||l.href)?40:0)+Math.min(sz,128)+medBonus;return{href:l.href,sc};}).filter(x=>x.href&&/^https?:|^data:image\\//i.test(x.href));links.sort((a,b)=>b.sc-a.sc);return links.slice(0,5).map(x=>x.href);}catch(_){return [];}})()";
            [webView evaluateJavaScript:extractJS completionHandler:^(id res, NSError *err) {
                (void)err;
                NSArray *cands = [res isKindOfClass:NSArray.class] ? (NSArray *)res : @[];
                CKFaviconResolveForHost(hostNow, origNow, cands, NO, ^(NSString * _Nullable dataUrl) {
                    CKBezelController *st = wFav;
                    if (!st || !dataUrl.length) return;
                    [st applyFavicon:dataUrl forHost:hostNow];
                });
            }];
        }
    }
    NSMutableDictionary *navPatch = [@{@"tabDelta": [self tabSnapshot:tab]} mutableCopy];
    if (histEntry) navPatch[@"historyAdd"] = histEntry;
    [self emitPartialState:navPatch];
}

- (WKWebView * _Nullable)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)windowFeatures {
    NSURL *u = action.request.URL;
    if (action.shouldPerformDownload) {
        [webView startDownloadUsingRequest:action.request completionHandler:^(WKDownload * _Nonnull dl) {
            if (dl) dl.delegate = self;
            else [self emitToast:@"Could not start download" kind:@"error"];
        }];
        return nil;
    }
    NSString *scheme = u.scheme.lowercaseString ?: @"";
    BOOL isWebScheme = ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]);
    if (scheme.length && !isWebScheme && ![scheme isEqualToString:@"about"] && ![scheme isEqualToString:@"blob"] && ![scheme isEqualToString:@"data"] && ![scheme isEqualToString:@"javascript"]) {
        if (action.navigationType == WKNavigationTypeLinkActivated && ![scheme isEqualToString:@"file"]) {
            [self openExternalURL:u fromHost:webView.URL.host ?: @"this page"];
        }
        return nil;
    }

    NSString *urlLow = u.absoluteString.lowercaseString ?: @"";
    NSString *hostLow = u.host.lowercaseString ?: @"";
    BOOL hasPopupSize = (windowFeatures.width != nil || windowFeatures.height != nil);
    BOOL isOAuth = ([hostLow isEqualToString:@"accounts.google.com"] ||
                    [hostLow isEqualToString:@"appleid.apple.com"] ||
                    [hostLow isEqualToString:@"login.microsoftonline.com"] ||
                    [hostLow hasSuffix:@".auth0.com"] || [hostLow isEqualToString:@"auth0.com"] ||
                    [urlLow containsString:@"github.com/login/oauth"] ||
                    [urlLow containsString:@"/oauth/"] ||
                    [urlLow containsString:@"/oauth2/"]);

    // Only ordinary links can be rerouted. Script-created contexts need a live opener and child.
    if (self.selfWebApp && action.navigationType == WKNavigationTypeLinkActivated && isWebScheme && !hasPopupSize && !isOAuth) {
        if ([self isSameWebAppFamily:u]) [webView loadRequest:action.request];
        else [self openURLInMainClackium:u.absoluteString];
        return nil;
    }
    if (self.selfWebApp && self.popupWindows.count >= 4) return nil;
    if ((self.selfWebApp || hasPopupSize || isOAuth) && self.popupWindows.count < 4) {
        CGFloat pw = windowFeatures.width ? MAX(380.0, MIN(960.0, windowFeatures.width.doubleValue)) : 520.0;
        CGFloat ph = windowFeatures.height ? MAX(420.0, MIN(900.0, windowFeatures.height.doubleValue)) : 680.0;
        NSRect parentF = self.bezelWindow ? self.bezelWindow.frame : NSMakeRect(200, 200, 1280, 840);
        NSRect f = NSMakeRect(NSMidX(parentF) - pw * 0.5, NSMidY(parentF) - ph * 0.5, pw, ph);
        NSWindow *popWin = [[NSWindow alloc] initWithContentRect:f
                                                       styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        popWin.title = u.host.length ? u.host : (self.selfWebApp[@"name"] ?: @"Clackium");
        popWin.releasedWhenClosed = NO;
        NSVisualEffectView *popGlass = [[NSVisualEffectView alloc] initWithFrame:popWin.contentView.bounds];
        popGlass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        popGlass.material = NSVisualEffectMaterialSidebar;
        popGlass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        popGlass.state = NSVisualEffectStateActive;
        [popWin.contentView addSubview:popGlass];

        if (!configuration.userContentController) {
            configuration.userContentController = [WKUserContentController new];
        }
        [self configureUserContentController:configuration.userContentController forHost:u.host];

        CKWebView *popWV = [[CKWebView alloc] initWithFrame:popWin.contentView.bounds configuration:configuration];
        popWV.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        popWV.UIDelegate = self;
        popWV.navigationDelegate = self;
        popWV.customUserAgent = CKSafariUserAgent();
        BOOL dark = [self isDarkActiveForHost:u.host];
        [self applyDarkBackdropToWebView:popWV dark:dark ready:NO];
        if (isWebScheme && dark && ![self.nativeDarkHosts containsObject:CKShieldNormalizeHost(u.host ?: @"") ?: @""]) popWV.alphaValue = 0.0;
        [popWin.contentView addSubview:popWV];
        [self.popupWindows addObject:popWin];
        __weak CKBezelController *wself = self;
        __weak NSWindow *wPop = popWin;
        __weak CKWebView *wPopupView = popWV;
        __block id closeTok = nil;
        closeTok = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:popWin queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            if (closeTok) { [NSNotificationCenter.defaultCenter removeObserver:closeTok]; closeTok = nil; }
            CKWebView *closingView = wPopupView;
            [closingView stopSmoothScroll];
            if (closingView) [wself detachScriptHandlersForWebView:closingView];
            NSWindow *closing = wPop;
            if (closing) {
                dispatch_async(dispatch_get_main_queue(), ^{ [wself.popupWindows removeObject:closing]; });
            }
        }];
        if (NSApp.activationPolicy != NSApplicationActivationPolicyProhibited) [popWin makeKeyAndOrderFront:nil];
        return popWV;
    }

    // Normal browser mode: open a real tab using WebKit's passed configuration and RETURN its WKWebView
    // so target="_blank", window.open('', '_blank') -> w.location, POST forms, Referer & window.opener all work!
    BOOL openInBackground = ((((action.modifierFlags & NSEventModifierFlagCommand) != 0) || action.buttonNumber == 4 || action.buttonNumber == 2) &&
                             (action.modifierFlags & NSEventModifierFlagShift) == 0);
    CKBezelTab *tab = [self createTabWithConfiguration:configuration
                                            initialURL:u.absoluteString ?: @"about:blank"
                                                select:!openInBackground
                                       loadImmediately:NO];
    [self emitPartialState:@{@"tabs": [self tabsSnapshot], @"activeTabId": self.activeTabId ?: @""}];
    return tab.webView;
}

- (void)webViewDidClose:(WKWebView *)webView {
    NSWindow *w = webView.window;
    if (w && [self.popupWindows containsObject:w]) {
        [self.popupWindows removeObject:w];
        [w close];
        return;
    }
    for (CKBezelTab *t in [self.tabs copy]) {
        if (t.webView == webView) {
            [self closeTab:t.tabId];
            [self emitPartialState:@{@"tabs": [self tabsSnapshot], @"activeTabId": self.activeTabId ?: @""}];
            return;
        }
    }
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(null_unspecified WKNavigation *)navigation withError:(NSError *)error {
    CKBezelTab *failTab = [self tabForWebView:webView];
    if (failTab && !webView.isLoading && failTab.committedGen > 0) {
        failTab.navGen = failTab.committedGen;
    }
    if (error.code == NSURLErrorCancelled || error.code == 102) {
        if (!webView.isLoading) {
            [self revealWebView:webView expectedGen:0 force:YES];
        }
        return;
    }
    [self revealWebView:webView expectedGen:0 force:YES];
    for (CKBezelTab *t in self.tabs) {
        if (t.webView == webView) {
            t.loading = NO; t.progress = 1.0;
            [self emitPartialState:@{@"tabs": [self tabsSnapshot]}];
            [self emitToast:[NSString stringWithFormat:@"Could not open page: %@", error.localizedDescription ?: @"network error"] kind:@"error"];
            break;
        }
    }
}

- (void)webView:(WKWebView *)webView didFailNavigation:(null_unspecified WKNavigation *)navigation withError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) {
        if (!webView.isLoading && webView.URL) {
            [self revealWebView:webView expectedGen:0 force:YES];
        }
        return;
    }
    [self revealWebView:webView expectedGen:0 force:YES];
    for (CKBezelTab *t in self.tabs) {
        if (t.webView == webView) {
            t.loading = NO; t.progress = 1.0;
            [self emitPartialState:@{@"tabs": [self tabsSnapshot]}];
            break;
        }
    }
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    CKBezelTab *t = [self tabForWebView:webView];
    if (t) {
        if (![t.tabId isEqualToString:self.activeTabId] && !self.selfWebApp) {
            // Background tab killed by memory pressure: defer reload until user selects it.
            [self teardownWebViewForTab:t];
            t.loading = NO;
            t.progress = 1.0;
            t.lifecycleState = CKTabStateDiscarded;
            [self scheduleDeltaEmitForTab:t];
            return;
        }
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - t.lastTerminateTime < 10.0) t.terminateCount++;
        else t.terminateCount = 1;
        t.lastTerminateTime = now;
        if (t.terminateCount > 2) {
            t.loading = NO;
            t.progress = 1.0;
            [self revealWebView:webView expectedGen:t.navGen force:YES];
            [self scheduleDeltaEmitForTab:t];
            [self emitToast:@"Page crashed repeatedly — press Cmd+R to reload" kind:@"error"];
            return;
        }
    }
    [self beginNavigationVeilForWebView:webView hideContent:YES scheduleSafety:YES];
    [webView reload];
}

// Mouse capture (the Pointer Lock API) for games and 3D tools. WebKit refuses every request unless the UI delegate answers this one.
// It only asks after a real click in the focused window, and gives the pointer back on Esc, a tab switch or losing focus.
- (void)_webViewDidRequestPointerLock:(WKWebView *)webView completionHandler:(void (^)(BOOL))completionHandler {
    completionHandler(webView.window.isKeyWindow && !webView.isHiddenOrHasHiddenAncestor);
}

- (void)webView:(WKWebView *)webView
requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
initiatedByFrame:(WKFrameInfo *)frame
type:(WKMediaCaptureType)type
decisionHandler:(void (^)(WKPermissionDecision))decisionHandler API_AVAILABLE(macos(12.0)) {
    (void)frame;
    NSString *kind = @"camera and microphone";
    if (type == WKMediaCaptureTypeCamera) kind = @"camera";
    else if (type == WKMediaCaptureTypeMicrophone) kind = @"microphone";
    NSString *host = origin.host.length ? origin.host : @"This website";
    NSAlert *al = [NSAlert new];
    al.messageText = [NSString stringWithFormat:@"Allow \"%@\" to use your %@?", host, kind];
    al.informativeText = @"You can revoke permission at any time by closing or reloading the tab.";
    [al addButtonWithTitle:@"Allow"];
    [al addButtonWithTitle:@"Deny"];
    NSWindow *w = webView.window ?: self.bezelWindow;
    CKBezelTab *capTab = [self tabForWebView:webView];
    if (w) {
        [al beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) {
            BOOL granted = (r == NSAlertFirstButtonReturn);
            if (granted && capTab) capTab.hasMediaCapture = YES;
            decisionHandler(granted ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
        }];
    } else {
        BOOL granted = ([al runModal] == NSAlertFirstButtonReturn);
        if (granted && capTab) capTab.hasMediaCapture = YES;
        decisionHandler(granted ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
    }
}

- (void)webView:(WKWebView *)webView runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> * _Nullable))completionHandler {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = parameters.allowsDirectories;
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
    NSWindow *w = webView.window ?: self.bezelWindow;
    if (w) {
        [panel beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) {
            completionHandler(r == NSModalResponseOK ? panel.URLs : nil);
        }];
    } else {
        completionHandler([panel runModal] == NSModalResponseOK ? panel.URLs : nil);
    }
}

- (void)webView:(WKWebView *)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completionHandler {
    NSAlert *a = [NSAlert new];
    a.messageText = frame.securityOrigin.host.length ? frame.securityOrigin.host : @"Clackium";
    a.informativeText = message ?: @"";
    [a addButtonWithTitle:@"OK"];
    NSWindow *w = webView.window ?: self.bezelWindow;
    if (w) [a beginSheetModalForWindow:w completionHandler:^(__unused NSModalResponse r) { completionHandler(); }];
    else { [a runModal]; completionHandler(); }
}

- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    NSAlert *a = [NSAlert new];
    a.messageText = frame.securityOrigin.host.length ? frame.securityOrigin.host : @"Clackium";
    a.informativeText = message ?: @"";
    [a addButtonWithTitle:@"OK"];
    [a addButtonWithTitle:@"Cancel"];
    NSWindow *w = webView.window ?: self.bezelWindow;
    if (w) [a beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) { completionHandler(r == NSAlertFirstButtonReturn); }];
    else completionHandler([a runModal] == NSAlertFirstButtonReturn);
}

- (void)webView:(WKWebView *)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString * _Nullable)defaultText initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString * _Nullable))completionHandler {
    NSAlert *a = [NSAlert new];
    a.messageText = frame.securityOrigin.host.length ? frame.securityOrigin.host : @"Clackium";
    a.informativeText = prompt ?: @"";
    NSTextField *tf = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    tf.stringValue = defaultText ?: @"";
    a.accessoryView = tf;
    [a addButtonWithTitle:@"OK"];
    [a addButtonWithTitle:@"Cancel"];
    NSWindow *w = webView.window ?: self.bezelWindow;
    if (w) [a beginSheetModalForWindow:w completionHandler:^(NSModalResponse r) { completionHandler(r == NSAlertFirstButtonReturn ? tf.stringValue : nil); }];
    else completionHandler([a runModal] == NSAlertFirstButtonReturn ? tf.stringValue : nil);
}

- (void)webView:(WKWebView *)webView navigationAction:(WKNavigationAction *)navigationAction didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}

- (void)webView:(WKWebView *)webView navigationResponse:(WKNavigationResponse *)navigationResponse didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}

- (void)detachDownloadProgress:(WKDownload *)download {
    NSProgress *prog = download.progress;
    if (prog && [self.downloadProgressMap objectForKey:prog]) {
        @try {
            [prog removeObserver:self forKeyPath:@"fractionCompleted"];
            [prog removeObserver:self forKeyPath:@"completedUnitCount"];
        } @catch (NSException *e) {}
        [self.downloadProgressMap removeObjectForKey:prog];
    }
}

- (void)startDownloadOnWebView:(WKWebView * _Nullable)wv urlString:(NSString *)urlStr referer:(NSString * _Nullable)referer saveAs:(BOOL)saveAs {
    WKWebView *target = wv ?: [self activeTab].webView;
    if (!target || !CKIsDownloadableURLString(urlStr)) {
        [self emitToast:@"Unsupported download link" kind:@"error"];
        return;
    }
    NSString *lo = urlStr.lowercaseString;
    if ([lo hasPrefix:@"blob:"]) {
        [self downloadBlobURL:urlStr onWebView:target referer:referer saveAs:saveAs];
        return;
    }
    NSURL *u = [NSURL URLWithString:urlStr];
    if (!u) {
        [self emitToast:@"Invalid download URL" kind:@"error"];
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    NSString *ref = referer.length ? referer : (target.URL.absoluteString ?: @"");
    NSString *safeRef = CKSanitizedReferer(ref, u);
    if (safeRef.length) {
        [req setValue:safeRef forHTTPHeaderField:@"Referer"];
    }
    __weak CKBezelController *wself = self;
    [target startDownloadUsingRequest:req completionHandler:^(WKDownload * _Nullable dl) {
        CKBezelController *st = wself;
        if (!st) return;
        if (!dl) {
            [st emitToast:@"Could not start download" kind:@"error"];
            return;
        }
        [st.downloadMetaMap setObject:@{@"saveAs": @(saveAs), @"referer": safeRef, @"origUrl": urlStr} forKey:dl];
        dl.delegate = st;
    }];
}

- (void)downloadBlobURL:(NSString *)blobUrl onWebView:(WKWebView *)wv referer:(NSString * _Nullable)referer saveAs:(BOOL)saveAs {
    WKFrameInfo *targetFrame = ([wv isKindOfClass:CKWebView.class]) ? ((CKWebView *)wv).ctxFrameInfo : nil;
    NSString *js = @"return (async function(u){const r=await fetch(u);const b=await r.blob();const mime=b.type||'application/octet-stream';if(b.size>104857600)return {tooLarge:true,size:b.size,mime:mime};const ab=await b.arrayBuffer();const bytes=new Uint8Array(ab);let bin='';const chunk=0x8000;for(let i=0;i<bytes.length;i+=chunk){bin+=String.fromCharCode.apply(null,bytes.subarray(i,i+chunk));}return {b64:btoa(bin),mime:mime,size:bytes.length};})(blobUrl);";
    __weak CKBezelController *wself = self;
    [wv callAsyncJavaScript:js arguments:@{@"blobUrl": blobUrl} inFrame:targetFrame inContentWorld:WKContentWorld.pageWorld completionHandler:^(id _Nullable result, NSError * _Nullable err) {
        CKBezelController *st = wself;
        if (!st) return;
        if (err || ![result isKindOfClass:NSDictionary.class]) {
            [st emitToast:@"Could not read blob download" kind:@"error"];
            return;
        }
        if ([result[@"tooLarge"] boolValue]) {
            [st emitToast:@"Blob file is over 100 MB limit" kind:@"error"];
            return;
        }
        NSString *b64 = [result[@"b64"] isKindOfClass:NSString.class] ? result[@"b64"] : @"";
        NSString *mime = [result[@"mime"] isKindOfClass:NSString.class] ? result[@"mime"] : @"";
        BOOL priv = st.privateMode;
        dispatch_async(st.ioQueue, ^{
            @autoreleasepool {
                NSData *data = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
                if (!data) {
                    dispatch_async(dispatch_get_main_queue(), ^{ [wself emitToast:@"Could not decode blob download" kind:@"error"]; });
                    return;
                }
                NSString *ext = @"";
                if ([mime containsString:@"png"]) ext = @".png";
                else if ([mime containsString:@"jpeg"] || [mime containsString:@"jpg"]) ext = @".jpg";
                else if ([mime containsString:@"webp"]) ext = @".webp";
                else if ([mime containsString:@"gif"]) ext = @".gif";
                else if ([mime containsString:@"pdf"]) ext = @".pdf";
                else if ([mime containsString:@"svg"]) ext = @".svg";
                else if ([mime containsString:@"mp4"]) ext = @".mp4";
                else if ([mime containsString:@"webm"]) ext = @".webm";
                NSString *name = [NSString stringWithFormat:@"download%@", ext];
                NSString *dlId = NSUUID.UUID.UUIDString;
                NSString *stagingDir = [CKDownloadStagingRoot(priv) stringByAppendingPathComponent:dlId];
                [NSFileManager.defaultManager createDirectoryAtPath:stagingDir withIntermediateDirectories:YES attributes:nil error:nil];
                NSString *stagedPath = [stagingDir stringByAppendingPathComponent:name];
                if (![data writeToFile:stagedPath atomically:YES]) {
                    [NSFileManager.defaultManager removeItemAtPath:stagingDir error:nil];
                    dispatch_async(dispatch_get_main_queue(), ^{ [wself emitToast:@"Could not save blob download" kind:@"error"]; });
                    return;
                }
                NSUInteger len = data.length;
                dispatch_async(dispatch_get_main_queue(), ^{
                    CKBezelController *st2 = wself;
                    if (!st2) { [NSFileManager.defaultManager removeItemAtPath:stagingDir error:nil]; return; }
                    NSString *safeBlobRef = referer.length ? CKSanitizedReferer(referer, [NSURL URLWithString:referer]) : @"";
                    NSMutableDictionary *rec = [@{
                        @"id": dlId,
                        @"filename": name,
                        @"url": blobUrl,
                        @"origUrl": blobUrl,
                        @"saveAs": @(saveAs),
                        @"referer": safeBlobRef,
                        @"state": @"done",
                        @"path": stagedPath,
                        @"stagingDir": stagingDir,
                        @"receivedBytes": @(len),
                        @"totalBytes": @(len),
                        @"progress": @1.0,
                        @"ts": @((long long)(NSDate.date.timeIntervalSince1970 * 1000.0))
                    } mutableCopy];
                    [st2.downloads insertObject:rec atIndex:0];
                    [st2 trimDownloadsHistory];
                    [st2 finalizeStagedDownloadRecord:rec stagedPath:stagedPath stagingDir:stagingDir forceSaveAs:saveAs];
                });
            }
        });
    }];
}

- (void)presentSavePanelForDownloadRecord:(NSMutableDictionary *)rec sourcePath:(NSString *)srcPath stagingDir:(NSString * _Nullable)stagingDir {
    NSString *name = CKSanitizeDownloadFilename(rec[@"filename"], @"download");
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = name;
    NSString *dlDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
    if ([NSFileManager.defaultManager fileExistsAtPath:dlDir]) {
        panel.directoryURL = [NSURL fileURLWithPath:dlDir isDirectory:YES];
    }
    NSWindow *w = self.bezelWindow ?: NSApp.mainWindow ?: NSApp.keyWindow;
    __weak CKBezelController *wself = self;
    void (^handle)(NSModalResponse) = ^(NSModalResponse r) {
        CKBezelController *st = wself;
        if (!st) return;
        if (r == NSModalResponseOK && panel.URL) {
            NSFileManager *fm = NSFileManager.defaultManager;
            NSURL *srcURL = [NSURL fileURLWithPath:srcPath].URLByStandardizingPath;
            NSURL *dstURL = panel.URL.URLByStandardizingPath;
            NSError *err = nil;
            BOOL dstInStage = NO;
            if (stagingDir.length) {
                NSURL *stageURL = [NSURL fileURLWithPath:stagingDir].URLByResolvingSymlinksInPath.URLByStandardizingPath;
                NSURL *resolvedDst = dstURL.URLByResolvingSymlinksInPath.URLByStandardizingPath;
                id stageId = nil;
                [stageURL getResourceValue:&stageId forKey:NSURLFileResourceIdentifierKey error:nil];
                if (stageId) {
                    NSMutableSet *seen = [NSMutableSet new];
                    NSURL *cur = resolvedDst;
                    while (cur) {
                        id curId = nil;
                        [cur getResourceValue:&curId forKey:NSURLFileResourceIdentifierKey error:nil];
                        if (curId && [curId isEqual:stageId]) { dstInStage = YES; break; }
                        NSString *cp = cur.path;
                        if (!cp.length || [seen containsObject:cp]) break;
                        [seen addObject:cp];
                        NSURL *parent = cur.URLByDeletingLastPathComponent;
                        if (!parent || [parent.path isEqualToString:cp]) break;
                        cur = parent;
                    }
                }
                if (!dstInStage) {
                    NSNumber *caseSens = nil;
                    [stageURL getResourceValue:&caseSens forKey:NSURLVolumeSupportsCaseSensitiveNamesKey error:nil];
                    NSStringCompareOptions cmp = [caseSens boolValue] ? 0 : NSCaseInsensitiveSearch;
                    NSString *stdStage = stageURL.path;
                    NSString *stdDst = resolvedDst.path;
                    if ([stdDst compare:stdStage options:cmp] == NSOrderedSame ||
                        (stdDst.length > stdStage.length && [[stdDst substringToIndex:stdStage.length] compare:stdStage options:cmp] == NSOrderedSame && [stdDst characterAtIndex:stdStage.length] == '/')) {
                        dstInStage = YES;
                    }
                }
            }
            id srcFileId = nil, dstFileId = nil;
            [srcURL getResourceValue:&srcFileId forKey:NSURLFileResourceIdentifierKey error:nil];
            [dstURL getResourceValue:&dstFileId forKey:NSURLFileResourceIdentifierKey error:nil];
            NSNumber *srcCaseSens = nil;
            [srcURL getResourceValue:&srcCaseSens forKey:NSURLVolumeSupportsCaseSensitiveNamesKey error:nil];
            NSStringCompareOptions srcCmp = [srcCaseSens boolValue] ? 0 : NSCaseInsensitiveSearch;
            BOOL sameFile = (srcFileId && dstFileId)
                ? [srcFileId isEqual:dstFileId]
                : ([srcURL.URLByResolvingSymlinksInPath.path compare:dstURL.URLByResolvingSymlinksInPath.path options:srcCmp] == NSOrderedSame);
            BOOL ok = NO;
            if (dstInStage || sameFile) {
                err = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:@{NSLocalizedDescriptionKey: @"Choose a destination outside the temporary download folder"}];
                ok = NO;
            } else if ([fm fileExistsAtPath:dstURL.path]) {
                // Stage short sibling temp file so existing destination is never destroyed if replace fails.
                NSURL *tmpURL = [dstURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:[NSString stringWithFormat:@".ck-%@.tmp", NSUUID.UUID.UUIDString]];
                if ([fm copyItemAtURL:srcURL toURL:tmpURL error:&err]) {
                    ok = [fm replaceItemAtURL:dstURL withItemAtURL:tmpURL backupItemName:nil options:0 resultingItemURL:nil error:&err];
                    if (ok) [fm removeItemAtURL:srcURL error:nil];
                    else [fm removeItemAtURL:tmpURL error:nil];
                }
            } else {
                ok = [fm moveItemAtURL:srcURL toURL:dstURL error:&err];
                if (!ok) {
                    err = nil;
                    ok = [fm copyItemAtURL:srcURL toURL:dstURL error:&err];
                    if (ok) [fm removeItemAtURL:srcURL error:nil];
                }
            }
            if (ok) {
                if (stagingDir.length) [fm removeItemAtPath:stagingDir error:nil];
                rec[@"path"] = dstURL.path;
                rec[@"filename"] = dstURL.lastPathComponent;
                rec[@"state"] = @"done";
                [rec removeObjectForKey:@"error"];
                [rec removeObjectForKey:@"needsSave"];
                [rec removeObjectForKey:@"stagingDir"];
                [st saveDownloads];
                [st emitPartialState:@{@"downloads": [st.downloads copy]}];
                [st emitToast:[NSString stringWithFormat:@"Saved %@", rec[@"filename"]] kind:@"success"];
            } else {
                rec[@"needsSave"] = @YES;
                rec[@"error"] = err.localizedDescription ?: @"Could not save file";
                [st saveDownloads];
                [st emitPartialState:@{@"downloads": [st.downloads copy]}];
                [st emitToast:[NSString stringWithFormat:@"Save failed: %@", rec[@"error"]] kind:@"error"];
            }
        } else {
            if (![rec[@"needsSave"] boolValue]) {
                // User cancelled Save As on a finished staged download; keep file available to save.
                rec[@"needsSave"] = @YES;
                rec[@"error"] = @"Choose Save to pick a destination";
            }
            [st saveDownloads];
            [st emitPartialState:@{@"downloads": [st.downloads copy]}];
        }
    };
    if (w) [panel beginSheetModalForWindow:w completionHandler:handle];
    else handle([panel runModal]);
}

- (void)finalizeStagedDownloadRecord:(NSMutableDictionary *)rec stagedPath:(NSString *)stagedPath stagingDir:(NSString * _Nullable)stagingDir forceSaveAs:(BOOL)forceSaveAs {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *attrs = [fm attributesOfItemAtPath:stagedPath error:nil];
    if (attrs) {
        unsigned long long sz = attrs.fileSize;
        rec[@"receivedBytes"] = @(sz);
        rec[@"totalBytes"] = @(sz);
    }
    rec[@"state"] = @"done";
    rec[@"progress"] = @1.0;

    if (forceSaveAs) {
        rec[@"path"] = stagedPath;
        rec[@"needsSave"] = @YES;
        if (stagingDir.length) rec[@"stagingDir"] = stagingDir;
        [self saveDownloads];
        [self emitPartialState:@{@"downloads": [self.downloads copy]}];
        [self presentSavePanelForDownloadRecord:rec sourcePath:stagedPath stagingDir:stagingDir];
        return;
    }

    NSString *dlDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
    [fm createDirectoryAtPath:dlDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *finalPath = CKUniqueDownloadPath(dlDir, rec[@"filename"]);
    NSError *mvErr = nil;
    BOOL moved = [fm moveItemAtURL:[NSURL fileURLWithPath:stagedPath] toURL:[NSURL fileURLWithPath:finalPath] error:&mvErr];
    if (!moved) {
        NSError *cpErr = nil;
        if ([fm copyItemAtURL:[NSURL fileURLWithPath:stagedPath] toURL:[NSURL fileURLWithPath:finalPath] error:&cpErr]) {
            [fm removeItemAtPath:stagedPath error:nil];
            moved = YES;
        } else {
            mvErr = cpErr ?: mvErr;
        }
    }
    if (moved) {
        if (stagingDir.length) [fm removeItemAtPath:stagingDir error:nil];
        rec[@"path"] = finalPath;
        rec[@"filename"] = finalPath.lastPathComponent;
        [rec removeObjectForKey:@"error"];
        [rec removeObjectForKey:@"needsSave"];
        [rec removeObjectForKey:@"stagingDir"];
        [self saveDownloads];
        [self emitPartialState:@{@"downloads": [self.downloads copy]}];
        [self emitToast:[NSString stringWithFormat:@"Downloaded %@", rec[@"filename"]] kind:@"success"];
    } else {
        // Never lose a completed download if ~/Downloads is blocked by macOS folder permissions.
        rec[@"path"] = stagedPath;
        rec[@"needsSave"] = @YES;
        if (stagingDir.length) rec[@"stagingDir"] = stagingDir;
        rec[@"error"] = @"Downloads folder blocked — click Save";
        [self saveDownloads];
        [self emitPartialState:@{@"downloads": [self.downloads copy]}];
        [self emitToast:@"Downloads access blocked — choose where to save" kind:@"error"];
        [self presentSavePanelForDownloadRecord:rec sourcePath:stagedPath stagingDir:stagingDir];
    }
}

- (void)download:(WKDownload *)download willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request decisionHandler:(void (^)(WKDownloadRedirectPolicy))decisionHandler {
    (void)download; (void)response; (void)request;
    decisionHandler(WKDownloadRedirectPolicyAllow);
}

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response suggestedFilename:(NSString *)suggestedFilename completionHandler:(void (^)(NSURL * _Nullable))completionHandler {
    NSString *dlId = NSUUID.UUID.UUIDString;
    NSString *safe = CKSanitizeDownloadFilename(suggestedFilename, response.suggestedFilename);
    // Stage inside our own cache directory so WebKit Networking never hits Downloads TCC/sandbox-extension failures.
    NSString *stagingDir = [CKDownloadStagingRoot(self.privateMode) stringByAppendingPathComponent:dlId];
    NSError *dirErr = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:stagingDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        [self emitToast:[NSString stringWithFormat:@"Could not create download temp folder: %@", dirErr.localizedDescription ?: @"unknown error"] kind:@"error"];
        completionHandler(nil);
        return;
    }
    NSString *stagedPath = [stagingDir stringByAppendingPathComponent:safe];
    NSDictionary *meta = [self.downloadMetaMap objectForKey:download];
    NSString *origUrl = [meta[@"origUrl"] isKindOfClass:NSString.class] ? meta[@"origUrl"] : @"";
    if (!origUrl.length) origUrl = download.originalRequest.URL.absoluteString ?: @"";
    NSString *refUrl = [meta[@"referer"] isKindOfClass:NSString.class] ? meta[@"referer"] : @"";
    long long expected = response.expectedContentLength > 0 ? response.expectedContentLength : 0;
    BOOL saveAsFlag = [meta[@"saveAs"] boolValue];
    NSMutableDictionary *rec = [@{
        @"id": dlId,
        @"filename": safe,
        @"url": response.URL.absoluteString.length ? response.URL.absoluteString : origUrl,
        @"origUrl": origUrl.length ? origUrl : (response.URL.absoluteString ?: @""),
        @"saveAs": @(saveAsFlag),
        @"referer": refUrl,
        @"state": @"active",
        @"ownerPid": @(getpid()),
        @"path": stagedPath,
        @"stagingDir": stagingDir,
        @"receivedBytes": @0,
        @"totalBytes": @(expected),
        @"progress": @0.0,
        @"ts": @((long long)(NSDate.date.timeIntervalSince1970 * 1000.0))
    } mutableCopy];
    [self.downloads insertObject:rec atIndex:0];
    [self trimDownloadsHistory];
    [self.activeDownloads setObject:rec forKey:download];
    NSProgress *prog = download.progress;
    if (prog) {
        [self.downloadProgressMap setObject:download forKey:prog];
        [prog addObserver:self forKeyPath:@"fractionCompleted" options:NSKeyValueObservingOptionNew context:(__bridge void *)prog];
        [prog addObserver:self forKeyPath:@"completedUnitCount" options:NSKeyValueObservingOptionNew context:(__bridge void *)prog];
    }
    [self saveDownloads];
    [self emitPartialState:@{@"downloads": [self.downloads copy]}];
    [self emitToast:[NSString stringWithFormat:@"Downloading %@", rec[@"filename"]] kind:@"info"];
    completionHandler([NSURL fileURLWithPath:stagedPath isDirectory:NO]);
}

- (void)downloadDidFinish:(WKDownload *)download {
    [self detachDownloadProgress:download];
    NSMutableDictionary *rec = [self.activeDownloads objectForKey:download];
    NSDictionary *meta = [self.downloadMetaMap objectForKey:download];
    BOOL forceSaveAs = [meta[@"saveAs"] boolValue];
    [self.downloadMetaMap removeObjectForKey:download];
    if (rec) {
        NSString *stagedPath = [rec[@"path"] isKindOfClass:NSString.class] ? rec[@"path"] : @"";
        NSString *stagingDir = [rec[@"stagingDir"] isKindOfClass:NSString.class] ? rec[@"stagingDir"] : nil;
        [self.activeDownloads removeObjectForKey:download];
        [self finalizeStagedDownloadRecord:rec stagedPath:stagedPath stagingDir:stagingDir forceSaveAs:forceSaveAs];
    }
}

- (void)finalizeDownload:(WKDownload *)download cancelled:(BOOL)cancelled error:(NSError * _Nullable)error {
    [self detachDownloadProgress:download];
    [self.downloadMetaMap removeObjectForKey:download];
    NSMutableDictionary *rec = [self.activeDownloads objectForKey:download];
    if (!rec) return;
    [self.activeDownloads removeObjectForKey:download];
    NSString *stagingDir = [rec[@"stagingDir"] isKindOfClass:NSString.class] ? rec[@"stagingDir"] : nil;
    if (stagingDir.length) {
        [NSFileManager.defaultManager removeItemAtPath:stagingDir error:nil];
        [rec removeObjectForKey:@"stagingDir"];
    }
    rec[@"state"] = cancelled ? @"cancelled" : @"failed";
    if (!cancelled && error.localizedDescription.length) rec[@"error"] = error.localizedDescription;
    [self saveDownloads];
    [self emitPartialState:@{@"downloads": [self.downloads copy]}];
    if (!cancelled) {
        [self emitToast:[NSString stringWithFormat:@"Download failed: %@", rec[@"filename"]] kind:@"error"];
    }
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData * _Nullable)resumeData {
    (void)resumeData;
    BOOL cancelled = (error.code == NSURLErrorCancelled);
    [self finalizeDownload:download cancelled:cancelled error:error];
}

// ---- Snapshots & Events ----

- (NSDictionary *)tabSnapshot:(CKBezelTab *)t {
    NSURL *u = [NSURL URLWithString:t.url ?: @""];
    NSString *host = u.host ?: @"";
    NSMutableDictionary *d = [@{
        @"id": t.tabId ?: @"",
        @"title": t.title.length ? t.title : (host.length ? host : @"New Tab"),
        @"url": t.url ?: @"about:blank",
        @"host": host,
        @"isStartPage": @(t.isStartPage),
        @"loading": @(t.loading),
        @"progress": @(t.progress),
        @"canGoBack": @(t.webView ? t.webView.canGoBack : NO),
        @"canGoForward": @(t.webView ? t.webView.canGoForward : NO),
        @"favicon": @"",
        @"blockedCount": @(t.blockedCount),
        @"discarded": @(t.lifecycleState == CKTabStateDiscarded),
        @"shieldPaused": @([self isShieldPausedForHost:host]),
        @"shieldNeedsReload": @(t.shieldNeedsReload),
        @"edited": @(t.edited),
        @"darkModeActive": @([self isDarkActiveForHost:host]),
        @"darkModeSiteOff": @(host.length && [self host:host matchesDisabledSet:self.darkDisabledHosts])
    } mutableCopy];
    d[@"installableApp"] = t.installableApp ?: NSNull.null;
    return d;
}

- (void)scheduleDeltaEmitForTab:(CKBezelTab *)tab {
    if (tab.tabId.length) [self.dirtyTabIds addObject:tab.tabId];
    if (self.tabEmitScheduled) return;
    self.tabEmitScheduled = YES;
    __weak CKBezelController *wself = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(50 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (!wself) return;
        wself.tabEmitScheduled = NO;
        NSSet<NSString *> *dirty = [wself.dirtyTabIds copy];
        [wself.dirtyTabIds removeAllObjects];
        if (!wself.readyForEvents) return;
        if (dirty.count == 1) {
            CKBezelTab *single = [wself tabWithId:dirty.anyObject];
            if (single) {
                NSString *json = CKToJSONString(@{@"tabDelta": [wself tabSnapshot:single]});
                bezel_emit_event_to("main", "state", json.UTF8String);
                return;
            }
        }
        NSDictionary *patch = @{@"tabs": [wself tabsSnapshot], @"activeTabId": wself.activeTabId ?: @""};
        NSString *json = CKToJSONString(patch);
        if (![json isEqualToString:wself.lastTabsEmitJSON]) {
            wself.lastTabsEmitJSON = json;
            bezel_emit_event_to("main", "state", json.UTF8String);
        }
    });
}

- (NSArray<NSDictionary *> *)tabsSnapshot {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:self.tabs.count];
    for (CKBezelTab *t in self.tabs) {
        [arr addObject:[self tabSnapshot:t]];
    }
    return arr;
}

- (NSDictionary *)sponsorBlockStateDict {
    char *raw = ck_yt_ffi_sb_state();
    if (!raw) return @{};
    NSData *d = [NSData dataWithBytesNoCopy:raw length:strlen(raw) freeWhenDone:YES];
    id parsed = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : @{};
}

- (void)refreshSponsorBlockAcrossTabsWithStateJSON:(NSString *)stateJSON {
    if (self.shieldRuleList) {
        self.cachedShieldScript = CKShieldUserScriptWithDisabledHosts(self.shieldDisabledHosts);
        for (WKUserContentController *ucc in self.controllerUsers.keyEnumerator.allObjects) {
            [self installUserScriptsOnController:ucc];
        }
    }
    NSString *js = [NSString stringWithFormat:@"try{window.__ckSBRefresh&&window.__ckSBRefresh(%@);}catch(_){}", stateJSON.length ? stateJSON : @"{}"];
    for (CKBezelTab *tab in self.tabs) {
        NSString *host = CKShieldNormalizeHost(tab.webView.URL.host ?: @"");
        if ([host isEqualToString:@"youtube.com"] || [host hasSuffix:@".youtube.com"]) {
            [tab.webView evaluateJavaScript:js completionHandler:nil];
        }
    }
}

- (NSDictionary *)shieldSnapshot {
    return @{
        @"enabled": @(self.shieldEnabled),
        @"desiredEnabled": @(self.pendingShieldHosts != nil || self.shieldEnabled),
        @"active": @(self.shieldRuleList != nil),
        @"status": self.pendingShieldHosts ? @"pending" : self.shieldLastCompileFailed ? @"failed" : self.shieldRuleList ? @"active" : @"off",
        @"ruleCount": @(self.shieldRuleList ? CKShieldRuleCount() + self.shieldDisabledHosts.count : 0),
        @"disabledHosts": [self.shieldDisabledHosts.allObjects sortedArrayUsingSelector:@selector(compare:)],
        @"sponsorblock": [self sponsorBlockStateDict]
    };
}

- (NSDictionary *)darkModeSnapshot {
    return @{
        @"mode": self.darkModeSetting ?: @"auto",
        @"systemDark": @(self.systemIsDark),
        @"effectiveOn": @([self effectiveDarkModeGlobal]),
        @"disabledHosts": [self.darkDisabledHosts.allObjects sortedArrayUsingSelector:@selector(compare:)]
    };
}

- (void)applyFavicon:(NSString *)dataUrl forHost:(NSString *)rawHost {
    NSString *norm = CKFaviconNormalizeHost(rawHost);
    if (!norm.length || !dataUrl.length) return;
    for (CKBezelTab *t in self.tabs) {
        NSURL *tu = [NSURL URLWithString:t.url ?: @""];
        if ([CKFaviconNormalizeHost(tu.host) isEqualToString:norm]) t.favicon = dataUrl;
    }
    // Emit only the tiny delta for this host (~6KB once instead of re-serializing all tabs/bookmarks/history!).
    [self emitPartialState:@{@"faviconDelta": @{norm: dataUrl}}];
}

- (void)prefetchBookmarkFavicons {
    if (self.privateMode || self.selfWebApp) return;
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    NSMutableSet<NSString *> *seenHosts = [NSMutableSet set];
    for (NSDictionary *b in [self.bookmarks copy]) {
        NSString *u = [b[@"url"] isKindOfClass:NSString.class] ? b[@"url"] : @"";
        NSURL *parsed = u.length ? [NSURL URLWithString:u] : nil;
        NSString *norm = CKFaviconNormalizeHost(parsed.host);
        if (!norm.length || [seenHosts containsObject:norm]) continue;
        [seenHosts addObject:norm];
        if (!CKFaviconCachedExactForHost(parsed.host).length) [urls addObject:u];
    }
    NSUInteger histCount = 0;
    for (NSDictionary *h in [self.history copy]) {
        if (histCount >= 24) break;
        NSString *u = [h[@"url"] isKindOfClass:NSString.class] ? h[@"url"] : @"";
        NSURL *parsed = u.length ? [NSURL URLWithString:u] : nil;
        NSString *norm = CKFaviconNormalizeHost(parsed.host);
        if (!norm.length || [seenHosts containsObject:norm]) continue;
        [seenHosts addObject:norm];
        histCount++;
        if (!CKFaviconCachedExactForHost(parsed.host).length) [urls addObject:u];
    }
    __weak CKBezelController *wself = self;
    for (NSString *u in urls) {
        NSURL *parsed = [NSURL URLWithString:u];
        NSString *host = parsed.host;
        if (!host.length) continue;
        CKFaviconPrefetchForURL(u, ^(NSString * _Nullable dataUrl) {
            CKBezelController *st = wself;
            if (st && dataUrl.length) [st applyFavicon:dataUrl forHost:host];
        });
    }
}

- (NSArray<NSDictionary *> *)bookmarksSnapshot {
    return [self.bookmarks copy];
}

- (NSArray<NSDictionary *> *)historySnapshot {
    NSUInteger n = MIN((NSUInteger)80, self.history.count);
    return n > 0 ? [self.history subarrayWithRange:NSMakeRange(0, n)] : @[];
}

- (NSDictionary *)fullSnapshot {
    NSMutableDictionary *m = [@{
        @"version": CKCurrentVersion(),
        @"mode": self.selfWebApp ? @"webapp" : @"browser",
        @"appearance": self.systemIsDark ? @"dark" : @"light",
        @"compact": @(self.compactMode),
        @"fullscreen": @(self.inFullScreen),
        @"windowLights": [self windowLightsMetrics],
        @"privateMode": @(self.privateMode),
        @"homepage": self.homepage ?: @"",
        @"shield": [self shieldSnapshot],
        @"darkMode": [self darkModeSnapshot],
        @"bridge": [self.bridgeState copy],
        @"tabs": [self tabsSnapshot],
        @"activeTabId": self.activeTabId ?: @"",
        @"bookmarks": [self bookmarksSnapshot],
        @"bookmarkFolders": [self.bookmarkFolders copy],
        @"favicons": CKFaviconCacheSnapshot(),
        @"history": [self historySnapshot],
        @"downloads": [self.downloads copy],
        @"webapps": CKWebAppList(),
        @"update": [self.updateState copy],
        @"passwords": @{@"count": @(CKPasswordTotalCount()), @"passkeys": @(CKPasskeyCount()), @"icloud": CKPasskeyProvisioningStatus()},
        @"occluded": @(self.windowOccluded),
        @"lowPower": @(self.lowPowerMode),
        @"reduceTransparency": @(self.reduceTransparency),
        @"perf": @{
            @"metal": @(CKMetalIsAvailable()),
            @"metalDevice": CKMetalDeviceName() ?: @"",
            @"hwDecode": CKHardwareDecodeCapabilities() ?: @{}
        }
    } mutableCopy];
    if (self.selfWebApp) m[@"webapp"] = self.selfWebApp;
    return m;
}

- (void)emitPartialState:(NSDictionary *)patch {
    if (!self.readyForEvents) return;
    NSString *json = CKToJSONString(patch);
    bezel_emit_event_to("main", "state", json.UTF8String);
}

- (void)emitToast:(NSString *)msg kind:(NSString *)kind {
    if (!self.readyForEvents) return;
    NSString *json = CKToJSONString(@{@"message": msg, @"kind": kind ?: @"info"});
    bezel_emit_event_to("main", "toast", json.UTF8String);
}

- (void)openURLInMainClackium:(NSString *)urlStr {
    if (!urlStr.length) return;
    NSString *appPath = @"/Applications/Clackium.app";
    if ([NSFileManager.defaultManager fileExistsAtPath:appPath]) {
        NSTask *t = [NSTask new];
        t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
        t.arguments = @[@"-a", appPath, urlStr];
        if ([t launchAndReturnError:nil]) return;
    }
    NSURL *u = [NSURL URLWithString:urlStr];
    if (u) [[NSWorkspace sharedWorkspace] openURL:u];
}

// ---- Apple Event URL Handler (Default Browser Support) ----

- (void)handleGetURLEvent:(NSAppleEventDescriptor *)event withReplyEvent:(NSAppleEventDescriptor *)reply {
    NSString *urlStr = [[event paramDescriptorForKeyword:keyDirectObject] stringValue];
    if (!urlStr.length) return;
    if (!self.initialized) {
        self.pendingOpenURL = urlStr;
        return;
    }
    // Dismiss any open overlay/modal so the opened link is immediately visible & interactive
    if (self.overlayOpen) {
        self.overlayOpen = NO;
        self.edgePeekSent = NO;
        self.edgeBarSent = NO;
        [self updateZOrder];
        if (self.readyForEvents) bezel_emit_event_to("main", "edge", "{\"kind\":\"dismiss\"}");
    }
    // Reuse a solitary untouched Start Page tab instead of leaving a blank tab behind
    CKBezelTab *only = (self.tabs.count == 1) ? self.tabs.firstObject : nil;
    if (only.isStartPage && !only.loading) {
        NSString *resolved = CKResolveInputURL(urlStr);
        only.url = resolved;
        only.loading = YES;
        only.progress = 0.12;
        NSURL *u = [NSURL URLWithString:resolved];
        if (u) {
            [self loadBrowserURL:u inTab:only];
        }
        [self selectTab:only.tabId];
    } else {
        [self createTabWithURL:urlStr select:YES];
    }
    self.canvasVisible = YES;
    [self applyContainerLayout];
    [self emitPartialState:@{@"tabs": [self tabsSnapshot], @"activeTabId": self.activeTabId ?: @""}];
    [self.bezelWindow makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

// ---- Composite Window Capture (Bezel Chrome + Live Webpage WKWebView) ----

- (void)captureCompositeToPath:(NSString *)outPath ticket:(uint64_t)ticket {
    WKWebView *chrome = [self resolveChromeWebView];
    if (!chrome || !self.bezelWindow) {
        bezel_ipc_reject(ticket, "window not ready");
        return;
    }
    // Freeze immutable geometry and tab identity before async snapshots
    CGSize capSize = self.bezelWindow.contentView.bounds.size;
    CGRect capLayout = self.layoutRect;
    CGFloat scale = self.bezelWindow.backingScaleFactor;
    if (scale <= 0) scale = 2.0;
    CGFloat capRadius = self.layoutRadius * scale;
    BOOL capOverlay = self.overlayOpen;
    BOOL capDark = self.systemIsDark;
    CKBezelTab *tab = [self activeTab];
    NSString *capTabId = [tab.tabId copy];
    NSUInteger capNavGen = tab ? tab.navGen : 0;
    BOOL hasPage = (self.canvasVisible && !self.pageContainer.hidden && tab && tab.webView && capLayout.size.width > 10 && capLayout.size.height > 10);

    WKSnapshotConfiguration *chromeConf = [WKSnapshotConfiguration new];
    chromeConf.afterScreenUpdates = YES;
    [chrome takeSnapshotWithConfiguration:chromeConf completionHandler:^(NSImage * _Nullable chromeImg, NSError * _Nullable err) {
        (void)err;
        if (!chromeImg) {
            bezel_ipc_reject(ticket, "chrome snapshot failed");
            return;
        }
        void (^finish)(NSImage * _Nullable) = ^(NSImage * _Nullable pageImg) {
            CGImageRef chromeCG = [chromeImg CGImageForProposedRect:NULL context:nil hints:nil];
            CGImageRef pageCG = pageImg ? [pageImg CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
            if (chromeCG) CGImageRetain(chromeCG);
            if (pageCG) CGImageRetain(pageCG);
            NSString *pathCopy = [outPath copy];
            dispatch_async(self.captureQueue, ^{
                @autoreleasepool {
                    size_t pw = (size_t)MAX(1, llround(capSize.width * scale));
                    size_t ph = (size_t)MAX(1, llround(capSize.height * scale));
                    CGRect pagePx = CGRectMake(capLayout.origin.x * scale, capLayout.origin.y * scale,
                                               capLayout.size.width * scale, capLayout.size.height * scale);
                    CGImageRef finalCG = NULL;
                    if (chromeCG) {
                        finalCG = CKMetalCompositeLayers(pageCG, pagePx, chromeCG, pw, ph, (float)capRadius, capDark, capOverlay);
                    }
                    if (!finalCG) {
                        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                        CGContextRef cg = CGBitmapContextCreate(NULL, pw, ph, 8, pw * 4, cs,
                            (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                        if (cg) {
                            CGContextSetInterpolationQuality(cg, kCGInterpolationHigh);
                            if (capDark) CGContextSetRGBFillColor(cg, 0.085, 0.090, 0.115, 1.0);
                            else CGContextSetRGBFillColor(cg, 0.925, 0.935, 0.955, 1.0);
                            CGContextFillRect(cg, CGRectMake(0, 0, pw, ph));
                            CGRect pageFlip = CGRectMake(pagePx.origin.x, (CGFloat)ph - pagePx.origin.y - pagePx.size.height, pagePx.size.width, pagePx.size.height);
                            if (!capOverlay) {
                                if (chromeCG) CGContextDrawImage(cg, CGRectMake(0, 0, pw, ph), chromeCG);
                                if (pageCG) {
                                    CGContextSaveGState(cg);
                                    CGPathRef rpath = CGPathCreateWithRoundedRect(pageFlip, capRadius, capRadius, NULL);
                                    CGContextAddPath(cg, rpath); CGContextClip(cg); CGPathRelease(rpath);
                                    CGContextDrawImage(cg, pageFlip, pageCG);
                                    CGContextRestoreGState(cg);
                                }
                            } else {
                                if (pageCG) {
                                    CGContextSaveGState(cg);
                                    CGPathRef rpath = CGPathCreateWithRoundedRect(pageFlip, capRadius, capRadius, NULL);
                                    CGContextAddPath(cg, rpath); CGContextClip(cg); CGPathRelease(rpath);
                                    CGContextDrawImage(cg, pageFlip, pageCG);
                                    CGContextRestoreGState(cg);
                                }
                                if (chromeCG) CGContextDrawImage(cg, CGRectMake(0, 0, pw, ph), chromeCG);
                            }
                            finalCG = CGBitmapContextCreateImage(cg);
                            CGContextRelease(cg);
                        }
                        CGColorSpaceRelease(cs);
                    }
                    BOOL ok = NO;
                    if (finalCG) {
                        NSString *tmpPath = [pathCopy stringByAppendingFormat:@".tmp-%u", arc4random()];
                        NSURL *tmpURL = [NSURL fileURLWithPath:tmpPath];
                        CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)tmpURL,
                            (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
                        if (dest) {
                            CGImageDestinationAddImage(dest, finalCG, NULL);
                            ok = CGImageDestinationFinalize(dest);
                            CFRelease(dest);
                        }
                        if (ok) {
                            if (rename(tmpPath.fileSystemRepresentation, pathCopy.fileSystemRepresentation) != 0) {
                                ok = NO;
                                unlink(tmpPath.fileSystemRepresentation);
                            }
                        } else {
                            unlink(tmpPath.fileSystemRepresentation);
                        }
                        CGImageRelease(finalCG);
                    }
                    if (chromeCG) CGImageRelease(chromeCG);
                    if (pageCG) CGImageRelease(pageCG);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (ok) {
                            NSString *res = CKToJSONString(@{@"ok": @YES, @"path": pathCopy});
                            bezel_ipc_resolve(ticket, res.UTF8String);
                        } else {
                            bezel_ipc_reject(ticket, "failed writing composite PNG");
                        }
                    });
                }
            });
        };

        if (hasPage) {
            if (!tab.webView || ![self.activeTabId isEqualToString:capTabId] || tab.navGen != capNavGen) {
                bezel_ipc_reject(ticket, "active tab changed during capture");
                return;
            }
            WKSnapshotConfiguration *pConf = [WKSnapshotConfiguration new];
            pConf.afterScreenUpdates = YES;
            [tab.webView takeSnapshotWithConfiguration:pConf completionHandler:^(NSImage * _Nullable pageImg, NSError * _Nullable perr) {
                (void)perr;
                if (!pageImg || ![self.activeTabId isEqualToString:capTabId] || tab.navGen != capNavGen) {
                    bezel_ipc_reject(ticket, "page snapshot failed or tab changed");
                    return;
                }
                finish(pageImg);
            }];
        } else {
            finish(nil);
        }
    }];
}

// ---- IPC Dispatcher ----

- (NSString *)resolveInitialURL {
    NSString *initialUrl = self.pendingOpenURL;
    if (!initialUrl.length && self.selfWebApp) {
        initialUrl = self.selfWebApp[@"url"];
    }
    if (!initialUrl.length) {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        for (NSUInteger i = 1; i < args.count; i++) {
            NSString *a = args[i];
            if ([a hasPrefix:@"http://"] || [a hasPrefix:@"https://"] || [a hasPrefix:@"file://"]) {
                initialUrl = a;
                break;
            }
        }
    }
    if (initialUrl.length) return initialUrl;
    if (!self.privateMode) {
        NSString *hp = [self.homepage stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (hp.length && ![hp.lowercaseString isEqualToString:@"start"] && ![hp.lowercaseString isEqualToString:@"about:blank"]) return hp;
    }
    return @"about:blank";
}

- (void)prewarmShieldAndBoot {
    // Kick off shared Shield DFA lookup at t = 0 ms, in parallel with NSWindow & chrome WebView creation.
    if (self.shieldEnabled) {
        [self applyShieldPolicyEnabled:YES disabledHosts:self.shieldDisabledHosts];
    } else {
        self.shieldLookupDone = YES;
    }
    __weak CKBezelController *wself = self;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    self.winBecomeObserver = [nc addObserverForName:NSWindowDidBecomeKeyNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        [wself tryEarlyBoot];
    }];
    self.winUpdateObserver = [nc addObserverForName:NSWindowDidUpdateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        [wself tryEarlyBoot];
    }];
    dispatch_async(dispatch_get_main_queue(), ^{ [wself tryEarlyBoot]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{ [wself tryEarlyBoot]; });
    if (!self.selfWebApp) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2500 * NSEC_PER_MSEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSString *curVer = CKCurrentVersion();
            if (!curVer.length) return;
            BOOL needsRefresh = NO;
            for (NSDictionary *w in CKWebAppList()) {
                NSString *ap = [w[@"appPath"] isKindOfClass:NSString.class] ? w[@"appPath"] : @"";
                if (!ap.length || ![NSFileManager.defaultManager fileExistsAtPath:ap]) continue;
                NSDictionary *pl = [NSDictionary dictionaryWithContentsOfFile:[ap stringByAppendingPathComponent:@"Contents/Info.plist"]];
                NSString *wv = [pl[@"CFBundleShortVersionString"] isKindOfClass:NSString.class] ? pl[@"CFBundleShortVersionString"] : @"";
                if (![wv isEqualToString:curVer]) { needsRefresh = YES; break; }
            }
            if (needsRefresh) { (void)CKWebAppRefreshAll(); }
        });
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2500 * NSEC_PER_MSEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSDictionary *appPl = [NSDictionary dictionaryWithContentsOfFile:@"/Applications/Clackium.app/Contents/Info.plist"];
            NSString *hostVer = [appPl[@"CFBundleShortVersionString"] isKindOfClass:NSString.class] ? appPl[@"CFBundleShortVersionString"] : @"";
            NSString *selfVer = CKCurrentVersion();
            if (hostVer.length && selfVer.length && ![hostVer isEqualToString:selfVer]) {
                (void)CKWebAppRefreshAll();
            }
        });
    }
}

- (void)tryEarlyBoot {
    if (self.earlyBootStarted) return;
    NSWindow *win = NSApp.mainWindow ?: NSApp.keyWindow ?: NSApp.windows.firstObject;
    if (!win) return;
    self.earlyBootStarted = YES;
    self.initialized = YES;
    if (self.winBecomeObserver) { [NSNotificationCenter.defaultCenter removeObserver:self.winBecomeObserver]; self.winBecomeObserver = nil; }
    if (self.winUpdateObserver) { [NSNotificationCenter.defaultCenter removeObserver:self.winUpdateObserver]; self.winUpdateObserver = nil; }

    [self attachToBezelWindow];
    NSString *initialUrl = [self resolveInitialURL];
    BOOL isStartPage = [initialUrl isEqualToString:@"about:blank"];
    self.canvasVisible = !isStartPage;
    [self applyContainerLayout];
    [self logBoot:@"window_attached"];

    NSString *host = [NSURL URLWithString:CKResolveInputURL(initialUrl)].host;
    BOOL jarNeedsImport = (!self.privateMode && self.lastJarMtime > self.lastImportedJarMtime + 0.1);
    __weak CKBezelController *wself = self;
    __block BOOL launched = NO;
    void (^openInitial)(void) = ^{
        CKBezelController *st = wself;
        if (!st || launched) return;
        launched = YES;
        if (st.tabs.count == 0) {
            [st logBoot:@"load_start"];
            [st createTabWithURL:initialUrl select:YES];
            if (st.readyForEvents) {
                [st emitPartialState:@{@"tabs": [st tabsSnapshot], @"activeTabId": st.activeTabId ?: @""}];
            }
        }
        [st startBridgeWatcher];
        if (!st.selfWebApp && !st.privateMode) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [wself prefetchBookmarkFavicons];
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                if ([wself.updateState[@"autoUpdate"] boolValue]) [wself runUpdateCheckForce:NO ticket:0];
            });
        }
    };
    // Chrome and blank pages need not wait. loadBrowserURL gates every cold remote load.
    if (jarNeedsImport && !isStartPage) {
        [self importCookiesForPriorityHost:host overwriting:YES done:^{
            CKBezelController *st = wself;
            if (!st) return;
            [st logBoot:@"priority_cookies"];
            if (st.selfWebApp) {
                st.lastImportedJarMtime = st.lastJarMtime;
                [st saveSettings];
            } else {
                // Trickle-import remaining browser cookies after first paint completes.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [wself importCookiesOverwriting:YES done:^{
                        wself.lastImportedJarMtime = wself.lastJarMtime;
                        [wself saveSettings];
                    }];
                });
            }
            openInitial();
        }];
    } else {
        openInitial();
        if (jarNeedsImport && isStartPage) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [wself importCookiesOverwriting:YES done:^{
                    wself.lastImportedJarMtime = wself.lastJarMtime;
                    [wself saveSettings];
                }];
            });
        }
    }
}

- (void)runUpdateCheckForce:(BOOL)force ticket:(uint64_t)ticket {
    self.updateState[@"checking"] = @YES;
    if (force) {
        self.updateState[@"error"] = @"";
        [self emitPartialState:@{@"update": [self.updateState copy]}];
    }
    __weak CKBezelController *wself = self;
    CKUpdaterCheckLatest(CKDefaultRepo, CKCurrentVersion(), force, ^(NSDictionary *res) {
        CKBezelController *st = wself;
        if (!st) return;
        st.updateState[@"checking"] = @NO;
        st.updateState[@"available"] = res[@"available"] ?: @NO;
        st.updateState[@"latest"] = res[@"latest"] ?: CKCurrentVersion();
        st.updateState[@"notes"] = res[@"notes"] ?: @"";
        st.updateState[@"status"] = res[@"status"] ?: @"Up to date";
        [st emitPartialState:@{@"update": [st.updateState copy]}];
        if (ticket) {
            bezel_ipc_resolve(ticket, CKToJSONString(@{@"ok": @YES, @"update": [st.updateState copy]}).UTF8String);
        }
    });
}

- (char * _Nullable)handleIPC:(NSString *)cmd payload:(NSDictionary *)p {
    if ([cmd isEqualToString:@"native.init"]) {
        [self logBoot:@"native_init"];
        [self attachToBezelWindow];
        self.readyForEvents = YES;
        if (!self.earlyBootStarted) {
            [self tryEarlyBoot];
        }
        return CKDupJSON([self fullSnapshot]);
    }

    if ([cmd isEqualToString:@"native.layout"]) {
        [self attachToBezelWindow];
        self.layoutRect = CGRectMake([p[@"x"] doubleValue], [p[@"y"] doubleValue], [p[@"width"] doubleValue], [p[@"height"] doubleValue]);
        if (p[@"radius"] != nil) self.layoutRadius = [p[@"radius"] doubleValue];
        // A layout report can still describe the previously selected tab.
        CKBezelTab *active = [self activeTab];
        self.canvasVisible = active && !active.isStartPage;
        [self applyContainerLayout];
        return CKDupJSON(@{@"ok": @YES});
    }

    if ([cmd isEqualToString:@"native.overlay"]) {
        self.overlayOpen = [p[@"open"] boolValue];
        self.overlayModal = (p[@"modal"] != nil) ? [p[@"modal"] boolValue] : self.overlayOpen;
        self.overlayFindOpen = [p[@"find"] boolValue];
        NSMutableArray<NSValue *> *rects = [NSMutableArray array];
        if ([p[@"rects"] isKindOfClass:NSArray.class]) {
            for (id item in (NSArray *)p[@"rects"]) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *rd = (NSDictionary *)item;
                CGRect r = CGRectMake([rd[@"x"] doubleValue], [rd[@"y"] doubleValue], [rd[@"w"] doubleValue], [rd[@"h"] doubleValue]);
                if (r.size.width > 1.0 && r.size.height > 1.0) [rects addObject:[NSValue valueWithRect:r]];
            }
        }
        self.overlayRects = [rects copy];
        if (!self.overlayOpen) {
            self.edgePeekSent = NO;
            self.edgeBarSent = NO;
            self.overlayModal = NO;
            self.overlayFindOpen = NO;
            self.overlayRects = @[];
            [self syncTrafficLightVisibility];
        } else if (p[@"peek"] != nil && ![p[@"peek"] boolValue] && self.edgePeekSent) {
            self.edgePeekSent = NO;
            [self syncTrafficLightVisibility];
        }
        [self updateZOrder];
        return CKDupJSON(@{@"ok": @YES});
    }

    if ([cmd isEqualToString:@"native.tab"]) {
        NSString *op = p[@"op"] ?: @"";
        if ([op isEqualToString:@"new"]) {
            NSString *url = [p[@"url"] isKindOfClass:NSString.class] ? p[@"url"] : @"about:blank";
            [self createTabWithURL:url select:YES];
        } else if ([op isEqualToString:@"select"]) {
            [self selectTab:p[@"id"]];
        } else if ([op isEqualToString:@"close"]) {
            [self closeTab:p[@"id"] ?: self.activeTabId];
        } else if ([op isEqualToString:@"duplicate"]) {
            CKBezelTab *t = [self tabWithId:p[@"id"]] ?: [self activeTab];
            if (t) [self createTabWithURL:t.url ?: @"about:blank" select:YES];
        } else if ([op isEqualToString:@"devtools"]) {
            CKBezelTab *t = [self activeTab];
            if (t && [t.webView respondsToSelector:NSSelectorFromString(@"_inspector")]) {
                #pragma clang diagnostic push
                #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                id insp = [t.webView performSelector:NSSelectorFromString(@"_inspector")];
                if (insp && [insp respondsToSelector:NSSelectorFromString(@"show")]) {
                    [insp performSelector:NSSelectorFromString(@"show")];
                }
                #pragma clang diagnostic pop
            }
        } else if ([op isEqualToString:@"find"]) {
            CKBezelTab *t = [self activeTab];
            NSString *q = [p[@"query"] isKindOfClass:NSString.class] ? p[@"query"] : @"";
            BOOL back = [p[@"backwards"] boolValue];
            if (t && q.length) {
                WKFindConfiguration *fc = [WKFindConfiguration new];
                fc.backwards = back;
                fc.wraps = YES;
                [t.webView findString:q withConfiguration:fc completionHandler:^(WKFindResult *r) {}];
            }
        } else if ([op isEqualToString:@"zoom"]) {
            CKBezelTab *t = [self activeTab];
            NSString *dir = [p[@"dir"] isKindOfClass:NSString.class] ? p[@"dir"] : @"reset";
            if (t && t.webView) {
                CGFloat z = t.webView.pageZoom;
                if ([dir isEqualToString:@"in"]) z = MIN(3.0, z + 0.1);
                else if ([dir isEqualToString:@"out"]) z = MAX(0.5, z - 0.1);
                else z = 1.0;
                t.webView.pageZoom = z;
                [self emitToast:[NSString stringWithFormat:@"Zoom %d%%", (int)llround(z * 100.0)] kind:@"info"];
            }
        } else if ([op isEqualToString:@"print"]) {
            CKBezelTab *t = [self activeTab];
            if (t && t.webView && self.bezelWindow) {
                NSPrintInfo *pi = [NSPrintInfo.sharedPrintInfo copy];
                pi.horizontalPagination = NSPrintingPaginationModeFit;
                pi.verticalPagination = NSPrintingPaginationModeAutomatic;
                NSPrintOperation *op = [t.webView printOperationWithPrintInfo:pi];
                [op runOperationModalForWindow:self.bezelWindow delegate:nil didRunSelector:NULL contextInfo:NULL];
            }
        }
        return CKDupJSON(@{@"tabs": [self tabsSnapshot], @"activeTabId": self.activeTabId ?: @""});
    }

    if ([cmd isEqualToString:@"native.nav"]) {
        NSString *op = p[@"op"] ?: @"";
        CKBezelTab *t = [self tabWithId:p[@"tabId"]] ?: [self activeTab];
        if ([op isEqualToString:@"openExternal"]) {
            NSString *u = [p[@"url"] isKindOfClass:NSString.class] ? p[@"url"] : (t.url ?: @"");
            if (u.length) [self openURLInMainClackium:u];
            return CKDupJSON(@{@"ok": @YES});
        }
        if (!t) return CKDupJSON(@{@"ok": @NO});
        if ([op isEqualToString:@"go"]) {
            NSString *resolved = CKResolveInputURL(p[@"url"] ?: @"");
            BOOL fromBlank = t.isStartPage || !t.pageReady;
            t.url = resolved;
            t.installableApp = nil;
            NSURL *u = [NSURL URLWithString:resolved];
            if (u) {
                if ([resolved isEqual:@"about:blank"]) t.title = resolved;
                t.loading = YES;
                t.progress = 0.08;
                [self beginNavigationVeilForWebView:t.webView hideContent:fromBlank scheduleSafety:NO];
                [self loadBrowserURL:u inTab:t];
            }
        } else if ([op isEqualToString:@"back"]) {
            if (t.webView.canGoBack) [t.webView goBack];
        } else if ([op isEqualToString:@"forward"]) {
            if (t.webView.canGoForward) [t.webView goForward];
        } else if ([op isEqualToString:@"reload"]) {
            [t.webView reload];
        } else if ([op isEqualToString:@"stop"]) {
            if (t.waitingForShield) {
                t.waitingForShield = nil;
                t.loading = NO;
                t.url = t.webView.URL.absoluteString ?: @"about:blank";
            }
            [t.webView stopLoading];
        }
        return CKDupJSON(@{@"tabs": [self tabsSnapshot], @"activeTabId": self.activeTabId ?: @""});
    }

    if ([cmd isEqualToString:@"native.shield"]) {
        NSString *op = p[@"op"] ?: @"";
        NSSet *desired = self.pendingShieldHosts ?: self.shieldDisabledHosts;
        BOOL enabled = self.pendingShieldHosts != nil || self.shieldEnabled;
        if ([op isEqual:@"toggleGlobal"]) {
            [self applyShieldPolicyEnabled:!enabled disabledHosts:desired];
        } else if ([op isEqual:@"toggleSite"]) {
            NSString *h = CKShieldNormalizeHost(p[@"host"] ?: [NSURL URLWithString:[self activeTab].url ?: @""].host ?: @"");
            if (h.length) {
                NSMutableSet *hosts = [desired mutableCopy];
                [self toggleException:h inSet:hosts];
                [self applyShieldPolicyEnabled:enabled disabledHosts:hosts];
            }
        } else if ([op isEqual:@"toggleSponsorBlock"] || [op isEqual:@"setSponsorBlockEnabled"] ||
                   [op isEqual:@"setSponsorCategory"] || [op isEqual:@"setSponsorNotice"] ||
                   [op isEqual:@"setAutoRefreshRules"] || [op isEqual:@"clearSponsorCache"]) {
            NSData *pd = [NSJSONSerialization dataWithJSONObject:p options:0 error:nil];
            NSString *ps = pd ? [[NSString alloc] initWithData:pd encoding:NSUTF8StringEncoding] : @"{}";
            char *raw = ck_yt_ffi_sb_update(ps.UTF8String);
            NSString *stateStr = raw ? [[NSString alloc] initWithBytesNoCopy:raw length:strlen(raw) encoding:NSUTF8StringEncoding freeWhenDone:YES] : @"{}";
            [self refreshSponsorBlockAcrossTabsWithStateJSON:stateStr];
        } else if ([op isEqual:@"refreshYoutubeRules"]) {
            __weak CKBezelController *wself = self;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                char *raw = ck_yt_ffi_sb_update("{\"op\":\"refreshYoutubeRules\"}");
                NSString *stateStr = raw ? [[NSString alloc] initWithBytesNoCopy:raw length:strlen(raw) encoding:NSUTF8StringEncoding freeWhenDone:YES] : @"{}";
                dispatch_async(dispatch_get_main_queue(), ^{
                    CKBezelController *st = wself;
                    if (!st) return;
                    [st refreshSponsorBlockAcrossTabsWithStateJSON:stateStr];
                    [st emitPartialState:@{@"shield": [st shieldSnapshot]}];
                    [st emitToast:@"YouTube ad rules updated" kind:@"info"];
                });
            });
        }
        return CKDupJSON(@{@"shield": [self shieldSnapshot], @"tabs": [self tabsSnapshot]});
    }

    if ([cmd isEqualToString:@"native.darkmode"]) {
        NSString *op = p[@"op"] ?: @"";
        if ([op isEqualToString:@"setMode"]) {
            NSString *m = p[@"mode"];
            if ([m isEqualToString:@"auto"] || [m isEqualToString:@"on"] || [m isEqualToString:@"off"]) {
                self.darkModeSetting = m;
                if (!self.privateMode) {
                    self.darkSettingsWriteInFlight++;
                    __weak CKBezelController *wself = self;
                    [self saveSettingsWithCompletion:^{
                        CKBezelController *st = wself;
                        if (!st) return;
                        st.darkSettingsWriteInFlight = MAX(0, st.darkSettingsWriteInFlight - 1);
                        [st broadcastDarkModeSettingsChanged];
                    }];
                }
                [self refreshDarkModeAcrossTabsForce:YES];
            }
        } else if ([op isEqualToString:@"toggleSite"]) {
            NSString *h = CKShieldNormalizeHost(p[@"host"] ?: [NSURL URLWithString:[self activeTab].url ?: @""].host ?: @"");
            if (h.length) {
                [self toggleException:h inSet:self.darkDisabledHosts];
                if (!self.privateMode) {
                    self.darkSettingsWriteInFlight++;
                    __weak CKBezelController *wself = self;
                    [self saveSettingsWithCompletion:^{
                        CKBezelController *st = wself;
                        if (!st) return;
                        st.darkSettingsWriteInFlight = MAX(0, st.darkSettingsWriteInFlight - 1);
                        [st broadcastDarkModeSettingsChanged];
                    }];
                }
                [self refreshDarkModeAcrossTabsForce:YES];
            }
        } else if ([op isEqualToString:@"removeSite"]) {
            NSString *raw = [p[@"host"] isKindOfClass:NSString.class] ? p[@"host"] : @"";
            NSString *norm = CKShieldNormalizeHost(raw);
            NSString *trimmed = [[raw lowercaseString] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            BOOL removed = NO;
            if (trimmed.length && [self.darkDisabledHosts containsObject:trimmed]) {
                [self.darkDisabledHosts removeObject:trimmed];
                removed = YES;
            } else if (norm.length && [self.darkDisabledHosts containsObject:norm]) {
                [self.darkDisabledHosts removeObject:norm];
                removed = YES;
            }
            if (removed) {
                if (!self.privateMode) {
                    self.darkSettingsWriteInFlight++;
                    __weak CKBezelController *wself = self;
                    [self saveSettingsWithCompletion:^{
                        CKBezelController *st = wself;
                        if (!st) return;
                        st.darkSettingsWriteInFlight = MAX(0, st.darkSettingsWriteInFlight - 1);
                        [st broadcastDarkModeSettingsChanged];
                    }];
                }
                [self refreshDarkModeAcrossTabsForce:YES];
            }
        }
        return CKDupJSON(@{@"darkMode": [self darkModeSnapshot], @"tabs": [self tabsSnapshot]});
    }

    if ([cmd isEqualToString:@"native.bridge"]) {
        NSString *op = p[@"op"] ?: @"status";
        if ([op isEqualToString:@"revealExtension"]) {
            NSString *extPath = CKFindExtensionPath();
            [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:extPath]]];
            return CKDupJSON(@{@"ok": @YES, @"path": extPath});
        }
        if ([op isEqualToString:@"copyExtensionsUrl"]) {
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:@"chrome://extensions" forType:NSPasteboardTypeString];
            [self emitToast:@"Copied chrome://extensions to clipboard" kind:@"info"];
            return CKDupJSON(@{@"ok": @YES});
        }
        uint64_t ticket = bezel_ipc_defer();
        if ([op isEqualToString:@"sync"]) {
            self.bridgeState[@"syncing"] = @YES;
            [self emitPartialState:@{@"bridge": [self.bridgeState copy]}];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                int rc = -1;
                NSString *errStr = @"";
                if ([self.bridgeState[@"connected"] boolValue]) {
                    NSTask *t = [NSTask new];
                    t.executableURL = [NSURL fileURLWithPath:CKFindClackiumCLI()];
                    t.arguments = @[@"bridge", @"sync", @"--via", @"extension"];
                    NSPipe *outP = [NSPipe pipe], *errP = [NSPipe pipe];
                    t.standardOutput = outP; t.standardError = errP;
                    if ([t launchAndReturnError:nil]) {
                        NSData *ed = [errP.fileHandleForReading readDataToEndOfFile];
                        [t waitUntilExit];
                        rc = t.terminationStatus;
                        errStr = ed.length ? [[NSString alloc] initWithData:ed encoding:NSUTF8StringEncoding] : @"";
                    }
                }
                NSString *toastMsg = @"Synced Chrome logins";
                if (rc != 0) {
                    NSDictionary *offRes = CKImportChromeCookiesOffline(CKJarPath());
                    if ([offRes[@"ok"] boolValue]) {
                        rc = 0;
                        errStr = @"";
                        toastMsg = [NSString stringWithFormat:@"Imported %@ Chrome logins locally (Chrome not needed)", offRes[@"pulled"] ?: @0];
                    } else if (!errStr.length) {
                        errStr = offRes[@"error"] ?: @"Could not import Chrome logins";
                    }
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.bridgeState[@"syncing"] = @NO;
                    self.bridgeState[@"lastError"] = (rc == 0) ? @"" : [errStr stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                    [self importCookiesOverwriting:YES done:^{
                        NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:CKJarPath() error:nil];
                        self.lastJarMtime = [a.fileModificationDate timeIntervalSince1970];
                        self.lastImportedJarMtime = self.lastJarMtime;
                        [self saveSettings];
                        [self pollBridgeStatusAsync:^{
                            if (rc == 0) {
                                [[self activeTab].webView reload];
                                [self emitToast:toastMsg kind:@"success"];
                            }
                            NSString *json = CKToJSONString(@{@"ok": @(rc == 0), @"bridge": [self.bridgeState copy]});
                            bezel_ipc_resolve(ticket, json.UTF8String);
                        }];
                    }];
                });
            });
            return NULL;
        }
        if ([op isEqualToString:@"installHost"]) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSTask *t = [NSTask new];
                t.executableURL = [NSURL fileURLWithPath:CKFindClackiumCLI()];
                t.arguments = @[@"bridge", @"install-host", @"--browser", @"all"];
                t.standardOutput = [NSPipe pipe]; t.standardError = [NSPipe pipe];
                [t launchAndReturnError:nil];
                [t waitUntilExit];
                BOOL ok = (t.terminationStatus == 0);
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self pollBridgeStatusAsync:^{
                        NSString *json = CKToJSONString(@{@"ok": @(ok), @"bridge": [self.bridgeState copy]});
                        bezel_ipc_resolve(ticket, json.UTF8String);
                    }];
                });
            });
            return NULL;
        }
        [self pollBridgeStatusAsync:^{
            NSString *json = CKToJSONString(@{@"ok": @YES, @"bridge": [self.bridgeState copy]});
            bezel_ipc_resolve(ticket, json.UTF8String);
        }];
        return NULL;
    }

    if ([cmd isEqualToString:@"native.webapp"]) {
        NSString *op = p[@"op"] ?: @"list";
        if ([op isEqualToString:@"list"]) {
            return CKDupJSON(@{@"ok": @YES, @"webapps": CKWebAppList()});
        }
        if ([op isEqualToString:@"open"]) {
            BOOL ok = CKWebAppOpen(p[@"id"] ?: p[@"name"] ?: @"");
            return CKDupJSON(@{@"ok": @(ok)});
        }
        if ([op isEqualToString:@"reveal"]) {
            BOOL ok = CKWebAppReveal(p[@"id"] ?: p[@"name"] ?: @"");
            return CKDupJSON(@{@"ok": @(ok)});
        }
        if ([op isEqualToString:@"remove"]) {
            NSDictionary *res = CKWebAppRemove(p[@"id"] ?: p[@"name"] ?: @"");
            [self emitPartialState:@{@"webapps": res[@"webapps"] ?: @[]}];
            return CKDupJSON(res);
        }
        if ([op isEqualToString:@"refreshAll"]) {
            uint64_t ticket = bezel_ipc_defer();
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSDictionary *res = CKWebAppRefreshAll();
                dispatch_async(dispatch_get_main_queue(), ^{
                    bezel_ipc_resolve(ticket, CKToJSONString(res).UTF8String);
                });
            });
            return NULL;
        }
        if ([op isEqualToString:@"install"]) {
            uint64_t ticket = bezel_ipc_defer();
            NSMutableDictionary *opts = [p mutableCopy];
            CKBezelTab *t = [self activeTab];
            NSUInteger installGen = t.navGen;
            if (![opts[@"url"] length] && t.url.length) opts[@"url"] = t.url;
            if (![opts[@"name"] length] && t.title.length) opts[@"name"] = t.title;
            if (![opts[@"iconUrl"] length] && t.installableApp[@"iconUrl"]) opts[@"iconUrl"] = t.installableApp[@"iconUrl"];
            if (![opts[@"scope"] length] && t.installableApp[@"scope"]) opts[@"scope"] = t.installableApp[@"scope"];
            if (!opts[@"fallbackIcons"] && t.installableApp[@"fallbackIcons"]) opts[@"fallbackIcons"] = t.installableApp[@"fallbackIcons"];
            if (![opts[@"themeColor"] length] && t.installableApp[@"themeColor"]) opts[@"themeColor"] = t.installableApp[@"themeColor"];

            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSDictionary *res = CKWebAppInstallSync(opts);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if ([res[@"ok"] boolValue]) {
                        if (t.navGen == installGen && [t.installableApp[@"url"] isEqual:opts[@"url"]]) {
                            NSMutableDictionary *upd = [t.installableApp mutableCopy];
                            upd[@"installed"] = @YES;
                            t.installableApp = upd;
                        }
                        [self emitPartialState:@{@"webapps": res[@"webapps"] ?: @[], @"tabs": [self tabsSnapshot]}];
                        [self emitToast:[NSString stringWithFormat:@"Installed %@ Web App", res[@"webapp"][@"name"] ?: @"App"] kind:@"success"];
                    }
                    bezel_ipc_resolve(ticket, CKToJSONString(res).UTF8String);
                });
            });
            return NULL;
        }
    }

    if ([cmd isEqualToString:@"native.qa"]) {
        NSString *op = p[@"op"] ?: @"audit";
        NSString *url = [p[@"url"] isKindOfClass:NSString.class] && [p[@"url"] length] ? p[@"url"] : ([self activeTab].url ?: @"");
        if (!url.length || [url isEqualToString:@"about:blank"]) return bezel_ipc_error("no active URL");
        uint64_t ticket = bezel_ipc_defer();
        BOOL mobile = [p[@"mobile"] boolValue];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSTask *t = [NSTask new];
            t.executableURL = [NSURL fileURLWithPath:CKFindClackiumCLI()];
            NSString *outPng = nil;
            if ([op isEqualToString:@"screenshot"]) {
                outPng = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"clackium-qa-%@.png", NSUUID.UUID.UUIDString]];
                NSMutableArray *args = [@[@"screenshot", url, @"-o", outPng, @"--jar", CKJarPath()] mutableCopy];
                if (mobile) [args addObject:@"--mobile"];
                t.arguments = args;
            } else {
                t.arguments = @[@"audit", url, @"--json", @"--jar", CKJarPath()];
            }
            NSPipe *outP = [NSPipe pipe], *errP = [NSPipe pipe];
            t.standardOutput = outP; t.standardError = errP;
            [t launchAndReturnError:nil];
            NSData *od = [outP.fileHandleForReading readDataToEndOfFile];
            NSData *ed = [errP.fileHandleForReading readDataToEndOfFile];
            [t waitUntilExit];
            BOOL ok = (t.terminationStatus == 0);
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([op isEqualToString:@"screenshot"]) {
                    NSData *png = outPng ? [NSData dataWithContentsOfFile:outPng] : nil;
                    if (ok && png.length) {
                        NSString *dataUrl = [NSString stringWithFormat:@"data:image/png;base64,%@", [png base64EncodedStringWithOptions:0]];
                        bezel_ipc_resolve(ticket, CKToJSONString(@{@"ok": @YES, @"pngPath": outPng, @"pngDataUrl": dataUrl}).UTF8String);
                    } else {
                        NSString *msg = ed.length ? [[NSString alloc] initWithData:ed encoding:NSUTF8StringEncoding] : @"screenshot failed";
                        bezel_ipc_resolve(ticket, CKToJSONString(@{@"ok": @NO, @"error": msg}).UTF8String);
                    }
                } else {
                    id parsed = od.length ? [NSJSONSerialization JSONObjectWithData:od options:0 error:nil] : nil;
                    if (ok && parsed) {
                        bezel_ipc_resolve(ticket, CKToJSONString(@{@"ok": @YES, @"result": parsed}).UTF8String);
                    } else {
                        NSString *rawOut = od.length ? [[NSString alloc] initWithData:od encoding:NSUTF8StringEncoding] : @"";
                        NSString *rawErr = ed.length ? [[NSString alloc] initWithData:ed encoding:NSUTF8StringEncoding] : @"audit failed";
                        bezel_ipc_resolve(ticket, CKToJSONString(@{@"ok": @NO, @"error": rawErr.length ? rawErr : rawOut}).UTF8String);
                    }
                }
            });
        });
        return NULL;
    }

    if ([cmd isEqualToString:@"native.data"]) {
        NSString *op = p[@"op"] ?: @"getState";
        if ([op isEqualToString:@"toggleBookmark"]) {
            NSString *url = [p[@"url"] isKindOfClass:NSString.class] ? p[@"url"] : ([self activeTab].url ?: @"");
            NSString *title = [p[@"title"] isKindOfClass:NSString.class] ? p[@"title"] : ([self activeTab].title ?: url);
            NSString *folder = [p[@"folder"] isKindOfClass:NSString.class] ? [p[@"folder"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
            NSUInteger idx = [self.bookmarks indexOfObjectPassingTest:^BOOL(NSDictionary *b, NSUInteger i, BOOL *stop) {
                return [b[@"url"] isEqualToString:url];
            }];
            BOOL added = NO;
            if (idx != NSNotFound) {
                if (!title.length || [title isEqualToString:url]) {
                    NSString *bt = self.bookmarks[idx][@"title"];
                    if (bt.length) title = bt;
                }
                [self.bookmarks removeObjectAtIndex:idx];
            } else if (url.length && ![url isEqualToString:@"about:blank"]) {
                added = YES;
                NSMutableDictionary *entry = [@{@"title": title, @"url": url} mutableCopy];
                if (folder.length) {
                    entry[@"folder"] = folder;
                    if (![self.bookmarkFolders containsObject:folder]) {
                        [self.bookmarkFolders addObject:folder];
                        [self saveBookmarkFolders];
                    }
                }
                [self.bookmarks insertObject:entry atIndex:0];
                NSURL *pu = [NSURL URLWithString:url];
                if (pu.host.length && !CKFaviconCachedExactForHost(pu.host).length) {
                    NSString *h = pu.host;
                    __weak CKBezelController *wself = self;
                    CKFaviconPrefetchForURL(url, ^(NSString * _Nullable dataUrl) {
                        if (wself && dataUrl.length) [wself applyFavicon:dataUrl forHost:h];
                    });
                }
            }
            [self saveBookmarks];
            [self syncPinnedFaviconHosts];
            [self showGlassBannerAdded:added title:title];
            NSDictionary *snap = @{
                @"bookmarks": [self bookmarksSnapshot],
                @"bookmarkFolders": [self.bookmarkFolders copy],
                @"bookmarkFeedback": @{@"added": @(added), @"title": title ?: @""}
            };
            [self emitPartialState:snap];
            return CKDupJSON(@{@"ok": @YES, @"added": @(added), @"bookmarks": [self bookmarksSnapshot], @"bookmarkFolders": [self.bookmarkFolders copy]});
        }
        if ([op isEqualToString:@"addBookmarkFolder"]) {
            NSString *name = [p[@"name"] isKindOfClass:NSString.class] ? [p[@"name"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
            if (!name.length) return CKDupJSON(@{@"ok": @NO, @"error": @"Folder name is required"});
            if (![self.bookmarkFolders containsObject:name]) {
                [self.bookmarkFolders addObject:name];
                [self saveBookmarkFolders];
            }
            [self emitPartialState:@{@"bookmarkFolders": [self.bookmarkFolders copy]}];
            return CKDupJSON(@{@"ok": @YES, @"bookmarkFolders": [self.bookmarkFolders copy]});
        }
        if ([op isEqualToString:@"renameBookmarkFolder"]) {
            NSString *oldName = [p[@"oldName"] isKindOfClass:NSString.class] ? p[@"oldName"] : @"";
            NSString *newName = [p[@"newName"] isKindOfClass:NSString.class] ? [p[@"newName"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
            if (!oldName.length || !newName.length) return CKDupJSON(@{@"ok": @NO, @"error": @"Folder name is required"});
            NSUInteger fi = [self.bookmarkFolders indexOfObject:oldName];
            if (fi != NSNotFound) {
                if ([self.bookmarkFolders containsObject:newName] && ![oldName isEqualToString:newName]) {
                    [self.bookmarkFolders removeObjectAtIndex:fi];
                } else {
                    self.bookmarkFolders[fi] = newName;
                }
            }
            for (NSUInteger i = 0; i < self.bookmarks.count; i++) {
                NSDictionary *b = self.bookmarks[i];
                if ([b[@"folder"] isEqualToString:oldName]) {
                    NSMutableDictionary *m = [b mutableCopy];
                    m[@"folder"] = newName;
                    self.bookmarks[i] = m;
                }
            }
            [self saveBookmarkFolders];
            [self saveBookmarks];
            [self emitPartialState:@{@"bookmarks": [self bookmarksSnapshot], @"bookmarkFolders": [self.bookmarkFolders copy]}];
            return CKDupJSON(@{@"ok": @YES, @"bookmarks": [self bookmarksSnapshot], @"bookmarkFolders": [self.bookmarkFolders copy]});
        }
        if ([op isEqualToString:@"deleteBookmarkFolder"]) {
            NSString *name = [p[@"name"] isKindOfClass:NSString.class] ? p[@"name"] : @"";
            [self.bookmarkFolders removeObject:name];
            for (NSUInteger i = 0; i < self.bookmarks.count; i++) {
                NSDictionary *b = self.bookmarks[i];
                if ([b[@"folder"] isEqualToString:name]) {
                    NSMutableDictionary *m = [b mutableCopy];
                    [m removeObjectForKey:@"folder"];
                    self.bookmarks[i] = m;
                }
            }
            [self saveBookmarkFolders];
            [self saveBookmarks];
            [self emitPartialState:@{@"bookmarks": [self bookmarksSnapshot], @"bookmarkFolders": [self.bookmarkFolders copy]}];
            return CKDupJSON(@{@"ok": @YES, @"bookmarks": [self bookmarksSnapshot], @"bookmarkFolders": [self.bookmarkFolders copy]});
        }
        if ([op isEqualToString:@"moveBookmark"] || [op isEqualToString:@"editBookmark"]) {
            NSString *matchUrl = [p[@"oldUrl"] isKindOfClass:NSString.class] && [(NSString *)p[@"oldUrl"] length] ? p[@"oldUrl"] : ([p[@"url"] isKindOfClass:NSString.class] ? p[@"url"] : @"");
            NSString *newUrl = [p[@"url"] isKindOfClass:NSString.class] && [(NSString *)p[@"url"] length] ? p[@"url"] : matchUrl;
            NSString *newTitle = [p[@"title"] isKindOfClass:NSString.class] ? [p[@"title"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
            NSString *folder = [p[@"folder"] isKindOfClass:NSString.class] ? [p[@"folder"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
            NSUInteger idx = [self.bookmarks indexOfObjectPassingTest:^BOOL(NSDictionary *b, NSUInteger i, BOOL *stop) {
                return [b[@"url"] isEqualToString:matchUrl];
            }];
            if (idx != NSNotFound) {
                NSMutableDictionary *m = [self.bookmarks[idx] mutableCopy];
                if (newUrl.length) m[@"url"] = newUrl;
                if (newTitle.length) m[@"title"] = newTitle;
                if (folder != nil) {
                    if (folder.length) {
                        m[@"folder"] = folder;
                        if (![self.bookmarkFolders containsObject:folder]) {
                            [self.bookmarkFolders addObject:folder];
                            [self saveBookmarkFolders];
                        }
                    } else {
                        [m removeObjectForKey:@"folder"];
                    }
                }
                self.bookmarks[idx] = m;
                [self saveBookmarks];
                [self emitPartialState:@{@"bookmarks": [self bookmarksSnapshot], @"bookmarkFolders": [self.bookmarkFolders copy]}];
            }
            return CKDupJSON(@{@"ok": @YES, @"bookmarks": [self bookmarksSnapshot], @"bookmarkFolders": [self.bookmarkFolders copy]});
        }
        if ([op isEqualToString:@"clearHistory"]) {
            [self.history removeAllObjects];
            [self recordHistoryEntry:nil];
            [self emitPartialState:@{@"history": @[]}];
            return CKDupJSON(@{@"ok": @YES});
        }
        if ([op isEqualToString:@"revealDownload"]) {
            NSString *path = p[@"path"];
            if ([path isKindOfClass:NSString.class] && path.length && [NSFileManager.defaultManager fileExistsAtPath:path]) {
                [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
            } else {
                NSString *dlDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
                [NSFileManager.defaultManager createDirectoryAtPath:dlDir withIntermediateDirectories:YES attributes:nil error:nil];
                [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:dlDir isDirectory:YES]];
            }
            return CKDupJSON(@{@"ok": @YES});
        }
        if ([op isEqualToString:@"saveDownload"]) {
            NSString *dlId = [p[@"id"] isKindOfClass:NSString.class] ? p[@"id"] : @"";
            NSString *path = [p[@"path"] isKindOfClass:NSString.class] ? p[@"path"] : @"";
            NSMutableDictionary *targetRec = nil;
            if (dlId.length) {
                for (NSMutableDictionary *d in self.downloads) {
                    if ([d[@"id"] isEqualToString:dlId]) { targetRec = d; break; }
                }
            }
            NSString *src = path.length ? path : ([targetRec[@"path"] isKindOfClass:NSString.class] ? targetRec[@"path"] : @"");
            if (targetRec && src.length && [NSFileManager.defaultManager fileExistsAtPath:src]) {
                NSString *sd = [targetRec[@"stagingDir"] isKindOfClass:NSString.class] ? targetRec[@"stagingDir"] : nil;
                [self presentSavePanelForDownloadRecord:targetRec sourcePath:src stagingDir:sd];
                return CKDupJSON(@{@"ok": @YES});
            }
            [self emitToast:@"Downloaded file is no longer available" kind:@"error"];
            return CKDupJSON(@{@"ok": @NO, @"error": @"file missing"});
        }
        if ([op isEqualToString:@"retryDownload"]) {
            NSString *dlId = [p[@"id"] isKindOfClass:NSString.class] ? p[@"id"] : @"";
            NSDictionary *existing = nil;
            if (dlId.length) {
                for (NSDictionary *d in self.downloads) {
                    if ([d[@"id"] isEqualToString:dlId]) { existing = d; break; }
                }
            }
            NSString *orig = [existing[@"origUrl"] isKindOfClass:NSString.class] ? existing[@"origUrl"] : @"";
            NSString *url = orig.length ? orig : ([p[@"url"] isKindOfClass:NSString.class] ? p[@"url"] : @"");
            NSString *ref = [p[@"referer"] isKindOfClass:NSString.class] ? p[@"referer"] : ([existing[@"referer"] isKindOfClass:NSString.class] ? existing[@"referer"] : @"");
            BOOL saveAs = [existing[@"saveAs"] boolValue];
            if (!url.length) return CKDupJSON(@{@"ok": @NO, @"error": @"missing url"});
            [self startDownloadOnWebView:[self activeTab].webView urlString:url referer:ref saveAs:saveAs];
            return CKDupJSON(@{@"ok": @YES});
        }
        if ([op isEqualToString:@"openDownload"]) {
            NSString *path = p[@"path"];
            if ([path isKindOfClass:NSString.class] && path.length && [NSFileManager.defaultManager fileExistsAtPath:path]) {
                [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:path]];
            } else {
                [self emitToast:@"File was moved or deleted" kind:@"error"];
            }
            return CKDupJSON(@{@"ok": @YES});
        }
        if ([op isEqualToString:@"cancelDownload"]) {
            NSString *dlId = p[@"id"];
            if ([dlId isKindOfClass:NSString.class] && dlId.length) {
                for (WKDownload *dl in self.activeDownloads.keyEnumerator.allObjects) {
                    NSMutableDictionary *rec = [self.activeDownloads objectForKey:dl];
                    if ([rec[@"id"] isEqualToString:dlId]) {
                        __weak CKBezelController *wself = self;
                        [dl cancel:^(NSData * _Nullable resumeData) {
                            (void)resumeData;
                            dispatch_async(dispatch_get_main_queue(), ^{
                                [wself finalizeDownload:dl cancelled:YES error:nil];
                            });
                        }];
                        break;
                    }
                }
            }
            return CKDupJSON(@{@"ok": @YES, @"downloads": [self.downloads copy]});
        }
        if ([op isEqualToString:@"removeDownload"]) {
            NSString *dlId = p[@"id"];
            if ([dlId isKindOfClass:NSString.class] && dlId.length) {
                NSUInteger idx = [self.downloads indexOfObjectPassingTest:^BOOL(NSDictionary *d, NSUInteger i, BOOL *stop) {
                    return [d[@"id"] isEqualToString:dlId] && ![d[@"state"] isEqualToString:@"active"];
                }];
                if (idx != NSNotFound) {
                    NSDictionary *rem = self.downloads[idx];
                    NSString *sd = [rem[@"stagingDir"] isKindOfClass:NSString.class] ? rem[@"stagingDir"] : @"";
                    if (sd.length) [NSFileManager.defaultManager removeItemAtPath:sd error:nil];
                    [self.downloads removeObjectAtIndex:idx];
                }
                [self saveDownloads];
                [self emitPartialState:@{@"downloads": [self.downloads copy]}];
            }
            return CKDupJSON(@{@"ok": @YES, @"downloads": [self.downloads copy]});
        }
        if ([op isEqualToString:@"clearDownloads"]) {
            NSMutableArray *keep = [NSMutableArray new];
            for (NSMutableDictionary *d in self.downloads) {
                if ([d[@"state"] isEqualToString:@"active"] || [d[@"needsSave"] boolValue]) [keep addObject:d];
            }
            [self.downloads setArray:keep];
            [self saveDownloads];
            [self emitPartialState:@{@"downloads": [self.downloads copy]}];
            return CKDupJSON(@{@"ok": @YES, @"downloads": [self.downloads copy]});
        }
        if ([op isEqualToString:@"setHomepage"]) {
            NSString *hp = [p[@"homepage"] isKindOfClass:NSString.class] ? [p[@"homepage"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
            self.homepage = hp;
            [self saveSettings];
            [self emitPartialState:@{@"homepage": self.homepage}];
            return CKDupJSON(@{@"ok": @YES, @"homepage": self.homepage});
        }
        if ([op isEqualToString:@"newWindow"] || [op isEqualToString:@"newPrivateWindow"]) {
            BOOL priv = [op isEqualToString:@"newPrivateWindow"];
            NSString *openUrl = [p[@"url"] isKindOfClass:NSString.class] ? p[@"url"] : @"";
            NSString *exe = NSProcessInfo.processInfo.arguments.firstObject;
            if (exe.length) {
                NSTask *t = [NSTask new];
                t.executableURL = [NSURL fileURLWithPath:exe];
                NSMutableArray *args = [NSMutableArray array];
                if (priv) [args addObject:@"--private"];
                if (openUrl.length) [args addObject:openUrl];
                t.arguments = args;
                [t launchAndReturnError:nil];
            }
            return CKDupJSON(@{@"ok": @YES});
        }
        if ([op isEqualToString:@"setCompact"]) {
            self.compactMode = [p[@"compact"] boolValue];
            if (!self.compactMode) self.cornerOpen = NO;
            [self syncTrafficLightVisibility];
            [self saveSettings];
            return CKDupJSON(@{@"ok": @YES, @"compact": @(self.compactMode)});
        }
        return CKDupJSON([self fullSnapshot]);
    }

    if ([cmd isEqualToString:@"native.update"]) {
        NSString *op = p[@"op"] ?: @"check";
        if ([op isEqualToString:@"setAuto"]) {
            self.updateState[@"autoUpdate"] = @([p[@"auto"] boolValue]);
            [self saveSettings];
            [self emitPartialState:@{@"update": [self.updateState copy]}];
            return CKDupJSON(@{@"ok": @YES, @"update": [self.updateState copy]});
        }
        if ([op isEqualToString:@"later"]) {
            self.updateState[@"available"] = @NO;
            self.updateState[@"error"] = @"";
            [self emitPartialState:@{@"update": [self.updateState copy]}];
            return CKDupJSON(@{@"ok": @YES, @"update": [self.updateState copy]});
        }
        if ([op isEqualToString:@"skip"]) {
            NSString *ver = [p[@"version"] isKindOfClass:NSString.class] ? p[@"version"] : (self.updateState[@"latest"] ?: @"");
            CKUpdaterSkipVersion(ver);
            self.updateState[@"available"] = @NO;
            self.updateState[@"error"] = @"";
            [self emitPartialState:@{@"update": [self.updateState copy]}];
            return CKDupJSON(@{@"ok": @YES, @"update": [self.updateState copy]});
        }
        if ([op isEqualToString:@"check"]) {
            uint64_t ticket = bezel_ipc_defer();
            [self runUpdateCheckForce:YES ticket:ticket];
            return NULL;
        }
        if ([op isEqualToString:@"install"]) {
            if ([self.updateState[@"installing"] boolValue]) {
                return CKDupJSON(@{@"ok": @YES, @"update": [self.updateState copy]});
            }
            NSString *ver = [p[@"version"] isKindOfClass:NSString.class] && [p[@"version"] length] ? p[@"version"] : (self.updateState[@"latest"] ?: @"");
            self.updateState[@"installing"] = @YES;
            self.updateState[@"error"] = @"";
            self.updateState[@"stage"] = @"downloading";
            self.updateState[@"progress"] = @(0.04);
            self.updateState[@"status"] = [NSString stringWithFormat:@"Preparing Clackium v%@…", ver];
            [self emitPartialState:@{@"update": [self.updateState copy]}];
            __weak CKBezelController *wself = self;
            CKUpdaterInstallAndRelaunch(CKDefaultRepo, ver, ^(NSString *stage, double progress, NSString *status) {
                CKBezelController *st = wself;
                if (!st) return;
                st.updateState[@"installing"] = @YES;
                st.updateState[@"stage"] = stage;
                st.updateState[@"progress"] = @(progress);
                st.updateState[@"status"] = status;
                [st emitPartialState:@{@"update": [st.updateState copy]}];
            }, ^{
                CKBezelController *st = wself;
                if (!st) return;
                [st recordWindowFrame];
                [st saveSettingsSync];
            }, ^(NSString *errMsg) {
                CKBezelController *st = wself;
                if (!st) return;
                st.updateState[@"installing"] = @NO;
                st.updateState[@"stage"] = @"";
                st.updateState[@"progress"] = @0;
                st.updateState[@"error"] = errMsg ?: @"Update failed";
                st.updateState[@"status"] = errMsg ?: @"Update failed";
                [st emitPartialState:@{@"update": [st.updateState copy]}];
                [st emitToast:(errMsg ?: @"Update failed") kind:@"error"];
            });
            return CKDupJSON(@{@"ok": @YES, @"update": [self.updateState copy]});
        }
    }

    if ([cmd isEqualToString:@"native.passwords"]) {
        NSString *op = p[@"op"] ?: @"status";
        if ([op isEqualToString:@"importChrome"]) {
            uint64_t ticket = bezel_ipc_defer();
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSDictionary *res = CKImportChromeLoginsOffline();
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSDictionary *pw = @{@"count": @(CKPasswordTotalCount()), @"passkeys": @(CKPasskeyCount()), @"icloud": CKPasskeyProvisioningStatus()};
                    [self emitPartialState:@{@"passwords": pw}];
                    if ([res[@"ok"] boolValue]) {
                        [self emitToast:[NSString stringWithFormat:@"Imported %@ Chrome passwords (zero-PIN autofill ready)", res[@"imported"] ?: @0] kind:@"success"];
                    }
                    NSMutableDictionary *out = [res mutableCopy];
                    out[@"passwords"] = pw;
                    bezel_ipc_resolve(ticket, CKToJSONString(out).UTF8String);
                });
            });
            return NULL;
        }
        if ([op isEqualToString:@"openPasswordsApp"]) {
            NSURL *appURL = [NSURL fileURLWithPath:@"/System/Applications/Passwords.app"];
            if ([[NSFileManager defaultManager] fileExistsAtPath:appURL.path]) {
                [[NSWorkspace sharedWorkspace] openApplicationAtURL:appURL configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
            } else {
                [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Passwords-Settings.extension"]];
            }
            return CKDupJSON(@{@"ok": @YES});
        }
        if ([op isEqualToString:@"requestICloudAccess"]) {
            NSDictionary *st = CKPasskeyProvisioningStatus();
            if (![st[@"entitled"] boolValue]) {
                [self createTabWithURL:@"https://developer.apple.com/contact/request/macos-browsers-passkeys/" select:YES];
                [self emitPartialState:@{@"tabs": [self tabsSnapshot], @"activeTabId": self.activeTabId ?: @"", @"openedRequestForm": @YES}];
                return CKDupJSON(@{@"ok": @YES, @"openedRequestForm": @YES, @"passwords": @{@"count": @(CKPasswordTotalCount()), @"passkeys": @(CKPasskeyCount()), @"icloud": st}});
            }
            if ([st[@"authState"] isEqualToString:@"denied"]) {
                [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy"]];
                return CKDupJSON(@{@"ok": @YES, @"openedSystemSettings": @YES, @"passwords": @{@"count": @(CKPasswordTotalCount()), @"passkeys": @(CKPasskeyCount()), @"icloud": st}});
            }
            uint64_t ticket = bezel_ipc_defer();
            CKRequestICloudPasskeyAccess(^(NSString *authState) {
                NSDictionary *pw = @{@"count": @(CKPasswordTotalCount()), @"passkeys": @(CKPasskeyCount()), @"icloud": CKPasskeyProvisioningStatus()};
                [self emitPartialState:@{@"passwords": pw}];
                bezel_ipc_resolve(ticket, CKToJSONString(@{@"ok": @YES, @"authState": authState ?: @"", @"passwords": pw}).UTF8String);
            });
            return NULL;
        }
        if ([op isEqualToString:@"importAppleCSV"]) {
            uint64_t ticket = bezel_ipc_defer();
            NSOpenPanel *panel = [NSOpenPanel openPanel];
            panel.title = @"Import Apple Passwords CSV";
            panel.message = @"Export from Apple Passwords (File → Export All Passwords…) and select the CSV file.";
            panel.canChooseFiles = YES;
            panel.canChooseDirectories = NO;
            panel.allowsMultipleSelection = NO;
            [panel beginWithCompletionHandler:^(NSModalResponse r) {
                if (r != NSModalResponseOK || !panel.URL.path.length) {
                    bezel_ipc_resolve(ticket, CKToJSONString(@{@"ok": @YES, @"cancelled": @YES}).UTF8String);
                    return;
                }
                NSDictionary *res = CKImportApplePasswordsCSV(panel.URL.path);
                NSDictionary *pw = @{@"count": @(CKPasswordTotalCount()), @"passkeys": @(CKPasskeyCount()), @"icloud": CKPasskeyProvisioningStatus()};
                [self emitPartialState:@{@"passwords": pw}];
                if ([res[@"ok"] boolValue]) {
                    [self emitToast:[NSString stringWithFormat:@"Imported %@ Apple Passwords (zero-PIN autofill ready)", res[@"imported"] ?: @0] kind:@"success"];
                }
                NSMutableDictionary *out = [res mutableCopy];
                out[@"passwords"] = pw;
                bezel_ipc_resolve(ticket, CKToJSONString(out).UTF8String);
            }];
            return NULL;
        }
        return CKDupJSON(@{@"ok": @YES, @"passwords": @{@"count": @(CKPasswordTotalCount()), @"passkeys": @(CKPasskeyCount()), @"icloud": CKPasskeyProvisioningStatus()}});
    }

    if ([cmd isEqualToString:@"native.capture"]) {
        NSString *path = p[@"path"];
        if (![path isKindOfClass:NSString.class] || !path.length) return bezel_ipc_error("missing capture path");
        uint64_t ticket = bezel_ipc_defer();
        [self captureCompositeToPath:path ticket:ticket];
        return NULL;
    }

    return NULL;
}

@end

// ---- Bezel Native C Entry Points ----

static int CKOnBezelWindowEvent(const char *label, const char *event, const char *detail_json, void * _Nullable ctx) {
    (void)label; (void)ctx;
    if (!event || strcmp(event, "menu") != 0 || !detail_json) return 0;
    if (gCtrl) {
        if (strstr(detail_json, "\"close-window\"")) {
            NSWindow *kw = NSApp.keyWindow;
            if (kw && kw != gCtrl.bezelWindow) {
                [kw orderOut:nil];
                [kw close];
            } else {
                [gCtrl closeMainWindowAndQuit];
            }
            return 1;
        }
        if (strstr(detail_json, "\"autofill-icloud-passwords\"")) {
            WKWebView *targetWV = nil;
            NSWindow *kw = NSApp.keyWindow;
            if (kw && kw != gCtrl.bezelWindow) {
                if ([kw.firstResponder isKindOfClass:WKWebView.class]) targetWV = (WKWebView *)kw.firstResponder;
                else {
                    for (NSView *sv in kw.contentView.subviews) {
                        if ([sv isKindOfClass:WKWebView.class]) { targetWV = (WKWebView *)sv; break; }
                    }
                }
            }
            if (!targetWV) {
                CKBezelTab *t = [gCtrl activeTab];
                if (t) targetWV = t.webView;
            }
            CKTriggerSystemICloudPasswords(targetWV);
            return 0;
        }
        if (strstr(detail_json, "\"close-tab\"")) {
            NSWindow *kw = NSApp.keyWindow;
            if (kw && kw != gCtrl.bezelWindow) {
                [kw orderOut:nil];
                [kw close];
                return 1;
            }
        }
    }
    if (gCtrl && gCtrl.readyForEvents) {
        if (strstr(detail_json, "\"focus-url\"") || strstr(detail_json, "\"find\"") || strstr(detail_json, "\"settings\"") || strstr(detail_json, "\"new-tab\"")) {
            WKWebView *chrome = [gCtrl resolveChromeWebView];
            if (chrome && gCtrl.bezelWindow) [gCtrl.bezelWindow makeFirstResponder:chrome];
        }
        bezel_emit_event_to("main", "menu", detail_json);
    }
    return 0;
}

int bezel_app_start(void) {
    gCtrl = [CKBezelController new];

    // Register Apple Event handler so clicking http/https links opens in Clackium
    [[NSAppleEventManager sharedAppleEventManager] setEventHandler:gCtrl
                                                       andSelector:@selector(handleGetURLEvent:withReplyEvent:)
                                                     forEventClass:kInternetEventClass
                                                        andEventID:kAEGetURL];

    // Register native macOS menu shortcuts
    bezel_set_menu_options("{\"windowClose\":false}");
    bezel_set_window_handler(CKOnBezelWindowEvent, NULL);
    if (!gCtrl.selfWebApp) {
        bezel_menu_add("File", "new-tab", "New Tab", "Cmd+T");
        bezel_menu_add("File", "new-window", "New Window", "Cmd+N");
        bezel_menu_add("File", "new-private-window", "New Private Window", "Cmd+Shift+N");
        bezel_menu_add("File", "focus-url", "Search / Open Location...", "Cmd+K");
        bezel_menu_add("File", "close-tab", "Close Tab", "Cmd+W");
        bezel_menu_add("File", "install-webapp", "Install Site as Web App...", "Cmd+Shift+A");
        bezel_menu_add("Bookmarks", "bookmark", "Bookmark This Page", "Cmd+D");
        bezel_menu_add("View", "toggle-sidebar", "Toggle Compact Sidebar", "Cmd+\\");
        bezel_menu_add("View", "toggle-qa", "Headless QA Runner", "Cmd+Shift+Q");
    } else {
        bezel_menu_add("File", "close-window", "Close Window", "Cmd+W");
    }
    bezel_menu_add("View", "downloads", "Downloads", "Cmd+Shift+J");
    bezel_menu_add("Edit", "find", "Find in Page...", "Cmd+F");
    bezel_menu_add("Edit", "autofill-icloud-passwords", "AutoFill from iCloud Passwords...", "Cmd+Shift+\\");
    CKSetPasskeyOpenURLHandler(^(NSString *url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gCtrl && !gCtrl.selfWebApp) {
                [gCtrl createTabWithURL:url select:YES];
                [gCtrl emitPartialState:@{@"tabs": [gCtrl tabsSnapshot], @"activeTabId": gCtrl.activeTabId ?: @"", @"openedRequestForm": @YES}];
            }
            else [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]];
        });
    });
    bezel_menu_add("View", "reload", "Reload Page", "Cmd+R");
    bezel_menu_add("View", "back", "Back", "Cmd+[");
    bezel_menu_add("View", "forward", "Forward", "Cmd+]");
    bezel_menu_add("View", "toggle-dark", "Toggle Smart Dark Mode", "Cmd+Shift+D");
    bezel_menu_add("View", "toggle-shield", "Toggle Ad & Tracker Shield", "Cmd+Shift+S");
    bezel_menu_add("View", "zoom-in", "Zoom In", "Cmd+=");
    bezel_menu_add("View", "zoom-out", "Zoom Out", "Cmd+-");
    bezel_menu_add("View", "zoom-reset", "Actual Size", "Cmd+0");
    bezel_menu_add("View", "devtools", "Web Inspector", "Cmd+Alt+I");
    bezel_menu_add("File", "print", "Print...", "Cmd+P");
    bezel_menu_add("File", "sync-bridge", "Chrome Login Bridge...", "Cmd+Shift+B");
    bezel_menu_add("File", "check-updates", "Check for Updates...", "");

    NSMutableDictionary *opts = [@{
        @"titleBar": @"overlay",
        @"vibrancy": @"sidebar",
        @"vibrancyState": @"active",
        @"transparent": @YES
    } mutableCopy];
    if (gCtrl.selfWebApp) {
        NSString *name = gCtrl.selfWebApp[@"name"];
        if ([name isKindOfClass:NSString.class] && name.length) opts[@"title"] = name;
        opts[@"width"] = @1280;
        opts[@"height"] = @840;
    } else {
        opts[@"title"] = gCtrl.privateMode ? @"Clackium — Private" : @"Clackium";
        opts[@"width"] = @1440;
        opts[@"height"] = @920;
    }
    if (gCtrl.savedWindowFrame) {
        double sw = [gCtrl.savedWindowFrame[@"w"] doubleValue];
        double sh = [gCtrl.savedWindowFrame[@"h"] doubleValue];
        if (sw >= 480 && sh >= 360) {
            opts[@"width"] = @((int)sw);
            opts[@"height"] = @((int)sh);
        }
    }
    bezel_set_window_options(CKToJSONString(opts).UTF8String);
    [gCtrl prewarmShieldAndBoot];
    return 0;
}

char * _Nullable bezel_app_ipc(const char *cmd, const char *payload_json) {
    if (!gCtrl || !cmd) return NULL;
    return [gCtrl handleIPC:[NSString stringWithUTF8String:cmd] payload:CKParsePayload(payload_json)];
}

void bezel_app_shutdown(void) {
    if (gCtrl) {
        [gCtrl.bridgeTimer invalidate];
        gCtrl.bridgeTimer = nil;
        [gCtrl.cookieExportTimer invalidate];
        gCtrl.cookieExportTimer = nil;
        if (gCtrl.cookieObserverRegistered) {
            [gCtrl.store.httpCookieStore removeObserver:gCtrl];
            gCtrl.cookieObserverRegistered = NO;
        }
        [gCtrl.lifecycleTimer invalidate];
        gCtrl.lifecycleTimer = nil;
        if (gCtrl.memoryPressureSource) {
            dispatch_source_cancel(gCtrl.memoryPressureSource);
            gCtrl.memoryPressureSource = nil;
        }
        if (gCtrl.mouseMonitor) {
            [NSEvent removeMonitor:gCtrl.mouseMonitor];
            gCtrl.mouseMonitor = nil;
        }
        if (gCtrl.dragMonitor) {
            [NSEvent removeMonitor:gCtrl.dragMonitor];
            gCtrl.dragMonitor = nil;
        }
        if (gCtrl.scrollMonitor) {
            [NSEvent removeMonitor:gCtrl.scrollMonitor];
            gCtrl.scrollMonitor = nil;
        }
        if (gCtrl.keyMonitor) {
            [NSEvent removeMonitor:gCtrl.keyMonitor];
            gCtrl.keyMonitor = nil;
        }
        [gCtrl.settingsDebounceTimer invalidate];
        gCtrl.settingsDebounceTimer = nil;
        [gCtrl recordWindowFrame];
        [gCtrl.settingsDebounceTimer invalidate];
        gCtrl.settingsDebounceTimer = nil;
        [gCtrl saveSettingsSync];
        for (CKBezelTab *tab in [gCtrl.tabs copy]) {
            [gCtrl teardownWebViewForTab:tab];
        }
        [gCtrl.tabs removeAllObjects];
        gCtrl = nil;
    }
}

NS_ASSUME_NONNULL_END
