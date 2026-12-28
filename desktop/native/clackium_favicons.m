// Clackium Native First-Party Favicon Resolver & Persistent LRU Host Cache.
// Fetches site favicons directly from each origin (SVG, ICO, PNG, WebP, GIF),
// falls back to streaming HTML <head> <link rel="icon"> discovery when /favicon.ico is absent,
// downsamples raster icons directly during ImageIO decode to crisp 64x64 PNG data URIs,
// bounds global fetch concurrency & download body sizes, and caches per host.

#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#include <sys/stat.h>
#include <arpa/inet.h>

NS_ASSUME_NONNULL_BEGIN

static const NSUInteger CKFavMaxCacheEntries = 512;
static const NSUInteger CKFavMaxMissedEntries = 512;
static const NSUInteger CKFavMaxConcurrentFetches = 4;
static const NSUInteger CKFavMaxImageBytes = 192 * 1024;  // 192 KiB hard streaming cap
static const NSUInteger CKFavMaxHTMLBytes = 48 * 1024;    // 48 KiB <head> discovery cap
static const NSUInteger CKFavMaxSVGBytes = 98304;
static const NSInteger CKFavTargetPx = 64;

typedef void (^CKFavCallback)(NSString * _Nullable dataUrl);
typedef void (^CKFavFetchBlock)(void);

static NSObject *gFavLock = nil;
static NSMutableDictionary<NSString *, NSString *> *gFavCache = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gFavLRU = nil;
static NSMutableDictionary<NSString *, NSMutableArray<CKFavCallback> *> *gFavInFlight = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gFavMissedAt = nil;
static NSMutableDictionary<NSString *, NSSet<NSString *> *> *gFavMissedCandidates = nil;
static NSMutableSet<NSString *> *gFavPinnedHosts = nil;
static NSMutableArray<CKFavFetchBlock> *gFavPendingFetches = nil;
static NSUInteger gFavActiveFetches = 0;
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
        gFavMissedCandidates = [NSMutableDictionary dictionary];
        gFavPinnedHosts = [NSMutableSet set];
        gFavPendingFetches = [NSMutableArray array];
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
    while ([s hasSuffix:@"."]) s = [s substringToIndex:s.length - 1];
    return s.length ? s : nil;
}

static NSString * _Nullable CKFavApexHost(NSString *host) {
    NSArray<NSString *> *parts = [host componentsSeparatedByString:@"."];
    if (parts.count < 3) return nil;
    NSString *last2 = [NSString stringWithFormat:@"%@.%@", parts[parts.count - 2], parts[parts.count - 1]];
    NSSet *ccTlds = [NSSet setWithArray:@[@"co.uk", @"org.uk", @"ac.uk", @"com.au", @"com.br", @"co.jp", @"co.nz", @"com.mx"]];
    if ([ccTlds containsObject:last2]) {
        if (parts.count < 4) return nil;
        return [NSString stringWithFormat:@"%@.%@", parts[parts.count - 3], last2];
    }
    return last2;
}

// Caller must hold gFavLock.
static void CKFavPruneMetadataLocked(NSTimeInterval now) {
    if (gFavLRU.count > gFavCache.count) {
        NSArray<NSString *> *lruKeys = gFavLRU.allKeys;
        for (NSString *k in lruKeys) {
            if (!gFavCache[k]) [gFavLRU removeObjectForKey:k];
        }
    }
    if (gFavMissedAt.count > 0) {
        NSArray<NSString *> *missKeys = gFavMissedAt.allKeys;
        for (NSString *k in missKeys) {
            if (gFavMissedAt[k].doubleValue <= now || gFavCache[k]) {
                [gFavMissedAt removeObjectForKey:k];
                [gFavMissedCandidates removeObjectForKey:k];
            }
        }
        if (gFavMissedAt.count > CKFavMaxMissedEntries) {
            NSArray<NSString *> *sorted = [gFavMissedAt.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                double ta = gFavMissedAt[a].doubleValue;
                double tb = gFavMissedAt[b].doubleValue;
                return ta < tb ? NSOrderedAscending : (ta > tb ? NSOrderedDescending : NSOrderedSame);
            }];
            NSUInteger excess = gFavMissedAt.count - CKFavMaxMissedEntries;
            for (NSUInteger i = 0; i < excess; i++) {
                [gFavMissedAt removeObjectForKey:sorted[i]];
                [gFavMissedCandidates removeObjectForKey:sorted[i]];
            }
        }
    }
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
        NSTimeInterval now = CFAbsoluteTimeGetCurrent();
        @synchronized (gFavLock) {
            gFavSavePending = NO;
            if (gFavCache.count <= CKFavMaxCacheEntries) {
                CKFavPruneMetadataLocked(now);
                snap = [gFavCache copy];
            } else {
                // LRU eviction protecting bookmarked/pinned hosts first.
                NSMutableDictionary<NSString *, NSString *> *trimmed = [NSMutableDictionary dictionaryWithCapacity:CKFavMaxCacheEntries];
                for (NSString *pk in gFavPinnedHosts) {
                    if (gFavCache[pk] && trimmed.count < CKFavMaxCacheEntries) trimmed[pk] = gFavCache[pk];
                }
                NSArray<NSString *> *sorted = [gFavCache.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                    double ta = [gFavLRU[a] doubleValue];
                    double tb = [gFavLRU[b] doubleValue];
                    return tb > ta ? NSOrderedDescending : (tb < ta ? NSOrderedAscending : NSOrderedSame);
                }];
                for (NSString *k in sorted) {
                    if (trimmed.count >= CKFavMaxCacheEntries) break;
                    if (!trimmed[k]) trimmed[k] = gFavCache[k];
                }
                gFavCache = [trimmed mutableCopy];
                CKFavPruneMetadataLocked(now);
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

NSString * _Nullable CKFaviconCachedExactForHost(NSString * _Nullable host) {
    CKFavEnsureLoaded();
    NSString *h = CKFaviconNormalizeHost(host);
    if (!h.length) return nil;
    @synchronized (gFavLock) {
        NSString *v = gFavCache[h];
        if (v.length) gFavLRU[h] = @(CFAbsoluteTimeGetCurrent());
        return v;
    }
}

// Apex artwork is provisional: only an exact hit should suppress discovery.
NSString * _Nullable CKFaviconCachedForHost(NSString * _Nullable host) {
    NSString *h = CKFaviconNormalizeHost(host);
    if (!h.length) return nil;
    return CKFaviconCachedExactForHost(h) ?: CKFaviconCachedExactForHost(CKFavApexHost(h));
}

NSString * _Nullable CKFaviconCachedForURL(NSString * _Nullable urlStr) {
    if (![urlStr isKindOfClass:NSString.class] || !urlStr.length) return nil;
    NSURL *u = [NSURL URLWithString:urlStr];
    return u.host.length ? CKFaviconCachedForHost(u.host) : nil;
}

static CGColorSpaceRef CKFavSRGBColorSpace(void) {
    static CGColorSpaceRef cs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    });
    return cs;
}

// Pick the sub-image index inside a multi-resolution ICO/ICNS closest to 64px
// (prefers smallest rep >= 64px to avoid upscaling, else largest rep < 64px).
static size_t CKFavBestImageIndex(CGImageSourceRef src) {
    size_t count = CGImageSourceGetCount(src);
    if (count <= 1) return 0;
    size_t bestIdx = 0;
    NSInteger bestDim = 0;
    BOOL bestAtLeastTarget = NO;
    for (size_t i = 0; i < count; i++) {
        CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, i, NULL);
        if (!props) continue;
        NSNumber *wNum = (__bridge NSNumber *)CFDictionaryGetValue(props, kCGImagePropertyPixelWidth);
        NSNumber *hNum = (__bridge NSNumber *)CFDictionaryGetValue(props, kCGImagePropertyPixelHeight);
        NSInteger dim = MAX(wNum.integerValue, hNum.integerValue);
        CFRelease(props);
        if (dim <= 0) continue;
        BOOL ge = (dim >= CKFavTargetPx);
        if (bestDim == 0) {
            bestIdx = i; bestDim = dim; bestAtLeastTarget = ge;
        } else if (ge && !bestAtLeastTarget) {
            bestIdx = i; bestDim = dim; bestAtLeastTarget = YES;
        } else if (ge && bestAtLeastTarget) {
            if (dim < bestDim) { bestIdx = i; bestDim = dim; }
        } else if (!ge && !bestAtLeastTarget) {
            if (dim > bestDim) { bestIdx = i; bestDim = dim; }
        }
    }
    return bestIdx;
}

static NSData * _Nullable CKFavEncodePNG(CGImageRef img) {
    if (!img) return nil;
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.png"), 1, NULL);
    if (!dest) return nil;
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return (ok && out.length > 0 && out.length <= CKFavMaxSVGBytes) ? out : nil;
}

static NSString * _Nullable CKFaviconDataToURI(NSData *data, NSString * _Nullable mimeType) {
    if (!data.length || data.length > CKFavMaxImageBytes) return nil;
    NSString *ml = (mimeType ?: @"").lowercaseString;

    // SVG check (inline vector data URI — crisp at every DPI)
    BOOL looksSVG = [ml containsString:@"svg"];
    if (!looksSVG && data.length <= CKFavMaxSVGBytes) {
        NSUInteger headLen = MIN((NSUInteger)512, data.length);
        NSString *head = [[NSString alloc] initWithBytes:data.bytes length:headLen encoding:NSUTF8StringEncoding];
        if (head && [head rangeOfString:@"<svg" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            looksSVG = YES;
        }
    }
    if (looksSVG && data.length <= CKFavMaxSVGBytes) {
        NSString *b64 = [data base64EncodedStringWithOptions:0];
        return b64.length ? [@"data:image/svg+xml;base64," stringByAppendingString:b64] : nil;
    }

    // Reject HTML/plain error pages masquerading as 200 OK
    if ([ml containsString:@"text/html"] || [ml containsString:@"text/plain"]) return nil;

    // Decode & downsample directly to <= 64px during decode via ImageIO (never decodes full-res bitmap).
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return nil;
    if (CGImageSourceGetCount(src) == 0) {
        CFRelease(src);
        return nil;
    }
    size_t bestIdx = CKFavBestImageIndex(src);
    NSDictionary *thumbOpts = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @NO,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(CKFavTargetPx)
    };
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(src, bestIdx, (__bridge CFDictionaryRef)thumbOpts);
    CFRelease(src);
    if (!thumb) return nil;

    size_t tw = CGImageGetWidth(thumb);
    size_t th = CGImageGetHeight(thumb);
    if (tw < 1 || th < 1) {
        CGImageRelease(thumb);
        return nil;
    }

    // Render aspect-fit into a fixed 64x64 RGBA8 bitmap context.
    const size_t target = (size_t)CKFavTargetPx;
    const size_t bpr = target * 4;
    uint8_t *buf = calloc(target * target, 4);
    if (!buf) {
        CGImageRelease(thumb);
        return nil;
    }
    CGColorSpaceRef cs = CKFavSRGBColorSpace();
    CGBitmapInfo bi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big;
    CGContextRef ctx = CGBitmapContextCreate(buf, target, target, 8, bpr, cs, bi);
    if (!ctx) {
        free(buf);
        CGImageRelease(thumb);
        return nil;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGFloat scale = MIN((CGFloat)target / (CGFloat)tw, (CGFloat)target / (CGFloat)th);
    CGFloat dw = (CGFloat)tw * scale;
    CGFloat dh = (CGFloat)th * scale;
    CGRect dst = CGRectMake(((CGFloat)target - dw) * 0.5, ((CGFloat)target - dh) * 0.5, dw, dh);
    CGContextDrawImage(ctx, dst, thumb);
    CGImageRelease(thumb);

    // Detect transparent dark-monochrome icons (e.g. GitHub Octocat) and place them on a crisp
    // Safari-style soft-white squircle so they stay sharp in both macOS Dark Mode and Light Mode.
    NSInteger totalPx = (NSInteger)(target * target), transPx = 0, opaquePx = 0, darkNeutralPx = 0;
    for (size_t y = 0; y < target; y++) {
        uint8_t *row = buf + y * bpr;
        for (size_t x = 0; x < target; x++) {
            uint8_t pr = row[x * 4], pg = row[x * 4 + 1], pb = row[x * 4 + 2], a = row[x * 4 + 3];
            if (a < 24) { transPx++; continue; }
            opaquePx++;
            // Unpremultiply so anti-aliased edge pixels have accurate chroma/luma.
            int r = (a < 255) ? MIN(255, (int)pr * 255 / (int)a) : (int)pr;
            int g = (a < 255) ? MIN(255, (int)pg * 255 / (int)a) : (int)pg;
            int b = (a < 255) ? MIN(255, (int)pb * 255 / (int)a) : (int)pb;
            double luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0;
            int mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
            if (luma < 0.34 && (mx - mn) < 42) darkNeutralPx++;
        }
    }

    CGImageRef finalImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    free(buf);
    if (!finalImg) return nil;

    if (opaquePx > 0 && ((double)transPx / (double)totalPx) > 0.12 && ((double)darkNeutralPx / (double)opaquePx) > 0.85) {
        CGContextRef pctx = CGBitmapContextCreate(NULL, target, target, 8, bpr, cs, bi);
        if (pctx) {
            CGContextSetInterpolationQuality(pctx, kCGInterpolationHigh);
            CGPathRef bgPath = CGPathCreateWithRoundedRect(CGRectMake(0, 0, target, target), 14.0, 14.0, NULL);
            CGContextSetRGBFillColor(pctx, 0.95, 0.96, 0.98, 1.0);
            CGContextAddPath(pctx, bgPath);
            CGContextFillPath(pctx);
            CGPathRelease(bgPath);
            CGContextDrawImage(pctx, CGRectMake(7.0, 7.0, (CGFloat)target - 14.0, (CGFloat)target - 14.0), finalImg);
            CGImageRef plated = CGBitmapContextCreateImage(pctx);
            CGContextRelease(pctx);
            if (plated) {
                CGImageRelease(finalImg);
                finalImg = plated;
            }
        }
    }

    NSData *png = CKFavEncodePNG(finalImg);
    CGImageRelease(finalImg);
    if (!png.length) return nil;
    NSString *b64 = [png base64EncodedStringWithOptions:0];
    return b64.length ? [@"data:image/png;base64," stringByAppendingString:b64] : nil;
}

static BOOL CKFavIsPrivateHost(NSString * _Nullable raw);

typedef void (^CKFavStreamCompletion)(NSData * _Nullable data, NSURLResponse * _Nullable resp, NSError * _Nullable err, BOOL exceeded);

@interface CKFavStreamState : NSObject
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, assign) NSUInteger maxBytes;
@property (nonatomic, assign) BOOL stopOnLimit; // YES = keep prefix on limit (HTML), NO = abort oversized (image)
@property (nonatomic, assign) BOOL expectImage;
@property (nonatomic, assign) BOOL exceeded;
@property (nonatomic, assign) BOOL stoppedAtCap;
@property (nonatomic, strong, nullable) NSURLResponse *response;
@property (nonatomic, copy) CKFavStreamCompletion completion;
@end
@implementation CKFavStreamState
@end

@interface CKFavSessionDelegate : NSObject <NSURLSessionDataDelegate, NSURLSessionTaskDelegate>
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, CKFavStreamState *> *states;
@end

@implementation CKFavSessionDelegate
- (instancetype)init {
    self = [super init];
    if (self) _states = [NSMutableDictionary dictionary];
    return self;
}

- (void)registerTask:(NSURLSessionDataTask *)task
            maxBytes:(NSUInteger)maxBytes
         stopOnLimit:(BOOL)stopOnLimit
         expectImage:(BOOL)expectImage
          completion:(CKFavStreamCompletion)completion {
    CKFavStreamState *st = [CKFavStreamState new];
    st.buffer = [NSMutableData data];
    st.maxBytes = maxBytes;
    st.stopOnLimit = stopOnLimit;
    st.expectImage = expectImage;
    st.completion = completion;
    @synchronized (self.states) {
        self.states[@(task.taskIdentifier)] = st;
    }
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    (void)session; (void)task; (void)response;
    NSURL *u = request.URL;
    NSString *sch = u.scheme.lowercaseString ?: @"";
    if (!u || (![sch isEqualToString:@"https"] && ![sch isEqualToString:@"http"]) || CKFavIsPrivateHost(u.host)) {
        completionHandler(nil);
        return;
    }
    completionHandler(request);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    (void)session;
    CKFavStreamState *st = nil;
    @synchronized (self.states) {
        st = self.states[@(dataTask.taskIdentifier)];
    }
    if (!st) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    st.response = response;
    if ([response isKindOfClass:NSHTTPURLResponse.class]) {
        NSInteger code = ((NSHTTPURLResponse *)response).statusCode;
        if (code < 200 || code >= 300) {
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
    }
    if (st.expectImage) {
        NSString *ml = (response.MIMEType ?: @"").lowercaseString;
        if ([ml containsString:@"text/html"] || [ml containsString:@"text/plain"]) {
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
        if (response.expectedContentLength > 0 && (uint64_t)response.expectedContentLength > (uint64_t)st.maxBytes) {
            st.exceeded = YES;
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    (void)session;
    CKFavStreamState *st = nil;
    @synchronized (self.states) {
        st = self.states[@(dataTask.taskIdentifier)];
    }
    if (!st || !data.length) return;
    if (st.buffer.length + data.length > st.maxBytes) {
        if (st.stopOnLimit) {
            NSUInteger room = st.maxBytes > st.buffer.length ? (st.maxBytes - st.buffer.length) : 0;
            if (room > 0) [st.buffer appendBytes:data.bytes length:room];
            st.stoppedAtCap = YES;
            [dataTask cancel];
        } else {
            st.exceeded = YES;
            [st.buffer setLength:0];
            [dataTask cancel];
        }
        return;
    }
    [st.buffer appendData:data];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError * _Nullable)error {
    (void)session;
    CKFavStreamState *st = nil;
    @synchronized (self.states) {
        NSNumber *key = @(task.taskIdentifier);
        st = self.states[key];
        [self.states removeObjectForKey:key];
    }
    if (!st || !st.completion) return;
    if (st.stoppedAtCap && error && [error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) {
        st.completion(st.buffer, st.response, nil, NO);
        return;
    }
    if (st.exceeded) {
        st.completion(nil, st.response, error, YES);
        return;
    }
    st.completion(error ? nil : st.buffer, st.response, error, NO);
}
@end

static CKFavSessionDelegate *gFavDelegate = nil;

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
        gFavDelegate = [CKFavSessionDelegate new];
        sess = [NSURLSession sessionWithConfiguration:cfg delegate:gFavDelegate delegateQueue:nil];
    });
    return sess;
}

static void CKFavStartStreamRequest(NSURLRequest *req,
                                    NSUInteger maxBytes,
                                    BOOL stopOnLimit,
                                    BOOL expectImage,
                                    CKFavStreamCompletion completion) {
    NSURLSession *sess = CKFavSession();
    NSURLSessionDataTask *task = [sess dataTaskWithRequest:req];
    [gFavDelegate registerTask:task maxBytes:maxBytes stopOnLimit:stopOnLimit expectImage:expectImage completion:completion];
    [task resume];
}

// Parse <link rel="...icon..." href="..."> from HTML <head> when direct /favicon.* probes miss.
static NSArray<NSString *> *CKFavParseHTMLLinks(NSData *htmlData, NSURL *baseURL) {
    if (!htmlData.length || !baseURL) return @[];
    NSUInteger cap = MIN(htmlData.length, CKFavMaxHTMLBytes);
    NSString *html = [[NSString alloc] initWithBytes:htmlData.bytes length:cap encoding:NSUTF8StringEncoding];
    if (!html) html = [[NSString alloc] initWithBytes:htmlData.bytes length:cap encoding:NSISOLatin1StringEncoding];
    if (!html.length) return @[];

    static NSRegularExpression *linkRe = nil, *relRe = nil, *hrefRe = nil;
    static dispatch_once_t reOnce;
    dispatch_once(&reOnce, ^{
        linkRe = [NSRegularExpression regularExpressionWithPattern:@"<link\\b[^>]*>" options:NSRegularExpressionCaseInsensitive error:nil];
        relRe = [NSRegularExpression regularExpressionWithPattern:@"\\brel\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))" options:NSRegularExpressionCaseInsensitive error:nil];
        hrefRe = [NSRegularExpression regularExpressionWithPattern:@"\\bhref\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))" options:NSRegularExpressionCaseInsensitive error:nil];
    });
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
        if (z10 && ((v6.s6_addr[10] == 0xFF && v6.s6_addr[11] == 0xFF) || (v6.s6_addr[10] == 0 && v6.s6_addr[11] == 0))) {
            return CKFavIsPrivateIPv4(tail4);
        }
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
        if (raw.length <= CKFavMaxSVGBytes) { done(raw, NO); return; }
        CKFavTryCandidates(candidates, index + 1, transient, done);
        return;
    }
    NSURL *u = [NSURL URLWithString:raw];
    if (!u || (![u.scheme.lowercaseString isEqualToString:@"https"] && ![u.scheme.lowercaseString isEqualToString:@"http"]) || CKFavIsPrivateHost(u.host)) {
        CKFavTryCandidates(candidates, index + 1, transient, done);
        return;
    }
    NSURLRequest *req = [NSURLRequest requestWithURL:u];
    CKFavStartStreamRequest(req, CKFavMaxImageBytes, NO, YES, ^(NSData * _Nullable data, NSURLResponse * _Nullable resp, NSError * _Nullable err, BOOL exceeded) {
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        if (!err && !exceeded && data.length && data.length <= CKFavMaxImageBytes && (!http || (http.statusCode >= 200 && http.statusCode < 300))) {
            NSString *uri = CKFaviconDataToURI(data, resp.MIMEType);
            if (uri.length) {
                done(uri, NO);
                return;
            }
        }
        CKFavTryCandidates(candidates, index + 1, transient || CKFavIsTransient(http), done);
    });
}

static void CKFavDrainPendingFetches(void) {
    CKFavFetchBlock next = nil;
    @synchronized (gFavLock) {
        if (gFavActiveFetches < CKFavMaxConcurrentFetches && gFavPendingFetches.count > 0) {
            next = gFavPendingFetches.firstObject;
            [gFavPendingFetches removeObjectAtIndex:0];
            gFavActiveFetches++;
        }
    }
    if (next) next();
}

static void CKFavFinishHost(NSString *host, NSSet<NSString *> *candidates, NSString * _Nullable dataUrl, BOOL transient) {
    NSArray<CKFavCallback> *cbs = nil;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    @synchronized (gFavLock) {
        cbs = [gFavInFlight[host] copy];
        [gFavInFlight removeObjectForKey:host];
        if (gFavActiveFetches > 0) gFavActiveFetches--;
        if (dataUrl.length) {
            gFavCache[host] = dataUrl;
            gFavLRU[host] = @(now);
            [gFavMissedAt removeObjectForKey:host];
            [gFavMissedCandidates removeObjectForKey:host];
        } else {
            gFavMissedCandidates[host] = candidates;
            gFavMissedAt[host] = @(now + (transient ? 60.0 : 300.0));
            if (gFavMissedAt.count > CKFavMaxMissedEntries) {
                CKFavPruneMetadataLocked(now);
            }
        }
    }
    CKFavDrainPendingFetches();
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
    BOOL runNow = NO;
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
    CKFavFetchBlock startFetch = ^{
        CKFavTryCandidates(list, 0, NO, ^(NSString * _Nullable dataUrl, BOOL transient) {
            if (dataUrl.length || !allowHtmlFallback) {
                CKFavFinishHost(host, seen, dataUrl, transient);
                return;
            }
            // Direct probes missed: stream up to 48 KiB of HTML <head> to discover <link rel="icon">.
            NSURL *pageURL = [NSURL URLWithString:[base stringByAppendingString:@"/"]];
            if (!pageURL || CKFavIsPrivateHost(pageURL.host)) { CKFavFinishHost(host, seen, nil, transient); return; }
            NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:pageURL];
            [req setValue:@"text/html,application/xhtml+xml;q=0.9,*/*;q=0.5" forHTTPHeaderField:@"Accept"];
            CKFavStartStreamRequest(req, CKFavMaxHTMLBytes, YES, NO, ^(NSData * _Nullable htmlData, NSURLResponse * _Nullable resp, NSError * _Nullable err, BOOL exceeded) {
                (void)exceeded;
                BOOL blocked = transient || CKFavIsTransient([resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil);
                if (err || !htmlData.length) { CKFavFinishHost(host, seen, nil, blocked); return; }
                NSArray<NSString *> *htmlCands = CKFavParseHTMLLinks(htmlData, resp.URL ?: pageURL);
                NSMutableArray<NSString *> *fresh = [NSMutableArray array];
                for (NSString *c in htmlCands) {
                    if (![seen containsObject:c]) [fresh addObject:c];
                }
                if (!fresh.count) { CKFavFinishHost(host, seen, nil, blocked); return; }
                CKFavTryCandidates(fresh, 0, blocked, ^(NSString * _Nullable htmlIcon, BOOL stillBlocked) {
                    CKFavFinishHost(host, seen, htmlIcon, stillBlocked);
                });
            });
        });
    };

    @synchronized (gFavLock) {
        NSString *existing = gFavCache[host];
        if (existing.length && !forceRefresh) {
            gFavLRU[host] = @(CFAbsoluteTimeGetCurrent());
            dispatch_async(dispatch_get_main_queue(), ^{ completion(existing); });
            return;
        }
        NSMutableArray<CKFavCallback> *waiters = gFavInFlight[host];
        if (waiters) {
            // A page may supply an icon while a bookmark prefetch is still probing defaults.
            [waiters addObject:^(NSString *dataUrl) {
                if (!dataUrl && pageCandidates.count) CKFaviconResolveForHost(rawHost, originURL, pageCandidates, NO, completion);
                else completion(dataUrl);
            }];
            return;
        }
        NSNumber *retryAt = gFavMissedAt[host];
        // Detector and navigation callbacks can report different subsets of the same links.
        if (!forceRefresh && retryAt && CFAbsoluteTimeGetCurrent() < retryAt.doubleValue &&
            [seen isSubsetOfSet:gFavMissedCandidates[host]]) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
            return;
        }
        gFavInFlight[host] = [NSMutableArray arrayWithObject:[completion copy]];
        if (gFavActiveFetches < CKFavMaxConcurrentFetches) {
            gFavActiveFetches++;
            runNow = YES;
        } else {
            [gFavPendingFetches addObject:[startFetch copy]];
        }
    }

    if (runNow) startFetch();
}

void CKFaviconPrefetchForURL(NSString *urlStr, void (^completion)(NSString * _Nullable dataUrl)) {
    NSURL *u = [NSURL URLWithString:urlStr];
    if (!u || !u.host.length) { completion(nil); return; }
    NSString *existing = CKFaviconCachedExactForHost(u.host);
    if (existing.length) { completion(existing); return; }
    NSString *origin = [NSString stringWithFormat:@"%@://%@%@",
        u.scheme ?: @"https", u.host, u.port ? [NSString stringWithFormat:@":%@", u.port] : @""];
    CKFaviconResolveForHost(u.host, origin, nil, NO, completion);
}

NS_ASSUME_NONNULL_END
