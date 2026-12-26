// Clackium Native First-Party Favicon Resolver & Persistent Host Cache.
// Fetches site favicons directly from each origin (SVG, ICO, PNG, WebP, GIF),
// normalizes raster icons to crisp 64x64 Retina PNG data URIs, and caches per host
// so tabs, Start Page favorites, bookmarks, history, and Spotlight always display real icons.

#import <Cocoa/Cocoa.h>
#include <sys/stat.h>

NS_ASSUME_NONNULL_BEGIN

static NSMutableDictionary<NSString *, NSString *> *gFavCache = nil;
static NSMutableSet<NSString *> *gFavInFlight = nil;
static NSMutableSet<NSString *> *gFavMissed = nil;
static BOOL gFavLoaded = NO;
static BOOL gFavSavePending = NO;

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
    return s.length ? s : nil;
}

static void CKFavEnsureLoaded(void) {
    if (gFavLoaded) return;
    gFavLoaded = YES;
    gFavCache = [NSMutableDictionary dictionary];
    gFavInFlight = [NSMutableSet set];
    gFavMissed = [NSMutableSet set];
    NSData *d = [NSData dataWithContentsOfFile:CKFavCachePath()];
    if (d.length) {
        id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([obj isKindOfClass:NSDictionary.class]) {
            [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
                (void)stop;
                if ([k isKindOfClass:NSString.class] && [v isKindOfClass:NSString.class] && [(NSString *)v hasPrefix:@"data:image/"]) {
                    gFavCache[k] = v;
                }
            }];
        }
    }
}

static void CKFavScheduleSave(void) {
    if (gFavSavePending) return;
    gFavSavePending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        gFavSavePending = NO;
        NSDictionary *snap = [gFavCache copy];
        if (snap.count > 256) {
            NSMutableDictionary *trimmed = [NSMutableDictionary dictionaryWithCapacity:256];
            NSArray *keys = [snap.allKeys subarrayWithRange:NSMakeRange(0, 256)];
            for (NSString *k in keys) trimmed[k] = snap[k];
            snap = trimmed;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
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
    });
}

NSString * _Nullable CKFaviconCachedForHost(NSString * _Nullable host) {
    CKFavEnsureLoaded();
    NSString *h = CKFaviconNormalizeHost(host);
    return h ? gFavCache[h] : nil;
}

NSString * _Nullable CKFaviconCachedForURL(NSString * _Nullable urlStr) {
    if (![urlStr isKindOfClass:NSString.class] || !urlStr.length) return nil;
    NSURL *u = [NSURL URLWithString:urlStr];
    return u.host.length ? CKFaviconCachedForHost(u.host) : nil;
}

static NSString * _Nullable CKFaviconDataToURI(NSData *data, NSString * _Nullable mimeType) {
    if (!data.length || data.length > 1024 * 1024) return nil;
    NSString *ml = (mimeType ?: @"").lowercaseString;

    // SVG check (inline vector data URI — crisp at every DPI)
    BOOL looksSVG = [ml containsString:@"svg"];
    if (!looksSVG && data.length < 65536) {
        NSUInteger headLen = MIN((NSUInteger)512, data.length);
        NSString *head = [[NSString alloc] initWithBytes:data.bytes length:headLen encoding:NSUTF8StringEncoding];
        if (head && [head rangeOfString:@"<svg" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            looksSVG = YES;
        }
    }
    if (looksSVG && data.length <= 65536) {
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
    if (!png.length || png.length > 65536) return nil;
    NSString *b64 = [png base64EncodedStringWithOptions:0];
    return b64.length ? [@"data:image/png;base64," stringByAppendingString:b64] : nil;
}

static NSURLSession *CKFavSession(void) {
    static NSURLSession *sess = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 6.0;
        cfg.timeoutIntervalForResource = 10.0;
        cfg.HTTPAdditionalHeaders = @{
            @"User-Agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15",
            @"Accept": @"image/png,image/svg+xml,image/webp,image/x-icon,image/*,*/*;q=0.8"
        };
        sess = [NSURLSession sessionWithConfiguration:cfg];
    });
    return sess;
}

static void CKFavTryCandidates(NSArray<NSString *> *candidates, NSUInteger index,
                               void (^done)(NSString * _Nullable dataUrl)) {
    if (index >= candidates.count) {
        done(nil);
        return;
    }
    NSString *raw = candidates[index];
    if ([raw hasPrefix:@"data:image/"]) {
        if (raw.length <= 65536) { done(raw); return; }
        CKFavTryCandidates(candidates, index + 1, done);
        return;
    }
    NSURL *u = [NSURL URLWithString:raw];
    if (!u || (![u.scheme.lowercaseString isEqualToString:@"https"] && ![u.scheme.lowercaseString isEqualToString:@"http"])) {
        CKFavTryCandidates(candidates, index + 1, done);
        return;
    }
    [[CKFavSession() dataTaskWithURL:u completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable resp, NSError * _Nullable err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        if (!err && data.length && (!http || (http.statusCode >= 200 && http.statusCode < 300))) {
            NSString *uri = CKFaviconDataToURI(data, resp.MIMEType);
            if (uri.length) {
                done(uri);
                return;
            }
        }
        CKFavTryCandidates(candidates, index + 1, done);
    }] resume];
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
    NSString *existing = gFavCache[host];
    if (existing.length && !forceRefresh) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(existing); });
        return;
    }
    if ([gFavInFlight containsObject:host]) return;
    if (!forceRefresh && (!pageCandidates || !pageCandidates.count) && [gFavMissed containsObject:host]) return;

    [gFavInFlight addObject:host];

    NSMutableArray<NSString *> *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    void (^addURL)(NSString *) = ^(NSString *s) {
        if (![s isKindOfClass:NSString.class] || !s.length || [seen containsObject:s]) return;
        [seen addObject:s];
        [list addObject:s];
    };
    for (NSString *c in (pageCandidates ?: @[])) addURL(c);
    if (originURL.length) {
        NSString *base = [originURL hasSuffix:@"/"] ? [originURL substringToIndex:originURL.length - 1] : originURL;
        addURL([base stringByAppendingString:@"/favicon.ico"]);
        addURL([base stringByAppendingString:@"/apple-touch-icon.png"]);
    } else {
        addURL([NSString stringWithFormat:@"https://%@/favicon.ico", rawHost ?: host]);
        addURL([NSString stringWithFormat:@"https://%@/apple-touch-icon.png", rawHost ?: host]);
    }

    CKFavTryCandidates(list, 0, ^(NSString * _Nullable dataUrl) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [gFavInFlight removeObject:host];
            if (dataUrl.length) {
                gFavCache[host] = dataUrl;
                [gFavMissed removeObject:host];
                CKFavScheduleSave();
                completion(dataUrl);
            } else {
                [gFavMissed addObject:host];
                completion(nil);
            }
        });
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
