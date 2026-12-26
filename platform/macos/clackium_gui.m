// Clackium desktop browser: AppKit chrome around WKWebView.
// GUI mode is entered only through ck_gui_run; the mirror path never orders a window on screen.
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include "clack_rt.h"
#include "clackium_platform.h"
#import "clackium_shield.h"
#import "clackium_darkmode.h"

#define CK_SIDE_W 248.0
#define CK_PAD 10.0
#define CK_DRAWER_W 328.0
#define CK_HISTORY_MAX 5000

static NSString *CKEscape(NSString *s) {
    s = [s ?: @"" stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    s = [s stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    return [s stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
}
static NSString *CKInitial(NSString *s) {
    return s.length ? [s substringWithRange:[s rangeOfComposedCharacterSequenceAtIndex:0]].uppercaseString : @"•";
}

// Start page: a search field plus up to eight bookmarks, then the most visited sites. Built locally, loads nothing.
static NSString *CKHomePage(NSArray<NSDictionary *> *bookmarks, NSArray<NSDictionary *> *history) {
    NSMutableArray *links = [NSMutableArray new];
    NSMutableSet *hosts = [NSMutableSet new];
    void (^add)(NSString *, NSString *) = ^(NSString *url, NSString *title) {
        NSURL *u = [NSURL URLWithString:url];
        if (links.count >= 8 || !u.host.length || ![u.scheme hasPrefix:@"http"] || [hosts containsObject:u.host]) return;
        [hosts addObject:u.host];
        NSString *name = title.length ? title : [u.host hasPrefix:@"www."] ? [u.host substringFromIndex:4] : u.host;
        [links addObject:[NSString stringWithFormat:@"<li><a href=\"%@\"><b aria-hidden=\"true\">%@</b><span>%@</span></a></li>",
            CKEscape(u.absoluteString), CKEscape(CKInitial(name)), CKEscape(name)]];
    };
    for (NSDictionary *d in bookmarks) add(d[@"url"], [d[@"title"] isKindOfClass:NSString.class] ? d[@"title"] : @"");
    NSCountedSet *visits = [NSCountedSet new];
    for (NSDictionary *d in history) {
        NSURL *u = [NSURL URLWithString:d[@"url"]];
        if (u.host.length) [visits addObject:[NSString stringWithFormat:@"%@://%@%@/", u.scheme, u.host, u.port ? [@":" stringByAppendingString:u.port.stringValue] : @""]];
    }
    for (NSString *site in [visits.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSUInteger x = [visits countForObject:a], y = [visits countForObject:b];
        return x == y ? [a compare:b] : x > y ? NSOrderedAscending : NSOrderedDescending;
    }]) add(site, @"");
    return [NSString stringWithFormat:
        @"<!doctype html><html lang=\"en\" data-clackium-home=\"1\"><head><meta charset=\"utf-8\"><title>New Tab</title>"
         "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'\"><style>"
         ":root{color-scheme:light dark;--bg:#fbfbfd;--fg:#1d1d24;--dim:#62626e;--field:#fff;--line:#0000001a;--tile:#0000000b;--hover:#00000015;--accent:#5b54e8}"
         "@media(prefers-color-scheme:dark){:root{--bg:#18181d;--fg:#f0f0f5;--dim:#a2a2b0;--field:#23232a;--line:#ffffff1c;--tile:#ffffff10;--hover:#ffffff1f;--accent:#9d97ff}}"
         "*{box-sizing:border-box}body{margin:0;min-height:100vh;background:var(--bg);color:var(--fg);font:15px/1.4 -apple-system,sans-serif}"
         "main{max-width:600px;margin:0 auto;padding:27vh 24px 40px}"
         "h1{margin:0 0 28px;text-align:center;font-size:34px;font-weight:600;letter-spacing:-.03em}"
         "input{width:100%%;height:54px;padding:0 22px;border:1px solid var(--line);border-radius:16px;background:var(--field);color:inherit;font:inherit;font-size:17px;outline:0;box-shadow:0 6px 24px #00000012}"
         "input::placeholder{color:var(--dim);opacity:1}input:focus{border-color:var(--accent);box-shadow:0 0 0 3px color-mix(in srgb,var(--accent) 28%%,transparent)}"
         "ul{display:flex;flex-wrap:wrap;justify-content:center;gap:8px;margin:32px 0 0;padding:0;list-style:none}"
         "li{width:calc(25%% - 6px)}a{display:block;padding:14px 8px;border-radius:14px;color:var(--fg);text-align:center;text-decoration:none}a:hover{background:var(--tile)}"
         "a:focus-visible{outline:2px solid var(--accent)}"
         "b{display:grid;place-items:center;width:46px;height:46px;margin:0 auto 9px;border-radius:13px;background:var(--hover);font-size:18px;font-weight:600}"
         "span{display:block;overflow:hidden;font-size:12.5px;color:var(--dim);white-space:nowrap;text-overflow:ellipsis}"
         "</style></head><body><main><h1>Clackium</h1>"
         "<form><input name=\"q\" type=\"text\" aria-label=\"Search or enter URL\" placeholder=\"Search or enter URL\" autocomplete=\"off\" autocapitalize=\"off\" spellcheck=\"false\"></form>"
         "%@</main><script>document.forms[0].addEventListener('submit',function(e){e.preventDefault();var q=this.q.value.trim();if(q)location.href='clackium:'+encodeURIComponent(q)})</script></body></html>",
        links.count ? [NSString stringWithFormat:@"<ul>%@</ul>", [links componentsJoinedByString:@""]] : @""];
}

static NSString *const kConsoleJS =
    @"(function(){function s(l,a){try{window.webkit.messageHandlers.ckConsole.postMessage({level:l,text:Array.prototype.map.call(a,String).join(' ').slice(0,500)})}catch(e){}}"
     "['error','warn'].forEach(function(k){var o=console[k];console[k]=function(){s(k,arguments);return o.apply(console,arguments)}});"
     "addEventListener('error',function(e){s('error',[e.message||('failed to load '+((e.target&&(e.target.src||e.target.href))||'resource'))])},true);"
     "addEventListener('unhandledrejection',function(e){s('error',['unhandled rejection: '+e.reason])});})();";

static NSString *const kAuditJS =
    @"(function(){var i=[];function add(w,m,n){if(n>0)i.push({weight:w,message:m,count:n})}"
     "var q=function(s){return Array.prototype.slice.call(document.querySelectorAll(s))};"
     "add(10,'html element has no lang',document.documentElement.getAttribute('lang')?0:1);"
     "add(10,'document has no title',document.title?0:1);"
     "add(5,'no main landmark',q('main,[role=main]').length?0:1);"
     "add(15,'images without alt',q('img:not([alt])').length);"
     "var named=function(e){return (e.textContent||'').trim()||e.getAttribute('aria-label')||e.getAttribute('aria-labelledby')||e.title||e.value||e.querySelector('img[alt]:not([alt=\"\"]),svg title')};"
     "add(15,'links or buttons without a name',q('a[href],button,[role=button]').filter(function(e){return !named(e)}).length);"
     "add(15,'form fields without a label',q('input:not([type=hidden]):not([type=submit]):not([type=button]),select,textarea').filter(function(e){return !(e.labels&&e.labels.length)&&!e.getAttribute('aria-label')&&!e.getAttribute('aria-labelledby')&&!e.title}).length);"
     "var last=0,skip=0;q('h1,h2,h3,h4,h5,h6').forEach(function(h){var l=+h.tagName[1];if(last&&l>last+1)skip++;last=l});add(5,'skipped heading levels',skip);"
     "var ids={},dup=0;q('[id]').forEach(function(e){if(ids[e.id])dup++;ids[e.id]=1});add(5,'duplicate ids',dup);"
     "var vp=document.querySelector('meta[name=viewport]');add(5,'viewport blocks zoom',vp&&/user-scalable\\s*=\\s*no|maximum-scale\\s*=\\s*1(\\.0)?\\b/.test(vp.content)?1:0);"
     "var rgb=function(c){var m=c.match(/[\\d.]+/g);return m?m.map(Number):null};"
     "var lum=function(c){var a=c.slice(0,3).map(function(v){v/=255;return v<=.03928?v/12.92:Math.pow((v+.055)/1.055,2.4)});return .2126*a[0]+.7152*a[1]+.0722*a[2]};"
     "var bg=function(e){while(e){var s=getComputedStyle(e);if(s.backgroundImage!=='none')return null;var c=rgb(s.backgroundColor);if(c&&(c.length<4||c[3]>.9))return c;e=e.parentElement}return [255,255,255]};"
     "var low=0;q('body *').slice(0,1500).forEach(function(e){if(!Array.prototype.some.call(e.childNodes,function(n){return n.nodeType===3&&n.textContent.trim()}))return;"
     "if(!e.getClientRects().length)return;var s=getComputedStyle(e),f=rgb(s.color),b=bg(e);if(!f||!b)return;var x=lum(f),y=lum(b),r=(Math.max(x,y)+.05)/(Math.min(x,y)+.05);"
     "var big=parseFloat(s.fontSize)>=24||(parseFloat(s.fontSize)>=18.66&&+s.fontWeight>=700);if(r<(big?3:4.5))low++});add(15,'low contrast text',low);"
     "var score=100;i.forEach(function(x){score-=x.weight});return JSON.stringify({score:Math.max(0,score),issues:i})})()";

#pragma mark - JSON persistence

static id CKReadJSON(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d) return nil;
    NSError *e = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:&e];
    if (!obj) NSLog(@"clackium: cannot parse %@: %@", path.lastPathComponent, e.localizedDescription);
    return obj;
}

// Atomic write with 0600 from creation.
static BOOL CKWriteJSON(id obj, NSString *path) {
    NSError *e = nil;
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingPrettyPrinted error:&e];
    if (!d) { NSLog(@"clackium: cannot encode %@: %@", path.lastPathComponent, e.localizedDescription); return NO; }
    [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
    NSString *tmp = [path stringByAppendingFormat:@".tmp.%d", getpid()];
    int fd = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) { NSLog(@"clackium: cannot create %@: %s", tmp, strerror(errno)); return NO; }
    BOOL ok = write(fd, d.bytes, d.length) == (ssize_t)d.length;
    ok = (close(fd) == 0) && ok;
    ok = ok && rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
    if (!ok) { NSLog(@"clackium: cannot write %@: %s", path, strerror(errno)); unlink(tmp.fileSystemRepresentation); }
    return ok;
}

static NSURL *CKSmartURL(NSString *input) {
    NSString *s = [input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s.length) return nil;
    NSString *lower = s.lowercaseString;
    for (NSString *p in @[@"http://", @"https://", @"file://", @"about:", @"data:"]) {
        if ([lower hasPrefix:p]) {
            NSURL *u = [NSURL URLWithString:s];
            if (u) return u;
        }
    }
    if ([s hasPrefix:@"/"] && [[NSFileManager defaultManager] fileExistsAtPath:s]) return [NSURL fileURLWithPath:s];
    BOOL spaced = [s rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location != NSNotFound;
    NSString *host = [[s componentsSeparatedByString:@"/"].firstObject componentsSeparatedByString:@":"].firstObject.lowercaseString;
    BOOL local = [host isEqualToString:@"localhost"] || [host hasPrefix:@"127."];
    if (!spaced && (local || ([host containsString:@"."] && ![host hasSuffix:@"."]))) {
        NSURL *u = [NSURL URLWithString:[(local ? @"http://" : @"https://") stringByAppendingString:s]];
        if (u) return u;
    }
    NSURLComponents *c = [NSURLComponents componentsWithString:@"https://duckduckgo.com/"];
    c.queryItems = @[[NSURLQueryItem queryItemWithName:@"q" value:s]];
    return c.URL;
}

#pragma mark - Views

static NSColor *CKDyn(NSColor *light, NSColor *dark) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
        NSString *m = [a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        return [m isEqualToString:NSAppearanceNameDarkAqua] ? dark : light;
    }];
}
static NSColor *CKGray(CGFloat w, CGFloat a) { return [NSColor colorWithSRGBRed:w green:w blue:w alpha:a]; }
static NSColor *CKTint(CGFloat a) { return CKDyn(CKGray(0, a), CKGray(1, a * 1.25)); }
static NSColor *CKHairline(void) { return CKDyn(CKGray(0, .09), CKGray(1, .11)); }
static NSColor *CKSpecularRim(void) { return CKDyn(CKGray(1, .75), CKGray(1, .20)); }
static NSColor *CKSurface(void) { return CKDyn(CKGray(1, 1), [NSColor colorWithSRGBRed:.095 green:.098 blue:.112 alpha:1]); }

static NSImage *CKSymbol(NSString *name, CGFloat size, NSColor *color) {
    NSImageSymbolConfiguration *c = [NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium];
    if (color) c = [c configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:color]];
    return [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil] imageWithSymbolConfiguration:c];
}
static void CKDrawImage(NSImage *img, NSRect box) {
    NSSize s = img.size;
    if (s.width <= 0 || s.height <= 0) return;
    CGFloat k = MIN(1, MIN(box.size.width / s.width, box.size.height / s.height));
    NSRect r = NSMakeRect(NSMidX(box) - s.width * k / 2, NSMidY(box) - s.height * k / 2, s.width * k, s.height * k);
    [img drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
static void CKDrawText(NSString *s, NSRect r, NSFont *font, NSColor *color, NSTextAlignment align) {
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail; ps.alignment = align;
    [s drawInRect:r withAttributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: ps}];
}
static BOOL CKReduceMotion(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }
static CAMediaTimingFunction *CKSpringCurve(void) {
    return [CAMediaTimingFunction functionWithControlPoints:.22f :1.0f :.36f :1.0f];
}

// Draws a refined multi-layer Liquid Glass card with luminous specular top highlight and crisp edge.
static void CKDrawLiquidGlass(NSRect bounds, CGFloat radius, BOOL elevated, BOOL clearLook) {
    NSRect inset = NSInsetRect(bounds, .5, .5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:inset xRadius:radius yRadius:radius];
    NSColor *top, *bot;
    if (clearLook) {
        top = CKDyn([NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:.56], [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:.085]);
        bot = CKDyn([NSColor colorWithSRGBRed:.93 green:.94 blue:.97 alpha:.46], [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:.045]);
    } else if (elevated) {
        top = CKDyn([NSColor colorWithSRGBRed:.99 green:.992 blue:1 alpha:.90], [NSColor colorWithSRGBRed:.165 green:.17 blue:.21 alpha:.88]);
        bot = CKDyn([NSColor colorWithSRGBRed:.94 green:.95 blue:.975 alpha:.84], [NSColor colorWithSRGBRed:.11 green:.115 blue:.145 alpha:.84]);
    } else {
        top = CKDyn([NSColor colorWithSRGBRed:.98 green:.985 blue:1 alpha:.86], [NSColor colorWithSRGBRed:.15 green:.155 blue:.19 alpha:.82]);
        bot = CKDyn([NSColor colorWithSRGBRed:.93 green:.94 blue:.97 alpha:.80], [NSColor colorWithSRGBRed:.105 green:.11 blue:.14 alpha:.78]);
    }
    [NSGraphicsContext saveGraphicsState];
    [p addClip];
    [[[NSGradient alloc] initWithStartingColor:top endingColor:bot] drawInRect:inset angle:90];
    NSRect sheen = NSMakeRect(inset.origin.x, inset.origin.y, inset.size.width, MIN(inset.size.height * .45, 22));
    NSColor *sTop = CKDyn(CKGray(1, clearLook ? .45 : .60), CKGray(1, clearLook ? .09 : .12));
    NSColor *sBot = CKDyn(CKGray(1, 0), CKGray(1, 0));
    [[[NSGradient alloc] initWithStartingColor:sTop endingColor:sBot] drawInRect:sheen angle:90];
    [NSGraphicsContext restoreGraphicsState];
    [CKDyn(CKGray(0, .09), CKGray(1, .14)) setStroke];
    p.lineWidth = .75;
    [p stroke];
    NSBezierPath *inner = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(inset, .75, .75) xRadius:MAX(1, radius - .75) yRadius:MAX(1, radius - .75)];
    [CKSpecularRim() setStroke];
    inner.lineWidth = .5;
    [inner stroke];
}

// Smooth layer scale spring microanimation on tactile button/tab press.
static void CKAnimatePress(NSView *v, BOOL down) {
    if (CKReduceMotion() || !v.layer) return;
    CALayer *L = v.layer;
    CGFloat w = v.bounds.size.width, h = v.bounds.size.height;
    if (w <= 0 || h <= 0) return;
    CATransform3D target = CATransform3DIdentity;
    if (down) {
        CATransform3D t = CATransform3DMakeTranslation(w / 2.0, h / 2.0, 0);
        t = CATransform3DScale(t, .93, .93, 1);
        target = CATransform3DTranslate(t, -w / 2.0, -h / 2.0, 0);
    }
    if (down) {
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform"];
        a.fromValue = [NSValue valueWithCATransform3D:L.presentationLayer ? L.presentationLayer.transform : L.transform];
        a.toValue = [NSValue valueWithCATransform3D:target];
        a.duration = .08;
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        L.transform = target;
        [L addAnimation:a forKey:@"ckPress"];
    } else {
        CASpringAnimation *s = [CASpringAnimation animationWithKeyPath:@"transform"];
        s.fromValue = [NSValue valueWithCATransform3D:L.presentationLayer ? L.presentationLayer.transform : L.transform];
        s.toValue = [NSValue valueWithCATransform3D:target];
        s.stiffness = 520; s.damping = 26; s.mass = 1;
        s.duration = s.settlingDuration;
        L.transform = target;
        [L addAnimation:s forKey:@"ckPress"];
    }
}

#if defined(__MAC_26_0)
API_AVAILABLE(macos(26.0))
@interface CKGlassBackdrop : NSGlassEffectView
@end
@implementation CKGlassBackdrop
- (NSView *)hitTest:(NSPoint)p { return nil; }
@end
#endif

static NSView *CKMakeGlassBackdrop(NSRect frame, CGFloat radius, BOOL clearStyle, BOOL interactive) {
#if defined(__MAC_26_0)
    if (@available(macOS 26.0, *)) {
        if (NSClassFromString(@"NSGlassEffectView")) {
            CKGlassBackdrop *g = [[CKGlassBackdrop alloc] initWithFrame:frame];
            g.cornerRadius = radius;
            g.style = clearStyle ? NSGlassEffectViewStyleClear : NSGlassEffectViewStyleRegular;
            g.contentView = [NSView new];
            g.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
#if defined(__MAC_27_0)
            if (@available(macOS 27.0, *)) {
                if ([g respondsToSelector:@selector(setEffectIsInteractive:)]) g.effectIsInteractive = interactive;
            }
#endif
            return g;
        }
    }
#endif
    return nil;
}

static void CKUpdateGlassRadius(NSView *g, CGFloat radius) {
#if defined(__MAC_26_0)
    if (@available(macOS 26.0, *)) {
        if ([g isKindOfClass:NSClassFromString(@"NSGlassEffectView")]) {
            ((NSGlassEffectView *)g).cornerRadius = radius;
        }
    }
#endif
}

@interface CKWindow : NSWindow
@property(nonatomic) BOOL mirror;
@end
@implementation CKWindow
// The mirror window never reaches the screen, so it reports the active look it is meant to document.
- (BOOL)isKeyWindow { return self.mirror || super.isKeyWindow; }
- (BOOL)isMainWindow { return self.mirror || super.isMainWindow; }
@end

@interface CKFlipped : NSView
@property(nonatomic, copy) void (^onLayout)(void);
@end
@implementation CKFlipped
- (BOOL)isFlipped { return YES; }
- (void)resizeSubviewsWithOldSize:(NSSize)old { [super resizeSubviewsWithOldSize:old]; if (self.onLayout) self.onLayout(); }
@end

@interface CKHover : CKFlipped
@property(nonatomic) BOOL hover;
@property(nonatomic, copy) void (^onHover)(BOOL inside);
@end
@implementation CKHover
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) if (a.owner == self) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)setHover:(BOOL)h { if (_hover == h) return; _hover = h; self.needsDisplay = YES; if (self.onHover) self.onHover(h); }
- (void)mouseEntered:(NSEvent *)e { self.hover = YES; }
- (void)mouseExited:(NSEvent *)e { self.hover = NO; }
@end

// Empty window chrome: drags the window, double-click zooms. Supports live Liquid Glass in floating peek mode.
@interface CKChrome : CKHover
@property(nonatomic) BOOL paint, floating, mirror;
@property(nonatomic, strong) NSView *glass;
@end
@implementation CKChrome
- (void)drawRect:(NSRect)r {
    if (self.paint) {
        // Continuous full-height Liquid Glass backdrop (zero clipped sub-rect seams).
        NSColor *a = CKDyn([NSColor colorWithSRGBRed:.945 green:.950 blue:.965 alpha:1], [NSColor colorWithSRGBRed:.105 green:.110 blue:.138 alpha:1]);
        NSColor *b = CKDyn([NSColor colorWithSRGBRed:.915 green:.922 blue:.942 alpha:1], [NSColor colorWithSRGBRed:.078 green:.082 blue:.104 alpha:1]);
        [[[NSGradient alloc] initWithStartingColor:a endingColor:b] drawInRect:self.bounds angle:105];
    }
    if (self.floating) {
        if (!self.glass) {
            // High-frost Liquid Glass drawer hugging the left edge cleanly (zero legible text bleed behind icons).
            NSRect box = self.bounds;
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(-16, 0, box.size.width + 15.5, box.size.height) xRadius:16 yRadius:16];
            NSColor *top = CKDyn([NSColor colorWithSRGBRed:.955 green:.960 blue:.978 alpha:.99], [NSColor colorWithSRGBRed:.115 green:.122 blue:.152 alpha:.99]);
            NSColor *bot = CKDyn([NSColor colorWithSRGBRed:.920 green:.928 blue:.952 alpha:.99], [NSColor colorWithSRGBRed:.084 green:.089 blue:.114 alpha:.99]);
            [NSGraphicsContext saveGraphicsState];
            [p addClip];
            [[[NSGradient alloc] initWithStartingColor:top endingColor:bot] drawInRect:box angle:90];
            NSRect sheen = NSMakeRect(0, 0, box.size.width, 32);
            [[[NSGradient alloc] initWithStartingColor:CKDyn(CKGray(1, .50), CKGray(1, .09)) endingColor:CKGray(1, 0)] drawInRect:sheen angle:90];
            [NSGraphicsContext restoreGraphicsState];
            // Right-edge luminous glass hairline
            NSBezierPath *edge = [NSBezierPath bezierPath];
            [edge moveToPoint:NSMakePoint(box.size.width - .5, 16)];
            [edge lineToPoint:NSMakePoint(box.size.width - .5, box.size.height - 16)];
            [CKDyn(CKGray(0, .12), CKGray(1, .18)) setStroke];
            edge.lineWidth = .75;
            [edge stroke];
        } else {
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5) xRadius:14 yRadius:14];
            [CKSpecularRim() setStroke];
            p.lineWidth = .6;
            [p stroke];
        }
    }
}
- (void)setFloating:(BOOL)on {
    if (_floating == on) return;
    _floating = on;
    self.wantsLayer = YES;
    if (on && !self.mirror && !self.glass) {
        // Real within-window blur + macOS 26/27 Liquid Glass layered for creamy frost over any webpage
        NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:self.bounds];
        blur.material = NSVisualEffectMaterialHUDWindow;
        blur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        blur.state = NSVisualEffectStateActive;
        blur.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        NSView *g = CKMakeGlassBackdrop(self.bounds, 14, NO, YES);
        if (g) {
            blur.wantsLayer = YES; blur.layer.cornerRadius = 14; blur.layer.masksToBounds = YES;
            [g addSubview:blur positioned:NSWindowBelow relativeTo:nil];
            self.glass = g;
        } else {
            self.glass = blur;
        }
        [self addSubview:self.glass positioned:NSWindowBelow relativeTo:nil];
    }
    if (self.glass) self.glass.hidden = !on;
    NSShadow *s = on ? [NSShadow new] : nil;
    s.shadowColor = CKGray(0, .42); s.shadowBlurRadius = 28; s.shadowOffset = NSMakeSize(4, 0);
    self.shadow = s;
    self.needsDisplay = YES;
}
- (void)layout {
    [super layout];
    if (self.glass) self.glass.frame = self.bounds;
}
- (void)mouseDown:(NSEvent *)e {
    if (e.clickCount == 2) [self.window zoom:nil]; else [self.window performWindowDragWithEvent:e];
}
@end

// Sees the pointer at the window edge without taking clicks from the page.
@interface CKEdge : CKHover
@end
@implementation CKEdge
- (NSView *)hitTest:(NSPoint)p { return nil; }
@end

// Floating Liquid Glass panel/card (Find bar, Toast, Suggestions, QA Drawer, Update Banner).
@interface CKCard : CKFlipped
@property(nonatomic) CGFloat radius;
@property(nonatomic) BOOL raised, mirror;
@property(nonatomic, strong) NSView *glass;
@end
@implementation CKCard
- (void)ensureGlass {
    if (self.mirror || self.glass) return;
    CGFloat k = self.radius ?: 12;
    self.glass = CKMakeGlassBackdrop(self.bounds, k, NO, NO);
    if (self.glass) {
        self.wantsLayer = YES;
        [self addSubview:self.glass positioned:NSWindowBelow relativeTo:nil];
    }
}
- (void)setRadius:(CGFloat)radius {
    _radius = radius;
    if (self.glass) CKUpdateGlassRadius(self.glass, radius ?: 12);
    self.needsDisplay = YES;
}
- (void)layout {
    [super layout];
    if (self.glass) self.glass.frame = self.bounds;
}
- (void)drawRect:(NSRect)r {
    CGFloat k = self.radius ?: 12;
    if (!self.glass) {
        CKDrawLiquidGlass(self.bounds, k, self.raised, NO);
    } else {
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5) xRadius:k yRadius:k];
        [CKSpecularRim() setStroke];
        p.lineWidth = .5;
        [p stroke];
    }
}
- (void)setRaised:(BOOL)on {
    _raised = on;
    if (!on) return;
    self.wantsLayer = YES;
    NSShadow *s = [NSShadow new];
    s.shadowColor = CKGray(0, .28); s.shadowBlurRadius = 22; s.shadowOffset = NSMakeSize(0, -7);
    self.shadow = s;
}
- (void)mouseDown:(NSEvent *)e {}
@end

// Hardware-accelerated GPU shadow under the inset webpage canvas (zero software bitmap redraws).
@interface CKCanvasShadow : CKFlipped
@end
@implementation CKCanvasShadow
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) {
        self.wantsLayer = YES;
        self.layer.masksToBounds = NO;
        [self restyle];
    }
    return self;
}
- (void)restyle {
    if (!self.layer) return;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
                     isEqualToString:NSAppearanceNameDarkAqua];
        self.layer.shadowColor = CKGray(0, 1).CGColor;
        self.layer.shadowOpacity = dark ? .45f : .18f;
        self.layer.shadowRadius = dark ? 15.0 : 13.0;
        self.layer.shadowOffset = CGSizeMake(0, -2);
    }];
    CGRect box = CGRectInset(self.bounds, 10, 10);
    if (box.size.width > 0 && box.size.height > 0) {
        CGPathRef path = CGPathCreateWithRoundedRect(box, 12, 12, NULL);
        self.layer.shadowPath = path;
        CGPathRelease(path);
    }
}
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; [self restyle]; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self restyle]; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
@end

// The inset rounded webpage canvas: clipped, glass-rim hairline border.
@interface CKCanvas : CKFlipped
@property(nonatomic) BOOL bleed;
@end
@implementation CKCanvas
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) { self.wantsLayer = YES; self.layer.masksToBounds = YES; [self restyle]; }
    return self;
}
- (void)restyle {
    self.layer.cornerRadius = self.bleed ? 0 : 12;
    self.layer.borderWidth = self.bleed ? 0 : .75;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{ self.layer.borderColor = CKHairline().CGColor; }];
}
- (void)setBleed:(BOOL)b { _bleed = b; [self restyle]; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self restyle]; }
- (void)drawRect:(NSRect)r {
    CGFloat k = self.bleed ? 0 : 12;
    [CKSurface() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:k yRadius:k] fill];
}
@end

// Stands in for the live page in offscreen captures, where web content does not draw itself.
@interface CKPagePreview : CKFlipped
@property(nonatomic, strong) NSImage *image;
@property(nonatomic) NSRect page;
@property(nonatomic) CGFloat radius;
@end
@implementation CKPagePreview
- (void)drawRect:(NSRect)r {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5) xRadius:self.radius yRadius:self.radius];
    [NSGraphicsContext saveGraphicsState];
    [p addClip];
    [self.image drawInRect:self.page fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
    if (self.radius > 0) { [CKHairline() setStroke]; p.lineWidth = .75; [p stroke]; }
}
@end

// Pure custom-drawn borderless Liquid Glass icon button: zero AppKit bezel artifacts, spring press feedback, status badge dot.
@interface CKIconButton : NSButton
@property(nonatomic) BOOL hover, on, pressed, badge;
@property(nonatomic, strong) NSColor *badgeColor;
@property(nonatomic, copy) NSString *letter;
@property(nonatomic, strong) NSImage *shot; // fills the button, top aligned
@end
@implementation CKIconButton
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) {
        self.wantsLayer = YES;
        self.bordered = NO;
        self.focusRingType = NSFocusRingTypeNone;
    }
    return self;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) if (a.owner == self) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { self.hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { self.hover = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)e {
    if (!self.enabled) return;
    self.pressed = YES; self.needsDisplay = YES;
    CKAnimatePress(self, YES);
    [super mouseDown:e];
    self.pressed = NO; self.needsDisplay = YES;
    CKAnimatePress(self, NO);
}
- (void)drawRect:(NSRect)r {
    if (self.shot) {
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5) xRadius:8 yRadius:8];
        CGFloat h = self.bounds.size.width * self.shot.size.height / MAX(1, self.shot.size.width);
        [NSGraphicsContext saveGraphicsState];
        [p addClip];
        [self.shot drawInRect:NSMakeRect(0, 0, self.bounds.size.width, h) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
        [NSGraphicsContext restoreGraphicsState];
        [CKTint(self.hover ? .32 : .14) setStroke]; [p stroke];
        return;
    }
    BOOL tile = self.letter != nil, down = self.pressed || self.cell.isHighlighted;
    if (self.enabled && (tile || self.hover || self.on || down)) {
        CGFloat rad = tile ? 10 : 8;
        NSRect box = NSInsetRect(self.bounds, .5, .5);
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:box xRadius:rad yRadius:rad];
        if (tile) {
            [CKDyn(CKGray(1, self.hover ? .72 : .48), CKGray(1, self.hover ? .14 : .075)) setFill];
            [bg fill];
            [CKDyn(CKGray(0, .06), CKGray(1, self.hover ? .16 : .09)) setStroke];
            bg.lineWidth = .5;
            [bg stroke];
        } else {
            NSColor *fill = down
                ? CKDyn(CKGray(0, .12), CKGray(1, .18))
                : self.on
                    ? CKDyn([NSColor.controlAccentColor colorWithAlphaComponent:.14], [NSColor.controlAccentColor colorWithAlphaComponent:.20])
                    : CKDyn(CKGray(0, .065), CKGray(1, .11));
            [fill setFill];
            [bg fill];
            if (self.on || self.hover) {
                [CKDyn(CKGray(0, .05), CKGray(1, .13)) setStroke];
                bg.lineWidth = .5;
                [bg stroke];
            }
        }
    }
    if (tile && !self.image) {
        CKDrawText(self.letter, NSMakeRect(0, (self.bounds.size.height - 20) / 2, self.bounds.size.width, 20),
                   [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold], NSColor.labelColor, NSTextAlignmentCenter);
    } else if (tile) {
        CKDrawImage(self.image, NSInsetRect(self.bounds, 8, (self.bounds.size.height - 18) / 2));
    } else if (self.image) {
        // Crisp hierarchical vector symbol tinting (consistent disabled/active opacity in both Light & Dark modes).
        CGFloat alpha = !self.enabled ? .36 : (self.hover || self.on || down) ? 1.0 : .82;
        NSColor *baseTint = self.contentTintColor ?: NSColor.labelColor;
        NSColor *finalTint = [baseTint colorWithAlphaComponent:alpha];
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithHierarchicalColor:finalTint];
        NSImage *rendered = [self.image imageWithSymbolConfiguration:cfg] ?: self.image;
        NSSize s = rendered.size;
        if (s.width > 0 && s.height > 0) {
            NSRect box = NSInsetRect(self.bounds, 5, 5);
            CGFloat k = MIN(1, MIN(box.size.width / s.width, box.size.height / s.height));
            NSRect dst = NSMakeRect(NSMidX(box) - s.width * k / 2, NSMidY(box) - s.height * k / 2, s.width * k, s.height * k);
            [rendered drawInRect:dst fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        }
    }
    if (self.badge) {
        NSRect dot = NSMakeRect(self.bounds.size.width - 8.5, 4.5, 5.5, 5.5);
        [self.badgeColor ?: [NSColor colorWithSRGBRed:.20 green:.82 blue:.45 alpha:1] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    }
}
@end

// The primary accented Liquid Glass action button of a panel.
@interface CKPrimaryButton : NSButton
@end
@implementation CKPrimaryButton
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) { self.wantsLayer = YES; self.bordered = NO; }
    return self;
}
- (NSSize)intrinsicContentSize { NSSize s = super.intrinsicContentSize; return NSMakeSize(s.width + 16, 28); }
- (void)mouseDown:(NSEvent *)e {
    if (!self.enabled) return;
    CKAnimatePress(self, YES);
    [super mouseDown:e];
    CKAnimatePress(self, NO);
}
- (void)drawRect:(NSRect)r {
    NSRect box = NSInsetRect(self.bounds, .5, .5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:box xRadius:8 yRadius:8];
    NSColor *top = CKDyn([NSColor colorWithSRGBRed:.38 green:.35 blue:.94 alpha:1], [NSColor colorWithSRGBRed:.42 green:.39 blue:.96 alpha:1]);
    NSColor *bot = CKDyn([NSColor colorWithSRGBRed:.29 green:.26 blue:.84 alpha:1], [NSColor colorWithSRGBRed:.32 green:.29 blue:.86 alpha:1]);
    if (!self.enabled) {
        [CKTint(.1) setFill]; [p fill];
    } else {
        if (self.cell.isHighlighted) {
            top = [top blendedColorWithFraction:.18 ofColor:NSColor.blackColor] ?: top;
            bot = [bot blendedColorWithFraction:.18 ofColor:NSColor.blackColor] ?: bot;
        }
        [NSGraphicsContext saveGraphicsState];
        [p addClip];
        [[[NSGradient alloc] initWithStartingColor:top endingColor:bot] drawInRect:box angle:90];
        [NSGraphicsContext restoreGraphicsState];
        [CKGray(1, .28) setStroke]; p.lineWidth = .5; [p stroke];
    }
    CKDrawText(self.title, NSMakeRect(8, (self.bounds.size.height - 17) / 2, self.bounds.size.width - 16, 17),
               [NSFont systemFontOfSize:13 weight:NSFontWeightMedium], self.enabled ? NSColor.whiteColor : NSColor.secondaryLabelColor, NSTextAlignmentCenter);
}
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:8 yRadius:8] fill]; }
@end

@interface CKAddressField : NSTextField
@property(nonatomic, copy) void (^onFocus)(void);
@end
@implementation CKAddressField
- (BOOL)becomeFirstResponder {
    if (self.onFocus) self.onFocus();
    return [super becomeFirstResponder];
}
- (void)mouseDown:(NSEvent *)e {
    BOOL editing = self.currentEditor != nil;
    [super mouseDown:e];
    if (!editing) [self.currentEditor selectAll:nil];
}
@end

// Liquid Glass Omnibar capsule (stays neatly inside the sidebar, or elevates as centered Spotlight palette in compact mode).
@interface CKPill : CKFlipped
@property(nonatomic) double progress;
@property(nonatomic) BOOL focused, floating, mirror;
@property(nonatomic, strong) NSView *glass, *bar;
@property(nonatomic, strong) CAGradientLayer *shimmer;
@end
@implementation CKPill
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) {
        self.wantsLayer = YES;
        _bar = [NSView new]; _bar.wantsLayer = YES; _bar.hidden = YES; _bar.layer.cornerRadius = 1; _bar.layer.masksToBounds = YES;
        _shimmer = [CAGradientLayer layer];
        _shimmer.startPoint = CGPointMake(0, .5); _shimmer.endPoint = CGPointMake(1, .5);
        [_bar.layer addSublayer:_shimmer];
        [self addSubview:_bar];
    }
    return self;
}
- (void)ensureGlass {
    if (self.mirror || self.glass) return;
    self.glass = CKMakeGlassBackdrop(self.bounds, self.floating ? 14 : 11, !self.floating, YES);
    if (self.glass) [self addSubview:self.glass positioned:NSWindowBelow relativeTo:nil];
}
- (void)layout {
    [super layout];
    if (self.glass) self.glass.frame = self.bounds;
}
- (void)setProgress:(double)p {
    BOOL was = _progress > 0 && _progress < 1, on = p > 0 && p < 1;
    _progress = p;
    self.bar.hidden = !on;
    if (!on) { [self.shimmer removeAllAnimations]; return; }
    CGFloat w = MAX(0, self.bounds.size.width - 22);
    self.bar.frame = NSMakeRect(11, self.bounds.size.height - 2.5, w * p, 2);
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.shimmer.frame = NSMakeRect(0, 0, w, 2);
    [CATransaction commit];
    if (was) return;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        CGColorRef base = [NSColor.controlAccentColor colorWithAlphaComponent:.85].CGColor;
        CGColorRef glow = [NSColor.controlAccentColor blendedColorWithFraction:.65 ofColor:NSColor.whiteColor].CGColor;
        self.shimmer.colors = @[(__bridge id)base, (__bridge id)(glow ?: base), (__bridge id)base];
    }];
    self.shimmer.locations = @[@0, @.5, @1];
    if (CKReduceMotion()) return;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"locations"];
    a.fromValue = @[@-.6, @-.3, @0]; a.toValue = @[@1, @1.3, @1.6]; a.duration = 1.15; a.repeatCount = HUGE_VALF;
    [self.shimmer addAnimation:a forKey:@"shimmer"];
}
- (void)setFloating:(BOOL)on {
    if (_floating == on) return;
    _floating = on;
    if (self.glass) CKUpdateGlassRadius(self.glass, on ? 14 : 11);
    NSShadow *s = on ? [NSShadow new] : nil;
    s.shadowColor = CKGray(0, .34); s.shadowBlurRadius = 26; s.shadowOffset = NSMakeSize(0, -8);
    self.shadow = s;
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)r {
    CGFloat rad = self.floating ? 14 : 11;
    if (!self.glass) {
        CKDrawLiquidGlass(self.bounds, rad, self.floating, !self.floating && !self.focused);
    }
    if (self.focused) {
        NSRect inset = NSInsetRect(self.bounds, .75, .75);
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:inset xRadius:rad yRadius:rad];
        if (!self.glass) {
            [CKDyn([NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:.92], [NSColor colorWithSRGBRed:.15 green:.155 blue:.195 alpha:.92]) setFill];
            [ring fill];
        }
        [[NSColor.controlAccentColor colorWithAlphaComponent:.58] setStroke];
        ring.lineWidth = 1.5;
        [ring stroke];
    } else if (self.glass) {
        NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5) xRadius:rad yRadius:rad];
        [CKDyn(CKGray(0, .06), CKGray(1, .12)) setStroke];
        rim.lineWidth = .6;
        [rim stroke];
    }
}
- (void)mouseDown:(NSEvent *)e { for (NSView *v in self.subviews) if ([v isKindOfClass:CKAddressField.class]) [self.window makeFirstResponder:v]; }
@end

// Liquid Glass vertical tab row with smooth hover highlight, specular active pill, and close-circle hit feedback.
@interface CKTabItem : CKHover
@property(nonatomic, copy) NSString *title;
@property(nonatomic, strong) NSImage *icon;
@property(nonatomic) BOOL active, loading, closeHover;
@property(nonatomic, copy) void (^onSelect)(void);
@property(nonatomic, copy) void (^onClose)(void);
@end
@implementation CKTabItem
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) { self.wantsLayer = YES; }
    return self;
}
- (NSRect)closeBox { return NSMakeRect(self.bounds.size.width - 28, (self.bounds.size.height - 20) / 2, 20, 20); }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) if (a.owner == self) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseMoved:(NSEvent *)e {
    BOOL ch = NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.closeBox);
    if (ch != self.closeHover) { self.closeHover = ch; self.needsDisplay = YES; }
}
- (void)mouseExited:(NSEvent *)e { self.closeHover = NO; [super mouseExited:e]; }
- (void)drawRect:(NSRect)r {
    CGFloat h = self.bounds.size.height, w = self.bounds.size.width;
    NSRect pillRect = NSInsetRect(self.bounds, 1, 1.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:pillRect xRadius:10 yRadius:10];
    if (self.active) {
        [NSGraphicsContext saveGraphicsState];
        NSShadow *s = [NSShadow new];
        s.shadowColor = CKDyn(CKGray(0, .10), CKGray(0, .30)); s.shadowBlurRadius = 6; s.shadowOffset = NSMakeSize(0, -1.5);
        [s set];
        [CKDyn([NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:.86], [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:.145]) setFill];
        [p fill];
        [NSGraphicsContext restoreGraphicsState];
        [CKDyn(CKGray(0, .06), CKGray(1, .17)) setStroke];
        p.lineWidth = .6;
        [p stroke];
        NSBezierPath *top = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pillRect, .6, .6) xRadius:9.4 yRadius:9.4];
        [CKSpecularRim() setStroke];
        top.lineWidth = .45;
        [top stroke];
    } else if (self.hover) {
        [CKDyn(CKGray(0, .055), CKGray(1, .085)) setFill];
        [p fill];
    }
    CKDrawImage(self.icon ?: CKSymbol(self.loading ? @"circle.dotted" : @"globe", 13, NSColor.secondaryLabelColor), NSMakeRect(10, (h - 16) / 2, 16, 16));
    BOOL close = self.active || self.hover;
    CKDrawText(self.title ?: @"New Tab", NSMakeRect(34, (h - 17) / 2, MAX(0, w - 34 - (close ? 32 : 12)), 17),
               [NSFont systemFontOfSize:13 weight:self.active ? NSFontWeightMedium : NSFontWeightRegular],
               self.active ? NSColor.labelColor : NSColor.secondaryLabelColor, NSTextAlignmentLeft);
    if (close) {
        NSRect cb = self.closeBox;
        if (self.closeHover) {
            [CKDyn(CKGray(0, .09), CKGray(1, .16)) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:cb] fill];
        }
        CKDrawImage(CKSymbol(@"xmark", 9, self.closeHover ? NSColor.labelColor : NSColor.secondaryLabelColor), cb);
    }
}
- (void)mouseDown:(NSEvent *)e {
    CKAnimatePress(self, YES);
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ CKAnimatePress(self, NO); });
    if ((self.active || self.hover) && NSPointInRect(p, self.closeBox)) { if (self.onClose) self.onClose(); }
    else if (self.onSelect) self.onSelect();
}
- (void)otherMouseDown:(NSEvent *)e { if (self.onClose) self.onClose(); }
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityRadioButtonRole; }
- (NSString *)accessibilityLabel { return self.title; }
- (id)accessibilityValue { return @(self.active); }
- (BOOL)accessibilityPerformPress { if (self.onSelect) self.onSelect(); return YES; }
- (NSArray *)accessibilityCustomActions {
    __weak CKTabItem *weak = self;
    return @[[[NSAccessibilityCustomAction alloc] initWithName:@"Close Tab" handler:^BOOL{ if (weak.onClose) weak.onClose(); return YES; }]];
}
@end

// One clickable line: icon, title, optional detail.
@interface CKRow : CKHover
@property(nonatomic, copy) NSString *title, *detail, *symbol;
@property(nonatomic) BOOL selected;
@property(nonatomic, copy) void (^onClick)(void);
@end
@implementation CKRow
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) { self.wantsLayer = YES; }
    return self;
}
- (void)drawRect:(NSRect)r {
    CGFloat h = self.bounds.size.height, w = self.bounds.size.width;
    if (self.selected || self.hover) {
        [(self.selected ? [NSColor.controlAccentColor colorWithAlphaComponent:.22] : CKDyn(CKGray(0, .055), CKGray(1, .085))) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1, 1) xRadius:9 yRadius:9] fill];
    }
    CKDrawImage(CKSymbol(self.symbol, 12.5, self.hover ? NSColor.labelColor : NSColor.secondaryLabelColor), NSMakeRect(10, (h - 16) / 2, 16, 16));
    NSFont *f = [NSFont systemFontOfSize:13];
    if (!self.detail.length) {
        CKDrawText(self.title, NSMakeRect(34, (h - 17) / 2, w - 44, 17), f, self.hover ? NSColor.labelColor : NSColor.secondaryLabelColor, NSTextAlignmentLeft);
    } else if (h > 36) {
        CKDrawText(self.title, NSMakeRect(34, 5, w - 44, 17), f, NSColor.labelColor, NSTextAlignmentLeft);
        CKDrawText(self.detail, NSMakeRect(34, 22, w - 44, 15), [NSFont systemFontOfSize:11], NSColor.secondaryLabelColor, NSTextAlignmentLeft);
    } else {
        CGFloat tw = MIN((w - 54) * .6, ceil([self.title sizeWithAttributes:@{NSFontAttributeName: f}].width) + 2);
        CKDrawText(self.title, NSMakeRect(34, (h - 17) / 2, tw, 17), f, NSColor.labelColor, NSTextAlignmentLeft);
        CKDrawText(self.detail, NSMakeRect(42 + tw, (h - 15) / 2, MAX(0, w - tw - 52), 15), [NSFont systemFontOfSize:12], NSColor.secondaryLabelColor, NSTextAlignmentLeft);
    }
}
- (void)mouseDown:(NSEvent *)e { CKAnimatePress(self, YES); }
- (void)mouseUp:(NSEvent *)e {
    CKAnimatePress(self, NO);
    if (self.onClick && NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) self.onClick();
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel { return self.detail.length ? [NSString stringWithFormat:@"%@, %@", self.title, self.detail] : self.title; }
- (BOOL)accessibilityPerformPress { if (self.onClick) self.onClick(); return YES; }
@end

#pragma mark - Models

@interface CKTab : NSObject
@property(nonatomic, strong) WKWebView *web;
@property(nonatomic, strong) NSImage *icon;
@property(nonatomic, copy) NSString *iconHost;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *console;
@property(nonatomic, strong) NSDictionary *audit, *qa;
@property(nonatomic, strong) NSDictionary<NSNumber *, NSString *> *shots;
@property(nonatomic, copy) NSString *qaURL;
@property(nonatomic) BOOL home;
@property(nonatomic) double zoom;
@property(nonatomic) NSInteger blockedCount;
@property(nonatomic, copy) NSString *darkState;
@end
@implementation CKTab
@end

@interface CKDownload : NSObject
@property(nonatomic, strong) WKDownload *download;
@property(nonatomic, copy) NSString *path, *state;
@end
@implementation CKDownload
@end

// Bookmarks, history and downloads in one popover list.
typedef NS_ENUM(NSInteger, CKListKind) { CKListBookmarks, CKListHistory, CKListDownloads };

@interface CKLibrary : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic, strong) NSView *view;
@property(nonatomic, strong) NSSegmentedControl *tabs;
@property(nonatomic, strong) NSSearchField *search;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) NSTextField *empty;
@property(nonatomic, copy) NSArray<NSDictionary *> *items; // title, detail, symbol, source
@property(nonatomic, copy) NSArray<NSDictionary *> *(^load)(CKListKind kind);
@property(nonatomic, copy) void (^open)(CKListKind kind, id source, BOOL newTab);
@property(nonatomic, copy) void (^remove)(CKListKind kind, id source);
@end
@implementation CKLibrary
- (instancetype)init {
    if ((self = [super init])) {
        CKFlipped *v = [[CKFlipped alloc] initWithFrame:NSMakeRect(0, 0, 360, 440)];
        _view = v;
        _tabs = [NSSegmentedControl segmentedControlWithLabels:@[@"Bookmarks", @"History", @"Downloads"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(switched:)];
        _tabs.frame = NSMakeRect(12, 14, 336, 26); _tabs.segmentDistribution = NSSegmentDistributionFillEqually;
        _tabs.accessibilityLabel = @"Library section";
        _search = [[NSSearchField alloc] initWithFrame:NSMakeRect(12, 50, 336, 28)];
        _search.delegate = self; _search.accessibilityLabel = @"Search library";
        NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(6, 86, 348, 348)];
        sv.hasVerticalScroller = YES; sv.drawsBackground = NO; sv.scrollerStyle = NSScrollerStyleOverlay;
        _table = [[NSTableView alloc] initWithFrame:sv.bounds];
        [_table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"row"]];
        _table.tableColumns[0].width = 340;
        _table.headerView = nil; _table.rowHeight = 42; _table.backgroundColor = NSColor.clearColor;
        _table.style = NSTableViewStylePlain; _table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
        _table.intercellSpacing = NSMakeSize(0, 0); _table.dataSource = self; _table.delegate = self;
        NSMenu *m = [NSMenu new];
        [m addItemWithTitle:@"Open in New Tab" action:@selector(openInTab:) keyEquivalent:@""].target = self;
        [m addItemWithTitle:@"Remove" action:@selector(removeRow:) keyEquivalent:@""].target = self;
        _table.menu = m;
        sv.documentView = _table;
        _empty = [NSTextField labelWithString:@""];
        _empty.alignment = NSTextAlignmentCenter; _empty.textColor = NSColor.secondaryLabelColor;
        _empty.frame = NSMakeRect(12, 230, 336, 20);
        for (NSView *s in @[_tabs, _search, sv, _empty]) [v addSubview:s];
    }
    return self;
}
- (CKListKind)kind { return MAX(0, self.tabs.selectedSegment); }
- (void)reload {
    NSString *q = self.search.stringValue;
    NSArray *all = self.load(self.kind);
    if (q.length) all = [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *d, id b) {
        return [d[@"title"] localizedCaseInsensitiveContainsString:q] || [d[@"detail"] localizedCaseInsensitiveContainsString:q];
    }]];
    self.items = all;
    self.empty.hidden = all.count > 0;
    self.empty.stringValue = q.length ? @"No matches" : @[@"No bookmarks", @"No history", @"No downloads"][self.kind];
    [self.table reloadData];
}
- (void)switched:(id)s { self.search.stringValue = @""; [self reload]; }
- (void)controlTextDidChange:(NSNotification *)n { [self reload]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return self.items.count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)i {
    CKRow *r = [t makeViewWithIdentifier:@"row" owner:nil] ?: [CKRow new];
    NSDictionary *d = self.items[i];
    r.identifier = @"row"; r.hover = NO;
    r.title = d[@"title"]; r.detail = d[@"detail"]; r.symbol = d[@"symbol"]; r.toolTip = d[@"detail"];
    CKListKind kind = self.kind;
    __weak CKLibrary *weak = self;
    r.onClick = ^{ weak.open(kind, d[@"source"], NO); };
    r.needsDisplay = YES;
    return r;
}
- (NSDictionary *)clicked { NSInteger r = self.table.clickedRow; return r >= 0 && r < (NSInteger)self.items.count ? self.items[r] : nil; }
- (void)openInTab:(id)s { NSDictionary *d = self.clicked; if (d) self.open(self.kind, d[@"source"], YES); }
- (void)removeRow:(id)s { NSDictionary *d = self.clicked; if (d) { self.remove(self.kind, d[@"source"]); [self reload]; } }
@end

#pragma mark - Updates (contract v1)

static const long long kDay = 86400;

static NSString *CKUserDir(NSString *env, NSString *fallback) {
    NSString *x = NSProcessInfo.processInfo.environment[env];
    return [(x.length ? x : [NSHomeDirectory() stringByAppendingPathComponent:fallback]) stringByAppendingPathComponent:@"clackium"];
}
// Shared with the command-line `clackium update`.
static NSString *CKUpdateConfigPath(void) { return [CKUserDir(@"XDG_CONFIG_HOME", @".config") stringByAppendingPathComponent:@"update.json"]; }
static NSString *CKUpdateStatePath(void) { return [CKUserDir(@"XDG_CACHE_HOME", @"Library/Caches") stringByAppendingPathComponent:@"update.json"]; }

static NSMutableDictionary *CKLoadDict(NSString *path) {
    id o = CKReadJSON(path);
    return [o isKindOfClass:NSDictionary.class] ? [o mutableCopy] : [NSMutableDictionary new];
}
static NSString *CKStr(NSDictionary *d, NSString *k) { return [d[k] isKindOfClass:NSString.class] ? d[k] : @""; }
static long long CKNum(NSDictionary *d, NSString *k) { return [d[k] isKindOfClass:NSNumber.class] ? [d[k] longLongValue] : 0; }

// Strict stable x.y.z; anything else never counts as newer.
static BOOL CKParseVersion(NSString *s, long long out[3]) {
    NSArray<NSString *> *p = [s componentsSeparatedByString:@"."];
    if (p.count != 3) return NO;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    for (int i = 0; i < 3; i++) {
        if (!p[i].length || p[i].length > 9 || [p[i] rangeOfCharacterFromSet:bad].location != NSNotFound) return NO;
        out[i] = p[i].longLongValue;
    }
    return YES;
}
static BOOL CKIsNewer(NSString *candidate, NSString *current) {
    long long a[3], b[3];
    if (!CKParseVersion(candidate, a) || !CKParseVersion(current, b)) return NO;
    for (int i = 0; i < 3; i++) if (a[i] != b[i]) return a[i] > b[i];
    return NO;
}
static BOOL CKShouldPrompt(NSDictionary *state, NSString *current, long long now) {
    NSString *latest = CKStr(state, @"latest");
    if (!CKIsNewer(latest, current) || [CKStr(state, @"skipped") isEqualToString:latest]) return NO;
    return !([CKStr(state, @"noticed_version") isEqualToString:latest] && now < CKNum(state, @"noticed_at") + kDay);
}
static BOOL CKChecksAllowed(NSDictionary *config, NSDictionary *env) {
    return ![env[@"CI"] length] && ![env[@"CLACKIUM_NO_UPDATE_CHECK"] isEqual:@"1"] && !CKNum(config, @"check_disabled");
}

static NSString *CKFetch(NSURL *url, NSString *dest) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:60];
    [r setValue:@"clackium-update-check" forHTTPHeaderField:@"User-Agent"];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *error = nil;
    [[session downloadTaskWithRequest:r completionHandler:^(NSURL *file, NSURLResponse *resp, NSError *e) {
        NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 200;
        NSError *move = nil;
        if (e) error = e.localizedDescription;
        else if (code != 200) error = [NSString stringWithFormat:@"%@ returned HTTP %ld", url.lastPathComponent, (long)code];
        else if (![NSFileManager.defaultManager moveItemAtURL:file toURL:[NSURL fileURLWithPath:dest] error:&move]) error = move.localizedDescription;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    [session finishTasksAndInvalidate];
    return error;
}

static NSString *CKFileSHA256(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!d) return nil;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    for (NSUInteger at = 0; at < d.length; at += 1 << 26) CC_SHA256_Update(&ctx, (const char *)d.bytes + at, (CC_LONG)MIN(d.length - at, (NSUInteger)1 << 26));
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(h, &ctx);
    NSMutableString *s = [NSMutableString new];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", h[i]];
    return s;
}

static NSString *CKExpectedSum(NSString *sums, NSString *name) {
    for (NSString *line in [sums componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSArray<NSString *> *f = [[line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
            filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (f.count == 2 && f[0].length == 64 && [[f[1] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"*"]] isEqualToString:name])
            return f[0].lowercaseString;
    }
    return nil;
}

// Returns the signing team ("" when ad-hoc signed), or nil with a cause when the signature is not valid.
static NSString *CKSigningTeam(NSString *app, NSString **cause) {
    SecStaticCodeRef code = NULL;
    OSStatus st = SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:app], kSecCSDefaultFlags, &code);
    if (st == errSecSuccess) st = SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode, NULL);
    CFDictionaryRef info = NULL;
    if (st == errSecSuccess) st = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
    NSString *team = nil;
    if (st == errSecSuccess) team = [((__bridge NSDictionary *)info)[(__bridge id)kSecCodeInfoTeamIdentifier] copy] ?: @"";
    else *cause = CFBridgingRelease(SecCopyErrorMessageString(st, NULL)) ?: @"unknown signature error";
    if (info) CFRelease(info);
    if (code) CFRelease(code);
    return team;
}

// Downloads, verifies and atomically swaps the app bundle, keeping one `.previous` copy.
// Returns nil on success, else the cause; the current app is untouched on failure.
static NSString *CKInstallApp(NSString *app, NSString *base, NSString *version, NSString *work) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([app containsString:@"/AppTranslocation/"]) return @"move Clackium to the Applications folder first";
    if (![fm isWritableFileAtPath:app.stringByDeletingLastPathComponent])
        return [@"no permission to write to " stringByAppendingString:app.stringByDeletingLastPathComponent];
#if defined(__arm64__)
    NSString *arch = @"arm64";
#else
    NSString *arch = @"x64";
#endif
    NSString *name = [NSString stringWithFormat:@"Clackium-%@-macos-%@.zip", version, arch];
    NSString *zip = [work stringByAppendingPathComponent:name], *sums = [work stringByAppendingPathComponent:@"SHA256SUMS"];
    [fm removeItemAtPath:work error:nil];
    NSError *e = nil;
    if (![fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:&e]) return e.localizedDescription;
    NSString *(^run)(void) = ^NSString *{
        NSString *err = CKFetch([NSURL URLWithString:[base stringByAppendingString:@"/SHA256SUMS"]], sums);
        if (err) return err;
        NSString *want = CKExpectedSum([NSString stringWithContentsOfFile:sums encoding:NSUTF8StringEncoding error:nil] ?: @"", name);
        if (!want) return [@"SHA256SUMS has no entry for " stringByAppendingString:name];
        if ((err = CKFetch([NSURL URLWithString:[base stringByAppendingFormat:@"/%@", name]], zip))) return err;
        if (![CKFileSHA256(zip) isEqualToString:want]) return @"checksum mismatch; nothing was installed";
        NSTask *t = [NSTask new];
        NSString *out = [work stringByAppendingPathComponent:@"unpacked"];
        t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ditto"];
        t.arguments = @[@"-x", @"-k", zip, out];
        NSError *te = nil;
        if (![t launchAndReturnError:&te]) return te.localizedDescription;
        [t waitUntilExit];
        if (t.terminationStatus) return @"cannot unpack the release archive";
        NSString *fresh = [out stringByAppendingPathComponent:@"Clackium.app"];
        NSDictionary *ni = [NSDictionary dictionaryWithContentsOfFile:[fresh stringByAppendingPathComponent:@"Contents/Info.plist"]];
        NSDictionary *oi = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]];
        if (!ni || ![ni[@"CFBundleIdentifier"] isEqual:oi[@"CFBundleIdentifier"]] || ![ni[@"CFBundleShortVersionString"] isEqual:version])
            return @"the downloaded app is not the expected release";
        NSString *cause = nil, *team = CKSigningTeam(fresh, &cause);
        if (!team) return [@"signature check failed: " stringByAppendingString:cause];
        NSString *mine = CKSigningTeam(app, &cause);
        if (mine.length && ![mine isEqualToString:team]) return @"the downloaded app is signed by a different developer";
        NSString *staged = [app stringByAppendingString:@".new"], *previous = [app stringByAppendingString:@".previous"];
        [fm removeItemAtPath:staged error:nil];
        NSError *ce = nil;
        if (![fm copyItemAtPath:fresh toPath:staged error:&ce]) { [fm removeItemAtPath:staged error:nil]; return ce.localizedDescription; }
        if (renamex_np(staged.fileSystemRepresentation, app.fileSystemRepresentation, RENAME_SWAP) != 0) {
            NSString *why = [NSString stringWithFormat:@"cannot replace the app: %s", strerror(errno)];
            [fm removeItemAtPath:staged error:nil];
            return why;
        }
        // `staged` now holds the old app. Without a rollback copy the update is undone.
        NSError *pe = nil;
        if (([fm fileExistsAtPath:previous] && ![fm removeItemAtPath:previous error:&pe]) ||
            ![fm moveItemAtPath:staged toPath:previous error:&pe]) {
            if (renamex_np(staged.fileSystemRepresentation, app.fileSystemRepresentation, RENAME_SWAP) != 0)
                return [NSString stringWithFormat:@"cannot keep a rollback copy (%@) or restore the old app: %s", pe.localizedDescription, strerror(errno)];
            [fm removeItemAtPath:staged error:nil];
            return [@"cannot keep a rollback copy: " stringByAppendingString:pe.localizedDescription ?: @"unknown error"];
        }
        return nil;
    };
    NSString *result = run();
    [fm removeItemAtPath:work error:nil];
    return result;
}

#pragma mark - Controller

@interface CKBrowser : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate, NSMenuItemValidation,
    WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler, WKHTTPCookieStoreObserver>
@property(nonatomic) BOOL mirror;
@property(nonatomic, copy) NSString *initialURL, *jarPath, *dataDir, *cliPath, *version;
@property(nonatomic, strong) WKWebsiteDataStore *store;
@property(nonatomic, strong) CKWindow *window;
@property(nonatomic, strong) CKChrome *root, *sidebar;
@property(nonatomic, strong) CKCanvas *content;
@property(nonatomic, strong) CKCanvasShadow *canvasShadow;
@property(nonatomic, strong) CKEdge *edge;
@property(nonatomic, strong) CKFlipped *pins, *tabList;
@property(nonatomic, strong) NSScrollView *tabScroll;
@property(nonatomic, strong) NSBox *divider, *utilityDivider;
@property(nonatomic, strong) CKCard *findBar, *toast, *drawer, *suggest, *banner;
@property(nonatomic, strong) CKPill *omni;
@property(nonatomic, strong) CKAddressField *address;
@property(nonatomic, strong) NSTextField *findField, *status, *findResult;
@property(nonatomic, strong) NSImageView *lock;
@property(nonatomic, strong) NSButton *back, *forward, *reload, *star, *sideToggle;
@property(nonatomic, strong) CKRow *addRow;
@property(nonatomic, strong) NSArray<NSButton *> *utility, *findButtons;
@property(nonatomic, strong) NSTextField *drawerTitle;
@property(nonatomic, strong) NSButton *drawerClose, *qaRun;
@property(nonatomic, strong) NSProgressIndicator *qaSpinner;
@property(nonatomic, strong) NSArray<NSButton *> *shotButtons;
@property(nonatomic, strong) NSArray<NSTextField *> *shotLabels;
@property(nonatomic, strong) NSTextView *drawerText;
@property(nonatomic, strong) NSScrollView *drawerScroll;
@property(nonatomic, strong) NSSegmentedControl *viewportControl;
@property(nonatomic, strong) NSTextField *bannerTitle;
@property(nonatomic, strong) NSScrollView *bannerNotes;
@property(nonatomic, strong) NSButton *bannerAuto;
@property(nonatomic, strong) NSArray<NSButton *> *bannerButtons;
@property(nonatomic, strong) NSPopover *popover;
@property(nonatomic, strong) CKLibrary *library;
@property(nonatomic, strong) NSPanel *settings;
@property(nonatomic, strong) NSTextField *versionLabel;
@property(nonatomic, strong) NSButton *checkButton;
@property(nonatomic, strong) NSSwitch *checkSwitch, *autoSwitch, *shieldSwitch, *darkAutoSwitch;
@property(nonatomic, strong) NSTextField *bridgeStatusLabel;
@property(nonatomic, strong) NSPanel *bridgeSheet;
@property(nonatomic, strong) NSTextField *bridgeSheetStatus;
@property(nonatomic, strong) NSTimer *bridgeSheetTimer;
@property(nonatomic, strong) WKContentRuleList *shieldRuleList;
@property(nonatomic, strong) NSMutableSet<NSString *> *shieldDisabledHosts;
@property(nonatomic, strong) NSMutableSet<NSString *> *darkDisabledHosts;
@property(nonatomic, strong) NSMutableSet<NSString *> *darkForcedHosts;
@property(nonatomic) BOOL shieldEnabled, darkAutoEnabled, bridgeConnected, bridgeHostInstalled, bridgeDidInitialSync;
@property(nonatomic, strong) NSTimer *bridgeWatchTimer;
@property(nonatomic) time_t lastJarMtime;
@property(nonatomic) long lastJarMtimeNsec;
@property(nonatomic) off_t lastJarSize;
@property(nonatomic, strong) NSMutableArray<CKTab *> *tabs;
@property(nonatomic, strong) NSMutableArray<CKTabItem *> *tabItems;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSImage *> *icons;
@property(nonatomic) NSInteger current, suggestIndex;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *bookmarks, *history;
@property(nonatomic, strong) NSArray<NSDictionary *> *suggestions;
@property(nonatomic, strong) NSMutableArray<CKDownload *> *downloads;
@property(nonatomic, strong) NSMutableArray<NSURL *> *closed;
@property(nonatomic, strong) NSMutableArray<NSURL *> *pendingURLs;
@property(nonatomic, strong) NSSet<NSString *> *storeCookieKeys;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *storeCookieBaseline;
@property(nonatomic, strong) NSTimer *downloadTimer;
@property(nonatomic, copy) NSString *installedVersion;
@property(nonatomic) BOOL showBookmarks, showFind, showDrawer, showSidebar, showBanner, peek, editing, typed;
@property(nonatomic) BOOL ready, loadDone, syncing, qaBusy, checking, installing;
@property(nonatomic) CGFloat lightGap;
@property(nonatomic) int viewport;
@end

@implementation CKBrowser

- (instancetype)init {
    if ((self = [super init])) {
        _tabs = [NSMutableArray new]; _tabItems = [NSMutableArray new]; _downloads = [NSMutableArray new];
        _closed = [NSMutableArray new]; _pendingURLs = [NSMutableArray new]; _icons = [NSMutableDictionary new];
        _current = -1; _suggestIndex = -1; _showBookmarks = YES; _showSidebar = YES;
        _shieldEnabled = YES; _darkAutoEnabled = YES;
        _shieldDisabledHosts = [NSMutableSet new];
        _darkDisabledHosts = [NSMutableSet new];
        _darkForcedHosts = [NSMutableSet new];
        _cliPath = NSBundle.mainBundle.executablePath;
    }
    return self;
}

- (NSString *)file:(NSString *)name { return [self.dataDir stringByAppendingPathComponent:name]; }

- (void)loadData {
    NSArray *(^list)(NSString *) = ^NSArray *(NSString *name) {
        id o = self.dataDir.length ? CKReadJSON([self file:name]) : nil;
        NSMutableArray *out = [NSMutableArray new];
        if ([o isKindOfClass:NSArray.class])
            for (id d in o)
                if ([d isKindOfClass:NSDictionary.class] && [d[@"url"] isKindOfClass:NSString.class]) [out addObject:d];
        return out;
    };
    self.bookmarks = [list(@"bookmarks.json") mutableCopy];
    self.history = [list(@"history.json") mutableCopy];
    NSDictionary *prefs = self.dataDir.length ? CKLoadDict([self file:@"prefs.json"]) : @{};
    if (prefs[@"shield_enabled"] != nil) self.shieldEnabled = [prefs[@"shield_enabled"] boolValue];
    if (prefs[@"dark_mode_auto"] != nil) self.darkAutoEnabled = [prefs[@"dark_mode_auto"] boolValue];
    if ([prefs[@"shield_disabled_hosts"] isKindOfClass:NSArray.class])
        [self.shieldDisabledHosts addObjectsFromArray:prefs[@"shield_disabled_hosts"]];
    if ([prefs[@"dark_disabled_hosts"] isKindOfClass:NSArray.class])
        [self.darkDisabledHosts addObjectsFromArray:prefs[@"dark_disabled_hosts"]];
    if ([prefs[@"dark_forced_hosts"] isKindOfClass:NSArray.class])
        [self.darkForcedHosts addObjectsFromArray:prefs[@"dark_forced_hosts"]];
}

- (void)savePrefs {
    if (self.mirror || !self.dataDir.length) return;
    CKWriteJSON(@{
        @"shield_enabled": @(self.shieldEnabled),
        @"dark_mode_auto": @(self.darkAutoEnabled),
        @"shield_disabled_hosts": self.shieldDisabledHosts.allObjects,
        @"dark_disabled_hosts": self.darkDisabledHosts.allObjects,
        @"dark_forced_hosts": self.darkForcedHosts.allObjects,
    }, [self file:@"prefs.json"]);
}

- (NSString *)hostKeyForURL:(NSURL *)u {
    if (!u.host.length) return @"";
    NSString *h = u.host.lowercaseString;
    return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

- (BOOL)shieldActiveForHost:(NSString *)host {
    if (!self.shieldEnabled) return NO;
    return !host.length || ![self.shieldDisabledHosts containsObject:host];
}

- (BOOL)darkActiveForHost:(NSString *)host {
    if (host.length && [self.darkDisabledHosts containsObject:host]) return NO;
    if (host.length && [self.darkForcedHosts containsObject:host]) return YES;
    NSAppearance *app = self.window.effectiveAppearance ?: NSApp.effectiveAppearance;
    return self.darkAutoEnabled && CKIsSystemDark(app);
}

- (void)saveHistory { if (!self.mirror) CKWriteJSON(self.history, [self file:@"history.json"]); }

#pragma mark Construction

- (NSButton *)button:(NSString *)symbol label:(NSString *)label action:(SEL)action in:(NSView *)parent {
    CKIconButton *b = [CKIconButton buttonWithImage:CKSymbol(symbol, 13, nil) target:self action:action];
    b.bordered = NO; b.toolTip = label; b.accessibilityLabel = label;
    b.imagePosition = NSImageOnly; b.contentTintColor = NSColor.secondaryLabelColor;
    [parent addSubview:b];
    return b;
}

- (NSTextField *)field:(NSTextField *)f in:(NSView *)parent placeholder:(NSString *)ph {
    f.placeholderAttributedString = [[NSAttributedString alloc] initWithString:ph
        attributes:@{NSForegroundColorAttributeName: CKDyn(CKGray(.38, 1), CKGray(.66, 1)), NSFontAttributeName: [NSFont systemFontOfSize:13]}];
    f.delegate = self; f.accessibilityLabel = ph;
    f.usesSingleLineMode = YES; f.cell.scrollable = YES; f.font = [NSFont systemFontOfSize:13];
    f.bordered = NO; f.drawsBackground = NO; f.focusRingType = NSFocusRingTypeNone;
    [parent addSubview:f];
    return f;
}

- (NSTextField *)label:(NSString *)text size:(CGFloat)size weight:(NSFontWeight)weight in:(NSView *)parent {
    NSTextField *l = [NSTextField labelWithString:text];
    l.font = [NSFont systemFontOfSize:size weight:weight];
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    [parent addSubview:l];
    return l;
}

- (void)buildWindow:(NSSize)size {
    self.window = [[CKWindow alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    self.window.mirror = self.mirror;
    self.window.releasedWhenClosed = NO;
    self.window.title = @"Clackium";
    self.window.titlebarAppearsTransparent = YES;
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    self.window.tabbingMode = NSWindowTabbingModeDisallowed;
    self.window.minSize = NSMakeSize(640, 420);
    self.window.delegate = self;

    self.root = [[CKChrome alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    self.root.paint = self.mirror;
    self.root.wantsLayer = !self.mirror;
    self.window.contentView = self.root;
    if (!self.mirror) {
        NSVisualEffectView *glass = [[NSVisualEffectView alloc] initWithFrame:self.root.bounds];
        glass.material = NSVisualEffectMaterialSidebar;
        glass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        glass.state = NSVisualEffectStateFollowsWindowActiveState;
        glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [self.root addSubview:glass];
    }
    self.canvasShadow = [CKCanvasShadow new];
    self.content = [[CKCanvas alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    self.banner = [CKCard new]; self.banner.mirror = self.mirror; [self.banner ensureGlass];
    self.drawer = [CKCard new]; self.drawer.mirror = self.mirror; self.drawer.radius = 12; [self.drawer ensureGlass];
    self.edge = [CKEdge new]; self.sidebar = [CKChrome new]; self.sidebar.mirror = self.mirror; self.sidebar.wantsLayer = YES;
    self.findBar = [CKCard new]; self.findBar.mirror = self.mirror; self.findBar.raised = YES; self.findBar.radius = 12; [self.findBar ensureGlass];
    self.toast = [CKCard new]; self.toast.mirror = self.mirror; self.toast.raised = YES; self.toast.radius = 16; self.toast.hidden = YES; self.toast.wantsLayer = YES; [self.toast ensureGlass];
    self.omni = [CKPill new]; self.omni.mirror = self.mirror; [self.omni ensureGlass];
    self.suggest = [CKCard new]; self.suggest.mirror = self.mirror; self.suggest.raised = YES; self.suggest.radius = 12; self.suggest.hidden = YES; [self.suggest ensureGlass];
    for (NSView *v in @[self.canvasShadow, self.content, self.banner, self.drawer, self.findBar, self.toast, self.edge, self.sidebar, self.omni, self.suggest])
        [self.root addSubview:v];

    self.back = [self button:@"chevron.left" label:@"Back" action:@selector(goBack:) in:self.sidebar];
    self.back.image = CKSymbol(@"chevron.left", 12, nil);
    self.forward = [self button:@"chevron.right" label:@"Forward" action:@selector(goForward:) in:self.sidebar];
    self.forward.image = CKSymbol(@"chevron.right", 12, nil);
    self.reload = [self button:@"arrow.clockwise" label:@"Reload" action:@selector(reloadPage:) in:self.sidebar];
    self.sideToggle = [self button:@"sidebar.left" label:@"Toggle Sidebar (⌘S)" action:@selector(toggleSidebar:) in:self.sidebar];

    __weak CKBrowser *weak = self;
    self.lock = [NSImageView new];
    [self.omni addSubview:self.lock];
    self.address = (CKAddressField *)[self field:[CKAddressField new] in:self.omni placeholder:@"Search or enter URL"];
    self.address.onFocus = ^{ [weak beginAddress]; };
    self.star = [self button:@"star" label:@"Bookmark This Page" action:@selector(toggleBookmark:) in:self.omni];

    self.pins = [CKFlipped new];
    self.divider = [NSBox new]; self.divider.boxType = NSBoxCustom; self.divider.borderWidth = 0; self.divider.fillColor = CKHairline();
    self.tabList = [CKFlipped new];
    self.tabScroll = [NSScrollView new];
    self.tabScroll.drawsBackground = NO; self.tabScroll.hasVerticalScroller = YES;
    self.tabScroll.scrollerStyle = NSScrollerStyleOverlay; self.tabScroll.autohidesScrollers = YES;
    self.tabScroll.documentView = self.tabList;
    for (NSView *v in @[self.pins, self.divider, self.tabScroll]) [self.sidebar addSubview:v];
    self.addRow = [CKRow new];
    self.addRow.title = @"New Tab"; self.addRow.symbol = @"plus"; self.addRow.toolTip = @"New Tab (⌘T)";
    self.addRow.onClick = ^{ [weak newTab:nil]; };
    [self.tabList addSubview:self.addRow];
    self.utilityDivider = [NSBox new];
    self.utilityDivider.boxType = NSBoxCustom; self.utilityDivider.borderWidth = 0; self.utilityDivider.fillColor = CKHairline();
    [self.sidebar addSubview:self.utilityDivider];
    self.utility = @[
        [self button:@"shield.lefthalf.filled" label:@"Ad & Tracker Shield" action:@selector(toggleShieldForSite:) in:self.sidebar],
        [self button:@"moon.stars" label:@"Smart Dark Mode (⇧⌘D)" action:@selector(toggleDarkForSite:) in:self.sidebar],
        [self button:@"arrow.triangle.2.circlepath" label:@"Sync with Chrome" action:@selector(syncChrome:) in:self.sidebar],
        [self button:@"checkmark.seal" label:@"QA Runner (⇧⌘A)" action:@selector(toggleDrawer:) in:self.sidebar],
        [self button:@"book.closed" label:@"Bookmarks, History and Downloads" action:@selector(showLibrary:) in:self.sidebar],
        [self button:@"gearshape" label:@"Settings (⌘,)" action:@selector(showSettings:) in:self.sidebar]];

    self.findField = [self field:[NSTextField new] in:self.findBar placeholder:@"Find in page"];
    self.findResult = [self label:@"" size:11 weight:NSFontWeightRegular in:self.findBar];
    self.findResult.textColor = NSColor.secondaryLabelColor; self.findResult.alignment = NSTextAlignmentRight;
    self.findButtons = @[
        [self button:@"chevron.up" label:@"Previous Match" action:@selector(findPrevious:) in:self.findBar],
        [self button:@"chevron.down" label:@"Next Match" action:@selector(findNext:) in:self.findBar],
        [self button:@"xmark" label:@"Close Find Bar" action:@selector(closeFind:) in:self.findBar]];

    self.status = [self label:@"" size:12 weight:NSFontWeightMedium in:self.toast];
    self.status.alignment = NSTextAlignmentCenter; self.status.lineBreakMode = NSLineBreakByTruncatingMiddle;

    self.drawerTitle = [self label:@"QA Runner" size:15 weight:NSFontWeightSemibold in:self.drawer];
    self.drawerClose = [self button:@"xmark" label:@"Close QA Runner" action:@selector(toggleDrawer:) in:self.drawer];
    self.viewportControl = [NSSegmentedControl segmentedControlWithLabels:@[@"Fit", @"375", @"1280", @"1920"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(viewportChanged:)];
    self.viewportControl.selectedSegment = 0;
    self.viewportControl.segmentDistribution = NSSegmentDistributionFillEqually;
    self.viewportControl.accessibilityLabel = @"Viewport width";
    [self.drawer addSubview:self.viewportControl];
    self.qaRun = [CKPrimaryButton buttonWithTitle:@"Run Headless QA" target:self action:@selector(runHeadlessQA:)];
    [self.drawer addSubview:self.qaRun];
    self.qaSpinner = [NSProgressIndicator new];
    self.qaSpinner.style = NSProgressIndicatorStyleSpinning; self.qaSpinner.controlSize = NSControlSizeSmall; self.qaSpinner.displayedWhenStopped = NO;
    [self.drawer addSubview:self.qaSpinner];
    NSMutableArray *shots = [NSMutableArray new], *names = [NSMutableArray new];
    for (NSNumber *w in @[@375, @1920]) {
        CKIconButton *b = (CKIconButton *)[self button:@"photo" label:[NSString stringWithFormat:@"Open %@ px screenshot", w] action:@selector(openShot:) in:self.drawer];
        b.letter = @""; b.image = nil; b.tag = w.integerValue;
        [shots addObject:b];
        NSTextField *l = [self label:[NSString stringWithFormat:@"%@ px", w] size:11 weight:NSFontWeightRegular in:self.drawer];
        l.textColor = NSColor.secondaryLabelColor; l.alignment = NSTextAlignmentCenter;
        [names addObject:l];
    }
    self.shotButtons = shots; self.shotLabels = names;
    self.drawerScroll = [NSTextView scrollableTextView];
    self.drawerText = self.drawerScroll.documentView;
    self.drawerText.editable = NO; self.drawerText.drawsBackground = NO;
    self.drawerScroll.drawsBackground = NO; self.drawerScroll.scrollerStyle = NSScrollerStyleOverlay;
    self.drawerText.textContainerInset = NSMakeSize(9, 4);
    [self.drawer addSubview:self.drawerScroll];

    self.bannerTitle = [self label:@"" size:13 weight:NSFontWeightSemibold in:self.banner];
    self.bannerNotes = [NSTextView scrollableTextView];
    self.bannerNotes.drawsBackground = NO; self.bannerNotes.scrollerStyle = NSScrollerStyleOverlay;
    NSTextView *notes = self.bannerNotes.documentView;
    notes.editable = NO; notes.drawsBackground = NO; notes.textContainerInset = NSMakeSize(0, 0);
    notes.textContainer.lineFragmentPadding = 2;
    [self.banner addSubview:self.bannerNotes];
    self.bannerAuto = [NSButton checkboxWithTitle:@"Automatically download and install updates in the future" target:self action:@selector(autoToggled:)];
    [self.banner addSubview:self.bannerAuto];
    NSMutableArray *actions = [NSMutableArray new];
    for (NSArray *d in @[@[@"Skip This Version", @"skipUpdate:"], @[@"Remind Me Later", @"laterUpdate:"], @[@"Install Update", @"installUpdate:"]]) {
        NSButton *b = [actions.count == 2 ? CKPrimaryButton.class : NSButton.class buttonWithTitle:d[0] target:self action:NSSelectorFromString(d[1])];
        [self.banner addSubview:b];
        [actions addObject:b];
    }
    self.bannerButtons = actions;

    self.edge.onHover = ^(BOOL in) { if (in && !weak.showSidebar) [weak setPeeking:YES]; };
    self.sidebar.onHover = ^(BOOL in) { if (!in && !weak.editing && !weak.popover.shown) [weak setPeeking:NO]; };
    self.root.onLayout = ^{ [weak layout]; };
    self.ready = YES;
    [self renderBookmarks];
    [self layout];
}

- (void)setPeeking:(BOOL)on {
    if (self.peek == on) return;
    self.peek = on;
    [self layoutAnimated];
}

- (void)layoutAnimated {
    if (self.mirror || CKReduceMotion()) { [self layout]; return; }
    BOOL showSide = self.showSidebar || self.peek;
    if (showSide) self.sidebar.hidden = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = .28; c.allowsImplicitAnimation = YES;
        c.timingFunction = CKSpringCurve();
        [self layout];
        self.sidebar.animator.alphaValue = showSide ? 1.0 : 0.0;
    } completionHandler:^{
        if (!self.showSidebar && !self.peek) self.sidebar.hidden = YES;
        [self layout];
    }];
}

// The titlebar view is cut down to the traffic lights so it never covers the page or the controls beside it.
- (void)placeLights {
    if (self.window.styleMask & NSWindowStyleMaskFullScreen) return;
    NSButton *close = [self.window standardWindowButton:NSWindowCloseButton];
    NSButton *mini = [self.window standardWindowButton:NSWindowMiniaturizeButton], *zoom = [self.window standardWindowButton:NSWindowZoomButton];
    NSView *bar = close.superview, *holder = bar.superview;
    if (!close || !holder || holder == self.window.contentView.superview) return;
    if (!self.lightGap) self.lightGap = MAX(19, NSMinX(mini.frame) - NSMinX(close.frame));
    BOOL shown = self.showSidebar || self.peek;
    holder.hidden = !shown;
    if (!shown) return;
    CGFloat h = 28;
    NSRect want = NSMakeRect(12, NSHeight(holder.superview.bounds) - 12 - h, 78, h);
    if (!NSEqualRects(holder.frame, want)) holder.frame = want;
    if (!NSEqualRects(bar.frame, holder.bounds)) bar.frame = holder.bounds;
    NSArray *all = @[close, mini, zoom];
    for (NSUInteger i = 0; i < all.count; i++) {
        NSButton *b = all[i];
        NSPoint p = NSMakePoint(4 + i * self.lightGap, floor((h - b.frame.size.height) / 2));
        if (!NSEqualPoints(b.frame.origin, p)) [b setFrameOrigin:p];
    }
}

- (void)refreshUtilityBadges {
    NSString *host = [self hostKeyForURL:self.tab.web.URL];
    BOOL shieldOn = [self shieldActiveForHost:host];
    BOOL darkOn = [self darkActiveForHost:host];

    NSColor *activeGlyph = CKDyn([NSColor colorWithSRGBRed:.16 green:.38 blue:.86 alpha:1], [NSColor colorWithSRGBRed:.62 green:.80 blue:1.0 alpha:1]);
    CKIconButton *sh = (CKIconButton *)self.utility[0];
    sh.on = shieldOn;
    sh.contentTintColor = shieldOn ? activeGlyph : NSColor.secondaryLabelColor;
    sh.toolTip = shieldOn
        ? [NSString stringWithFormat:@"Ad & Tracker Shield: On (%ld cosmetic/beacons blocked on this page, %lu native rules)", (long)self.tab.blockedCount, (unsigned long)CKShieldRuleCount()]
        : @"Ad & Tracker Shield: Off for this site";
    sh.needsDisplay = YES;

    CKIconButton *dm = (CKIconButton *)self.utility[1];
    dm.on = darkOn;
    dm.contentTintColor = darkOn ? activeGlyph : NSColor.secondaryLabelColor;
    NSString *st = self.tab.darkState.length ? self.tab.darkState : (darkOn ? @"auto" : @"off");
    dm.toolTip = [NSString stringWithFormat:@"Smart Dark Mode (%@) — ⇧⌘D", st];
    dm.needsDisplay = YES;

    CKIconButton *br = (CKIconButton *)self.utility[2];
    br.badge = self.bridgeConnected;
    br.badgeColor = [NSColor colorWithSRGBRed:.22 green:.84 blue:.48 alpha:1];
    br.toolTip = self.bridgeConnected ? @"Sync with Chrome (Bridge connected)" : @"Sync with Chrome";
    br.needsDisplay = YES;

    CKIconButton *qa = (CKIconButton *)self.utility[3];
    qa.on = self.showDrawer;
    qa.contentTintColor = self.showDrawer ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
    qa.needsDisplay = YES;
}

- (void)layout {
    if (!self.ready) return;
    CGFloat W = self.root.bounds.size.width, H = self.root.bounds.size.height;
    BOOL docked = self.showSidebar, floating = !docked && self.peek;
    CGFloat pad = docked ? CK_PAD : 0, x = docked ? CK_SIDE_W : 0, y = pad, right = W - pad;

    self.banner.hidden = !self.showBanner;
    if (self.showBanner) {
        CGFloat m = MAX(pad, 10), bx = MAX(x, 10), notesH = [(NSTextView *)self.bannerNotes.documentView string].length ? 48 : 0;
        self.banner.frame = NSMakeRect(bx, m, W - m - bx, 76 + notesH);
        [self layoutBanner];
        y = NSMaxY(self.banner.frame) + CK_PAD;
    }
    self.drawer.hidden = !self.showDrawer;
    if (self.showDrawer) {
        CGFloat m = MAX(pad, 10), top = MAX(y, 10);
        self.drawer.frame = NSMakeRect(W - m - CK_DRAWER_W, top, CK_DRAWER_W, H - top - m);
        right = NSMinX(self.drawer.frame) - CK_PAD;
        [self layoutDrawer];
    }
    self.content.bleed = !docked;
    self.content.frame = NSMakeRect(x, y, MAX(0, right - x), MAX(0, H - y - pad));
    self.canvasShadow.hidden = !docked;
    self.canvasShadow.frame = NSInsetRect(self.content.frame, -10, -10);

    // Compact mode parks the sidebar past the left edge; pointing at the edge slides a real Liquid Glass sidebar over the page.
    self.edge.hidden = docked;
    self.edge.frame = NSMakeRect(0, 0, 6, H);
    self.sidebar.floating = floating;
    if (!NSAnimationContext.currentContext.allowsImplicitAnimation) {
        self.sidebar.hidden = !docked && !floating;
        self.sidebar.alphaValue = (docked || floating) ? 1.0 : 0.0;
    }
    self.sidebar.frame = (docked || floating) ? NSMakeRect(0, 0, CK_SIDE_W, H) : NSMakeRect(-CK_SIDE_W - 14, 0, CK_SIDE_W, H);
    self.sidebar.needsDisplay = YES;

    CGFloat in = CK_SIDE_W - 24, sh = self.sidebar.bounds.size.height;
    // Paired Back/Forward group + subtle gap before Reload & Sidebar Toggle, all 26x26 aligned with traffic lights.
    [self.sideToggle setFrame:NSMakeRect(CK_SIDE_W - 12 - 26, 13, 26, 26)];
    [self.reload     setFrame:NSMakeRect(CK_SIDE_W - 12 - 54, 13, 26, 26)];
    [self.forward    setFrame:NSMakeRect(CK_SIDE_W - 12 - 86, 13, 26, 26)];
    [self.back       setFrame:NSMakeRect(CK_SIDE_W - 12 - 112, 13, 26, 26)];

    CGFloat sy = 100;
    NSUInteger rows = (self.pins.subviews.count + 3) / 4;
    self.pins.hidden = !self.showBookmarks || !rows;
    self.divider.hidden = self.pins.hidden;
    if (!self.pins.hidden) {
        self.pins.frame = NSMakeRect(12, sy, in, rows * 44 - 6);
        CGFloat tw = (in - 18) / 4;
        for (NSUInteger i = 0; i < self.pins.subviews.count; i++) self.pins.subviews[i].frame = NSMakeRect((i % 4) * (tw + 6), (i / 4) * 44, tw, 38);
        sy += rows * 44 + 6;
        self.divider.frame = NSMakeRect(14, sy, in - 4, 1);
        sy += 10;
    }
    self.tabScroll.frame = NSMakeRect(12, sy, in, MAX(0, sh - sy - 54));
    self.utilityDivider.fillColor = CKDyn(CKGray(0, .13), CKGray(1, .12));
    self.utilityDivider.frame = NSMakeRect(12, sh - 48, in, 1);
    CGFloat uw = 30, ugap = (in - uw * self.utility.count) / MAX(1, (NSInteger)self.utility.count - 1);
    for (NSUInteger i = 0; i < self.utility.count; i++)
        self.utility[i].frame = NSMakeRect(round(12 + i * (uw + ugap)), sh - 39, uw, 28);

    [self refreshUtilityBadges];
    [self layoutOmni];
    CGFloat cx = NSMinX(self.content.frame), cw = NSWidth(self.content.frame);
    self.findBar.hidden = !self.showFind;
    CGFloat fw = MIN(340, cw - 24);
    self.findBar.frame = NSMakeRect(cx + cw - fw - 12, y + 12, fw, 42);
    self.findField.frame = NSMakeRect(14, 12, fw - 190, 18);
    self.findResult.frame = NSMakeRect(fw - 176, 14, 72, 14);
    for (NSUInteger i = 0; i < self.findButtons.count; i++) self.findButtons[i].frame = NSMakeRect(fw - 98 + i * 30, 8, 26, 26);
    [self layoutToast];
    [self layoutTabs];
    [self layoutWeb];
    [self placeLights];
    if (!self.suggest.hidden) [self renderSuggestions];
}

// Omnibar stays 100% contained inside the sidebar when visible (never overflows over the webpage!),
// and opens as a centered Spotlight-style Liquid Glass Command Palette when invoked in compact mode.
- (void)layoutOmni {
    CGFloat W = self.root.bounds.size.width;
    BOOL side = self.showSidebar || self.peek;
    BOOL palette = !side && self.editing;
    self.omni.hidden = !side && !palette;
    CGFloat w = palette ? MIN(560, W - 64) : CK_SIDE_W - 24;
    CGFloat h = palette ? 44 : 36;
    self.omni.frame = side ? NSMakeRect(12, 52, w, h) : NSMakeRect(floor((W - w) / 2), 76, w, h);
    self.omni.focused = self.editing;
    self.omni.floating = palette;
    BOOL hideLock = self.editing && !palette;
    self.lock.hidden = hideLock;
    self.lock.frame = NSMakeRect(10, (h - 15) / 2, 15, 15);
    CGFloat ax = hideLock ? 11 : 29;
    self.address.frame = NSMakeRect(ax, (h - 17) / 2, w - ax - 30, 17);
    self.star.frame = NSMakeRect(w - 28, (h - 24) / 2, 24, 24);
    self.omni.needsDisplay = YES;
}

- (void)layoutToast {
    NSRect c = self.content.frame;
    CGFloat w = MIN(c.size.width - 32, ceil(self.status.intrinsicContentSize.width) + 32);
    self.toast.frame = NSMakeRect(NSMidX(c) - w / 2, NSMaxY(c) - 46, w, 30);
    self.status.frame = NSMakeRect(12, 7, w - 24, 16);
}

- (void)layoutDrawer {
    CGFloat w = CK_DRAWER_W, h = self.drawer.bounds.size.height, y = 12;
    self.drawerTitle.frame = NSMakeRect(14, y + 4, 200, 20);
    self.drawerClose.frame = NSMakeRect(w - 40, y, 28, 28); y += 40;
    self.viewportControl.frame = NSMakeRect(12, y, w - 24, 26); y += 36;
    self.qaRun.frame = NSMakeRect(12, y, w - 24, 30);
    self.qaSpinner.frame = NSMakeRect(w - 38, y + 7, 16, 16); y += 42;
    CKTab *t = self.tab;
    BOOL shots = t.shots.count && [t.qaURL isEqualToString:t.web.URL.absoluteString];
    CGFloat x = 14, sh = 126;
    for (NSUInteger i = 0; i < self.shotButtons.count; i++) {
        CKIconButton *b = (CKIconButton *)self.shotButtons[i];
        NSImage *img = shots ? [[NSImage alloc] initWithContentsOfFile:t.shots[@(b.tag)] ?: @""] : nil;
        CGFloat bw = i == 0 ? 58 : w - 28 - 58 - 12;
        b.hidden = self.shotLabels[i].hidden = !img;
        b.shot = img;
        b.frame = NSMakeRect(x, y, bw, sh);
        self.shotLabels[i].frame = NSMakeRect(x, y + sh + 5, bw, 14);
        x += bw + 12;
        b.needsDisplay = YES;
    }
    if (shots) y += sh + 28;
    self.drawerScroll.frame = NSMakeRect(1, y, w - 2, MAX(0, h - y - 8));
}

- (void)layoutBanner {
    CGFloat w = self.banner.bounds.size.width, h = self.banner.bounds.size.height, x = w - 12;
    for (NSButton *b in self.bannerButtons.reverseObjectEnumerator) {
        if (b.hidden) continue;
        [b sizeToFit];
        x -= b.frame.size.width;
        b.frame = NSMakeRect(x, 10, b.frame.size.width, 28);
        x -= 6;
    }
    self.bannerTitle.frame = NSMakeRect(16, 15, MAX(60, x - 20), 18);
    self.bannerNotes.frame = NSMakeRect(14, 42, w - 28, MAX(0, h - 76));
    self.bannerNotes.hidden = h <= 76;
    self.bannerAuto.frame = NSMakeRect(14, h - 30, w - 28, 20);
}

- (void)layoutTabs {
    CGFloat w = self.tabScroll.contentSize.width, y = 0;
    for (CKTabItem *item in self.tabItems) { item.frame = NSMakeRect(0, y, w, 38); y += 40; item.needsDisplay = YES; }
    self.addRow.frame = NSMakeRect(0, y, w, 36);
    self.tabList.frame = NSMakeRect(0, 0, w, MAX(y + 38, self.tabScroll.contentSize.height));
}

- (void)toggleSidebar:(id)s {
    self.showSidebar = !self.showSidebar;
    self.peek = NO;
    [self layoutAnimated];
}

- (void)windowDidBecomeKey:(NSNotification *)n { [self placeLights]; }
- (void)windowDidResignKey:(NSNotification *)n { [self placeLights]; }
- (void)windowDidEndLiveResize:(NSNotification *)n { [self placeLights]; }
- (void)windowDidExitFullScreen:(NSNotification *)n { [self layout]; }

- (CKTab *)tab { return self.current >= 0 && self.current < (NSInteger)self.tabs.count ? self.tabs[self.current] : nil; }

// Viewport presets use pageZoom so the CSS viewport matches even when the preset exceeds the window.
- (void)layoutWeb {
    CKTab *t = self.tab;
    if (!t) return;
    CGFloat W = self.content.bounds.size.width, H = self.content.bounds.size.height, w = W, z = t.zoom;
    if (self.viewport) {
        w = MIN(W, (CGFloat)self.viewport);
        z = w / self.viewport;
    }
    t.web.frame = NSMakeRect(floor((W - w) / 2), 0, w, H);
    t.web.pageZoom = z;
}

#pragma mark Tabs

- (WKWebViewConfiguration *)newConfiguration {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = self.store;
    cfg.applicationNameForUserAgent = @"Version/18.0 Safari/605.1.15";
    cfg.preferences.elementFullscreenEnabled = YES;
    [cfg.preferences setValue:@YES forKey:@"developerExtrasEnabled"];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:kConsoleJS
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO]];
    [cfg.userContentController addScriptMessageHandler:self name:@"ckConsole"];
    [cfg.userContentController addScriptMessageHandler:self name:@"clackiumShield"];
    [cfg.userContentController addScriptMessageHandler:self name:@"clackiumDarkMode"];
    if (self.shieldEnabled) {
        if (self.shieldRuleList) [cfg.userContentController addContentRuleList:self.shieldRuleList];
        [cfg.userContentController addUserScript:CKShieldUserScript()];
    }
    NSAppearance *app = self.window.effectiveAppearance ?: NSApp.effectiveAppearance;
    BOOL sysDark = CKIsSystemDark(app);
    [cfg.userContentController addUserScript:CKDarkModeUserScript(sysDark, self.darkAutoEnabled)];
    return cfg;
}

- (void)rebuildShieldRules:(void (^)(void))done {
    NSArray<NSString *> *disabled = self.shieldEnabled ? self.shieldDisabledHosts.allObjects : @[];
    __weak CKBrowser *weak = self;
    CKShieldCompileRuleList(disabled, ^(WKContentRuleList *list, NSError *err) {
        if (!weak) return;
        weak.shieldRuleList = list;
        for (CKTab *t in weak.tabs) {
            WKUserContentController *ucc = t.web.configuration.userContentController;
            [ucc removeAllContentRuleLists];
            if (weak.shieldEnabled && list) [ucc addContentRuleList:list];
        }
        if (done) done();
    });
}

- (void)syncDarkModeToAllTabs {
    NSAppearance *app = self.window.effectiveAppearance ?: NSApp.effectiveAppearance;
    BOOL sysDark = CKIsSystemDark(app);
    for (CKTab *t in self.tabs) {
        NSString *host = [self hostKeyForURL:t.web.URL];
        BOOL on = [self darkActiveForHost:host];
        [t.web evaluateJavaScript:CKDarkModeToggleJS(on) completionHandler:nil];
        WKUserContentController *ucc = t.web.configuration.userContentController;
        [ucc removeAllUserScripts];
        [ucc addUserScript:[[WKUserScript alloc] initWithSource:kConsoleJS
            injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO]];
        if (self.shieldEnabled) [ucc addUserScript:CKShieldUserScript()];
        [ucc addUserScript:CKDarkModeUserScript(sysDark, on)];
    }
    [self refreshUtilityBadges];
}

- (void)toggleShieldForSite:(id)sender {
    NSString *host = [self hostKeyForURL:self.tab.web.URL];
    if (!host.length) {
        self.shieldEnabled = !self.shieldEnabled;
        [self savePrefs];
        [self rebuildShieldRules:^{ [self refreshUtilityBadges]; }];
        [self setStatusText:self.shieldEnabled ? @"Ad & Tracker Shield enabled" : @"Ad & Tracker Shield paused"];
        return;
    }
    if ([self.shieldDisabledHosts containsObject:host]) {
        [self.shieldDisabledHosts removeObject:host];
        [self setStatusText:[NSString stringWithFormat:@"Shield enabled for %@", host]];
    } else {
        [self.shieldDisabledHosts addObject:host];
        [self setStatusText:[NSString stringWithFormat:@"Shield paused for %@", host]];
    }
    [self savePrefs];
    [self rebuildShieldRules:^{
        [self refreshUtilityBadges];
        [self reloadPage:nil];
    }];
}

- (void)toggleDarkForSite:(id)sender {
    NSString *host = [self hostKeyForURL:self.tab.web.URL];
    if (!host.length) {
        self.darkAutoEnabled = !self.darkAutoEnabled;
        [self savePrefs];
        [self syncDarkModeToAllTabs];
        [self setStatusText:self.darkAutoEnabled ? @"Automatic Dark Mode enabled" : @"Automatic Dark Mode off"];
        return;
    }
    BOOL wasOn = [self darkActiveForHost:host];
    if (wasOn) {
        [self.darkForcedHosts removeObject:host];
        [self.darkDisabledHosts addObject:host];
        [self setStatusText:[NSString stringWithFormat:@"Dark Mode off for %@", host]];
    } else {
        [self.darkDisabledHosts removeObject:host];
        [self.darkForcedHosts addObject:host];
        [self setStatusText:[NSString stringWithFormat:@"Dark Mode on for %@", host]];
    }
    [self savePrefs];
    [self syncDarkModeToAllTabs];
}

- (CKTab *)addTabWithConfiguration:(WKWebViewConfiguration *)cfg select:(BOOL)select {
    CKTab *t = [CKTab new];
    t.zoom = 1; t.console = [NSMutableArray new];
    t.web = [[WKWebView alloc] initWithFrame:self.content.bounds configuration:cfg];
    t.web.navigationDelegate = self; t.web.UIDelegate = self;
    t.web.allowsBackForwardNavigationGestures = YES;
    t.web.allowsMagnification = YES;
    if (@available(macOS 13.3, *)) t.web.inspectable = YES;
    for (NSString *k in @[@"title", @"URL", @"estimatedProgress", @"loading", @"canGoBack", @"canGoForward"])
        [t.web addObserver:self forKeyPath:k options:0 context:NULL];
    [self.tabs addObject:t];
    CKTabItem *item = [CKTabItem new];
    __weak CKBrowser *weak = self; __weak CKTab *wt = t;
    item.onSelect = ^{ [weak selectTab:[weak.tabs indexOfObject:wt]]; };
    item.onClose = ^{ [weak closeTabAt:[weak.tabs indexOfObject:wt]]; };
    [self.tabItems addObject:item];
    [self.tabList addSubview:item];
    if (select) [self selectTab:self.tabs.count - 1]; else [self layoutTabs];
    [self refreshTab:t];
    return t;
}

- (void)openURL:(NSURL *)url select:(BOOL)select {
    CKTab *t = [self addTabWithConfiguration:[self newConfiguration] select:select];
    if (!url) [self loadHome:t];
    else if (url.isFileURL) [t.web loadFileURL:url allowingReadAccessToURL:url.URLByDeletingLastPathComponent];
    else [t.web loadRequest:[NSURLRequest requestWithURL:url]];
}

- (void)loadHome:(CKTab *)t {
    t.home = YES;
    [t.web loadHTMLString:CKHomePage(self.bookmarks, self.history) baseURL:nil];
}

- (void)selectTab:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)self.tabs.count) return;
    [self.tab.web removeFromSuperview];
    if (self.editing) [self endAddress];
    self.current = i;
    [self.content addSubview:self.tab.web];
    for (NSUInteger k = 0; k < self.tabItems.count; k++) self.tabItems[k].active = (NSInteger)k == i;
    [self hideSuggestions];
    [self.window makeFirstResponder:self.tab.web];
    [self layoutTabs];
    [self layoutWeb];
    [self refreshChrome:YES];
    [self.tabItems[i] scrollRectToVisible:self.tabItems[i].bounds];
    if (self.showDrawer) [self runAudit];
}

- (void)closeTabAt:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)self.tabs.count) return;
    if (self.tabs.count == 1) { [self.window performClose:nil]; return; }
    CKTab *t = self.tabs[i];
    for (NSString *shot in t.shots.allValues) [NSFileManager.defaultManager removeItemAtPath:shot error:nil];
    if (t.web.URL && ![t.web.URL.scheme isEqualToString:@"about"]) [self.closed addObject:t.web.URL];
    [self disposeTab:t];
    [self.tabItems[i] removeFromSuperview];
    [self.tabs removeObjectAtIndex:i];
    [self.tabItems removeObjectAtIndex:i];
    NSInteger next = self.current > i ? self.current - 1 : MIN(self.current, (NSInteger)self.tabs.count - 1);
    self.current = -1;
    [self selectTab:next];
}

- (void)disposeTab:(CKTab *)t {
    for (NSString *k in @[@"title", @"URL", @"estimatedProgress", @"loading", @"canGoBack", @"canGoForward"])
        [t.web removeObserver:self forKeyPath:k];
    [t.web stopLoading];
    t.web.navigationDelegate = nil; t.web.UIDelegate = nil;
    [t.web removeFromSuperview];
}

- (CKTab *)tabForWeb:(WKWebView *)w {
    for (CKTab *t in self.tabs) if (t.web == w) return t;
    return nil;
}

- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)x {
    if (o == NSApp && [k isEqualToString:@"effectiveAppearance"]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self syncDarkModeToAllTabs]; });
        return;
    }
    CKTab *t = [self tabForWeb:o];
    if (!t) return;
    [self refreshTab:t];
    if (t == self.tab) [self refreshChrome:[k isEqualToString:@"URL"]];
}

- (void)refreshTab:(CKTab *)t {
    NSUInteger i = [self.tabs indexOfObject:t];
    if (i == NSNotFound) return;
    CKTabItem *item = self.tabItems[i];
    item.title = t.web.title.length ? t.web.title : (t.web.URL.host ?: @"New Tab");
    item.icon = t.icon; item.loading = t.web.loading;
    [item setNeedsDisplay:YES];
}

- (void)refreshChrome:(BOOL)resetAddress {
    CKTab *t = self.tab;
    if (!t) return;
    NSURL *u = t.web.URL;
    if (resetAddress && !self.editing) self.address.stringValue = [self displayFor:u];
    BOOL https = [u.scheme isEqualToString:@"https"], http = [u.scheme isEqualToString:@"http"];
    NSString *sym = https ? (t.web.hasOnlySecureContent || t.web.loading ? @"lock.fill" : @"exclamationmark.shield")
                          : (http ? @"exclamationmark.triangle" : @"magnifyingglass");
    NSString *desc = https ? @"Secure connection" : (http ? @"Not secure" : @"Search");
    self.lock.image = CKSymbol(sym, 11, nil);
    self.lock.accessibilityLabel = desc;
    self.lock.toolTip = desc;
    self.lock.contentTintColor = http ? NSColor.systemOrangeColor : [NSColor.labelColor colorWithAlphaComponent:0.7];
    self.back.enabled = t.web.canGoBack; self.forward.enabled = t.web.canGoForward;
    self.reload.image = CKSymbol(t.web.loading ? @"xmark" : @"arrow.clockwise", 13, nil);
    self.reload.toolTip = self.reload.accessibilityLabel = t.web.loading ? @"Stop" : @"Reload";
    self.omni.progress = t.web.loading ? t.web.estimatedProgress : 0;
    BOOL marked = u && [self bookmarkIndex:u.absoluteString] != NSNotFound;
    self.star.image = CKSymbol(marked ? @"star.fill" : @"star", 12, nil);
    self.star.contentTintColor = marked ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
    self.star.toolTip = self.star.accessibilityLabel = marked ? @"Remove Bookmark" : @"Bookmark This Page";
    self.star.hidden = t.home;
    self.window.title = t.web.title.length ? t.web.title : @"Clackium";
    [self refreshUtilityBadges];
    [self placeLights];
}

// The sidebar shows the site; the full address appears while editing.
- (NSString *)displayFor:(NSURL *)u {
    if (!u || [u.scheme isEqualToString:@"about"]) return @"";
    if (u.isFileURL) return u.lastPathComponent;
    if (!u.host.length) return u.absoluteString;
    NSString *h = [u.host hasPrefix:@"www."] ? [u.host substringFromIndex:4] : u.host;
    return u.port ? [NSString stringWithFormat:@"%@:%@", h, u.port] : h;
}

- (void)setStatusText:(NSString *)s {
    self.status.stringValue = s ?: @""; self.status.toolTip = s;
    BOOL show = s.length > 0 && !self.mirror;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideToast) object:nil];
    if (!show) { [self hideToast]; return; }
    BOOL wasHidden = self.toast.hidden;
    self.toast.hidden = NO;
    [self layoutToast];
    if (wasHidden && !CKReduceMotion()) {
        NSRect end = self.toast.frame;
        self.toast.frame = NSOffsetRect(end, 0, 10);
        self.toast.alphaValue = 0;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
            c.duration = .26; c.timingFunction = CKSpringCurve();
            self.toast.animator.frame = end;
            self.toast.animator.alphaValue = 1;
        } completionHandler:nil];
    } else {
        self.toast.alphaValue = 1;
    }
    NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: s, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
    [self performSelector:@selector(hideToast) withObject:nil afterDelay:s.length > 40 ? 8 : 4];
}
- (void)hideToast {
    if (self.toast.hidden) return;
    if (self.mirror || CKReduceMotion()) { self.toast.hidden = YES; return; }
    NSRect end = NSOffsetRect(self.toast.frame, 0, 8);
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = .18; c.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        self.toast.animator.alphaValue = 0;
        self.toast.animator.frame = end;
    } completionHandler:^{
        if (self.toast.alphaValue < .05) { self.toast.hidden = YES; self.toast.alphaValue = 1; }
    }];
}

- (void)fetchIcon:(CKTab *)t {
    NSURL *u = t.web.URL;
    if (self.mirror || !([u.scheme isEqualToString:@"https"] || [u.scheme isEqualToString:@"http"])) return;
    NSURLComponents *c = [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:NO];
    c.path = @"/favicon.ico"; c.query = nil; c.fragment = nil; c.user = nil; c.password = nil;
    NSString *host = u.host;
    if ([t.iconHost isEqualToString:host]) return;
    t.iconHost = host; t.icon = self.icons[host];
    if (t.icon) { [self refreshTab:t]; return; }
    [[NSURLSession.sharedSession dataTaskWithURL:c.URL completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSImage *img = d.length && d.length < 512 * 1024 ? [[NSImage alloc] initWithData:d] : nil;
        if (img) dispatch_async(dispatch_get_main_queue(), ^{
            self.icons[host] = img;
            if ([t.iconHost isEqualToString:host]) { t.icon = img; [self refreshTab:t]; }
            [self renderBookmarks];
        });
    }] resume];
}

#pragma mark Navigation

// A page asked to hand a URL to another application: the operator decides. One question at a time.
- (void)confirmExternal:(NSURL *)u from:(WKFrameInfo *)frame {
    static BOOL asking;
    if (asking || !self.window) return;
    asking = YES;
    NSString *host = frame.securityOrigin.host.length ? frame.securityOrigin.host : @"This page";
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"%@ wants to open a \u201C%@:\u201D link", host, u.scheme];
    alert.informativeText = @"It opens in another application.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Open"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        asking = NO;
        if (r == NSAlertSecondButtonReturn) [NSWorkspace.sharedWorkspace openURL:u];
    }];
}

- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))done {
    if (a.shouldPerformDownload) { done(WKNavigationActionPolicyDownload); return; }
    NSURL *u = a.request.URL;
    NSString *s = u.scheme.lowercaseString;
    CKTab *from = [self tabForWeb:w];
    if (from.home && [s isEqualToString:@"clackium"]) { // the start page's search form
        done(WKNavigationActionPolicyCancel);
        NSURL *to = CKSmartURL([u.absoluteString substringFromIndex:9].stringByRemovingPercentEncoding ?: @"");
        if (to) [w loadRequest:[NSURLRequest requestWithURL:to]];
        return;
    }
    if (s && ![@[@"http", @"https", @"file", @"about", @"data", @"blob"] containsObject:s]) {
        done(WKNavigationActionPolicyCancel);
        if (a.sourceFrame.isMainFrame && !self.mirror) [self confirmExternal:u from:a.sourceFrame];
        return;
    }
    // Only a local page may follow a link or form to a local file (the start page lists bookmarks).
    if ([s isEqualToString:@"file"] && !from.home &&
        (a.navigationType == WKNavigationTypeLinkActivated || a.navigationType == WKNavigationTypeFormSubmitted) &&
        !a.sourceFrame.request.URL.isFileURL) {
        done(WKNavigationActionPolicyCancel);
        return;
    }
    if (a.navigationType == WKNavigationTypeLinkActivated && (a.modifierFlags & NSEventModifierFlagCommand)) {
        [self openURL:u select:(a.modifierFlags & NSEventModifierFlagShift) != 0];
        done(WKNavigationActionPolicyCancel);
        return;
    }
    if (a.targetFrame.isMainFrame && ([s isEqualToString:@"http"] || [s isEqualToString:@"https"])) {
        NSString *host = [self hostKeyForURL:u];
        if ([self shieldActiveForHost:host]) {
            NSURL *clean = CKShieldStripURL(u);
            if (clean && ![clean.absoluteString isEqualToString:u.absoluteString]) {
                done(WKNavigationActionPolicyCancel);
                [w loadRequest:[NSURLRequest requestWithURL:clean]];
                return;
            }
        }
        WKUserContentController *ucc = w.configuration.userContentController;
        [ucc removeAllUserScripts];
        [ucc addUserScript:[[WKUserScript alloc] initWithSource:kConsoleJS
            injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO]];
        if (![self shieldActiveForHost:host]) {
            [ucc addUserScript:[[WKUserScript alloc] initWithSource:@"window.__clackiumShieldDisabled = true;"
                injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
        } else {
            [ucc addUserScript:CKShieldUserScript()];
        }
        NSAppearance *app = self.window.effectiveAppearance ?: NSApp.effectiveAppearance;
        [ucc addUserScript:CKDarkModeUserScript(CKIsSystemDark(app), [self darkActiveForHost:host])];
    }
    done(WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)w decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))done {
    BOOL attachment = NO;
    if ([r.response isKindOfClass:NSHTTPURLResponse.class]) {
        NSString *cd = [(NSHTTPURLResponse *)r.response valueForHTTPHeaderField:@"Content-Disposition"];
        attachment = [cd.lowercaseString hasPrefix:@"attachment"];
    }
    done(attachment || !r.canShowMIMEType ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(WKNavigation *)n {
    CKTab *t = [self tabForWeb:w];
    [t.console removeAllObjects];
    t.audit = nil;
    t.blockedCount = 0;
    t.darkState = nil;
    if (w.URL && ![w.URL.scheme isEqualToString:@"about"]) t.home = NO;
    if (t == self.tab) [self refreshUtilityBadges];
}

- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n {
    CKTab *t = [self tabForWeb:w];
    if (!t) return;
    self.loadDone = YES;
    [self fetchIcon:t];
    NSURL *u = w.URL;
    if (!self.mirror && ([u.scheme isEqualToString:@"https"] || [u.scheme isEqualToString:@"http"])) {
        [self.history addObject:@{@"url": u.absoluteString, @"title": w.title ?: @"", @"visited": @((long long)NSDate.date.timeIntervalSince1970)}];
        if (self.history.count > CK_HISTORY_MAX) [self.history removeObjectsInRange:NSMakeRange(0, self.history.count - CK_HISTORY_MAX)];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(saveHistory) object:nil];
        [self performSelector:@selector(saveHistory) withObject:nil afterDelay:2];
        [self scheduleCookieExport];
    }
    if (self.showDrawer && t == self.tab) [self runAudit];
}

- (void)showFailure:(NSError *)e in:(WKWebView *)w {
    self.loadDone = YES;
    // Cancelled navigations and loads handed to the download manager are not failures.
    if (e.code == NSURLErrorCancelled || ([e.domain isEqualToString:@"WebKitErrorDomain"] && e.code == 102)) return;
    NSString *(^esc)(NSString *) = ^(NSString *s) {
        return [[[s ?: @"" stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"]
            stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"] stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    };
    NSURL *bad = e.userInfo[NSURLErrorFailingURLErrorKey] ?: w.URL;
    NSString *html = [NSString stringWithFormat:
        @"<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>Cannot open page</title><style>:root{color-scheme:light dark}"
         "body{font:15px -apple-system;max-width:520px;margin:18vh auto;padding:0 24px}</style><main><h1>Cannot open page</h1><p>%@</p><p>%@</p></main>",
        esc(e.localizedDescription), esc(bad.absoluteString)];
    [w loadSimulatedRequest:[NSURLRequest requestWithURL:bad ?: [NSURL URLWithString:@"about:blank"]] responseHTMLString:html];
    [self setStatusText:e.localizedDescription];
}
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self showFailure:e in:w]; }
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e {
    self.loadDone = YES;
    if (e.code != NSURLErrorCancelled) [self setStatusText:e.localizedDescription];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w { [self setStatusText:@"Page process ended; reloading"]; [w reload]; }

#pragma mark UI delegate

- (WKWebView *)webView:(WKWebView *)w createWebViewWithConfiguration:(WKWebViewConfiguration *)cfg
   forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    return [self addTabWithConfiguration:cfg select:YES].web;
}
- (void)webViewDidClose:(WKWebView *)w {
    CKTab *t = [self tabForWeb:w];
    if (t) [self closeTabAt:[self.tabs indexOfObject:t]];
}
- (NSAlert *)alertFor:(WKFrameInfo *)frame message:(NSString *)m {
    NSAlert *a = [NSAlert new];
    a.messageText = frame.securityOrigin.host.length ? frame.securityOrigin.host : @"Page message";
    a.informativeText = m ?: @"";
    return a;
}
- (void)webView:(WKWebView *)w runJavaScriptAlertPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(void))done {
    if (self.mirror) { done(); return; }
    [[self alertFor:f message:m] beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { done(); }];
}
- (void)webView:(WKWebView *)w runJavaScriptConfirmPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(BOOL))done {
    if (self.mirror) { done(NO); return; }
    NSAlert *a = [self alertFor:f message:m];
    [a addButtonWithTitle:@"OK"]; [a addButtonWithTitle:@"Cancel"];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { done(r == NSAlertFirstButtonReturn); }];
}
- (void)webView:(WKWebView *)w runJavaScriptTextInputPanelWithPrompt:(NSString *)m defaultText:(NSString *)d initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSString *))done {
    if (self.mirror) { done(nil); return; }
    NSAlert *a = [self alertFor:f message:m];
    NSTextField *in = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
    in.stringValue = d ?: @"";
    a.accessoryView = in;
    [a addButtonWithTitle:@"OK"]; [a addButtonWithTitle:@"Cancel"];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { done(r == NSAlertFirstButtonReturn ? in.stringValue : nil); }];
}
- (void)webView:(WKWebView *)w runOpenPanelWithParameters:(WKOpenPanelParameters *)p initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSArray<NSURL *> *))done {
    if (self.mirror) { done(nil); return; }
    NSOpenPanel *o = [NSOpenPanel openPanel];
    o.allowsMultipleSelection = p.allowsMultipleSelection;
    o.canChooseDirectories = p.allowsDirectories;
    [o beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { done(r == NSModalResponseOK ? o.URLs : nil); }];
}

#pragma mark Downloads

- (void)webView:(WKWebView *)w navigationAction:(WKNavigationAction *)a didBecomeDownload:(WKDownload *)d { d.delegate = self; }
- (void)webView:(WKWebView *)w navigationResponse:(WKNavigationResponse *)r didBecomeDownload:(WKDownload *)d { d.delegate = self; }

- (void)download:(WKDownload *)d decideDestinationUsingResponse:(NSURLResponse *)r suggestedFilename:(NSString *)name completionHandler:(void (^)(NSURL *))done {
    if (self.mirror) { done(nil); return; }
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES) firstObject];
    NSString *safe = name.lastPathComponent;
    while ([safe hasPrefix:@"."]) safe = [safe substringFromIndex:1];
    if (!safe.length) safe = @"download";
    NSString *path = [dir stringByAppendingPathComponent:safe];
    for (int i = 2; [NSFileManager.defaultManager fileExistsAtPath:path]; i++) {
        NSString *n = [NSString stringWithFormat:@"%@ %d", safe.stringByDeletingPathExtension, i];
        if (safe.pathExtension.length) n = [n stringByAppendingPathExtension:safe.pathExtension];
        path = [dir stringByAppendingPathComponent:n];
    }
    CKDownload *item = [CKDownload new];
    item.download = d; item.path = path; item.state = @"Downloading";
    [self.downloads insertObject:item atIndex:0];
    if (!self.downloadTimer)
        self.downloadTimer = [NSTimer scheduledTimerWithTimeInterval:.5 target:self selector:@selector(tickDownloads:) userInfo:nil repeats:YES];
    done([NSURL fileURLWithPath:path]);
}

- (void)tickDownloads:(NSTimer *)t {
    BOOL busy = NO;
    for (CKDownload *d in self.downloads) if (d.download) {
        busy = YES;
        d.state = [NSString stringWithFormat:@"%.0f%%", d.download.progress.fractionCompleted * 100];
        [self setStatusText:[NSString stringWithFormat:@"Downloading %@ %@", d.path.lastPathComponent, d.state]];
    }
    if (self.popover.shown) [self.library reload];
    if (!busy) { [t invalidate]; self.downloadTimer = nil; }
}

- (void)finishDownload:(WKDownload *)d state:(NSString *)state {
    for (CKDownload *item in self.downloads) if (item.download == d) {
        item.state = state; item.download = nil;
        [self setStatusText:[NSString stringWithFormat:@"%@: %@", state, item.path.lastPathComponent]];
    }
    if (self.popover.shown) [self.library reload];
}
- (void)downloadDidFinish:(WKDownload *)d { [self finishDownload:d state:@"Done"]; }
- (void)download:(WKDownload *)d didFailWithError:(NSError *)e resumeData:(NSData *)data {
    [self finishDownload:d state:[@"Failed: " stringByAppendingString:e.localizedDescription]];
}

#pragma mark Omnibar

- (void)go:(NSURL *)u {
    [self hideSuggestions];
    if (!u) return;
    [self.window makeFirstResponder:self.tab.web];
    if (self.editing) [self endAddress];
    self.address.stringValue = [self displayFor:u];
    if (u.isFileURL) [self.tab.web loadFileURL:u allowingReadAccessToURL:u.URLByDeletingLastPathComponent];
    else [self.tab.web loadRequest:[NSURLRequest requestWithURL:u]];
}

- (void)beginAddress {
    if (self.editing) return;
    self.editing = YES; self.typed = NO;
    [self.tab.web evaluateJavaScript:@"if(document.activeElement&&document.activeElement.blur)document.activeElement.blur();" completionHandler:nil];
    NSURL *u = self.tab.web.URL;
    self.address.stringValue = !u || [u.scheme isEqualToString:@"about"] ? @"" : u.absoluteString;
    [self layoutOmni];
}
- (void)endAddress {
    self.editing = self.typed = NO;
    self.address.stringValue = [self displayFor:self.tab.web.URL];
    [self layoutOmni];
}

- (void)hideSuggestions { self.suggest.hidden = YES; self.suggestions = @[]; self.suggestIndex = -1; }

- (void)updateSuggestions {
    NSString *q = self.address.stringValue;
    NSMutableArray *out = [NSMutableArray new];
    NSMutableSet *seen = [NSMutableSet new];
    if (q.length) {
        NSArray *sources = @[self.bookmarks, self.history.reverseObjectEnumerator.allObjects];
        for (NSArray *src in sources) for (NSDictionary *d in src) {
            if (out.count >= 8) break;
            NSString *u = d[@"url"], *title = [d[@"title"] isKindOfClass:NSString.class] ? d[@"title"] : @"";
            if ([seen containsObject:u]) continue;
            if ([u localizedCaseInsensitiveContainsString:q] || [title localizedCaseInsensitiveContainsString:q]) {
                [out addObject:d]; [seen addObject:u];
            }
        }
    }
    self.suggestions = out; self.suggestIndex = -1;
    self.suggest.hidden = !out.count;
    [self renderSuggestions];
}

- (void)renderSuggestions {
    self.suggest.subviews = @[];
    NSRect o = self.omni.frame;
    self.suggest.frame = NSMakeRect(o.origin.x, NSMaxY(o) + 6, o.size.width, self.suggestions.count * 34 + 10);
    __weak CKBrowser *weak = self;
    for (NSUInteger i = 0; i < self.suggestions.count; i++) {
        NSDictionary *d = self.suggestions[i];
        NSString *title = CKStr(d, @"title"), *url = d[@"url"];
        CKRow *r = [[CKRow alloc] initWithFrame:NSMakeRect(5, 5 + i * 34, o.size.width - 10, 34)];
        r.title = title.length ? title : url; r.detail = url;
        r.symbol = [self bookmarkIndex:url] != NSNotFound ? @"star" : @"clock";
        r.selected = (NSInteger)i == self.suggestIndex;
        r.onClick = ^{ [weak go:[NSURL URLWithString:url]]; };
        [self.suggest addSubview:r];
    }
}

- (void)controlTextDidChange:(NSNotification *)n {
    if (n.object == self.address) { self.typed = YES; [self layoutOmni]; [self updateSuggestions]; }
    else if (n.object == self.findField) [self find:NO];
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    if (n.object != self.address || !self.editing) return;
    [self endAddress];
    // Delayed so a click on a suggestion row lands first.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{ if (!self.editing) [self hideSuggestions]; });
}
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)sel {
    if (c == self.findField) {
        if (sel == @selector(insertNewline:)) { [self find:(NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) != 0]; return YES; }
        if (sel == @selector(cancelOperation:)) { [self closeFind:nil]; return YES; }
        return NO;
    }
    NSInteger n = self.suggestions.count;
    if ((sel == @selector(moveDown:) || sel == @selector(moveUp:)) && n) {
        self.suggestIndex = sel == @selector(moveDown:) ? (self.suggestIndex + 1) % n : (self.suggestIndex <= 0 ? n - 1 : self.suggestIndex - 1);
        self.address.stringValue = self.suggestions[self.suggestIndex][@"url"];
        [self renderSuggestions];
        return YES;
    }
    if (sel == @selector(insertNewline:)) { [self go:CKSmartURL(self.address.stringValue)]; return YES; }
    if (sel == @selector(cancelOperation:)) {
        [self hideSuggestions];
        [self.window makeFirstResponder:self.tab.web];
        [self refreshChrome:YES];
        return YES;
    }
    return NO;
}

#pragma mark Bookmarks

- (NSUInteger)bookmarkIndex:(NSString *)url {
    return [self.bookmarks indexOfObjectPassingTest:^BOOL(NSDictionary *d, NSUInteger i, BOOL *stop) { return [d[@"url"] isEqual:url]; }];
}
- (void)saveBookmarks {
    if (!self.mirror) CKWriteJSON(self.bookmarks, [self file:@"bookmarks.json"]);
    [self renderBookmarks];
    [self refreshChrome:NO];
}
- (void)toggleBookmark:(id)s {
    NSURL *u = self.tab.web.URL;
    if (!u || [u.scheme isEqualToString:@"about"]) return;
    NSUInteger i = [self bookmarkIndex:u.absoluteString];
    if (i != NSNotFound) [self.bookmarks removeObjectAtIndex:i];
    else [self.bookmarks addObject:@{@"url": u.absoluteString, @"title": self.tab.web.title ?: u.host ?: u.absoluteString}];
    [self saveBookmarks];
}
// The first eight bookmarks sit above the tabs.
- (void)renderBookmarks {
    self.pins.subviews = @[];
    for (NSUInteger i = 0; i < MIN(self.bookmarks.count, 8); i++) {
        NSDictionary *d = self.bookmarks[i];
        NSString *title = CKStr(d, @"title"), *host = [NSURL URLWithString:d[@"url"]].host ?: @"";
        CKIconButton *b = (CKIconButton *)[self button:@"globe" label:title.length ? title : d[@"url"] action:@selector(openBookmark:) in:self.pins];
        b.image = self.icons[host]; b.tag = i;
        b.letter = CKInitial(title.length ? title : host);
        NSMenu *m = [NSMenu new];
        NSMenuItem *rm = [m addItemWithTitle:@"Remove Bookmark" action:@selector(removeBookmark:) keyEquivalent:@""];
        rm.target = self; rm.tag = i;
        b.menu = m;
    }
    [self layout];
}
- (void)openBookmark:(NSButton *)b { if (b.tag < (NSInteger)self.bookmarks.count) [self go:[NSURL URLWithString:self.bookmarks[b.tag][@"url"]]]; }
- (void)removeBookmark:(NSMenuItem *)m {
    if (m.tag < (NSInteger)self.bookmarks.count) { [self.bookmarks removeObjectAtIndex:m.tag]; [self saveBookmarks]; }
}

#pragma mark Library

- (NSArray<NSDictionary *> *)libraryItems:(CKListKind)kind {
    NSMutableArray *out = [NSMutableArray new];
    if (kind == CKListDownloads) {
        for (CKDownload *d in self.downloads)
            [out addObject:@{@"title": d.path.lastPathComponent, @"detail": d.state, @"symbol": @"arrow.down.circle", @"source": d}];
        return out;
    }
    NSArray *src = kind == CKListBookmarks ? self.bookmarks : self.history.reverseObjectEnumerator.allObjects;
    for (NSDictionary *d in src) {
        NSString *title = CKStr(d, @"title");
        [out addObject:@{@"title": title.length ? title : d[@"url"], @"detail": d[@"url"], @"symbol": kind == CKListBookmarks ? @"star" : @"clock", @"source": d}];
    }
    return out;
}

- (CKLibrary *)makeLibrary {
    CKLibrary *l = [CKLibrary new];
    __weak CKBrowser *weak = self;
    l.load = ^(CKListKind k) { return [weak libraryItems:k]; };
    l.open = ^(CKListKind k, id src, BOOL newTab) {
        if (k == CKListDownloads) {
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:((CKDownload *)src).path]]];
            return;
        }
        [weak.popover performClose:nil];
        NSURL *u = [NSURL URLWithString:src[@"url"]];
        if (newTab && u) [weak openURL:u select:YES]; else [weak go:u];
    };
    l.remove = ^(CKListKind k, id src) {
        if (k == CKListBookmarks) { [weak.bookmarks removeObjectIdenticalTo:src]; [weak saveBookmarks]; }
        else if (k == CKListHistory) { [weak.history removeObjectIdenticalTo:src]; [weak saveHistory]; }
        else if (!((CKDownload *)src).download) [weak.downloads removeObject:src];
    };
    return l;
}

- (void)openLibrary:(CKListKind)kind {
    if (self.window.attachedSheet) return;
    if (!self.library) self.library = [self makeLibrary];
    self.library.search.stringValue = @"";
    self.library.tabs.selectedSegment = kind;
    [self.library reload];
    if (self.popover.shown) return;
    if (!self.popover) {
        self.popover = [NSPopover new];
        self.popover.behavior = NSPopoverBehaviorTransient;
        self.popover.contentViewController = [NSViewController new];
        self.popover.contentViewController.view = self.library.view;
        self.popover.contentSize = self.library.view.frame.size;
    }
    NSButton *anchor = self.utility[4];
    BOOL side = self.showSidebar || self.peek;
    NSRect r = side ? [anchor convertRect:anchor.bounds toView:self.root] : NSMakeRect(12, self.root.bounds.size.height - 40, 1, 1);
    [self.popover showRelativeToRect:r ofView:self.root preferredEdge:side ? NSRectEdgeMinY : NSRectEdgeMaxX];
}
- (void)showLibrary:(id)s { if (self.popover.shown) [self.popover performClose:nil]; else [self openLibrary:CKListBookmarks]; }
- (void)showHistory:(id)s { [self openLibrary:CKListHistory]; }
- (void)showDownloads:(id)s { [self openLibrary:CKListDownloads]; }

#pragma mark Command-line engine

// Runs this same binary as the headless engine. The callback arrives on the main thread.
- (void)runCLI:(NSArray<NSString *> *)args timeout:(int)seconds done:(void (^)(int rc, NSData *out, NSString *err))done {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:self.cliPath];
    task.arguments = args;
    NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
    task.standardOutput = out; task.standardError = err; task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    NSError *launch = nil;
    if (![task launchAndReturnError:&launch]) { done(-1, nil, launch.localizedDescription); return; }
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), q, ^{ if (task.running) [task terminate]; });
    dispatch_group_t g = dispatch_group_create();
    __block NSData *o = nil, *e = nil;
    dispatch_group_async(g, q, ^{ o = [out.fileHandleForReading readDataToEndOfFile]; });
    dispatch_group_async(g, q, ^{ e = [err.fileHandleForReading readDataToEndOfFile]; });
    dispatch_group_async(g, q, ^{ [task waitUntilExit]; });
    dispatch_group_notify(g, dispatch_get_main_queue(), ^{
        NSString *text = [[[NSString alloc] initWithData:e encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (task.terminationReason == NSTaskTerminationReasonUncaughtSignal) text = [NSString stringWithFormat:@"stopped after %d s", seconds];
        done(task.terminationReason == NSTaskTerminationReasonExit ? task.terminationStatus : -1, o, text ?: @"");
    });
}

#pragma mark Settings and updates

- (NSString *)currentVersion {
    if (self.version) return self.version;
    NSBundle *b = NSBundle.mainBundle;
    NSString *v = [b.bundlePath hasSuffix:@".app"] ? b.infoDictionary[@"CFBundleShortVersionString"] : nil;
    if (!v) {
        NSTask *t = [NSTask new];
        NSPipe *p = [NSPipe pipe];
        t.executableURL = [NSURL fileURLWithPath:self.cliPath]; t.arguments = @[@"--version"]; t.standardOutput = p;
        if ([t launchAndReturnError:nil]) {
            NSString *s = [[NSString alloc] initWithData:[p.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
            v = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            v = [v componentsSeparatedByString:@" "].lastObject;
        }
    }
    return self.version = v ?: @"";
}

- (void)setConfig:(NSDictionary *)values {
    NSMutableDictionary *c = CKLoadDict(CKUpdateConfigPath());
    [c addEntriesFromDictionary:values];
    if (!CKWriteJSON(c, CKUpdateConfigPath())) [self setStatusText:@"Could not save update settings"];
}
- (void)setState:(NSDictionary *)values {
    NSMutableDictionary *c = CKLoadDict(CKUpdateStatePath());
    [c addEntriesFromDictionary:values];
    CKWriteJSON(c, CKUpdateStatePath());
}

- (NSView *)settingsView {
    CKFlipped *v = [[CKFlipped alloc] initWithFrame:NSMakeRect(0, 0, 464, 412)];
    NSDictionary *config = CKLoadDict(CKUpdateConfigPath());
    NSSwitch *(^row)(NSString *, CGFloat, BOOL, SEL) = ^(NSString *title, CGFloat y, BOOL on, SEL action) {
        [self label:title size:13 weight:NSFontWeightRegular in:v].frame = NSMakeRect(24, y, 320, 18);
        NSSwitch *s = [NSSwitch new];
        s.state = on ? NSControlStateValueOn : NSControlStateValueOff;
        s.target = self; s.action = action; s.accessibilityLabel = title;
        [s sizeToFit];
        s.frame = NSMakeRect(440 - s.frame.size.width, y + 9 - s.frame.size.height / 2, s.frame.size.width, s.frame.size.height);
        [v addSubview:s];
        return s;
    };
    void (^sep)(CGFloat) = ^(CGFloat y) {
        NSBox *b = [[NSBox alloc] initWithFrame:NSMakeRect(24, y, 416, 1)];
        b.boxType = NSBoxCustom; b.borderWidth = 0; b.fillColor = CKHairline();
        [v addSubview:b];
    };

    [self label:@"Privacy & Appearance" size:15 weight:NSFontWeightSemibold in:v].frame = NSMakeRect(24, 20, 320, 20);
    self.shieldSwitch = row(@"Ad & Tracker Shield (native WebKit blocker)", 54, self.shieldEnabled, @selector(shieldGlobalToggled:));
    self.darkAutoSwitch = row(@"Automatic Smart Dark Mode in Dark appearance", 88, self.darkAutoEnabled, @selector(darkGlobalToggled:));
    sep(122);

    [self label:@"Chrome Login & Cookie Bridge" size:15 weight:NSFontWeightSemibold in:v].frame = NSMakeRect(24, 136, 320, 20);
    NSString *btext = self.bridgeConnected ? @"Connected to Chrome"
        : self.bridgeHostInstalled ? @"Bridge host installed — load extension in chrome://extensions"
        : @"Not configured";
    self.bridgeStatusLabel = [self label:btext size:12 weight:NSFontWeightRegular in:v];
    self.bridgeStatusLabel.textColor = self.bridgeConnected ? [NSColor colorWithSRGBRed:.22 green:.80 blue:.46 alpha:1] : NSColor.secondaryLabelColor;
    self.bridgeStatusLabel.frame = NSMakeRect(24, 162, 416, 16);
    NSButton *bInstall = [NSButton buttonWithTitle:@"Install Host" target:self action:@selector(installBridgeHost:)];
    NSButton *bReveal = [NSButton buttonWithTitle:@"Reveal Extension" target:self action:@selector(revealBridgeExtension:)];
    NSButton *bSync = [NSButton buttonWithTitle:@"Sync Now" target:self action:@selector(syncChrome:)];
    CGFloat bx = 24;
    for (NSButton *b in @[bInstall, bReveal, bSync]) {
        [b sizeToFit];
        b.frame = NSMakeRect(bx, 188, b.frame.size.width + 6, 28);
        [v addSubview:b];
        bx += b.frame.size.width + 8;
    }
    sep(232);

    [self label:@"Updates" size:15 weight:NSFontWeightSemibold in:v].frame = NSMakeRect(24, 246, 300, 20);
    self.checkSwitch = row(@"Check for updates automatically", 280, !CKNum(config, @"check_disabled"), @selector(checkToggled:));
    self.autoSwitch = row(@"Install updates automatically", 314, CKNum(config, @"auto") != 0, @selector(autoToggled:));
    self.versionLabel = [self label:[@"Clackium " stringByAppendingString:self.currentVersion] size:13 weight:NSFontWeightRegular in:v];
    self.versionLabel.textColor = NSColor.secondaryLabelColor;
    self.versionLabel.frame = NSMakeRect(24, 352, 280, 18);
    self.checkButton = [NSButton buttonWithTitle:@"Check Now" target:self action:@selector(checkNow:)];
    [self.checkButton sizeToFit];
    CGFloat bw = self.checkButton.frame.size.width;
    self.checkButton.frame = NSMakeRect(440 - bw, 347, bw, 28);
    [v addSubview:self.checkButton];
    NSButton *done = [CKPrimaryButton buttonWithTitle:@"Done" target:self action:@selector(closeSettings:)];
    done.keyEquivalent = @"\r";
    done.frame = NSMakeRect(348, 376, 92, 28);
    [v addSubview:done];
    [self checkBridgeStatus];
    return v;
}

- (void)shieldGlobalToggled:(NSSwitch *)s {
    self.shieldEnabled = s.state == NSControlStateValueOn;
    [self savePrefs];
    [self rebuildShieldRules:^{ [self refreshUtilityBadges]; }];
}
- (void)darkGlobalToggled:(NSSwitch *)s {
    self.darkAutoEnabled = s.state == NSControlStateValueOn;
    [self savePrefs];
    [self syncDarkModeToAllTabs];
}
- (NSString *)bridgeTokenPath {
    NSString *bdir = [NSProcessInfo.processInfo.environment objectForKey:@"CLACKIUM_BRIDGE_DIR"];
    if (!bdir.length) bdir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/clackium/bridge"];
    return [bdir stringByAppendingPathComponent:@"token"];
}
- (void)recordJarStamp {
    if (!self.jarPath.length) return;
    struct stat st;
    if (stat(self.jarPath.fileSystemRepresentation, &st) == 0) {
        self.lastJarMtime = st.st_mtimespec.tv_sec;
        self.lastJarMtimeNsec = st.st_mtimespec.tv_nsec;
        self.lastJarSize = st.st_size;
    }
}
- (BOOL)jarChangedOnDisk {
    if (!self.jarPath.length) return NO;
    struct stat st;
    if (stat(self.jarPath.fileSystemRepresentation, &st) != 0) return NO;
    return st.st_mtimespec.tv_sec != self.lastJarMtime ||
           st.st_mtimespec.tv_nsec != self.lastJarMtimeNsec ||
           st.st_size != self.lastJarSize;
}
- (void)updateBridgeLabels {
    NSString *btext = self.bridgeConnected ? @"Connected to Chrome — live cookie & login sync active"
        : self.bridgeHostInstalled ? @"Native host ready — load chrome-bridge in Chrome (chrome://extensions)"
        : @"Not configured — click Install Host";
    NSColor *bcol = self.bridgeConnected ? [NSColor colorWithSRGBRed:.22 green:.80 blue:.46 alpha:1] : NSColor.secondaryLabelColor;
    if (self.bridgeStatusLabel) {
        self.bridgeStatusLabel.stringValue = btext;
        self.bridgeStatusLabel.textColor = bcol;
    }
    if (self.bridgeSheetStatus) {
        self.bridgeSheetStatus.stringValue = btext;
        self.bridgeSheetStatus.textColor = bcol;
    }
}
- (void)installBridgeHost:(id)sender {
    [self runCLI:@[@"bridge", @"install-host", @"--browser", @"all"] timeout:15 done:^(int rc, NSData *out, NSString *err) {
        if (rc == 0) {
            self.bridgeHostInstalled = YES;
            [self updateBridgeLabels];
            [self setStatusText:@"Chrome Bridge host installed — load chrome-bridge in chrome://extensions"];
            [self checkBridgeStatus];
        } else {
            [self setStatusText:[@"Bridge host install failed: " stringByAppendingString:err.length ? err : @"error"]];
        }
    }];
}
- (void)copyChromeExtensionsURL:(id)sender {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:@"chrome://extensions" forType:NSPasteboardTypeString];
    [self setStatusText:@"Copied chrome://extensions — paste into Chrome address bar"];
}
- (void)revealBridgeExtension:(id)sender {
    NSString *bundled = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"chrome-bridge"];
    if ([NSFileManager.defaultManager fileExistsAtPath:bundled]) {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:bundled]]];
        return;
    }
    [self runCLI:@[@"bridge", @"extension-path"] timeout:10 done:^(int rc, NSData *out, NSString *err) {
        NSString *p = [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (rc == 0 && p.length && [NSFileManager.defaultManager fileExistsAtPath:p]) {
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:p]]];
        } else {
            [self setStatusText:@"chrome-bridge folder not found"];
        }
    }];
}
- (void)closeBridgeSetup:(id)sender {
    [self.bridgeSheetTimer invalidate];
    self.bridgeSheetTimer = nil;
    if (self.bridgeSheet) {
        [self.window endSheet:self.bridgeSheet];
        self.bridgeSheet = nil;
        self.bridgeSheetStatus = nil;
    }
}
- (void)showBridgeSetup:(id)sender {
    if (self.window.attachedSheet) return;
    CKFlipped *v = [[CKFlipped alloc] initWithFrame:NSMakeRect(0, 0, 480, 290)];
    [self label:@"Connect Chrome Login & Cookie Bridge" size:16 weight:NSFontWeightSemibold in:v].frame = NSMakeRect(24, 22, 432, 22);
    self.bridgeSheetStatus = [self label:@"" size:12 weight:NSFontWeightMedium in:v];
    self.bridgeSheetStatus.frame = NSMakeRect(24, 50, 432, 18);
    [self updateBridgeLabels];

    NSString *steps = @"1. Native host is installed automatically for Chrome.\n"
                      @"2. Open chrome://extensions in Google Chrome and enable Developer mode.\n"
                      @"3. Click \"Load unpacked\" and select the revealed chrome-bridge folder.\n\n"
                      @"Clackium detects the extension automatically and syncs your logins live.";
    NSTextField *body = [self label:steps size:13 weight:NSFontWeightRegular in:v];
    body.textColor = NSColor.secondaryLabelColor;
    body.maximumNumberOfLines = 6;
    body.lineBreakMode = NSLineBreakByWordWrapping;
    body.frame = NSMakeRect(24, 80, 432, 108);

    NSButton *bCopy = [NSButton buttonWithTitle:@"Copy chrome://extensions" target:self action:@selector(copyChromeExtensionsURL:)];
    NSButton *bReveal = [CKPrimaryButton buttonWithTitle:@"Reveal chrome-bridge Folder" target:self action:@selector(revealBridgeExtension:)];
    [bCopy sizeToFit]; [bReveal sizeToFit];
    bReveal.frame = NSMakeRect(24, 200, bReveal.frame.size.width + 10, 28);
    bCopy.frame = NSMakeRect(NSMaxX(bReveal.frame) + 10, 200, bCopy.frame.size.width + 10, 28);
    [v addSubview:bReveal];
    [v addSubview:bCopy];

    NSButton *bDone = [NSButton buttonWithTitle:@"Close" target:self action:@selector(closeBridgeSetup:)];
    bDone.keyEquivalent = @"\x1b";
    bDone.frame = NSMakeRect(376, 244, 80, 28);
    [v addSubview:bDone];

    self.bridgeSheet = [[NSPanel alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
    self.bridgeSheet.title = @"Chrome Bridge";
    self.bridgeSheet.contentView = v;
    if (!self.bridgeHostInstalled) [self installBridgeHost:nil];
    [self checkBridgeStatus];
    __weak CKBrowser *weak = self;
    self.bridgeSheetTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *tm) {
        [weak checkBridgeStatus];
    }];
    [self.window beginSheet:self.bridgeSheet completionHandler:nil];
}
- (void)checkBridgeStatus {
    if (self.mirror) return;
    [self runCLI:@[@"bridge", @"status"] timeout:10 done:^(int rc, NSData *out, NSString *err) {
        if (rc != 0 || !out.length) return;
        id o = [NSJSONSerialization JSONObjectWithData:out options:0 error:nil];
        if (![o isKindOfClass:NSDictionary.class]) return;
        BOOL wasConnected = self.bridgeConnected;
        self.bridgeConnected = [o[@"extension_connected"] boolValue];
        self.bridgeHostInstalled = [o[@"host_installed"] boolValue];
        [self refreshUtilityBadges];
        [self updateBridgeLabels];
        if (self.bridgeConnected && (!wasConnected || !self.bridgeDidInitialSync)) {
            self.bridgeDidInitialSync = YES;
            if (self.bridgeSheet) [self closeBridgeSetup:nil];
            if (!self.syncing) [self syncChrome:nil];
        }
    }];
}

- (void)showSettings:(id)s {
    if (self.window.attachedSheet) return;
    NSView *v = [self settingsView];
    self.settings = [[NSPanel alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
    self.settings.title = @"Settings";
    self.settings.contentView = v;
    [self.window beginSheet:self.settings completionHandler:^(NSModalResponse r) { self.settings = nil; }];
}
- (void)closeSettings:(id)s { if (self.settings) [self.window endSheet:self.settings]; }

- (void)checkToggled:(NSSwitch *)s { [self setConfig:@{@"check_disabled": s.state == NSControlStateValueOn ? @NO : @YES}]; }
- (void)autoToggled:(NSButton *)s { // also sent by the settings switch
    BOOL on = [s state] == NSControlStateValueOn;
    [self setConfig:@{@"auto": on ? @YES : @NO, @"asked_auto": @YES}];
    self.autoSwitch.state = self.bannerAuto.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    // Turning it off leaves no state behind, except a version the person chose to skip.
    if (!on && !self.showBanner && !CKStr(CKLoadDict(CKUpdateStatePath()), @"skipped").length)
        [NSFileManager.defaultManager removeItemAtPath:CKUpdateStatePath() error:nil];
}

- (void)checkNow:(id)s {
    if (self.checking) return;
    self.versionLabel.stringValue = @"Checking…";
    [self checkForUpdate:^(NSString *problem) {
        NSString *latest = CKStr(CKLoadDict(CKUpdateStatePath()), @"latest");
        BOOL newer = !problem && CKIsNewer(latest, self.currentVersion);
        NSString *text = problem ? [@"Check failed: " stringByAppendingString:problem]
            : newer ? [NSString stringWithFormat:@"Clackium %@ is available", latest] : [NSString stringWithFormat:@"Clackium %@ is up to date", self.currentVersion];
        self.versionLabel.stringValue = text; self.versionLabel.toolTip = text;
        if (newer) { [self closeSettings:nil]; [self presentBanner]; }
        else if (!self.settings) [self setStatusText:text];
    }];
}

// One anonymous request, made and recorded by the shared command-line updater.
- (void)checkForUpdate:(void (^)(NSString *problem))done {
    if (self.checking) return;
    self.checking = YES; self.checkButton.enabled = NO;
    [self runCLI:@[@"update", @"--check"] timeout:30 done:^(int rc, NSData *out, NSString *err) {
        self.checking = NO; self.checkButton.enabled = YES;
        NSString *cause = CKStr(CKLoadDict(CKUpdateStatePath()), @"error");
        done(rc == 0 || rc == 10 ? nil : cause.length ? cause : err.length ? err : @"unknown error");
    }];
}

- (void)updateTick:(NSTimer *)timer {
    NSDictionary *config = CKLoadDict(CKUpdateConfigPath());
    if (self.mirror || self.installing || self.installedVersion || !CKChecksAllowed(config, NSProcessInfo.processInfo.environment)) return;
    void (^act)(void) = ^{
        NSDictionary *state = CKLoadDict(CKUpdateStatePath());
        NSString *latest = CKStr(state, @"latest");
        BOOL wanted = CKIsNewer(latest, self.currentVersion) && ![CKStr(state, @"skipped") isEqualToString:latest];
        if (wanted && CKNum(config, @"auto") && !CKStr(state, @"error").length && self.bundlePath) { [self installVersion:latest]; return; }
        if (!self.showBanner && CKShouldPrompt(state, self.currentVersion, (long long)NSDate.date.timeIntervalSince1970)) [self presentBanner];
    };
    long long now = (long long)NSDate.date.timeIntervalSince1970;
    if (now < CKNum(CKLoadDict(CKUpdateStatePath()), @"checked_at") + kDay) act();
    else [self checkForUpdate:^(NSString *problem) { if (!problem) act(); }];
}

// The rollback copy stays until this version has run cleanly once, or a week after its install.
- (void)startUpdates {
    NSString *app = self.bundlePath, *work = [self updateWorkDir];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm removeItemAtPath:work error:nil];
        if (app) [fm removeItemAtPath:[app stringByAppendingString:@".new"] error:nil];
        NSDictionary *state = CKLoadDict(CKUpdateStatePath());
        long long installed = (long long)CKNum(state, @"installed_at");
        if (app && ([CKStr(state, @"healthy_version") isEqualToString:self.currentVersion] ||
                    (installed > 0 && (long long)NSDate.date.timeIntervalSince1970 - installed > 7 * 86400)))
            [fm removeItemAtPath:[app stringByAppendingString:@".previous"] error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateTick:nil];
            // Still running after a minute counts as a clean launch.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (!self.mirror && self.currentVersion.length) [self setState:@{@"healthy_version": self.currentVersion}];
            });
            [NSTimer scheduledTimerWithTimeInterval:3600 target:self selector:@selector(updateTick:) userInfo:nil repeats:YES];
        });
    });
}

- (NSString *)bundlePath { NSString *p = NSBundle.mainBundle.bundlePath; return [p hasSuffix:@".app"] ? p : nil; }
- (NSString *)updateWorkDir { return [CKUpdateStatePath().stringByDeletingLastPathComponent stringByAppendingPathComponent:@"app-update"]; }

- (void)presentBanner {
    NSDictionary *state = CKLoadDict(CKUpdateStatePath());
    NSString *latest = CKStr(state, @"latest");
    if (self.installedVersion) {
        self.bannerTitle.stringValue = [NSString stringWithFormat:@"Clackium %@ is installed. Relaunch to use it.", self.installedVersion];
    } else {
        self.bannerTitle.stringValue = [NSString stringWithFormat:@"Clackium %@ is available — you have %@.", latest, self.currentVersion];
        [self setState:@{@"noticed_at": @((long long)NSDate.date.timeIntervalSince1970), @"noticed_version": latest}];
    }
    NSMutableArray *lines = [NSMutableArray new];
    for (NSString *raw in self.installedVersion ? @[] : [CKStr(state, @"notes") componentsSeparatedByString:@"\n"]) {
        NSString *l = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        while ([l hasPrefix:@"#"]) l = [l substringFromIndex:1];
        if ([l hasPrefix:@"- "] || [l hasPrefix:@"* "]) l = [@"•" stringByAppendingString:[l substringFromIndex:1]];
        l = [l stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (l.length) [lines addObject:l];
    }
    NSString *notes = [lines componentsJoinedByString:@"\n"];
    NSAttributedStringMarkdownParsingOptions *o = [NSAttributedStringMarkdownParsingOptions new];
    o.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
    NSAttributedString *text = notes.length ? [[NSAttributedString alloc] initWithMarkdownString:notes options:o baseURL:nil error:nil] : nil;
    NSMutableAttributedString *body = [[NSMutableAttributedString alloc] initWithString:text.string ?: notes];
    [body addAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:12], NSForegroundColorAttributeName: NSColor.secondaryLabelColor} range:NSMakeRange(0, body.length)];
    [((NSTextView *)self.bannerNotes.documentView).textStorage setAttributedString:body];
    self.bannerAuto.state = CKNum(CKLoadDict(CKUpdateConfigPath()), @"auto") ? NSControlStateValueOn : NSControlStateValueOff;
    self.bannerButtons[0].hidden = self.installedVersion != nil;
    self.bannerButtons[2].title = self.installedVersion ? @"Relaunch" : @"Install Update";
    for (NSButton *b in self.bannerButtons) b.enabled = YES;
    self.showBanner = YES;
    [self layoutAnimated];
}
- (void)hideBanner { self.showBanner = NO; [self layoutAnimated]; }
- (void)laterUpdate:(id)s { [self hideBanner]; }
- (void)skipUpdate:(id)s { [self setState:@{@"skipped": CKStr(CKLoadDict(CKUpdateStatePath()), @"latest")}]; [self hideBanner]; }

- (void)installUpdate:(id)s {
    if (self.installedVersion) { [self relaunch]; return; }
    if (!self.bundlePath) { [self setStatusText:@"This copy was started from the command line; update it with: clackium update"]; return; }
    [self installVersion:CKStr(CKLoadDict(CKUpdateStatePath()), @"latest")];
}

- (void)installVersion:(NSString *)version {
    NSString *repo = NSBundle.mainBundle.infoDictionary[@"CKRepository"], *app = self.bundlePath, *work = [self updateWorkDir];
    if (self.installing) return;
    if (![repo hasPrefix:@"https://"]) { [self setStatusText:@"Update failed: this build has no release repository"]; return; }
    self.installing = YES;
    BOOL prompted = self.showBanner;
    for (NSButton *b in self.bannerButtons) b.enabled = NO;
    if (prompted) self.bannerTitle.stringValue = [NSString stringWithFormat:@"Installing Clackium %@…", version];
    NSString *base = [NSString stringWithFormat:@"%@/releases/download/v%@", repo, version];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *problem = CKInstallApp(app, base, version, work);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.installing = NO;
            if (problem) {
                [self setState:@{@"error": problem}];
                [self presentBanner];
                [self setStatusText:[@"Update failed: " stringByAppendingString:problem]];
                return;
            }
            self.installedVersion = version;
            [self setState:@{@"installed_at": @((long long)NSDate.date.timeIntervalSince1970)}];
            if (prompted) [self presentBanner];
            else [self setStatusText:[NSString stringWithFormat:@"Clackium %@ is installed and starts at the next launch", version]];
        });
    });
}

- (BOOL)downloading { for (CKDownload *d in self.downloads) if (d.download) return YES; return NO; }

// Tabs reopen after the relaunch; active downloads are never cut off.
- (void)relaunch {
    if (self.downloading) { [self setStatusText:@"Relaunch is available when downloads finish"]; return; }
    NSMutableArray *open = [NSMutableArray new];
    for (CKTab *t in self.tabs) if (!t.home && [t.web.URL.scheme hasPrefix:@"http"]) [open addObject:t.web.URL.absoluteString];
    CKWriteJSON(open, [self file:@"relaunch.json"]);
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    t.arguments = @[@"-c", @"while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", @"sh",
                    [NSString stringWithFormat:@"%d", getpid()], self.bundlePath];
    NSError *e = nil;
    if (![t launchAndReturnError:&e]) { [self setStatusText:[@"Relaunch failed: " stringByAppendingString:e.localizedDescription]]; return; }
    [NSApp terminate:nil];
}

#pragma mark QA drawer

- (void)userContentController:(WKUserContentController *)u didReceiveScriptMessage:(WKScriptMessage *)m {
    CKTab *t = [self tabForWeb:m.webView];
    if (!t || ![m.body isKindOfClass:NSDictionary.class]) return;
    if ([m.name isEqualToString:@"clackiumShield"]) {
        t.blockedCount = [m.body[@"blocked"] integerValue];
        if (t == self.tab) [self refreshUtilityBadges];
        return;
    }
    if ([m.name isEqualToString:@"clackiumDarkMode"]) {
        if ([m.body[@"state"] isKindOfClass:NSString.class]) t.darkState = m.body[@"state"];
        if (t == self.tab) [self refreshUtilityBadges];
        return;
    }
    if (t.console.count >= 200) return;
    [t.console addObject:m.body];
    if (self.showDrawer && t == self.tab) [self renderDrawer];
}

- (void)runAudit {
    CKTab *t = self.tab;
    [self renderDrawer];
    [t.web evaluateJavaScript:kAuditJS completionHandler:^(id result, NSError *e) {
        NSData *d = [result isKindOfClass:NSString.class] ? [result dataUsingEncoding:NSUTF8StringEncoding] : nil;
        t.audit = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil]
                    : @{@"error": e.localizedDescription ?: @"audit returned no result"};
        if (t == self.tab) [self renderDrawer];
    }];
}

- (void)addLine:(NSString *)s size:(CGFloat)size color:(NSColor *)color to:(NSMutableAttributedString *)out {
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.paragraphSpacing = 4;
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:[s stringByAppendingString:@"\n"]
        attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:size weight:size >= 13 ? NSFontWeightSemibold : NSFontWeightRegular],
                     NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: ps}]];
}

- (void)renderDrawer {
    CKTab *t = self.tab;
    NSColor *text = NSColor.labelColor, *dim = NSColor.secondaryLabelColor;
    NSColor *good = CKDyn([NSColor colorWithSRGBRed:.08 green:.45 blue:.2 alpha:1], NSColor.systemGreenColor);
    NSColor *warn = CKDyn([NSColor colorWithSRGBRed:.66 green:.3 blue:0 alpha:1], NSColor.systemOrangeColor);
    NSColor *bad = CKDyn([NSColor colorWithSRGBRed:.74 green:.1 blue:.1 alpha:1], [NSColor colorWithSRGBRed:1 green:.45 blue:.42 alpha:1]);
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    void (^line)(NSString *, CGFloat, NSColor *) = ^(NSString *s, CGFloat size, NSColor *c) { [self addLine:s size:size color:c to:out]; };
    if (t.qa && [t.qaURL isEqualToString:t.web.URL.absoluteString]) {
        NSString *problem = CKStr(t.qa, @"error");
        line(@"Headless audit", 13, text);
        if (problem.length) line(problem, 12, bad);
        else {
            NSDictionary *audit = [t.qa[@"audit"] isKindOfClass:NSDictionary.class] ? t.qa[@"audit"] : @{};
            NSArray *found = [audit[@"violations"] isKindOfClass:NSArray.class] ? audit[@"violations"] : @[];
            line(found.count ? [NSString stringWithFormat:@"%lu %@", (unsigned long)found.count, found.count == 1 ? @"issue" : @"issues"] : @"Passed", 20, found.count ? warn : good);
            for (NSDictionary *v in found) {
                if (![v isKindOfClass:NSDictionary.class]) continue;
                NSString *sel = CKStr(v, @"selector"), *sev = CKStr(v, @"severity");
                BOOL high = [sev isEqualToString:@"critical"] || [sev isEqualToString:@"serious"];
                [self addLine:[NSString stringWithFormat:@"%@  %@%@", sev.capitalizedString, CKStr(v, @"message"), sel.length ? [@" · " stringByAppendingString:sel] : @""] size:12 color:text to:out];
                [out addAttributes:@{NSForegroundColorAttributeName: high ? bad : warn, NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightMedium]}
                             range:[out.string rangeOfString:sev.capitalizedString options:NSBackwardsSearch]];
            }
            for (NSDictionary *r in [t.qa[@"network"] isKindOfClass:NSArray.class] ? t.qa[@"network"] : @[])
                if ([r isKindOfClass:NSDictionary.class] && CKNum(r, @"status") >= 400)
                    line([NSString stringWithFormat:@"HTTP %lld  %@", CKNum(r, @"status"), CKStr(r, @"url")], 12, bad);
            line([NSString stringWithFormat:@"%lld ms", CKNum(t.qa, @"elapsed_ms")], 11, dim);
        }
        line(@"", 6, dim);
    }
    line(@"Accessibility score", 13, text);
    NSNumber *score = t.audit[@"score"];
    if (score) line(score.stringValue, 28, score.intValue >= 90 ? good : (score.intValue >= 70 ? warn : bad));
    else line(t.audit[@"error"] ?: @"…", 12, dim);
    for (NSDictionary *i in t.audit[@"issues"]) line([NSString stringWithFormat:@"%@ (%@)", i[@"message"], i[@"count"]], 12, text);
    line(@"", 6, dim);
    line([NSString stringWithFormat:@"Console (%lu)", (unsigned long)t.console.count], 13, text);
    for (NSDictionary *c in t.console)
        line([NSString stringWithFormat:@"%@: %@", c[@"level"], c[@"text"]], 11, [c[@"level"] isEqual:@"error"] ? bad : warn);
    [self.drawerText.textStorage setAttributedString:out];
    NSString *scheme = t.web.URL.scheme;
    self.qaRun.enabled = !self.qaBusy && [scheme hasPrefix:@"http"];
    self.qaRun.title = self.qaBusy ? @"Running…" : @"Run Headless QA";
    if (self.showDrawer) [self layoutDrawer];
}

- (NSString *)shotDir { return [NSTemporaryDirectory() stringByAppendingFormat:@"clackium-qa-%d", getpid()]; }

// Audit, then a phone and a desktop screenshot, one after another so the runs never race on the cookie jar.
- (void)runHeadlessQA:(id)s {
    CKTab *t = self.tab;
    NSString *url = t.web.URL.absoluteString;
    if (self.qaBusy || ![t.web.URL.scheme hasPrefix:@"http"]) return;
    self.qaBusy = YES;
    if (!self.mirror) [self.qaSpinner startAnimation:nil];
    [self renderDrawer];
    [NSFileManager.defaultManager createDirectoryAtPath:self.shotDir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
    NSArray *jar = self.jarPath.length ? @[@"--jar", self.jarPath] : @[];
    NSMutableDictionary *shots = [NSMutableDictionary new];
    __block NSDictionary *report = nil;
    void (^finish)(void) = ^{
        for (NSString *old in t.shots.allValues) [NSFileManager.defaultManager removeItemAtPath:old error:nil];
        t.qa = report; t.qaURL = url; t.shots = shots;
        self.qaBusy = NO;
        [self.qaSpinner stopAnimation:nil];
        [self renderDrawer];
    };
    void (^shoot)(NSArray *, void (^)(void)) = ^(NSArray *size, void (^next)(void)) {
        NSString *path = [self.shotDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@.png", size[0], NSUUID.UUID.UUIDString]];
        NSArray *args = [@[@"screenshot", url, @"-o", path, @"--width", size[0], @"--height", size[1]] arrayByAddingObjectsFromArray:jar];
        [self runCLI:args timeout:60 done:^(int rc, NSData *out, NSString *err) {
            if (rc == 0 && [NSFileManager.defaultManager fileExistsAtPath:path]) shots[@([size[0] intValue])] = path;
            else [self setStatusText:[NSString stringWithFormat:@"%@ px screenshot failed: %@", size[0], err]];
            next();
        }];
    };
    void (^start)(void) = ^{
        [self runCLI:[@[@"audit", url] arrayByAddingObjectsFromArray:jar] timeout:60 done:^(int rc, NSData *out, NSString *err) {
            id o = rc == 0 && out.length ? [NSJSONSerialization JSONObjectWithData:out options:0 error:nil] : nil;
            report = [o isKindOfClass:NSDictionary.class] ? o : @{@"error": err.length ? err : @"the audit returned no result"};
            shoot(@[@"375", @"812"], ^{ shoot(@[@"1920", @"1080"], finish); });
        }];
    };
    if (self.jarPath.length && !self.mirror) [self exportCookies:start]; else start();
}
- (void)openShot:(NSButton *)b {
    NSString *path = self.tab.shots[@(b.tag)];
    if (path) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
}

- (void)toggleDrawer:(id)s {
    self.showDrawer = !self.showDrawer;
    if (!self.showDrawer) { self.viewport = 0; self.viewportControl.selectedSegment = 0; }
    [self layoutAnimated];
    if (self.showDrawer) [self runAudit];
}
- (void)viewportChanged:(NSSegmentedControl *)c {
    const int widths[] = {0, 375, 1280, 1920};
    self.viewport = widths[MAX(0, MIN(3, c.selectedSegment))];
    [self layoutWeb];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self runAudit]; });
}

#pragma mark Actions

- (void)newTab:(id)s { [self openURL:nil select:YES]; [self focusAddress:nil]; }
- (void)closeTab:(id)s { if (self.settings) [self closeSettings:nil]; else [self closeTabAt:self.current]; }
- (void)reopenTab:(id)s { NSURL *u = self.closed.lastObject; if (u) { [self.closed removeLastObject]; [self openURL:u select:YES]; } }
- (void)focusAddress:(id)s {
    [self beginAddress];
    // Refocusing a field that is already being edited would end the edit first.
    if (!self.address.currentEditor) [self.window makeFirstResponder:self.address];
    [self.address.currentEditor selectAll:nil];
}
- (void)goBack:(id)s { [self.tab.web goBack]; }
- (void)goForward:(id)s { [self.tab.web goForward]; }
- (void)reloadPage:(id)s {
    // The toolbar button doubles as Stop while loading; the menu shortcut always reloads.
    if (s == self.reload && self.tab.web.loading) [self.tab.web stopLoading];
    else if (self.tab.home) [self loadHome:self.tab];
    else [self.tab.web reload];
}
- (void)selectNumber:(NSMenuItem *)m { [self selectTab:m.tag == 9 ? (NSInteger)self.tabs.count - 1 : m.tag - 1]; }
- (void)nextTab:(id)s { [self selectTab:(self.current + 1) % (NSInteger)self.tabs.count]; }
- (void)previousTab:(id)s { [self selectTab:(self.current + self.tabs.count - 1) % (NSInteger)self.tabs.count]; }
- (void)showFindBar:(id)s { self.showFind = YES; [self layout]; [self.window makeFirstResponder:self.findField]; }
- (void)closeFind:(id)s { self.showFind = NO; [self layout]; [self.window makeFirstResponder:self.tab.web]; }
- (void)find:(BOOL)backwards {
    NSString *q = self.findField.stringValue;
    if (!q.length) { self.findResult.stringValue = @""; return; }
    WKFindConfiguration *c = [WKFindConfiguration new];
    c.backwards = backwards; c.wraps = YES; c.caseSensitive = NO;
    [self.tab.web findString:q withConfiguration:c completionHandler:^(WKFindResult *r) {
        self.findResult.stringValue = r.matchFound ? @"" : @"No matches";
    }];
}
- (void)findNext:(id)s { if (!self.showFind) [self showFindBar:nil]; [self find:NO]; }
- (void)findPrevious:(id)s { if (!self.showFind) [self showFindBar:nil]; [self find:YES]; }
- (void)setZoom:(double)z {
    CKTab *t = self.tab;
    t.zoom = MAX(.3, MIN(3.0, z));
    [self layoutWeb];
    [self setStatusText:[NSString stringWithFormat:@"Zoom %.0f%%", t.zoom * 100]];
}
- (void)zoomIn:(id)s { [self setZoom:self.tab.zoom * 1.1]; }
- (void)zoomOut:(id)s { [self setZoom:self.tab.zoom / 1.1]; }
- (void)zoomReset:(id)s { [self setZoom:1]; }
- (void)toggleBookmarksBar:(id)s { self.showBookmarks = !self.showBookmarks; [self layoutAnimated]; }
- (void)printPage:(id)s {
    NSPrintOperation *op = [self.tab.web printOperationWithPrintInfo:NSPrintInfo.sharedPrintInfo];
    op.view.frame = self.tab.web.bounds;
    [op runOperationModalForWindow:self.window delegate:nil didRunSelector:NULL contextInfo:NULL];
}
- (void)showInspector:(id)s {
    // WebKit has no public call to open the inspector; fall back to the context menu when unavailable.
    id inspector = [self.tab.web respondsToSelector:NSSelectorFromString(@"_inspector")] ? [self.tab.web valueForKey:@"_inspector"] : nil;
    SEL show = NSSelectorFromString(@"show");
    if ([inspector respondsToSelector:show]) {
        ((void (*)(id, SEL))[inspector methodForSelector:show])(inspector, show);
    } else {
        [self setStatusText:@"Web Inspector: right-click the page and choose Inspect Element"];
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)m {
    if (m.action == @selector(goBack:)) return self.tab.web.canGoBack;
    if (m.action == @selector(goForward:)) return self.tab.web.canGoForward;
    if (m.action == @selector(reopenTab:)) return self.closed.count > 0;
    if (m.action == @selector(toggleSidebar:)) m.state = self.showSidebar ? NSControlStateValueOn : NSControlStateValueOff;
    if (m.action == @selector(toggleBookmarksBar:)) m.state = self.showBookmarks ? NSControlStateValueOn : NSControlStateValueOff;
    return YES;
}

#pragma mark Cookie jar

- (NSString *)cookieKey:(NSString *)name domain:(NSString *)domain path:(NSString *)path {
    return [NSString stringWithFormat:@"%@\x1f%@\x1f%@", name, domain.lowercaseString, path.length ? path : @"/"];
}

// The jar is either a bare array of cookies or an object with a "cookies" array.
- (NSArray *)jarCookies:(BOOL *)isObject {
    id o = self.jarPath.length ? CKReadJSON(self.jarPath) : nil;
    if (isObject) *isObject = [o isKindOfClass:NSDictionary.class];
    if ([o isKindOfClass:NSDictionary.class]) o = o[@"cookies"];
    return [o isKindOfClass:NSArray.class] ? o : @[];
}

- (void)importCookiesOverwriting:(BOOL)overwrite done:(void (^)(void))done {
    WKHTTPCookieStore *cs = self.store.httpCookieStore;
    NSArray *jar = [self jarCookies:NULL];
    [cs getAllCookies:^(NSArray<NSHTTPCookie *> *have) {
        NSMutableDictionary<NSString *, NSDictionary *> *haveMap = [NSMutableDictionary new];
        for (NSHTTPCookie *c in have) {
            NSString *k = [self cookieKey:c.name domain:c.domain path:c.path];
            NSString *ss = c.sameSitePolicy.length ? c.sameSitePolicy.lowercaseString : @"";
            haveMap[k] = @{@"value": c.value, @"expires": @(c.expiresDate ? (long long)c.expiresDate.timeIntervalSince1970 : 0),
                           @"secure": @((BOOL)c.isSecure), @"http_only": @((BOOL)c.isHTTPOnly), @"same_site": ss};
        }
        dispatch_group_t g = dispatch_group_create();
        for (NSDictionary *d in jar) {
            if (![d isKindOfClass:NSDictionary.class]) continue;
            NSString *name = d[@"name"], *value = d[@"value"], *domain = d[@"domain"], *path = d[@"path"];
            if (![name isKindOfClass:NSString.class] || ![value isKindOfClass:NSString.class] || ![domain isKindOfClass:NSString.class]) continue;
            if (![path isKindOfClass:NSString.class] || !path.length) path = @"/";
            double exp = [d[@"expires"] doubleValue];
            if (exp > 0 && exp < NSDate.date.timeIntervalSince1970) continue;
            NSString *key = [self cookieKey:name domain:domain path:path];
            NSDictionary *existing = haveMap[key];
            if (existing && (!overwrite || CKCookieDictEqual(existing, d))) continue;
            NSMutableDictionary *p = [@{NSHTTPCookieName: name, NSHTTPCookieValue: value, NSHTTPCookieDomain: domain, NSHTTPCookiePath: path} mutableCopy];
            if (exp > 0) p[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:exp];
            if ([d[@"secure"] boolValue]) p[NSHTTPCookieSecure] = @"TRUE";
            if ([d[@"http_only"] boolValue]) p[@"HttpOnly"] = @"TRUE";
            NSString *ss = [d[@"same_site"] isKindOfClass:NSString.class] ? [d[@"same_site"] lowercaseString] : @"";
            if ([ss isEqualToString:@"lax"]) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteLax;
            else if ([ss isEqualToString:@"strict"]) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteStrict;
            else if ([ss isEqualToString:@"none"] || [ss isEqualToString:@"no_restriction"]) p[NSHTTPCookieSameSitePolicy] = @"None";
            NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:p];
            if (!c) continue;
            dispatch_group_enter(g);
            [cs setCookie:c completionHandler:^{ dispatch_group_leave(g); }];
        }
        dispatch_group_notify(g, dispatch_get_main_queue(), ^{
            [cs getAllCookies:^(NSArray<NSHTTPCookie *> *after) {
                NSMutableDictionary *base = [NSMutableDictionary new];
                NSMutableSet *nowKeys = [NSMutableSet new];
                for (NSHTTPCookie *c in after) {
                    NSString *k = [self cookieKey:c.name domain:c.domain path:c.path];
                    [nowKeys addObject:k];
                    NSString *ss = c.sameSitePolicy.length ? c.sameSitePolicy.lowercaseString : @"";
                    base[k] = @{@"name": c.name, @"value": c.value, @"domain": c.domain, @"path": c.path,
                                @"expires": @(c.expiresDate ? (long long)c.expiresDate.timeIntervalSince1970 : 0),
                                @"secure": @((BOOL)c.isSecure), @"http_only": @((BOOL)c.isHTTPOnly), @"same_site": ss};
                }
                self.storeCookieBaseline = base;
                self.storeCookieKeys = nowKeys;
                if (done) done();
            }];
        });
    }];
}

static NSString *CKLockJarPath(NSString *jarPath) {
    if (!jarPath.length) return nil;
    NSString *dir = [jarPath stringByDeletingLastPathComponent];
    if (dir.length) {
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
    }
    NSString *lockPath = [jarPath stringByAppendingString:@".lock"];
    const char *lp = lockPath.fileSystemRepresentation;
    for (int i = 0; i < 400; i++) {
        int fd = open(lp, O_WRONLY | O_CREAT | O_EXCL, 0600);
        if (fd >= 0) { close(fd); return lockPath; }
        struct stat st;
        if (stat(lp, &st) == 0 && (time(NULL) - st.st_mtime) > 10) unlink(lp);
        usleep(5000);
    }
    return nil;
}

static BOOL CKCookieDictEqual(NSDictionary *a, NSDictionary *b) {
    if (!a || !b) return NO;
    return [a[@"value"] isEqual:b[@"value"]] &&
           [a[@"expires"] longLongValue] == [b[@"expires"] longLongValue] &&
           [a[@"secure"] boolValue] == [b[@"secure"] boolValue] &&
           [a[@"http_only"] boolValue] == [b[@"http_only"] boolValue] &&
           [[a[@"same_site"] ?: @"" lowercaseString] isEqualToString:[b[@"same_site"] ?: @"" lowercaseString]];
}

- (void)exportCookies:(void (^)(void))done {
    [self.store.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *all) {
        NSString *lockPath = CKLockJarPath(self.jarPath);
        if (!lockPath) { if (done) done(); return; }
        @try {
            BOOL isObject = NO;
            NSArray *jar = [self jarCookies:&isObject];
            if (![NSFileManager.defaultManager fileExistsAtPath:self.jarPath]) isObject = YES;
            else if (!CKReadJSON(self.jarPath)) return; // never overwrite an unreadable jar
            NSMutableDictionary *merged = [NSMutableDictionary new];
            NSMutableArray *order = [NSMutableArray new];
            void (^put)(NSString *, NSDictionary *) = ^(NSString *k, NSDictionary *d) {
                if (!merged[k]) [order addObject:k];
                merged[k] = d;
            };
            for (NSDictionary *d in jar)
                if ([d isKindOfClass:NSDictionary.class] && d[@"name"] && [d[@"domain"] isKindOfClass:NSString.class])
                    put([self cookieKey:d[@"name"] domain:d[@"domain"] path:d[@"path"]], d);
            NSMutableSet *now = [NSMutableSet new];
            NSMutableDictionary *nextBase = [NSMutableDictionary new];
            NSDictionary *prevBase = self.storeCookieBaseline;
            BOOL dirty = NO;
            for (NSHTTPCookie *c in all) {
                NSString *k = [self cookieKey:c.name domain:c.domain path:c.path];
                [now addObject:k];
                NSString *ss = c.sameSitePolicy.length ? c.sameSitePolicy.lowercaseString : @"";
                NSDictionary *cur = @{@"name": c.name, @"value": c.value, @"domain": c.domain, @"path": c.path,
                                      @"expires": @(c.expiresDate ? (long long)c.expiresDate.timeIntervalSince1970 : 0),
                                      @"secure": @((BOOL)c.isSecure), @"http_only": @((BOOL)c.isHTTPOnly), @"same_site": ss};
                nextBase[k] = cur;
                // Only write if this cookie was added or modified in WebKit since the last import/export,
                // or is absent from disk. Never clobber a newer on-disk value with an unchanged WebKit copy.
                NSDictionary *baseEntry = prevBase[k];
                if (!baseEntry || !CKCookieDictEqual(baseEntry, cur) || !merged[k]) {
                    put(k, cur);
                    dirty = YES;
                }
            }
            // Cookies the site removed during this run (sign-out) leave the jar too.
            for (NSString *k in self.storeCookieKeys) {
                if (![now containsObject:k]) {
                    if (merged[k]) dirty = YES;
                    [merged removeObjectForKey:k];
                    [order removeObject:k];
                }
            }
            self.storeCookieKeys = now;
            self.storeCookieBaseline = nextBase;
            if (dirty) {
                NSMutableArray *out = [NSMutableArray new];
                for (NSString *k in order) if (merged[k]) [out addObject:merged[k]];
                CKWriteJSON(isObject ? @{@"cookies": out} : (id)out, self.jarPath);
            }
        } @finally {
            unlink(lockPath.fileSystemRepresentation);
            if (done) done();
        }
    }];
}

- (void)exportNow { if (!self.syncing) [self exportCookies:nil]; }
- (void)scheduleCookieExport {
    if (self.mirror || !self.jarPath.length) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(exportNow) object:nil];
    [self performSelector:@selector(exportNow) withObject:nil afterDelay:1.5];
}
- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore *)s { [self scheduleCookieExport]; }

- (void)syncChrome:(id)sender {
    if (self.syncing) return;
    if (!self.jarPath.length) { [self setStatusText:@"Sync failed: no cookie jar path"]; return; }
    self.syncing = YES;
    [self setStatusText:@"Syncing with Chrome…"];
    [self exportCookies:^{
        [self runCLI:@[@"bridge", @"sync", @"--jar", self.jarPath] timeout:60 done:^(int rc, NSData *out, NSString *err) {
            if (rc != 0) {
                self.syncing = NO;
                [self checkBridgeStatus];
                if (sender != nil && !self.window.attachedSheet) {
                    [self showBridgeSetup:nil];
                    return;
                }
                NSString *why = [[err componentsSeparatedByString:@"; profile:"].firstObject stringByReplacingOccurrencesOfString:@"error: extension: " withString:@""];
                [self setStatusText:[@"Chrome Bridge not connected: " stringByAppendingString:why.length ? why : [NSString stringWithFormat:@"exit code %d", rc]]];
                return;
            }
            id res = out.length ? [NSJSONSerialization JSONObjectWithData:out options:0 error:nil] : nil;
            long fetched = [res isKindOfClass:NSDictionary.class] && [res[@"pulled"] isKindOfClass:NSDictionary.class]
                ? [res[@"pulled"][@"fetched"] longValue] : 0;
            self.bridgeConnected = YES;
            self.bridgeDidInitialSync = YES;
            [self refreshUtilityBadges];
            [self updateBridgeLabels];
            [self importCookiesOverwriting:YES done:^{
                self.syncing = NO;
                [self recordJarStamp];
                NSString *msg = fetched > 0
                    ? [NSString stringWithFormat:@"Synced %ld cookies with Chrome", fetched]
                    : @"Synced with Chrome";
                [self setStatusText:msg];
                if (sender != nil || self.tab.web.URL) [self reloadPage:nil];
            }];
        }];
    }];
}

#pragma mark Application

- (NSMenu *)menu:(NSString *)title in:(NSMenu *)bar {
    NSMenuItem *holder = [bar addItemWithTitle:title action:NULL keyEquivalent:@""];
    NSMenu *m = [[NSMenu alloc] initWithTitle:title];
    holder.submenu = m;
    return m;
}

- (NSMenuItem *)item:(NSString *)title action:(SEL)a key:(NSString *)key mods:(NSEventModifierFlags)mods in:(NSMenu *)m target:(id)target {
    NSMenuItem *i = [m addItemWithTitle:title action:a keyEquivalent:key];
    i.keyEquivalentModifierMask = mods;
    i.target = target;
    return i;
}

- (void)hidden:(NSString *)title action:(SEL)a key:(NSString *)key in:(NSMenu *)m {
    NSMenuItem *i = [self item:title action:a key:key mods:NSEventModifierFlagCommand in:m target:self];
    i.hidden = YES; i.allowsKeyEquivalentWhenHidden = YES;
}

- (void)buildMenu {
    NSEventModifierFlags cmd = NSEventModifierFlagCommand, sh = cmd | NSEventModifierFlagShift, opt = cmd | NSEventModifierFlagOption;
    NSMenu *bar = [NSMenu new], *m = [self menu:@"Clackium" in:bar];
    [self item:@"About Clackium" action:@selector(orderFrontStandardAboutPanel:) key:@"" mods:0 in:m target:nil];
    [self item:@"Check for Updates…" action:@selector(checkNow:) key:@"" mods:0 in:m target:self];
    [m addItem:NSMenuItem.separatorItem];
    [self item:@"Settings…" action:@selector(showSettings:) key:@"," mods:cmd in:m target:self];
    [m addItem:NSMenuItem.separatorItem];
    [self item:@"Hide Clackium" action:@selector(hide:) key:@"h" mods:cmd in:m target:nil];
    [self item:@"Quit Clackium" action:@selector(terminate:) key:@"q" mods:cmd in:m target:nil];
    m = [self menu:@"File" in:bar];
    [self item:@"New Tab" action:@selector(newTab:) key:@"t" mods:cmd in:m target:self];
    [self item:@"Reopen Closed Tab" action:@selector(reopenTab:) key:@"t" mods:sh in:m target:self];
    [self item:@"Open Location" action:@selector(focusAddress:) key:@"l" mods:cmd in:m target:self];
    [self hidden:@"Open Location" action:@selector(focusAddress:) key:@"k" in:m];
    [self item:@"Close Tab" action:@selector(closeTab:) key:@"w" mods:cmd in:m target:self];
    [self item:@"Print…" action:@selector(printPage:) key:@"p" mods:cmd in:m target:self];
    m = [self menu:@"Edit" in:bar];
    [self item:@"Undo" action:NSSelectorFromString(@"undo:") key:@"z" mods:cmd in:m target:nil];
    [self item:@"Redo" action:NSSelectorFromString(@"redo:") key:@"z" mods:sh in:m target:nil];
    [self item:@"Cut" action:@selector(cut:) key:@"x" mods:cmd in:m target:nil];
    [self item:@"Copy" action:@selector(copy:) key:@"c" mods:cmd in:m target:nil];
    [self item:@"Paste" action:@selector(paste:) key:@"v" mods:cmd in:m target:nil];
    [self item:@"Select All" action:@selector(selectAll:) key:@"a" mods:cmd in:m target:nil];
    [self item:@"Find in Page" action:@selector(showFindBar:) key:@"f" mods:cmd in:m target:self];
    [self item:@"Find Next" action:@selector(findNext:) key:@"g" mods:cmd in:m target:self];
    [self item:@"Find Previous" action:@selector(findPrevious:) key:@"g" mods:sh in:m target:self];
    m = [self menu:@"View" in:bar];
    [self item:@"Show Sidebar" action:@selector(toggleSidebar:) key:@"s" mods:cmd in:m target:self];
    [self hidden:@"Show Sidebar" action:@selector(toggleSidebar:) key:@"\\" in:m];
    [self item:@"Reload" action:@selector(reloadPage:) key:@"r" mods:cmd in:m target:self];
    [self item:@"Zoom In" action:@selector(zoomIn:) key:@"+" mods:cmd in:m target:self];
    [self hidden:@"Zoom In" action:@selector(zoomIn:) key:@"=" in:m];
    [self item:@"Zoom Out" action:@selector(zoomOut:) key:@"-" mods:cmd in:m target:self];
    [self item:@"Actual Size" action:@selector(zoomReset:) key:@"0" mods:cmd in:m target:self];
    [self item:@"Show Pinned Bookmarks" action:@selector(toggleBookmarksBar:) key:@"b" mods:sh in:m target:self];
    [self item:@"Ad & Tracker Shield for This Site" action:@selector(toggleShieldForSite:) key:@"" mods:0 in:m target:self];
    [self item:@"Smart Dark Mode for This Site" action:@selector(toggleDarkForSite:) key:@"d" mods:sh in:m target:self];
    [self item:@"QA Runner" action:@selector(toggleDrawer:) key:@"a" mods:sh in:m target:self];
    [self item:@"Web Inspector" action:@selector(showInspector:) key:@"i" mods:opt in:m target:self];
    [self item:@"Enter Full Screen" action:@selector(toggleFullScreen:) key:@"f" mods:cmd | NSEventModifierFlagControl in:m target:nil];
    m = [self menu:@"History" in:bar];
    [self item:@"Back" action:@selector(goBack:) key:@"[" mods:cmd in:m target:self];
    [self item:@"Forward" action:@selector(goForward:) key:@"]" mods:cmd in:m target:self];
    [self item:@"Show History" action:@selector(showHistory:) key:@"y" mods:cmd in:m target:self];
    [self item:@"Downloads" action:@selector(showDownloads:) key:@"l" mods:opt in:m target:self];
    m = [self menu:@"Bookmarks" in:bar];
    [self item:@"Bookmark This Page" action:@selector(toggleBookmark:) key:@"d" mods:cmd in:m target:self];
    m = [self menu:@"Window" in:bar];
    [self item:@"Minimize" action:@selector(performMiniaturize:) key:@"m" mods:cmd in:m target:nil];
    [self item:@"Next Tab" action:@selector(nextTab:) key:@"\t" mods:NSEventModifierFlagControl in:m target:self];
    [self item:@"Previous Tab" action:@selector(previousTab:) key:@"\t" mods:NSEventModifierFlagControl | NSEventModifierFlagShift in:m target:self];
    for (int i = 1; i <= 9; i++)
        [self item:i == 9 ? @"Last Tab" : [NSString stringWithFormat:@"Tab %d", i] action:@selector(selectNumber:)
               key:[NSString stringWithFormat:@"%d", i] mods:cmd in:m target:self].tag = i;
    NSApp.mainMenu = bar;
    NSApp.windowsMenu = m;
}

- (void)applicationWillFinishLaunching:(NSNotification *)n {
    [NSAppleEventManager.sharedAppleEventManager setEventHandler:self andSelector:@selector(handleGetURL:reply:)
        forEventClass:kInternetEventClass andEventID:kAEGetURL];
}

- (void)handleGetURL:(NSAppleEventDescriptor *)e reply:(NSAppleEventDescriptor *)reply {
    NSURL *u = [NSURL URLWithString:[e paramDescriptorForKeyword:keyDirectObject].stringValue ?: @""];
    if (!u || !([u.scheme.lowercaseString isEqualToString:@"http"] || [u.scheme.lowercaseString isEqualToString:@"https"])) return;
    if (!self.tabs.count) { [self.pendingURLs addObject:u]; return; }
    [self openURL:u select:YES];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [self buildMenu];
    [self buildWindow:NSMakeSize(1440, 920)];
    [self.window center];
    [self.window setFrameAutosaveName:@"ClackiumMain"];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSString *resume = [self file:@"relaunch.json"];
    id saved = [NSFileManager.defaultManager fileExistsAtPath:resume] ? CKReadJSON(resume) : nil;
    [NSFileManager.defaultManager removeItemAtPath:resume error:nil];
    if ([saved isKindOfClass:NSArray.class]) for (id one in saved) {
        NSURL *p = [one isKindOfClass:NSString.class] ? [NSURL URLWithString:one] : nil;
        if ([p.scheme hasPrefix:@"http"]) [self.pendingURLs addObject:p];
    }
    void (^start)(void) = ^{
        NSURL *u = CKSmartURL(self.initialURL ?: @"");
        if (u || !self.pendingURLs.count) [self openURL:u select:YES];
        for (NSURL *p in self.pendingURLs) [self openURL:p select:YES];
        [self.pendingURLs removeAllObjects];
        if (!u && self.tab.home) [self focusAddress:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self startUpdates]; });
    };
    [NSApp addObserver:self forKeyPath:@"effectiveAppearance" options:0 context:NULL];
    [self rebuildShieldRules:^{
        if (!self.jarPath.length) { start(); return; }
        [self importCookiesOverwriting:YES done:^{
            [self recordJarStamp];
            start();
            [self.store.httpCookieStore addObserver:self];
            [self scheduleCookieExport];
            [self checkBridgeStatus];
            self.bridgeWatchTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer *tm) {
                if (self.syncing || !self.jarPath.length) return;
                struct stat tst;
                BOOL hasToken = stat(self.bridgeTokenPath.fileSystemRepresentation, &tst) == 0;
                if (hasToken != self.bridgeConnected) {
                    [self checkBridgeStatus];
                }
                if ([self jarChangedOnDisk]) {
                    [self recordJarStamp];
                    [self importCookiesOverwriting:YES done:nil];
                }
            }];
        }];
    }];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { return YES; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
    [self saveHistory];
    [NSFileManager.defaultManager removeItemAtPath:self.shotDir error:nil];
    if (!self.jarPath.length) return NSTerminateNow;
    __block BOOL replied = NO;
    void (^reply)(void) = ^{ if (!replied) { replied = YES; [NSApp replyToApplicationShouldTerminate:YES]; } };
    [self exportCookies:reply];
    NSTimer *limit = [NSTimer timerWithTimeInterval:2 repeats:NO block:^(NSTimer *t) { reply(); }];
    [NSRunLoop.mainRunLoop addTimer:limit forMode:NSRunLoopCommonModes];
    return NSTerminateLater;
}

@end

#pragma mark - Entry points

int ck_gui_run(const char *initial_url, const char *cookie_jar_path, const char *data_dir) {
    @autoreleasepool {
        if (!NSThread.isMainThread) { fprintf(stderr, "clackium: GUI must start on the main thread\n"); return 1; }
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        static CKBrowser *browser;
        browser = [CKBrowser new];
        browser.initialURL = initial_url ? @(initial_url) : @"";
        browser.jarPath = cookie_jar_path ? @(cookie_jar_path) : @"";
        browser.dataDir = data_dir && *data_dir ? @(data_dir)
            : [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/clackium"];
        browser.store = WKWebsiteDataStore.defaultDataStore;
        [NSFileManager.defaultManager createDirectoryAtPath:browser.dataDir withIntermediateDirectories:YES
                                                attributes:@{NSFilePosixPermissions: @0700} error:nil];
        [browser loadData];
        app.delegate = browser;
        [app run];
    }
    return 0;
}

static BOOL CKPump(NSTimeInterval limit, BOOL (^until)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:limit];
    while (!until()) {
        if (end.timeIntervalSinceNow <= 0) return NO;
        @autoreleasepool {
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        }
    }
    return YES;
}

// Draws the window, page included, into a 2x bitmap without showing it.
static NSBitmapImageRep *CKCapture(CKBrowser *b, NSString **problem) {
    __block NSImage *page = nil;
    __block NSString *snapError = nil;
    __block BOOL snapped = NO;
    WKSnapshotConfiguration *sc = [WKSnapshotConfiguration new];
    sc.afterScreenUpdates = YES;
    [b.tab.web takeSnapshotWithConfiguration:sc completionHandler:^(NSImage *img, NSError *e) {
        page = img; snapError = e.localizedDescription; snapped = YES;
    }];
    CKPump(10, ^BOOL{ return snapped; });
    CKPagePreview *cover = [[CKPagePreview alloc] initWithFrame:b.content.bounds];
    cover.image = page; cover.page = b.tab.web.frame; cover.radius = b.content.bleed ? 0 : 12;
    if (page) [b.content addSubview:cover];
    else *problem = [NSString stringWithFormat:@"page snapshot failed: %@", snapError ?: @"timed out"];
    NSView *frame = b.window.contentView.superview ?: b.window.contentView;
    [frame layoutSubtreeIfNeeded];
    [b placeLights];
    NSRect bounds = frame.bounds;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:(NSInteger)bounds.size.width * 2 pixelsHigh:(NSInteger)bounds.size.height * 2
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = bounds.size;
    [frame cacheDisplayInRect:bounds toBitmapImageRep:rep];
    [cover removeFromSuperview];
    // AppKit draws the window buttons of an unseen window as inactive; paint their active colours.
    if (b.showSidebar || b.peek) {
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        NSArray *colors = @[[NSColor colorWithSRGBRed:1 green:.37 blue:.34 alpha:1], [NSColor colorWithSRGBRed:1 green:.74 blue:.18 alpha:1], [NSColor colorWithSRGBRed:.16 green:.78 blue:.25 alpha:1]];
        NSArray *rims = @[[NSColor colorWithSRGBRed:.84 green:.22 blue:.20 alpha:.7], [NSColor colorWithSRGBRed:.82 green:.56 blue:.08 alpha:.7], [NSColor colorWithSRGBRed:.10 green:.60 blue:.16 alpha:.7]];
        for (NSInteger i = 0; i < 3; i++) {
            NSButton *light = [b.window standardWindowButton:(NSWindowButton)i];
            NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect([light convertRect:light.bounds toView:frame], .5, .5)];
            [colors[i] setFill]; [dot fill];
            [rims[i] setStroke]; dot.lineWidth = .5; [dot stroke];
        }
        [NSGraphicsContext restoreGraphicsState];
    }
    return rep;
}

// Renders the full browser window offscreen. Returns NULL on success, else a malloc'd error message.
static char *CKMirror(const char *url, const char *out_png, int width, int height) {
    @autoreleasepool {
        if (!out_png || !*out_png) return strdup("output path is empty");
        if (width < 640 || height < 420 || width > 4096 || height > 4096) return strdup("size must be between 640x420 and 4096x4096");
        if (!NSThread.isMainThread) return strdup("mirror screenshot must run on the main thread");
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
        CKBrowser *b = [CKBrowser new];
        b.mirror = YES;
        b.store = WKWebsiteDataStore.nonPersistentDataStore;
        const char *dir = getenv("CLACKIUM_DATA_DIR");
        b.dataDir = dir ? @(dir) : @"";
        [b loadData];
        const char *appMode = getenv("CLACKIUM_MIRROR_APPEARANCE");
        if (appMode && strcmp(appMode, "dark") == 0) {
            app.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        } else if (appMode && strcmp(appMode, "light") == 0) {
            app.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        }
        const char *dmEnv = getenv("CLACKIUM_MIRROR_DARKMODE");
        if (dmEnv) b.darkAutoEnabled = strcmp(dmEnv, "0") != 0;
        const char *shEnv = getenv("CLACKIUM_MIRROR_SHIELD");
        if (shEnv) b.shieldEnabled = strcmp(shEnv, "0") != 0;
        __block BOOL rulesReady = !b.shieldEnabled;
        if (b.shieldEnabled) {
            [b rebuildShieldRules:^{ rulesReady = YES; }];
            CKPump(5, ^BOOL{ return rulesReady; });
        }
        [b buildWindow:NSMakeSize(width, height)];
        [b.window setFrameOrigin:NSMakePoint(-20000, -20000)];
        [b.window orderBack:nil];
        if (appMode && strcmp(appMode, "dark") == 0) {
            b.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        } else if (appMode && strcmp(appMode, "light") == 0) {
            b.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        }
        const char *compactEnv = getenv("CLACKIUM_MIRROR_COMPACT");
        if (compactEnv && strcmp(compactEnv, "peek") == 0) {
            b.showSidebar = NO; b.peek = YES; [b layout];
        } else if (compactEnv && strcmp(compactEnv, "1") == 0) {
            b.showSidebar = NO; b.peek = NO; [b layout];
        }
        NSString *input = url ? @(url) : @"";
        NSURL *u = CKSmartURL(input);
        [b openURL:u select:YES];
        BOOL loaded = CKPump(20, ^BOOL{ return b.loadDone && !b.tab.web.loading; });
        __block BOOL imgsDone = NO;
        [b.tab.web evaluateJavaScript:@"(() => { const imgs = Array.from(document.querySelectorAll(\'img\')).filter(i => { const r = i.getBoundingClientRect(); return r.top < window.innerHeight * 1.3 && r.width > 20; }); imgs.forEach(i => { if (i.loading === \'lazy\') i.loading = \'eager\'; if (i.dataset && i.dataset.src && !i.src) i.src = i.dataset.src; if (i.srcset && (!i.currentSrc || /grey-placeholder/i.test(i.currentSrc))) { const first = i.srcset.split(\',\').pop().trim().split(/\\s+/)[0]; if (first) i.src = first; } }); return Promise.all(imgs.slice(0, 16).map(i => (i.decode ? i.decode().catch(() => {}) : Promise.resolve()))).then(() => true); })()" completionHandler:^(id r, NSError *e) { imgsDone = YES; }];
        CKPump(3.0, ^BOOL{ return imgsDone; });
        CKPump(1.0, ^BOOL{ return NO; });
        [b refreshTab:b.tab];
        [b refreshChrome:YES];
        const char *focusEnv = getenv("CLACKIUM_MIRROR_FOCUS");
        if (focusEnv && strcmp(focusEnv, "1") == 0) {
            [b focusAddress:nil];
            CKPump(.25, ^BOOL{ return NO; });
        } else {
            [b.window makeFirstResponder:nil];
        }

        NSString *failure = nil, *snapProblem = nil;
        NSBitmapImageRep *rep = CKCapture(b, &snapProblem);
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSError *werr = nil;
        if (!png) failure = @"PNG encoding failed";
        else if (![png writeToFile:@(out_png) options:NSDataWritingAtomic error:&werr]) failure = werr.localizedDescription;
        else if (snapProblem) failure = snapProblem;
        else if (!loaded) failure = @"page load timed out after 20s (partial capture written)";
        for (CKTab *t in b.tabs) [b disposeTab:t];
        [b.window close];
        return failure ? strdup(failure.UTF8String) : NULL;
    }
}

int ck_gui_mirror_screenshot(const char *url, const char *out_png, int width, int height) {
    char *err = CKMirror(url, out_png, width, height);
    if (!err) return 0;
    fprintf(stderr, "clackium: mirror screenshot: %s\n", err);
    free(err);
    return 1;
}

#pragma mark - Clack FFI

int64_t ck_guiffi_run(ClackString url, ClackString jar, ClackString data_dir) {
    ClackCStr u, j, d;
    if (!clack_cstr_open(&u, url)) return 2;
    if (!clack_cstr_open(&j, jar)) { clack_cstr_free(u.heap); return 2; }
    if (!clack_cstr_open(&d, data_dir)) { clack_cstr_free(u.heap); clack_cstr_free(j.heap); return 2; }
    int rc = ck_gui_run(u.p, j.p, d.p);
    clack_cstr_free(u.heap); clack_cstr_free(j.heap); clack_cstr_free(d.heap);
    return rc;
}

// Empty string means success.
ClackString ck_guiffi_mirror(ClackString url, ClackString out_png, int64_t width, int64_t height) {
    ClackCStr u, o;
    if (!clack_cstr_open(&u, url)) return clack_str_from_cstr("url contains a NUL byte");
    if (!clack_cstr_open(&o, out_png)) { clack_cstr_free(u.heap); return clack_str_from_cstr("path contains a NUL byte"); }
    char *err = CKMirror(u.p, o.p, (int)width, (int)height);
    clack_cstr_free(u.heap); clack_cstr_free(o.heap);
    ClackString res = clack_str_from_cstr(err ? err : "");
    free(err);
    return res;
}
