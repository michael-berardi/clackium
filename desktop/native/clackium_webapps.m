// Clackium Standalone Web Apps (PWA / App Mode) engine for macOS.
// Smart manifest/icon detection, high-res .icns icon synthesis, APFS-cloned native .app bundling,
// Dock integration, and standalone Web App registry.

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include <sys/clonefile.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *CKWebAppsDataDir(void) {
    NSString *env = NSProcessInfo.processInfo.environment[@"CLACKIUM_DATA_DIR"];
    if (env.length) return env;
    return [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/clackium"];
}

static NSString *CKWebAppsRegistryPath(void) {
    return [CKWebAppsDataDir() stringByAppendingPathComponent:@"webapps.json"];
}

static NSString *CKWebAppsInstallDir(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/Clackium Apps"];
}

// FNV-1a, for stable slug suffixes only.
static NSString *CKWebAppShortHash(NSString *s) {
    uint32_t h = 2166136261u;
    for (const char *p = s.UTF8String; p && *p; p++) h = (h ^ (uint8_t)*p) * 16777619u;
    return [NSString stringWithFormat:@"%08x", h];
}

static BOOL CKWebAppHasNonLatin(NSString *name) {
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar c = [name characterAtIndex:i];
        if (c > 127 && [NSCharacterSet.alphanumericCharacterSet characterIsMember:c]) return YES;
    }
    return !name.length;
}

static NSString *CKWebAppSlug(NSString *name, NSString *url) {
    NSMutableString *out = [NSMutableString new];
    NSString *low = name.lowercaseString ?: @"app";
    BOOL lastDash = NO;
    for (NSUInteger i = 0; i < low.length; i++) {
        unichar c = [low characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [out appendFormat:@"%C", c];
            lastDash = NO;
        } else if (!lastDash && out.length > 0) {
            [out appendString:@"-"];
            lastDash = YES;
        }
    }
    while ([out hasSuffix:@"-"]) [out deleteCharactersInRange:NSMakeRange(out.length - 1, 1)];
    NSString *slug = out.length > 48 ? [out substringToIndex:48] : out;
    if (!slug.length) slug = @"webapp";
    // Non-Latin letters are dropped above, so disambiguate with a stable hash.
    if ([slug isEqualToString:@"webapp"] || CKWebAppHasNonLatin(name)) {
        return [NSString stringWithFormat:@"%@-%@", slug, CKWebAppShortHash([NSString stringWithFormat:@"%@\n%@", name, url])];
    }
    return slug;
}

static NSString *CKWebAppSafeFileName(NSString *name) {
    NSString *trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return @"Web App";
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|\n\r\t"];
    NSArray<NSString *> *parts = [trimmed componentsSeparatedByCharactersInSet:bad];
    NSString *clean = [[parts componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!clean.length) return @"Web App";
    if (clean.length > 64) clean = [clean substringToIndex:64];
    return clean;
}

static NSString * _Nullable CKWebAppReadIconDataURL(NSString *appPath) {
    NSString *icnsPath = [appPath stringByAppendingPathComponent:@"Contents/Resources/AppIcon.icns"];
    NSImage *img = [[NSImage alloc] initWithContentsOfFile:icnsPath];
    if (!img) return nil;
    NSSize sz = NSMakeSize(64, 64);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                    pixelsWide:64
                                                                    pixelsHigh:64
                                                                 bitsPerSample:8
                                                               samplesPerPixel:4
                                                                      hasAlpha:YES
                                                                      isPlanar:NO
                                                                colorSpaceName:NSDeviceRGBColorSpace
                                                                   bytesPerRow:0
                                                                  bitsPerPixel:0];
    if (!rep) return nil;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    ctx.imageInterpolation = NSImageInterpolationHigh;
    [NSGraphicsContext setCurrentContext:ctx];
    [img drawInRect:NSMakeRect(0, 0, sz.width, sz.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png.length) return nil;
    return [NSString stringWithFormat:@"data:image/png;base64,%@", [png base64EncodedStringWithOptions:0]];
}

// Detect whether the currently running bundle IS a standalone Clackium Web App.
NSDictionary * _Nullable CKWebAppDetectSelfConfig(void) {
    NSString *cfgPath = [[NSBundle mainBundle] pathForResource:@"webapp" ofType:@"json"];
    if (!cfgPath.length) {
        NSString *envPath = NSProcessInfo.processInfo.environment[@"CLACKIUM_WEBAPP_CONFIG"];
        if (envPath.length && [NSFileManager.defaultManager fileExistsAtPath:envPath]) {
            cfgPath = envPath;
        }
    }
    if (!cfgPath.length) {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        for (NSUInteger i = 1; i + 1 < args.count; i++) {
            if ([args[i] isEqualToString:@"--webapp-config"]) {
                cfgPath = args[i + 1];
                break;
            }
        }
    }
    if (!cfgPath.length) return nil;
    NSData *d = [NSData dataWithContentsOfFile:cfgPath];
    if (!d.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![obj isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *m = [(NSDictionary *)obj mutableCopy];
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    NSString *iconData = CKWebAppReadIconDataURL(bundlePath);
    if (iconData.length) m[@"iconDataUrl"] = iconData;
    return m;
}

// Smart Web App detector UserScript injected into every tab.
// Reads Web App Manifest (<link rel="manifest">), apple-touch-icon, high-res favicons, and PWA metadata.
WKUserScript *CKWebAppDetectorUserScript(void) {
    static NSString *const src =
        @"(function(){\n"
        @"  if (window !== window.top) return;\n"
        @"  if (window.__ckWebAppDetector) return;\n"
        @"  window.__ckWebAppDetector = true;\n"
        @"  let lastSent = '';\n"
        @"  function parseSize(s) {\n"
        @"    if (!s || s === 'any') return 512;\n"
        @"    let best = 0;\n"
        @"    for (const tok of String(s).toLowerCase().split(/\\s+/)) {\n"
        @"      const m = tok.match(/^(\\d+)x(\\d+)$/);\n"
        @"      if (m) best = Math.max(best, Math.min(parseInt(m[1], 10), parseInt(m[2], 10)));\n"
        @"    }\n"
        @"    return best;\n"
        @"  }\n"
        @"  function absUrl(u, base) {\n"
        @"    try { return new URL(u, base || location.href).href; } catch (_) { return ''; }\n"
        @"  }\n"
        @"  function pickBestIcon(list) {\n"
        @"    if (!list || !list.length) return '';\n"
        @"    const scored = list.filter(x => x && x.url).map(x => {\n"
        @"      let score = x.size || 0;\n"
        @"      const u = x.url.toLowerCase();\n"
        @"      const t = (x.type || '').toLowerCase();\n"
        @"      if (t.includes('png') || u.endsWith('.png') || u.includes('.png?')) score += 60;\n"
        @"      else if (t.includes('webp') || u.endsWith('.webp')) score += 40;\n"
        @"      else if (t.includes('svg') || u.endsWith('.svg')) score += 20;\n"
        @"      else if (u.endsWith('.ico')) score -= 40;\n"
        @"      if (x.source === 'manifest') score += 80;\n"
        @"      else if (x.source === 'apple') score += 55;\n"
        @"      if ((x.purpose || '').includes('any')) score += 15;\n"
        @"      if ((x.purpose || '').includes('monochrome')) score -= 120;\n"
        @"      return { url: x.url, score };\n"
        @"    }).sort((a, b) => b.score - a.score);\n"
        @"    return scored.length ? scored[0].url : '';\n"
        @"  }\n"
        @"  function cleanSiteName(raw) {\n"
        @"    if (!raw) return '';\n"
        @"    let s = String(raw).trim();\n"
        @"    s = s.replace(/^\\(\\d+\\)\\s*/, '');\n"
        @"    for (const sep of [' - ', ' | ', ' — ', ' · ', ' : ']) {\n"
        @"      const lastIdx = s.lastIndexOf(sep);\n"
        @"      if (lastIdx > 0 && s.length - lastIdx - sep.length <= 28) {\n"
        @"        const tail = s.slice(lastIdx + sep.length).trim();\n"
        @"        if (tail.length >= 2) { s = tail; break; }\n"
        @"      }\n"
        @"      const firstIdx = s.indexOf(sep);\n"
        @"      if (firstIdx >= 2 && firstIdx <= 24) {\n"
        @"        const head = s.slice(0, firstIdx).trim();\n"
        @"        if (head.length >= 2) { s = head; break; }\n"
        @"      }\n"
        @"    }\n"
        @"    if (s.length <= 48) return s;\n"
        @"    const space = s.lastIndexOf(' ', 48);\n"
        @"    return s.slice(0, space >= 16 ? space : 48).replace(/[\\s,;:|·—–-]+$/, '');\n"
        @"  }\n"
        @"  async function detect() {\n"
        @"    try {\n"
        @"      const currentUrl = location.href;\n"
        @"      const proto = location.protocol;\n"
        @"      if (proto !== 'https:' && proto !== 'http:') return;\n"
        @"      const icons = [];\n"
        @"      document.querySelectorAll('link[rel]').forEach(el => {\n"
        @"        const rel = (el.getAttribute('rel') || '').toLowerCase();\n"
        @"        const href = el.getAttribute('href');\n"
        @"        if (!href) return;\n"
        @"        const url = absUrl(href);\n"
        @"        if (!url) return;\n"
        @"        const sz = parseSize(el.getAttribute('sizes'));\n"
        @"        if (rel.includes('apple-touch-icon')) icons.push({ url, size: sz || 180, type: el.getAttribute('type') || '', source: 'apple' });\n"
        @"        else if (rel.includes('icon')) icons.push({ url, size: sz || 32, type: el.getAttribute('type') || '', source: 'icon' });\n"
        @"      });\n"
        @"      const ogSite = document.querySelector('meta[property=\"og:site_name\"]')?.getAttribute('content') || '';\n"
        @"      const appNameMeta = document.querySelector('meta[name=\"application-name\"]')?.getAttribute('content') || '';\n"
        @"      const appleCapable = (document.querySelector('meta[name=\"apple-mobile-web-app-capable\"]')?.getAttribute('content') || '').toLowerCase() === 'yes';\n"
        @"      const appleTitle = document.querySelector('meta[name=\"apple-mobile-web-app-title\"]')?.getAttribute('content') || '';\n"
        @"      let themeColor = document.querySelector('meta[name=\"theme-color\"]')?.getAttribute('content') || '';\n"
        @"      let name = appNameMeta || appleTitle || ogSite || cleanSiteName(document.title) || location.hostname.replace(/^www\\./, '');\n"
        @"      let startUrl = location.origin + '/';\n"
        @"      let scope = location.origin + '/';\n"
        @"      let installable = appleCapable;\n"
        @"      const manifestLink = document.querySelector('link[rel=\"manifest\"]');\n"
        @"      if (manifestLink && manifestLink.href) {\n"
        @"        try {\n"
        @"          const mUrl = manifestLink.href;\n"
        @"          const mc = (window.__ckManifestCache = window.__ckManifestCache || new Map());\n"
        @"          let mp = mc.get(mUrl);\n"
        @"          if (!mp) {\n"
        @"            mp = fetch(mUrl, { credentials: 'same-origin' }).then(r => r.ok ? r.json() : null).catch(() => null);\n"
        @"            mc.set(mUrl, mp);\n"
        @"          }\n"
        @"          const m = await mp;\n"
        @"          if (m) {\n"
        @"            if (m && typeof m === 'object') {\n"
        @"              const mName = (m.short_name || m.name || '').trim();\n"
        @"              if (mName) name = mName;\n"
        @"              if (m.start_url) startUrl = absUrl(m.start_url, mUrl) || startUrl;\n"
        @"              if (m.scope) scope = absUrl(m.scope, mUrl) || scope;\n"
        @"              if (m.theme_color) themeColor = m.theme_color;\n"
        @"              if (Array.isArray(m.icons)) {\n"
        @"                for (const ic of m.icons) {\n"
        @"                  if (ic && ic.src) {\n"
        @"                    const iu = absUrl(ic.src, mUrl);\n"
        @"                    if (iu) icons.push({ url: iu, size: parseSize(ic.sizes), type: ic.type || '', purpose: ic.purpose || '', source: 'manifest' });\n"
        @"                  }\n"
        @"                }\n"
        @"              }\n"
        @"              const disp = String(m.display || '').toLowerCase();\n"
        @"              if (mName && (disp === 'standalone' || disp === 'minimal-ui' || disp === 'fullscreen' || disp === 'window-controls-overlay' || (Array.isArray(m.icons) && m.icons.length > 0))) {\n"
        @"                installable = true;\n"
        @"              }\n"
        @"            }\n"
        @"          }\n"
        @"        } catch (_) {}\n"
        @"      }\n"
        @"      const iconUrl = pickBestIcon(icons) || (location.origin + '/favicon.ico');\n"
        @"      const fallbackIcons = [];\n"
        @"      const seen = new Set([iconUrl]);\n"
        @"      for (const ic of icons) { if (ic.url && !seen.has(ic.url)) { seen.add(ic.url); fallbackIcons.push(ic.url); if (fallbackIcons.length >= 6) break; } }\n"
        @"      if (location.href !== currentUrl) return;\n"
        @"      const payload = { installable, name, url: startUrl, currentUrl, scope, host: location.hostname, iconUrl, fallbackIcons, themeColor };\n"
        @"      const key = JSON.stringify(payload);\n"
        @"      if (key !== lastSent && window.webkit?.messageHandlers?.clackiumWebApp) {\n"
        @"        lastSent = key;\n"
        @"        window.webkit.messageHandlers.clackiumWebApp.postMessage(payload);\n"
        @"      }\n"
        @"    } catch (_) {}\n"
        @"  }\n"
        @"  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => setTimeout(detect, 180));\n"
        @"  else setTimeout(detect, 180);\n"
        @"  window.addEventListener('load', () => setTimeout(detect, 300));\n"
        @"  window.addEventListener('pageshow', e => { if (e.persisted) { lastSent = ''; setTimeout(detect, 0); } });\n"
        @"  const origReplace = history.replaceState;\n"
        @"  if (origReplace) history.replaceState = function() { const r = origReplace.apply(this, arguments); setTimeout(detect, 350); return r; };\n"
        @"  window.addEventListener('hashchange', () => setTimeout(detect, 350));\n"
        @"  const origPush = history.pushState;\n"
        @"  if (origPush) history.pushState = function() { const r = origPush.apply(this, arguments); setTimeout(detect, 350); return r; };\n"
        @"  window.addEventListener('popstate', () => setTimeout(detect, 350));\n"
        @"})();\n";
    static WKUserScript *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cached = [[WKUserScript alloc] initWithSource:src
                                        injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
                                     forMainFrameOnly:YES];
    });
    return cached;
}

// Parse hex color like #rrggbb or #rgb
static NSColor * _Nullable CKParseHexColor(NSString * _Nullable hex) {
    if (![hex isKindOfClass:NSString.class] || !hex.length) return nil;
    NSString *s = [hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    if (s.length == 3) {
        s = [NSString stringWithFormat:@"%C%C%C%C%C%C",
             [s characterAtIndex:0], [s characterAtIndex:0],
             [s characterAtIndex:1], [s characterAtIndex:1],
             [s characterAtIndex:2], [s characterAtIndex:2]];
    }
    if (s.length != 6) return nil;
    unsigned int rgb = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&rgb]) return nil;
    return [NSColor colorWithSRGBRed:((rgb >> 16) & 0xFF) / 255.0
                               green:((rgb >> 8) & 0xFF) / 255.0
                                blue:(rgb & 0xFF) / 255.0
                               alpha:1.0];
}

// Download icon data synchronously (called on background queue).
static NSImage * _Nullable CKFetchIconImage(NSArray<NSString *> *urls) {
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 8.0;
    cfg.timeoutIntervalForResource = 12.0;
    cfg.HTTPAdditionalHeaders = @{
        @"User-Agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    };
    NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg];
    NSImage *bestImg = nil;
    CGFloat bestArea = 0;

    for (NSString *raw in urls) {
        if (![raw isKindOfClass:NSString.class] || !raw.length) continue;
        NSURL *u = [NSURL URLWithString:raw];
        NSString *sch = u.scheme.lowercaseString ?: @"";
        if (!u || (![sch isEqualToString:@"https"] && ![sch isEqualToString:@"http"])) continue;

        __block NSData *data = nil;
        {
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            NSURLSessionDataTask *task = [sess dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                if (!e && d.length > 64 && d.length <= 2 * 1024 * 1024) {
                    NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)r statusCode] : 200;
                    if (code >= 200 && code < 300) data = d;
                }
                dispatch_semaphore_signal(sem);
            }];
            [task resume];
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(9 * NSEC_PER_SEC)));
        }
        if (!data.length) continue;
        NSImage *img = [[NSImage alloc] initWithData:data];
        if (!img || img.size.width < 16 || img.size.height < 16) continue;
        CGFloat area = img.size.width * img.size.height;
        for (NSImageRep *rep in img.representations) {
            if (rep.pixelsWide * rep.pixelsHigh > area) area = rep.pixelsWide * rep.pixelsHigh;
        }
        if (area > bestArea) {
            bestArea = area;
            bestImg = img;
            if (area >= 128 * 128) break; // crisp enough for macOS app icon
        }
    }
    [sess finishTasksAndInvalidate];
    return bestImg;
}

// Render a crisp 1024x1024 macOS squircle-framed app icon PNG from an NSImage (or clean monogram fallback).
static BOOL CKRenderMacOSAppIconPNG(NSImage * _Nullable sourceImg, NSString *appName, NSString * _Nullable themeColorHex, NSString *outPngPath) {
    const int N = 1024;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                    pixelsWide:N
                                                                    pixelsHigh:N
                                                                 bitsPerSample:8
                                                               samplesPerPixel:4
                                                                      hasAlpha:YES
                                                                      isPlanar:NO
                                                                colorSpaceName:NSDeviceRGBColorSpace
                                                                   bytesPerRow:0
                                                                  bitsPerPixel:0];
    if (!rep) return NO;

    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *nsCtx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    nsCtx.imageInterpolation = NSImageInterpolationHigh;
    [NSGraphicsContext setCurrentContext:nsCtx];
    CGContextRef cg = nsCtx.CGContext;
    CGContextClearRect(cg, CGRectMake(0, 0, N, N));

    // Standard macOS Big Sur / Sequoia / Tahoe 824x824 icon tile inside 1024x1024 canvas
    CGRect tile = CGRectMake(100, 100, 824, 824);
    CGFloat radius = 185.0;
    NSBezierPath *squircle = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:radius yRadius:radius];

    // Subtle soft drop shadow
    CGContextSaveGState(cg);
    NSShadow *shadow = [NSShadow new];
    shadow.shadowColor = [[NSColor blackColor] colorWithAlphaComponent:0.28];
    shadow.shadowOffset = NSMakeSize(0, -14);
    shadow.shadowBlurRadius = 26.0;
    [shadow set];
    [[NSColor whiteColor] setFill];
    [squircle fill];
    CGContextRestoreGState(cg);

    // Clip to macOS squircle
    CGContextSaveGState(cg);
    [squircle addClip];

    // Check if source image is opaque full-bleed or has transparent margins
    BOOL drawOpaqueBackdrop = YES;
    NSColor *bgColor = [NSColor colorWithSRGBRed:0.98 green:0.98 blue:0.99 alpha:1.0];
    if (sourceImg) {
        // Inspect corners to see if image is transparent logo vs full-bleed square icon
        NSBitmapImageRep *probe = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                          pixelsWide:32 pixelsHigh:32
                                                                       bitsPerSample:8 samplesPerPixel:4
                                                                            hasAlpha:YES isPlanar:NO
                                                                      colorSpaceName:NSDeviceRGBColorSpace
                                                                         bytesPerRow:0 bitsPerPixel:0];
        if (probe) {
            [NSGraphicsContext saveGraphicsState];
            [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:probe]];
            [sourceImg drawInRect:NSMakeRect(0, 0, 32, 32) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
            [NSGraphicsContext restoreGraphicsState];
            NSColor *c0 = [probe colorAtX:1 y:1];
            NSColor *c1 = [probe colorAtX:30 y:30];
            if (c0.alphaComponent > 0.92 && c1.alphaComponent > 0.92) {
                drawOpaqueBackdrop = NO; // Full-bleed icon (e.g., Claude, linear, etc.)
            } else {
                // Transparent logo (e.g., YouTube red play mark, Google Voice icon) -> crisp light/tinted macOS tile
                NSColor *theme = CKParseHexColor(themeColorHex);
                if (theme) {
                    NSColor *srgb = [theme colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                    CGFloat lum = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent;
                    // For dark themes like YouTube (#0f0f0f/#212121), clean crisp white tile makes the red YouTube logo pop just like the native icon!
                    bgColor = (lum > 0.85) ? srgb : [NSColor colorWithSRGBRed:0.985 green:0.985 blue:0.992 alpha:1.0];
                }
            }
        }
    }

    if (drawOpaqueBackdrop) {
        if (!sourceImg) {
            // Sleek obsidian-indigo gradient monogram when site has zero icon
            NSGradient *grad = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.16 green:0.20 blue:0.38 alpha:1.0]
                                                             endingColor:[NSColor colorWithSRGBRed:0.07 green:0.08 blue:0.16 alpha:1.0]];
            [grad drawInRect:tile angle:-90.0];
        } else {
            NSGradient *grad = [[NSGradient alloc] initWithStartingColor:bgColor
                                                             endingColor:[bgColor blendedColorWithFraction:0.06 ofColor:[NSColor blackColor]]];
            [grad drawInRect:tile angle:-90.0];
        }
    }

    if (sourceImg) {
        CGFloat inset = drawOpaqueBackdrop ? 118.0 : 0.0;
        CGRect dst = CGRectInset(tile, inset, inset);
        // Preserve aspect ratio
        NSSize isz = sourceImg.size;
        if (isz.width > 0 && isz.height > 0) {
            CGFloat scale = MIN(dst.size.width / isz.width, dst.size.height / isz.height);
            CGFloat dw = isz.width * scale;
            CGFloat dh = isz.height * scale;
            dst = CGRectMake(CGRectGetMidX(dst) - dw * 0.5, CGRectGetMidY(dst) - dh * 0.5, dw, dh);
        }
        [sourceImg drawInRect:dst fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    } else {
        NSString *letter = appName.length ? [[appName substringToIndex:1] uppercaseString] : @"W";
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:420 weight:NSFontWeightBold],
            NSForegroundColorAttributeName: [NSColor whiteColor]
        };
        NSSize ts = [letter sizeWithAttributes:attrs];
        [letter drawAtPoint:NSMakePoint(CGRectGetMidX(tile) - ts.width * 0.5, CGRectGetMidY(tile) - ts.height * 0.52) withAttributes:attrs];
    }

    // Subtle luminous top glass rim inside squircle
    [[[NSColor whiteColor] colorWithAlphaComponent:0.22] setStroke];
    squircle.lineWidth = 6.0;
    [squircle stroke];

    CGContextRestoreGState(cg);
    [NSGraphicsContext restoreGraphicsState];

    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return png.length > 0 && [png writeToFile:outPngPath atomically:YES];
}

static BOOL CKWebAppRunTool(NSString *path, NSArray<NSString *> *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = args;
    task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) return NO;
    [task waitUntilExit];
    return task.terminationReason == NSTaskTerminationReasonExit && task.terminationStatus == 0;
}

static BOOL CKWebAppSign(NSString *app) {
    return CKWebAppRunTool(@"/usr/bin/codesign", @[@"--force", @"--deep", @"--sign", @"-", app]) &&
           CKWebAppRunTool(@"/usr/bin/codesign", @[@"--verify", @"--deep", @"--strict", app]);
}

static BOOL CKBuildICNSFromPNG(NSString *pngPath, NSString *outIcnsPath) {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"clackium-icon-%@", NSUUID.UUID.UUIDString]];
    NSString *iconset = [tmp stringByAppendingPathComponent:@"AppIcon.iconset"];
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL ok = [fm createDirectoryAtPath:iconset withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSNumber *sz in @[@16, @32, @128, @256, @512]) {
        for (int scale = 1; scale <= 2 && ok; ++scale) {
            NSString *size = @(sz.intValue * scale).stringValue;
            NSString *name = [NSString stringWithFormat:@"icon_%@x%@%@.png", sz, sz, scale == 1 ? @"" : @"@2x"];
            ok = CKWebAppRunTool(@"/usr/bin/sips", @[@"-z", size, size, pngPath, @"--out", [iconset stringByAppendingPathComponent:name]]);
        }
    }
    ok = ok && CKWebAppRunTool(@"/usr/bin/iconutil", @[@"-c", @"icns", iconset, @"-o", outIcnsPath]) && [fm fileExistsAtPath:outIcnsPath];
    [fm removeItemAtPath:tmp error:nil];
    return ok;
}

static NSString *CKFindClackiumDesktopBinary(void) {
    NSString *std = @"/Applications/Clackium.app/Contents/MacOS/clackium-desktop";
    if ([NSFileManager.defaultManager isExecutableFileAtPath:std]) return std;
    NSString *cur = NSProcessInfo.processInfo.arguments.firstObject;
    if (cur.length && [NSFileManager.defaultManager isExecutableFileAtPath:cur]) return cur;
    return std;
}

static BOOL CKAddAppToDock(NSString *appPath) {
    NSString *py =
        @"import plistlib, subprocess, sys, urllib.parse, os\n"
        @"app_path = os.path.abspath(sys.argv[1])\n"
        @"label = os.path.splitext(os.path.basename(app_path))[0]\n"
        @"url_str = 'file://' + urllib.parse.quote(app_path) + '/'\n"
        @"raw = subprocess.check_output(['defaults', 'export', 'com.apple.dock', '-'])\n"
        @"d = plistlib.loads(raw)\n"
        @"apps = d.get('persistent-apps', [])\n"
        @"for item in apps:\n"
        @"    u = urllib.parse.unquote(item.get('tile-data', {}).get('file-data', {}).get('_CFURLString', '')).rstrip('/')\n"
        @"    if u == 'file://' + app_path:\n"
        @"        sys.exit(0)\n"
        @"entry = {\n"
        @"    'tile-data': {\n"
        @"        'file-data': {'_CFURLString': url_str, '_CFURLStringType': 15},\n"
        @"        'file-label': label,\n"
        @"        'file-type': 41,\n"
        @"    },\n"
        @"    'tile-type': 'file-tile',\n"
        @"}\n"
        @"apps.append(entry)\n"
        @"d['persistent-apps'] = apps\n"
        @"p = subprocess.Popen(['defaults', 'import', 'com.apple.dock', '-'], stdin=subprocess.PIPE)\n"
        @"p.communicate(plistlib.dumps(d, fmt=plistlib.FMT_BINARY))\n"
        @"subprocess.call(['killall', 'Dock'])\n";
    return CKWebAppRunTool(@"/usr/bin/python3", @[@"-c", py, appPath]);
}

// In-memory list cache: decoding and encoding every icon is too slow for each navigation.
static NSArray<NSDictionary *> * _Nullable gWebAppList;
static NSString * _Nullable gWebAppListKey;

static void CKWebAppInvalidateList(void) {
    @synchronized (NSFileManager.class) { gWebAppList = nil; }
}

static NSArray<NSDictionary *> *CKWebAppReadList(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *regPath = CKWebAppsRegistryPath();
    NSMutableArray<NSDictionary *> *out = [NSMutableArray new];
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet new];

    // Load saved registry entries that still exist on disk
    NSData *d = [NSData dataWithContentsOfFile:regPath];
    id parsed = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([parsed isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)parsed) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSString *ap = item[@"appPath"];
            if (![ap isKindOfClass:NSString.class] || ![fm fileExistsAtPath:ap]) continue;
            [seenPaths addObject:ap];
            NSMutableDictionary *m = [(NSDictionary *)item mutableCopy];
            NSString *icon = CKWebAppReadIconDataURL(ap);
            if (icon.length) m[@"iconDataUrl"] = icon;
            [out addObject:m];
        }
    }

    // Also scan ~/Applications/Clackium Apps for any manually installed bundles
    NSString *dir = CKWebAppsInstallDir();
    for (NSString *name in ([fm contentsOfDirectoryAtPath:dir error:nil] ?: @[])) {
        if ([name hasPrefix:@"."] || ![name hasSuffix:@".app"]) continue;
        NSString *ap = [dir stringByAppendingPathComponent:name];
        if ([seenPaths containsObject:ap]) continue;
        NSString *cfgPath = [ap stringByAppendingPathComponent:@"Contents/Resources/webapp.json"];
        NSData *cd = [NSData dataWithContentsOfFile:cfgPath];
        id co = cd.length ? [NSJSONSerialization JSONObjectWithData:cd options:0 error:nil] : nil;
        if (![co isKindOfClass:NSDictionary.class]) continue;
        NSMutableDictionary *m = [(NSDictionary *)co mutableCopy];
        m[@"appPath"] = ap;
        NSString *icon = CKWebAppReadIconDataURL(ap);
        if (icon.length) m[@"iconDataUrl"] = icon;
        [out addObject:m];
    }
    return out;
}


NSArray<NSDictionary *> *CKWebAppList(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    // The registry mtime is included so writes by another Clackium process are seen too.
    NSString *key = [NSString stringWithFormat:@"%f|%f|%@",
        [fm attributesOfItemAtPath:CKWebAppsInstallDir() error:nil].fileModificationDate.timeIntervalSinceReferenceDate,
        [fm attributesOfItemAtPath:CKWebAppsRegistryPath() error:nil].fileModificationDate.timeIntervalSinceReferenceDate,
        CKWebAppsRegistryPath()];
    @synchronized (NSFileManager.class) {
        if (!gWebAppList || ![gWebAppListKey isEqualToString:key]) {
            gWebAppList = [CKWebAppReadList() copy];
            gWebAppListKey = key;
        }
        return gWebAppList;
    }
}

static BOOL CKWebAppSaveRegistry(NSArray<NSDictionary *> *apps) {
    NSString *dir = CKWebAppsDataDir();
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray *clean = [NSMutableArray new];
    for (NSDictionary *a in apps) {
        NSMutableDictionary *m = [a mutableCopy];
        [m removeObjectForKey:@"iconDataUrl"]; // don't bloat JSON with base64 thumbnails
        [clean addObject:m];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:clean options:NSJSONWritingPrettyPrinted error:nil];
    NSString *p = CKWebAppsRegistryPath();
    NSString *tmp = [p stringByAppendingPathExtension:NSUUID.UUID.UUIDString];
    BOOL ok = data && [data writeToFile:tmp atomically:NO] && chmod(tmp.fileSystemRepresentation, 0600) == 0 &&
              rename(tmp.fileSystemRepresentation, p.fileSystemRepresentation) == 0;
    if (!ok) [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
    CKWebAppInvalidateList();
    return ok;
}

// Install a standalone native Clackium Web App .app bundle (call on background queue).
NSDictionary *CKWebAppInstallSync(NSDictionary *opts) {
    NSString *rawName = [opts[@"name"] isKindOfClass:NSString.class] ? opts[@"name"] : @"Web App";
    NSString *rawUrl = [opts[@"url"] isKindOfClass:NSString.class] ? opts[@"url"] : @"";
    if (!rawUrl.length) return @{@"ok": @NO, @"error": @"missing URL"};
    NSURL *u = [NSURL URLWithString:rawUrl];
    if (!u || !u.host.length) return @{@"ok": @NO, @"error": @"invalid URL"};

    NSString *name = CKWebAppSafeFileName(rawName);
    NSString *slug = CKWebAppSlug(name, rawUrl);
    NSString *host = u.host.lowercaseString ?: @"";
    NSString *scope = [opts[@"scope"] isKindOfClass:NSString.class] && [opts[@"scope"] length]
        ? opts[@"scope"]
        : [NSString stringWithFormat:@"%@://%@/", u.scheme ?: @"https", u.host];
    NSString *themeColor = [opts[@"themeColor"] isKindOfClass:NSString.class] ? opts[@"themeColor"] : @"";
    BOOL addToDock = [opts[@"addToDock"] boolValue];
    BOOL openAfter = [opts[@"openAfter"] boolValue];

    // Gather icon URL candidates
    NSMutableArray<NSString *> *iconCandidates = [NSMutableArray new];
    if ([opts[@"iconUrl"] isKindOfClass:NSString.class] && [opts[@"iconUrl"] length]) {
        [iconCandidates addObject:opts[@"iconUrl"]];
    }
    if ([opts[@"fallbackIcons"] isKindOfClass:NSArray.class]) {
        for (id f in (NSArray *)opts[@"fallbackIcons"]) {
            if ([f isKindOfClass:NSString.class] && [(NSString *)f length]) [iconCandidates addObject:f];
        }
    }
    [iconCandidates addObject:[NSString stringWithFormat:@"%@://%@/apple-touch-icon.png", u.scheme ?: @"https", u.host]];
    [iconCandidates addObject:[NSString stringWithFormat:@"%@://%@/favicon.ico", u.scheme ?: @"https", u.host]];

    NSImage *iconImg = CKFetchIconImage(iconCandidates);

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *installDir = CKWebAppsInstallDir();
    [fm createDirectoryAtPath:installDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *appPath = [installDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.app", name]];
    // Never replace a different app's bundle that happens to share the display name (e.g. the "Web App" fallback).
    NSData *oldData = [NSData dataWithContentsOfFile:[appPath stringByAppendingPathComponent:@"Contents/Resources/webapp.json"]];
    id oldCfg = oldData.length ? [NSJSONSerialization JSONObjectWithData:oldData options:0 error:nil] : nil;
    if ([oldCfg isKindOfClass:NSDictionary.class]) {
        NSString *oldHost = [oldCfg[@"host"] isKindOfClass:NSString.class] ? [oldCfg[@"host"] lowercaseString] : @"";
        if ((oldHost.length && ![oldHost isEqualToString:host]) || (!oldHost.length && ![oldCfg[@"id"] isEqual:slug])) {
            NSString *suffix = CKWebAppShortHash(host.length ? host : rawUrl);
            slug = [NSString stringWithFormat:@"%@-%@", slug, suffix];
            appPath = [installDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ (%@).app", name, CKWebAppSafeFileName(host.length ? host : suffix)]];
        }
    }
    NSString *tmpApp = [installDir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.staging-%@.app", slug, NSUUID.UUID.UUIDString]];
    NSString *macosDir = [tmpApp stringByAppendingPathComponent:@"Contents/MacOS"];
    NSString *resDir = [tmpApp stringByAppendingPathComponent:@"Contents/Resources"];
    NSDictionary *(^fail)(NSString *) = ^NSDictionary *(NSString *reason) {
        [fm removeItemAtPath:tmpApp error:nil];
        return @{@"ok": @NO, @"error": reason};
    };
    NSError *err = nil;
    if (![fm createDirectoryAtPath:macosDir withIntermediateDirectories:YES attributes:nil error:&err] ||
        ![fm createDirectoryAtPath:resDir withIntermediateDirectories:YES attributes:nil error:&err])
        return fail(err.localizedDescription ?: @"Could not create staging bundle");

    // APFS copy-on-write clone of Clackium's Bezel desktop binary (zero extra disk blocks on APFS!)
    NSString *srcBin = CKFindClackiumDesktopBinary();
    NSString *execName = [NSString stringWithFormat:@"clackium-webapp-%@", slug];
    NSString *dstBin = [macosDir stringByAppendingPathComponent:execName];
    if (clonefile(srcBin.fileSystemRepresentation, dstBin.fileSystemRepresentation, 0) != 0) {
        NSError *cpErr = nil;
        if (![fm copyItemAtPath:srcBin toPath:dstBin error:&cpErr]) {
            [fm removeItemAtPath:tmpApp error:nil];
            return @{@"ok": @NO, @"error": cpErr.localizedDescription ?: @"failed to copy Clackium engine"};
        }
    }
    if (chmod(dstBin.fileSystemRepresentation, 0755) != 0) return fail(@"Could not set executable permissions");

    // Render 1024x1024 PNG & compile AppIcon.icns
    NSString *tmpPng = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"ck-icon-%@.png", NSUUID.UUID.UUIDString]];
    NSString *icnsPath = [resDir stringByAppendingPathComponent:@"AppIcon.icns"];
    BOOL iconReady = CKRenderMacOSAppIconPNG(iconImg, name, themeColor, tmpPng) && CKBuildICNSFromPNG(tmpPng, icnsPath);
    [fm removeItemAtPath:tmpPng error:nil];
    if (!iconReady) return fail(@"Could not create Web App icon");

    // Write webapp.json
    NSString *nowIso = [[NSISO8601DateFormatter new] stringFromDate:[NSDate date]] ?: @"";
    NSDictionary *cfg = @{
        @"id": slug,
        @"name": name,
        @"url": rawUrl,
        @"scope": scope,
        @"host": host,
        @"iconUrl": iconCandidates.firstObject ?: @"",
        @"themeColor": themeColor,
        @"installedAt": nowIso,
        @"clackiumVersion": ([[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0.7.10"),
        @"engine": @"bezel"
    };
    NSData *cfgData = [NSJSONSerialization dataWithJSONObject:cfg options:NSJSONWritingPrettyPrinted error:nil];
    if (!cfgData || ![cfgData writeToFile:[resDir stringByAppendingPathComponent:@"webapp.json"] atomically:YES])
        return fail(@"Could not write Web App configuration");

    // Write Info.plist
    NSDictionary *plist = @{
        @"CFBundleIdentifier": [NSString stringWithFormat:@"dev.clackium.webapp.%@", slug],
        @"CFBundleName": name,
        @"CFBundleDisplayName": name,
        @"CFBundleExecutable": execName,
        @"CFBundleIconFile": @"AppIcon",
        @"CFBundlePackageType": @"APPL",
        @"CFBundleShortVersionString": ([[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0.7.10"),
        @"CFBundleVersion": ([[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"0.7.10"),
        @"LSMinimumSystemVersion": @"14.0",
        @"NSHighResolutionCapable": @YES,
        @"NSPrincipalClass": @"NSApplication",
        @"NSDownloadsFolderUsageDescription": @"Clackium Web Apps save files you download to your Downloads folder.",
        @"LSApplicationCategoryType": @"public.app-category.utilities",
        @"NSAppTransportSecurity": @{@"NSAllowsArbitraryLoadsInWebContent": @YES},
        @"CKWebAppURL": rawUrl,
        @"CKWebAppId": slug
    };
    NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    if (!plistData || ![plistData writeToFile:[tmpApp stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES])
        return fail(@"Could not write Web App metadata");
    if (!CKWebAppSign(tmpApp)) return fail(@"Could not sign or verify Web App");

    // Serialize the short publication transaction, not the network/icon work.
    NSString *lockPath = [installDir stringByAppendingPathComponent:@".publish.lock"];
    int fd = open(lockPath.fileSystemRepresentation, O_CREAT | O_RDWR | O_EXLOCK | O_CLOEXEC, 0600);
    if (fd < 0) return fail(@"Could not lock Web App registry");
    NSFileHandle *lock = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    // Exchange sibling directories in one operation; keep the old app at tmpApp
    // until registry publication succeeds. Never overwrite an unrelated bundle.
    BOOL replacing = [fm fileExistsAtPath:appPath];
    if (replacing) {
        NSData *data = [NSData dataWithContentsOfFile:[appPath stringByAppendingPathComponent:@"Contents/Resources/webapp.json"]];
        id current = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![current isKindOfClass:NSDictionary.class]) return fail(@"Another app already uses this name");
        NSString *existing = [current[@"host"] isKindOfClass:NSString.class] ? [current[@"host"] lowercaseString] : nil;
        if (existing.length ? ![existing isEqual:host] : ![current[@"id"] isEqual:slug])
            return fail(@"Another app already uses this name");
    }
    if (renamex_np(tmpApp.fileSystemRepresentation, appPath.fileSystemRepresentation, replacing ? RENAME_SWAP : RENAME_EXCL) != 0)
        return fail([NSString stringWithUTF8String:strerror(errno)]);

    // Update registry
    CKWebAppInvalidateList();
    NSMutableArray<NSDictionary *> *list = [CKWebAppList() mutableCopy];
    NSPredicate *keep = [NSPredicate predicateWithBlock:^BOOL(NSDictionary *e, NSDictionary *b) {
        return ![e[@"id"] isEqualToString:slug] && ![e[@"appPath"] isEqualToString:appPath];
    }];
    [list filterUsingPredicate:keep];
    NSMutableDictionary *entry = [cfg mutableCopy];
    entry[@"appPath"] = appPath;
    [list addObject:entry];
    if (!CKWebAppSaveRegistry(list)) {
        if (replacing && renamex_np(tmpApp.fileSystemRepresentation, appPath.fileSystemRepresentation, RENAME_SWAP) != 0)
            return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"Registry and rollback failed. Previous app retained at %@", tmpApp]};
        if (!replacing) [fm removeItemAtPath:appPath error:nil];
        return fail(@"Could not publish Web App registry");
    }
    if (replacing) [fm removeItemAtPath:tmpApp error:nil];
    [lock closeFile];

    NSString *iconData = CKWebAppReadIconDataURL(appPath);
    if (iconData.length) entry[@"iconDataUrl"] = iconData;

    if (addToDock) CKAddAppToDock(appPath);
    if (openAfter) {
        NSTask *op = [NSTask new];
        op.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
        op.arguments = @[@"-a", appPath];
        [op launchAndReturnError:nil];
    }

    return @{@"ok": @YES, @"webapp": entry, @"webapps": CKWebAppList()};
}

BOOL CKWebAppOpen(NSString *idOrName) {
    for (NSDictionary *w in CKWebAppList()) {
        if ([w[@"id"] isEqualToString:idOrName] || [w[@"name"] caseInsensitiveCompare:idOrName] == NSOrderedSame) {
            NSString *ap = w[@"appPath"];
            if (ap.length && [NSFileManager.defaultManager fileExistsAtPath:ap]) {
                NSTask *t = [NSTask new];
                t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
                t.arguments = @[@"-a", ap];
                [t launchAndReturnError:nil];
                return YES;
            }
        }
    }
    return NO;
}

BOOL CKWebAppReveal(NSString *idOrName) {
    for (NSDictionary *w in CKWebAppList()) {
        if ([w[@"id"] isEqualToString:idOrName] || [w[@"name"] caseInsensitiveCompare:idOrName] == NSOrderedSame) {
            NSString *ap = w[@"appPath"];
            if (ap.length && [NSFileManager.defaultManager fileExistsAtPath:ap]) {
                [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:ap]]];
                return YES;
            }
        }
    }
    return NO;
}

NSDictionary *CKWebAppRemove(NSString *idOrName) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSDictionary *> *list = [CKWebAppList() mutableCopy];
    NSInteger targetIdx = NSNotFound;
    for (NSUInteger i = 0; i < list.count; i++) {
        NSDictionary *w = list[i];
        if ([w[@"id"] isEqualToString:idOrName] || [w[@"appPath"] isEqualToString:idOrName]) {
            targetIdx = (NSInteger)i;
            break;
        }
    }
    if (targetIdx == NSNotFound) {
        NSInteger nameHits = 0, hitIdx = NSNotFound;
        for (NSUInteger i = 0; i < list.count; i++) {
            NSString *wn = [list[i][@"name"] isKindOfClass:NSString.class] ? list[i][@"name"] : @"";
            if (wn.length && [wn caseInsensitiveCompare:idOrName] == NSOrderedSame) {
                nameHits++; hitIdx = (NSInteger)i;
            }
        }
        if (nameHits == 1) targetIdx = hitIdx;
    }
    NSMutableArray<NSDictionary *> *kept = [NSMutableArray new];
    BOOL removed = NO;
    for (NSUInteger i = 0; i < list.count; i++) {
        NSDictionary *w = list[i];
        if ((NSInteger)i == targetIdx) {
            NSString *ap = w[@"appPath"];
            if (ap.length) [fm removeItemAtPath:ap error:nil];
            removed = YES;
        } else {
            [kept addObject:w];
        }
    }
    CKWebAppSaveRegistry(kept);
    return @{@"ok": @(removed), @"webapps": CKWebAppList()};
}

NSDictionary *CKWebAppRefreshAll(void) {
    NSString *srcBin = CKFindClackiumDesktopBinary();
    NSFileManager *fm = NSFileManager.defaultManager;
    NSUInteger updated = 0;
    NSMutableArray<NSString *> *failed = [NSMutableArray new];
    for (NSDictionary *w in CKWebAppList()) {
        NSString *ap = w[@"appPath"];
        NSString *slug = w[@"id"] ?: @"app";
        if (!ap.length || ![fm fileExistsAtPath:ap]) continue;
        NSString *execName = [NSString stringWithFormat:@"clackium-webapp-%@", slug];
        // Stage into a sibling temp bundle and swap atomically so codesign never mutates a live binary in place.
        NSString *tmpApp = [ap.stringByDeletingLastPathComponent stringByAppendingPathComponent:[NSString stringWithFormat:@".refresh-%@-%@.app", slug, NSUUID.UUID.UUIDString]];
        [fm removeItemAtPath:tmpApp error:nil];
        if (![fm copyItemAtPath:ap toPath:tmpApp error:nil]) { [fm removeItemAtPath:tmpApp error:nil]; [failed addObject:slug]; continue; }
        NSString *dstBin = [tmpApp stringByAppendingPathComponent:[@"Contents/MacOS" stringByAppendingPathComponent:execName]];
        [fm removeItemAtPath:dstBin error:nil];
        if (clonefile(srcBin.fileSystemRepresentation, dstBin.fileSystemRepresentation, 0) != 0) {
            if (![fm copyItemAtPath:srcBin toPath:dstBin error:nil]) {
                [fm removeItemAtPath:tmpApp error:nil];
                [failed addObject:slug];
                continue;
            }
        }
        if (chmod(dstBin.fileSystemRepresentation, 0755) != 0) {
            [fm removeItemAtPath:tmpApp error:nil];
            [failed addObject:slug];
            continue;
        }
        NSString *curVer = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        if (!curVer.length) {
            NSDictionary *appPl = [NSDictionary dictionaryWithContentsOfFile:@"/Applications/Clackium.app/Contents/Info.plist"];
            curVer = [appPl[@"CFBundleShortVersionString"] isKindOfClass:NSString.class] ? appPl[@"CFBundleShortVersionString"] : nil;
        }
        NSString *plistPath = [tmpApp stringByAppendingPathComponent:@"Contents/Info.plist"];
        NSMutableDictionary *pl = [[NSDictionary dictionaryWithContentsOfFile:plistPath] mutableCopy];
        if (pl) {
            if (curVer.length) {
                pl[@"CFBundleShortVersionString"] = curVer;
                pl[@"CFBundleVersion"] = curVer;
            }
            if (!pl[@"NSDownloadsFolderUsageDescription"]) {
                pl[@"NSDownloadsFolderUsageDescription"] = @"Clackium Web Apps save files you download to your Downloads folder.";
            }
            NSData *plData = [NSPropertyListSerialization dataWithPropertyList:pl format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
            if (!plData || ![plData writeToFile:plistPath atomically:YES]) {
                [fm removeItemAtPath:tmpApp error:nil];
                [failed addObject:slug];
                continue;
            }
        } else {
            [fm removeItemAtPath:tmpApp error:nil];
            [failed addObject:slug];
            continue;
        }
        if (curVer.length) {
            NSString *cfgPath = [tmpApp stringByAppendingPathComponent:@"Contents/Resources/webapp.json"];
            NSData *cfgRaw = [NSData dataWithContentsOfFile:cfgPath];
            id cfgObj = cfgRaw ? [NSJSONSerialization JSONObjectWithData:cfgRaw options:NSJSONReadingMutableContainers error:nil] : nil;
            if ([cfgObj isKindOfClass:NSMutableDictionary.class]) {
                cfgObj[@"clackiumVersion"] = curVer;
                NSData *outCfg = [NSJSONSerialization dataWithJSONObject:cfgObj options:NSJSONWritingPrettyPrinted error:nil];
                if (!outCfg || ![outCfg writeToFile:cfgPath atomically:YES]) {
                    [fm removeItemAtPath:tmpApp error:nil];
                    [failed addObject:slug];
                    continue;
                }
            }
        }
        if (CKWebAppSign(tmpApp) && renamex_np(tmpApp.fileSystemRepresentation, ap.fileSystemRepresentation, RENAME_SWAP) == 0) {
            [fm removeItemAtPath:tmpApp error:nil];
            updated++;
        } else {
            [fm removeItemAtPath:tmpApp error:nil];
            [failed addObject:slug];
        }
    }
    if (updated > 0) {
        NSString *regVer = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        if (!regVer.length) {
            NSDictionary *appPl = [NSDictionary dictionaryWithContentsOfFile:@"/Applications/Clackium.app/Contents/Info.plist"];
            regVer = [appPl[@"CFBundleShortVersionString"] isKindOfClass:NSString.class] ? appPl[@"CFBundleShortVersionString"] : nil;
        }
        if (regVer.length) {
            NSMutableArray *updatedList = [NSMutableArray new];
            for (NSDictionary *w in CKWebAppList()) {
                NSMutableDictionary *m = [w mutableCopy];
                if (![failed containsObject:(w[@"id"] ?: @"")]) m[@"clackiumVersion"] = regVer;
                [updatedList addObject:m];
            }
            CKWebAppSaveRegistry(updatedList);
        }
    }
    CKWebAppInvalidateList();
    return @{@"ok": @(failed.count == 0), @"updated": @(updated), @"failed": failed};
}

NS_ASSUME_NONNULL_END
