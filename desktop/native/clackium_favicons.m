// Clackium Native First-Party Favicon Resolver & Persistent LRU Host Cache.
// Fetches site favicons directly from each origin (SVG, ICO, PNG, WebP, GIF),
// falls back to parsing HTML <link rel="icon"> when /favicon.ico is absent,
// normalizes raster icons to crisp 64x64 Retina PNG data URIs, and caches per host
// so tabs, Start Page favorites, bookmarks, history, and Spotlight always display real icons.

#import <Cocoa/Cocoa.h>
#include <sys/stat.h>
#include <arpa/inet.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CKFavCallback)(NSString * _Nullable dataUrl);

static NSObject *gFavLock = nil;
static NSMutableDictionary<NSString *, NSString *> *gFavCache = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gFavLRU = nil;
static NSMutableDictionary<NSString *, NSMutableArray<CKFavCallback> *> *gFavInFlight = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gFavMissedAt = nil;
static NSMutableSet<NSString *> *gFavPinnedHosts = nil;
static BOOL gFavLoaded = NO;
static BOOL gFavSavePending = NO;

static void CKFavInitGlobals(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gFavLock = [NSObject new];
        gFavCache = [NSMutableDictionary dictionary];
        gFavLRU = [NSMutableDictionary dictionary];
        gFavInFlight = [NSMutableDictionary dictionary];
        gFavMissedAt = [NSMutableDictionary dictionary];
        gFavPinnedHosts = [NSMutableSet set];
    });
}

static NSString *CKFavCachePath(void) {
    NSString *xdg = NSProcessInfo.processInfo.environment[@"XDG_CACHE_HOME"];
    NSString *dir = xdg.length
        ? [xdg stringByAppendingPathComponent:@"clackium"]
        : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/clackium"];
    return [dir stringByAppendingPathComponent:@"favicons.json"];
}

NSString * _Nullable CKFaviconNormalizeHost(NSString * _Nullable raw) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSString *s = [[raw lowercaseString] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([s hasPrefix:@"www."]) s = [s substringFromIndex:4];
    else if ([s hasPrefix:@"m."]) s = [s substringFromIndex:2];
    else if ([s hasPrefix:@"mobile."]) s = [s substringFromIndex:7];
    return s.length ? s : nil;
}

static NSString * _Nullable CKFavApexHost(NSString *host) {
    NSArray<NSString *> *parts = [host componentsSeparatedByString:@"."];
    if (parts.count < 3) return nil;
    NSString *last2 = [NSString stringWithFormat:@"%@.%@", parts[parts.count - 2], parts[parts.count - 1]];
    // Preserve common 2-label public suffixes (co.uk, com.au, org.uk, etc.)
    NSSet *ccTlds = [NSSet setWithArray:@[@"co.uk", @"org.uk", @"ac.uk", @"com.au", @"com.br", @"co.jp", @"co.nz", @"com.mx"]];
    if ([ccTlds containsObject:last2]) {
        if (parts.count < 4) return nil;
        return [NSString stringWithFormat:@"%@.%@", parts[parts.count - 3], last2];
    }
    return last2;
}

static void CKFavParseDiskData(NSData * _Nullable d) {
    if (!d.length) return;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![obj isKindOfClass:NSDictionary.class]) return;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    @synchronized (gFavLock) {
        [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
            (void)stop;
            if ([k isKindOfClass:NSString.class] && [v isKindOfClass:NSString.class] && [(NSString *)v hasPrefix:@"data:image/"]) {
                NSString *nk = CKFaviconNormalizeHost((NSString *)k);
                if (nk.length && !gFavCache[nk]) {
                    gFavCache[nk] = v;
                    gFavLRU[nk] = @(now);
                }
            }
        }];
    }
}

static void CKFavEnsureLoaded(void) {
    CKFavInitGlobals();
    BOOL needLoad = NO;
    @synchronized (gFavLock) {
        if (!gFavLoaded) {
            gFavLoaded = YES;
            needLoad = YES;
        }
    }
    if (needLoad) {
        NSData *d = [NSData dataWithContentsOfFile:CKFavCachePath()];
        CKFavParseDiskData(d);
    }
}

void CKFaviconWarmLoadAsync(void) {
    CKFavInitGlobals();
    @synchronized (gFavLock) {
        if (gFavLoaded) return;
        gFavLoaded = YES;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *d = [NSData dataWithContentsOfFile:CKFavCachePath()];
        CKFavParseDiskData(d);
    });
}

void CKFaviconPinHosts(NSArray<NSString *> * _Nullable hosts) {
    CKFavInitGlobals();
    @synchronized (gFavLock) {
        [gFavPinnedHosts removeAllObjects];
        for (id h in (hosts ?: @[])) {
            NSString *nh = CKFaviconNormalizeHost(h);
            if (nh.length) [gFavPinnedHosts addObject:nh];
        }
    }
}

NSDictionary<NSString *, NSString *> *CKFaviconCacheSnapshot(void) {
    CKFavEnsureLoaded();
    @synchronized (gFavLock) {
        return [gFavCache copy];
    }
}

static void CKFavScheduleSave(void) {
    CKFavInitGlobals();
    @synchronized (gFavLock) {
        if (gFavSavePending) return;
        gFavSavePending = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary<NSString *, NSString *> *snap = nil;
        @synchronized (gFavLock) {
            gFavSavePending = NO;
            if (gFavCache.count <= 512) {
                snap = [gFavCache copy];
            } else {
                // LRU eviction protecting bookmarked/pinned hosts first.
                NSMutableDictionary<NSString *, NSString *> *trimmed = [NSMutableDictionary dictionaryWithCapacity:512];
                for (NSString *pk in gFavPinnedHosts) {
                    if (gFavCache[pk] && trimmed.count < 512) trimmed[pk] = gFavCache[pk];
                }
                NSArray<NSString *> *sorted = [gFavCache.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                    double ta = [gFavLRU[a] doubleValue];
                    double tb = [gFavLRU[b] doubleValue];
                    return tb > ta ? NSOrderedDescending : (tb < ta ? NSOrderedAscending : NSOrderedSame);
                }];
                for (NSString *k in sorted) {
                    if (trimmed.count >= 512) break;
                    if (!trimmed[k]) trimmed[k] = gFavCache[k];
                }
                gFavCache = [trimmed mutableCopy];
                snap = [trimmed copy];
            }
        }
        NSString *path = CKFavCachePath();
        NSString *dir = path.stringByDeletingLastPathComponent;
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @(0700)} error:nil];
        NSData *d = [NSJSONSerialization dataWithJSONObject:snap options:0 error:nil];
        if (!d) return;
        NSString *tmp = [NSString stringWithFormat:@"%@.%d.tmp", path, (int)getpid()];
        if ([d writeToFile:tmp atomically:NO]) {
            chmod(tmp.fileSystemRepresentation, 0600);
            rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation);
        }
    });
}

NSString * _Nullable CKFaviconCachedForHost(NSString * _Nullable host) {
    CKFavEnsureLoaded();
    NSString *h = CKFaviconNormalizeHost(host);
    if (!h.length) return nil;
    @synchronized (gFavLock) {
        NSString *v = gFavCache[h];
        if (v.length) {
            gFavLRU[h] = @(CFAbsoluteTimeGetCurrent());
            return v;
        }
        NSString *apex = CKFavApexHost(h);
        if (apex.length) {
            NSString *av = gFavCache[apex];
            if (av.length) return av;
        }
    }
    return nil;
}

NSString * _Nullable CKFaviconCachedForURL(NSString * _Nullable urlStr) {
    if (![urlStr isKindOfClass:NSString.class] || !urlStr.length) return nil;
    NSURL *u = [NSURL URLWithString:urlStr];
    return u.host.length ? CKFaviconCachedForHost(u.host) : nil;
}

static NSString * _Nullable CKFaviconDataToURI(NSData *data, NSString * _Nullable mimeType) {
    if (!data.length || data.length > 2 * 1024 * 1024) return nil;
    NSString *ml = (mimeType ?: @"").lowercaseString;

    // SVG check (inline vector data URI — crisp at every DPI)
    BOOL looksSVG = [ml containsString:@"svg"];
    if (!looksSVG && data.length <= 98304) {
        NSUInteger headLen = MIN((NSUInteger)512, data.length);
        NSString *head = [[NSString alloc] initWithBytes:data.bytes length:headLen encoding:NSUTF8StringEncoding];
        if (head && [head rangeOfString:@"<svg" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            looksSVG = YES;
        }
    }
    if (looksSVG && data.length <= 98304) {
        NSString *b64 = [data base64EncodedStringWithOptions:0];
        return b64.length ? [@"data:image/svg+xml;base64," stringByAppendingString:b64] : nil;
    }

    // Reject HTML error pages masquerading as 200 OK
    if ([ml containsString:@"text/html"] || [ml containsString:@"text/plain"]) return nil;

    NSImage *img = [[NSImage alloc] initWithData:data];
    if (!img) return nil;

    // Pick largest representation inside multi-size ICO/ICNS
    NSImageRep *bestRep = nil;
    NSInteger bestArea = 0;
    for (NSImageRep *rep in img.representations) {
        NSInteger area = rep.pixelsWide * rep.pixelsHigh;
        if (area > bestArea) { bestArea = area; bestRep = rep; }
    }
    NSSize sz = bestRep && bestRep.pixelsWide > 0 && bestRep.pixelsHigh > 0
        ? NSMakeSize(bestRep.pixelsWide, bestRep.pixelsHigh)
        : img.size;
    if (sz.width < 1 || sz.height < 1) return nil;

    // Render crisp 64x64 aspect-fit PNG
    const NSInteger target = 64;
    NSBitmapImageRep *bmp = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:target
                      pixelsHigh:target
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:0
                    bitsPerPixel:0];
    if (!bmp) return nil;
    bmp.size = NSMakeSize(target, target);

    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:bmp];
    [NSGraphicsContext setCurrentContext:ctx];
    ctx.imageInterpolation = NSImageInterpolationHigh;
    [[NSColor clearColor] setFill];
    NSRectFill(NSMakeRect(0, 0, target, target));

    CGFloat scale = MIN((CGFloat)target / sz.width, (CGFloat)target / sz.height);
    CGFloat dw = sz.width * scale;
    CGFloat dh = sz.height * scale;
    NSRect dst = NSMakeRect((target - dw) * 0.5, (target - dh) * 0.5, dw, dh);
    if (bestRep) {
        [bestRep drawInRect:dst];
    } else {
        [img drawInRect:dst fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    }
    [NSGraphicsContext restoreGraphicsState];

    // Detect transparent dark-monochrome icons (e.g. GitHub Octocat) and place them on a crisp
    // Safari-style soft-white squircle so they stay sharp in both macOS Dark Mode and Light Mode.
    unsigned char *px = bmp.bitmapData;
    NSInteger bpr = bmp.bytesPerRow;
    NSInteger totalPx = target * target, transPx = 0, opaquePx = 0, darkNeutralPx = 0;
    if (px) {
        for (NSInteger y = 0; y < target; y++) {
            unsigned char *row = px + y * bpr;
            for (NSInteger x = 0; x < target; x++) {
                unsigned char r = row[x * 4], g = row[x * 4 + 1], b = row[x * 4 + 2], a = row[x * 4 + 3];
                if (a < 24) { transPx++; continue; }
                opaquePx++;
                double luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0;
                int mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
                if (luma < 0.34 && (mx - mn) < 42) darkNeutralPx++;
            }
        }
    }
    if (opaquePx > 0 && ((double)transPx / (double)totalPx) > 0.12 && ((double)darkNeutralPx / (double)opaquePx) > 0.85) {
        NSBitmapImageRep *plated = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL pixelsWide:target pixelsHigh:target
                       bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                      colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        if (plated) {
            plated.size = NSMakeSize(target, target);
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext *pctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:plated];
            [NSGraphicsContext setCurrentContext:pctx];
            pctx.imageInterpolation = NSImageInterpolationHigh;
            NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, target, target) xRadius:14 yRadius:14];
            [[NSColor colorWithCalibratedRed:0.95 green:0.96 blue:0.98 alpha:1.0] setFill];
            [bg fill];
            [bmp drawInRect:NSMakeRect(7, 7, target - 14, target - 14) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0 respectFlipped:NO hints:nil];
            [NSGraphicsContext restoreGraphicsState];
            bmp = plated;
        }
    }
    NSData *png = [bmp representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png.length || png.length > 98304) return nil;
    NSString *b64 = [png base64EncodedStringWithOptions:0];
    return b64.length ? [@"data:image/png;base64," stringByAppendingString:b64] : nil;
}

static BOOL CKFavIsPrivateHost(NSString * _Nullable raw);

@interface CKFavRedirectGuard : NSObject <NSURLSessionTaskDelegate>
@end
@implementation CKFavRedirectGuard
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    (void)session; (void)task; (void)response;
    NSURL *u = request.URL;
    NSString *sch = u.scheme.lowercaseString ?: @"";
    if (!u || (![sch isEqualToString:@"https"] && ![sch isEqualToString:@"http"]) || CKFavIsPrivateHost(u.host)) {
        completionHandler(nil);
        return;
    }
    completionHandler(request);
}
@end

static NSURLSession *CKFavSession(void) {
    static NSURLSession *sess = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 3.5;
        cfg.timeoutIntervalForResource = 7.0;
        cfg.HTTPMaximumConnectionsPerHost = 4;
        cfg.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:4 * 1024 * 1024 diskCapacity:0 directoryURL:nil];
        cfg.HTTPAdditionalHeaders = @{
            @"User-Agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15",
            @"Accept": @"image/png,image/svg+xml,image/webp,image/x-icon,image/*,*/*;q=0.8"
        };
        static CKFavRedirectGuard *guard = nil;
        guard = [CKFavRedirectGuard new];
        sess = [NSURLSession sessionWithConfiguration:cfg delegate:guard delegateQueue:nil];
    });
    return sess;
}

// Parse <link rel="...icon..." href="..."> from HTML <head> when direct /favicon.* probes miss.
static NSArray<NSString *> *CKFavParseHTMLLinks(NSData *htmlData, NSURL *baseURL) {
    if (!htmlData.length || !baseURL) return @[];
    NSUInteger cap = MIN(htmlData.length, (NSUInteger)49152);
    NSString *html = [[NSString alloc] initWithBytes:htmlData.bytes length:cap encoding:NSUTF8StringEncoding];
    if (!html) html = [[NSString alloc] initWithBytes:htmlData.bytes length:cap encoding:NSISOLatin1StringEncoding];
    if (!html.length) return @[];

    NSRegularExpression *linkRe = [NSRegularExpression regularExpressionWithPattern:@"<link\\b[^>]*>" options:NSRegularExpressionCaseInsensitive error:nil];
    NSRegularExpression *relRe = [NSRegularExpression regularExpressionWithPattern:@"\\brel\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))" options:NSRegularExpressionCaseInsensitive error:nil];
    NSRegularExpression *hrefRe = [NSRegularExpression regularExpressionWithPattern:@"\\bhref\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))" options:NSRegularExpressionCaseInsensitive error:nil];
    if (!linkRe || !relRe || !hrefRe) return @[];

    NSMutableArray<NSDictionary *> *scored = [NSMutableArray array];
    NSArray<NSTextCheckingResult *> *matches = [linkRe matchesInString:html options:0 range:NSMakeRange(0, html.length)];
    for (NSTextCheckingResult *m in matches) {
        NSString *tag = [html substringWithRange:m.range];
        NSTextCheckingResult *rm = [relRe firstMatchInString:tag options:0 range:NSMakeRange(0, tag.length)];
        NSTextCheckingResult *hm = [hrefRe firstMatchInString:tag options:0 range:NSMakeRange(0, tag.length)];
        if (!rm || !hm) continue;
        NSString *rel = @"";
        for (NSUInteger g = 1; g <= 3; g++) {
            NSRange r = [rm rangeAtIndex:g];
            if (r.location != NSNotFound) { rel = [tag substringWithRange:r].lowercaseString; break; }
        }
        if (![rel containsString:@"icon"] || [rel containsString:@"mask-icon"]) continue;
        NSString *href = @"";
        for (NSUInteger g = 1; g <= 3; g++) {
            NSRange r = [hm rangeAtIndex:g];
            if (r.location != NSNotFound) { href = [tag substringWithRange:r]; break; }
        }
        href = [href stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!href.length) continue;
        NSString *resolved = nil;
        if ([href hasPrefix:@"data:image/"]) {
            resolved = href;
        } else {
            NSURL *u = [NSURL URLWithString:href relativeToURL:baseURL].absoluteURL;
            if (u && ([u.scheme.lowercaseString isEqualToString:@"https"] || [u.scheme.lowercaseString isEqualToString:@"http"])) {
                resolved = u.absoluteString;
            }
        }
        if (!resolved.length) continue;
        NSInteger sc = 50;
        if ([rel containsString:@"apple-touch"]) sc += 15;
        if ([resolved.lowercaseString containsString:@".svg"]) sc += 30;
        if ([resolved.lowercaseString containsString:@".png"]) sc += 20;
        [scored addObject:@{@"u": resolved, @"sc": @(sc)}];
    }
    [scored sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"sc"] compare:a[@"sc"]];
    }];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSDictionary *d in scored) {
        NSString *u = d[@"u"];
        if (![seen containsObject:u]) {
            [seen addObject:u];
            [out addObject:u];
            if (out.count >= 5) break;
        }
    }
    return out;
}

/* A challenge (403) or server error may clear as soon as a real tab visits. */
static BOOL CKFavIsPrivateIPv4(uint32_t ipHostOrder) {
    uint8_t a = (ipHostOrder >> 24) & 0xFF;
    uint8_t b = (ipHostOrder >> 16) & 0xFF;
    if (a == 0 || a == 10 || a == 127) return YES;
    if (a == 169 && b == 254) return YES;
    if (a == 172 && b >= 16 && b <= 31) return YES;
    if (a == 192 && b == 168) return YES;
    if (a == 100 && b >= 64 && b <= 127) return YES;
    return NO;
}

static BOOL CKFavIsPrivateHost(NSString * _Nullable raw) {
    NSString *h = [raw.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    while ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];
    if (!h.length) return YES;
    if ([h hasPrefix:@"["] && [h hasSuffix:@"]"]) h = [h substringWithRange:NSMakeRange(1, h.length - 2)];
    if ([h isEqualToString:@"localhost"] || [h hasSuffix:@".local"] || [h hasSuffix:@".localhost"] || [h hasSuffix:@".internal"]) return YES;
    const char *cs = h.UTF8String;
    if (!cs) return YES;
    struct in_addr v4;
    if (inet_aton(cs, &v4) == 1) return CKFavIsPrivateIPv4(ntohl(v4.s_addr));
    if ([h containsString:@":"]) {
        struct in6_addr v6;
        if (inet_pton(AF_INET6, cs, &v6) != 1) return YES;
        BOOL allZero = YES;
        for (int i = 0; i < 15; i++) if (v6.s6_addr[i] != 0) { allZero = NO; break; }
        if (allZero && (v6.s6_addr[15] == 0 || v6.s6_addr[15] == 1)) return YES;
        if ((v6.s6_addr[0] & 0xFE) == 0xFC) return YES;
        if (v6.s6_addr[0] == 0xFE && (v6.s6_addr[1] & 0xC0) == 0x80) return YES;
        uint32_t tail4 = ((uint32_t)v6.s6_addr[12] << 24) | ((uint32_t)v6.s6_addr[13] << 16) | ((uint32_t)v6.s6_addr[14] << 8) | (uint32_t)v6.s6_addr[15];
        BOOL z10 = YES;
        for (int i = 0; i < 10; i++) if (v6.s6_addr[i] != 0) { z10 = NO; break; }
        // ::ffff:a.b.c.d (IPv4-mapped) and ::a.b.c.d (IPv4-compatible)
        if (z10 && ((v6.s6_addr[10] == 0xFF && v6.s6_addr[11] == 0xFF) || (v6.s6_addr[10] == 0 && v6.s6_addr[11] == 0))) {
            return CKFavIsPrivateIPv4(tail4);
        }
        // 64:ff9b::/96 (NAT64 well-known prefix)
        BOOL nat64 = (v6.s6_addr[0] == 0x00 && v6.s6_addr[1] == 0x64 && v6.s6_addr[2] == 0xFF && v6.s6_addr[3] == 0x9B);
        for (int i = 4; nat64 && i < 12; i++) if (v6.s6_addr[i] != 0) nat64 = NO;
        if (nat64) return CKFavIsPrivateIPv4(tail4);
        return NO;
    }
    return NO;
}

static BOOL CKFavIsTransient(NSHTTPURLResponse * _Nullable http) {
    return http && (http.statusCode == 403 || http.statusCode >= 500);
}

static void CKFavTryCandidates(NSArray<NSString *> *candidates, NSUInteger index,
                               BOOL transient,
                               void (^done)(NSString * _Nullable dataUrl, BOOL transient)) {
    if (index >= candidates.count) {
        done(nil, transient);
        return;
    }
    NSString *raw = candidates[index];
    if ([raw hasPrefix:@"data:image/"]) {
        if (raw.length <= 98304) { done(raw, NO); return; }
        CKFavTryCandidates(candidates, index + 1, transient, done);
        return;
    }
    NSURL *u = [NSURL URLWithString:raw];
    if (!u || (![u.scheme.lowercaseString isEqualToString:@"https"] && ![u.scheme.lowercaseString isEqualToString:@"http"]) || CKFavIsPrivateHost(u.host)) {
        CKFavTryCandidates(candidates, index + 1, transient, done);
        return;
    }
    [[CKFavSession() dataTaskWithURL:u completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable resp, NSError * _Nullable err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        if (!err && data.length && data.length <= 1024 * 1024 && (!http || (http.statusCode >= 200 && http.statusCode < 300))) {
            NSString *uri = CKFaviconDataToURI(data, resp.MIMEType);
            if (uri.length) {
                done(uri, NO);
                return;
            }
        }
        CKFavTryCandidates(candidates, index + 1, transient || CKFavIsTransient(http), done);
    }] resume];
}

static void CKFavFinishHost(NSString *host, NSString * _Nullable dataUrl, BOOL transient) {
    NSArray<CKFavCallback> *cbs = nil;
    @synchronized (gFavLock) {
        cbs = [gFavInFlight[host] copy];
        [gFavInFlight removeObjectForKey:host];
        if (dataUrl.length) {
            gFavCache[host] = dataUrl;
            gFavLRU[host] = @(CFAbsoluteTimeGetCurrent());
            [gFavMissedAt removeObjectForKey:host];
        } else {
            gFavMissedAt[host] = @(CFAbsoluteTimeGetCurrent() + (transient ? 60.0 : 300.0)); // retry-after time
        }
    }
    if (dataUrl.length) CKFavScheduleSave();
    dispatch_async(dispatch_get_main_queue(), ^{
        for (CKFavCallback cb in cbs) cb(dataUrl);
    });
}

void CKFaviconResolveForHost(NSString * _Nullable rawHost,
                             NSString * _Nullable originURL,
                             NSArray<NSString *> * _Nullable pageCandidates,
                             BOOL forceRefresh,
                             void (^completion)(NSString * _Nullable dataUrl)) {
    CKFavEnsureLoaded();
    NSString *host = CKFaviconNormalizeHost(rawHost);
    if (!host.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }
    @synchronized (gFavLock) {
        NSString *existing = gFavCache[host];
        if (existing.length && !forceRefresh) {
            gFavLRU[host] = @(CFAbsoluteTimeGetCurrent());
            dispatch_async(dispatch_get_main_queue(), ^{ completion(existing); });
            return;
        }
        NSMutableArray<CKFavCallback> *waiters = gFavInFlight[host];
        if (waiters) {
            [waiters addObject:[completion copy]];
            return;
        }
        // Negative-cache misses for 5 minutes (60s after a 403/5xx) unless pageCandidates or forceRefresh are provided.
        NSNumber *retryAt = gFavMissedAt[host];
        if (!forceRefresh && (!pageCandidates || !pageCandidates.count) && retryAt && CFAbsoluteTimeGetCurrent() < retryAt.doubleValue) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
            return;
        }
        gFavInFlight[host] = [NSMutableArray arrayWithObject:[completion copy]];
    }

    NSMutableArray<NSString *> *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    void (^addURL)(NSString *) = ^(NSString *s) {
        if (![s isKindOfClass:NSString.class] || !s.length || [seen containsObject:s]) return;
        [seen addObject:s];
        [list addObject:s];
    };
    for (NSString *c in (pageCandidates ?: @[])) addURL(c);

    NSString *base = nil;
    if (originURL.length) {
        base = [originURL hasSuffix:@"/"] ? [originURL substringToIndex:originURL.length - 1] : originURL;
    } else {
        base = [NSString stringWithFormat:@"https://%@", rawHost ?: host];
    }
    addURL([base stringByAppendingString:@"/favicon.ico"]);
    addURL([base stringByAppendingString:@"/favicon.svg"]);
    addURL([base stringByAppendingString:@"/icon.svg"]);
    addURL([base stringByAppendingString:@"/apple-touch-icon.png"]);

    BOOL allowHtmlFallback = (!pageCandidates || pageCandidates.count == 0);
    CKFavTryCandidates(list, 0, NO, ^(NSString * _Nullable dataUrl, BOOL transient) {
        if (dataUrl.length || !allowHtmlFallback) {
            CKFavFinishHost(host, dataUrl, transient);
            return;
        }
        // Direct probes missed: fetch HTML <head> to discover <link rel="icon"> on CDN/custom paths.
        NSURL *pageURL = [NSURL URLWithString:[base stringByAppendingString:@"/"]];
        if (!pageURL || CKFavIsPrivateHost(pageURL.host)) { CKFavFinishHost(host, nil, transient); return; }
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:pageURL];
        [req setValue:@"text/html,application/xhtml+xml;q=0.9,*/*;q=0.5" forHTTPHeaderField:@"Accept"];
        [[CKFavSession() dataTaskWithRequest:req completionHandler:^(NSData * _Nullable htmlData, NSURLResponse * _Nullable resp, NSError * _Nullable err) {
            BOOL blocked = transient || CKFavIsTransient([resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil);
            if (err || !htmlData.length) { CKFavFinishHost(host, nil, blocked); return; }
            NSArray<NSString *> *htmlCands = CKFavParseHTMLLinks(htmlData, resp.URL ?: pageURL);
            NSMutableArray<NSString *> *fresh = [NSMutableArray array];
            for (NSString *c in htmlCands) {
                if (![seen containsObject:c]) [fresh addObject:c];
            }
            if (!fresh.count) { CKFavFinishHost(host, nil, blocked); return; }
            CKFavTryCandidates(fresh, 0, blocked, ^(NSString * _Nullable htmlIcon, BOOL stillBlocked) {
                CKFavFinishHost(host, htmlIcon, stillBlocked);
            });
        }] resume];
    });
}

void CKFaviconPrefetchForURL(NSString *urlStr, void (^completion)(NSString * _Nullable dataUrl)) {
    NSURL *u = [NSURL URLWithString:urlStr];
    if (!u || !u.host.length) { completion(nil); return; }
    NSString *existing = CKFaviconCachedForHost(u.host);
    if (existing.length) { completion(existing); return; }
    NSString *origin = [NSString stringWithFormat:@"%@://%@%@",
        u.scheme ?: @"https", u.host, u.port ? [NSString stringWithFormat:@":%@", u.port] : @""];
    CKFaviconResolveForHost(u.host, origin, nil, NO, completion);
}

NS_ASSUME_NONNULL_END
