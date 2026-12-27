// Games need the Pointer Lock API: WebKit asks the browser's UI delegate, and refuses the page when nobody answers.
// Build & run:
//   clang -fobjc-arc -Iplatform -Idesktop/native -I<bezel>/platform -undefined dynamic_lookup -framework Cocoa -framework WebKit -framework AuthenticationServices -framework LocalAuthentication -framework Security -framework UniformTypeIdentifiers -framework QuartzCore -framework Carbon \
//     desktop/native/*.m tests/pointer_lock_test.m -o "$TMPDIR/ck_lock_test" && "$TMPDIR/ck_lock_test"
// Clackium's own answer is read and then turned into a refusal, so the test never takes the real mouse.
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

@interface TKeyWindow : NSWindow
@property BOOL key;
@end
@implementation TKeyWindow
- (BOOL)isKeyWindow { return self.key; }
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@protocol TLock
- (void)_webViewDidRequestPointerLock:(WKWebView *)w completionHandler:(void (^)(BOOL))h;
@end

@interface TDelegate : NSObject <WKUIDelegate>
@property id shipped;
@property int asked;
@property BOOL answer;
@end
@implementation TDelegate
- (void)_webViewDidRequestPointerLock:(WKWebView *)w completionHandler:(void (^)(BOOL))h {
    self.asked++;
    [(id<TLock>)self.shipped _webViewDidRequestPointerLock:w completionHandler:^(BOOL yes) { self.answer = yes; }];
    h(NO);
}
@end

static void spin(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static int check(BOOL ok, const char *name) { printf("%s: %s\n", ok ? "PASS" : "FAIL", name); return !ok; }

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        int bad = 0;
        TDelegate *d = [TDelegate new];
        d.shipped = class_createInstance(NSClassFromString(@"CKBezelController"), 0);
        bad += check([d.shipped respondsToSelector:@selector(_webViewDidRequestPointerLock:completionHandler:)], "the desktop browser answers mouse capture requests");
        if (bad) return bad;
        TKeyWindow *w = [[TKeyWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 400, 300) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO; w.key = YES;
        SEL occ = NSSelectorFromString(@"_setWindowOcclusionDetectionEnabled:");
        WKWebView *v = [[WKWebView alloc] initWithFrame:w.contentView.bounds];
        if ([v respondsToSelector:occ]) ((void (*)(id, SEL, BOOL))[v methodForSelector:occ])(v, occ, NO);
        v.UIDelegate = d; [w.contentView addSubview:v]; [w orderBack:nil]; [w makeFirstResponder:v];
        [v loadHTMLString:@"<canvas id=c></canvas><script>window.seen='';document.addEventListener('pointerlockerror',()=>seen+='refused')</script>" baseURL:[NSURL URLWithString:@"https://game.test/"]];
        spin(2);
        [v evaluateJavaScript:@"c.requestPointerLock()?.catch?.(()=>{});1" completionHandler:nil];
        spin(1);
        bad += check(d.asked == 1, "WebKit asks when a page requests the mouse");
        bad += check(d.answer, "allowed in the focused window");
        __block BOOL a = YES;
        w.key = NO; [(id<TLock>)d.shipped _webViewDidRequestPointerLock:v completionHandler:^(BOOL y) { a = y; }];
        bad += check(!a, "refused in a window without focus");
        a = YES; w.key = YES; v.hidden = YES; [(id<TLock>)d.shipped _webViewDidRequestPointerLock:v completionHandler:^(BOOL y) { a = y; }];
        bad += check(!a, "refused for a background tab");
        [w close];
        fflush(stdout); _exit(bad);
    }
}
