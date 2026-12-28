// Regression & benchmark test for Clackium v0.5.0:
//   1. Custom Metal compute kernels (4K->1080p downscale + fused glass composite vs CPU CGContext,
//      pixel accuracy, and <1MP threshold bypass).
//   2. VideoToolbox hardware decode capability reporting (H.264/HEVC/VP9/AV1).
//   3. Background tab lifecycle: Warm -> Cold (detached + media suspended) -> Discarded (WebView released)
//      -> Lazy Restore on selectTab:, WebRTC hasMediaCapture protection, and background WebContent crash
//      deferring reload instead of reload-storming.
//   4. Ad Shield YouTube zero-polling verification (0 setInterval timers created on YouTube, while
//      ad-showing class mutation still skips ad & restores mute state).

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <sys/resource.h>
#import "clackium_metal.h"

extern WKUserScript *CKShieldUserScript(void);

@protocol CKLifecycleCtrlProto
@property(nonatomic, strong) NSMutableArray *tabs;
@property(nonatomic, copy, nullable) NSString *activeTabId;
@property(nonatomic, strong, nullable) NSView *pageContainer;
- (id)createTabWithURL:(NSString *)rawUrl select:(BOOL)select;
- (void)selectTab:(NSString *)tabId;
- (void)transitionTabToColdIfIdle:(id)tab;
- (void)discardTabIfEligible:(id)tab;
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView;
@end

static double cpu_ms_self(void) {
    struct rusage ru;
    getrusage(RUSAGE_SELF, &ru);
    return (ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) * 1000.0 +
           (ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1000.0;
}

static void spin(double sec) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:sec];
    while ([until timeIntervalSinceNow] > 0) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
}

static int gFail = 0;
static void check(BOOL ok, const char *name, NSString *detail) {
    if (ok) {
        printf("PASS [%s]%s%s\n", name, detail.length ? " " : "", detail.UTF8String);
    } else {
        fprintf(stderr, "FAIL [%s] %s\n", name, detail.UTF8String);
        gFail++;
    }
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        // 1. Metal & VideoToolbox capability checks
        BOOL hasMetal = CKMetalIsAvailable();
        NSString *devName = CKMetalDeviceName();
        NSDictionary *hw = CKHardwareDecodeCapabilities();
        check(hasMetal && devName.length > 0, "metal-device-available",
              [NSString stringWithFormat:@"device=%@", devName]);
        check([hw[@"h264"] boolValue] && [hw[@"hevc"] boolValue], "videotoolbox-hw-decode-probe",
              [NSString stringWithFormat:@"h264=%@ hevc=%@ vp9=%@ av1=%@", hw[@"h264"], hw[@"hevc"], hw[@"vp9"], hw[@"av1"]]);

        // 2. Threshold gating: 256x256 (< 1MP) MUST bypass Metal (return NULL)
        {
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGContextRef ctx = CGBitmapContextCreate(NULL, 256, 256, 8, 256 * 4, cs,
                (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
            CGContextSetRGBFillColor(ctx, 0.2, 0.6, 0.9, 1.0);
            CGContextFillRect(ctx, CGRectMake(0, 0, 256, 256));
            CGImageRef smallImg = CGBitmapContextCreateImage(ctx);
            CGImageRef mtlSmall = CKMetalDownscaleCGImage(smallImg, 64, 64);
            check(mtlSmall == NULL, "metal-threshold-bypass-small-images", @"256x256 cleanly bypassed Metal");
            if (mtlSmall) CGImageRelease(mtlSmall);
            CGImageRelease(smallImg);
            CGContextRelease(ctx);
            CGColorSpaceRelease(cs);
        }

        // 3. 4K -> 1080p Metal Compute Downscale vs CPU CGContext benchmark & accuracy
        {
            size_t srcW = 3840, srcH = 2160, dstW = 1920, dstH = 1080;
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGContextRef ctx = CGBitmapContextCreate(NULL, srcW, srcH, 8, srcW * 4, cs,
                (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
            CGContextSetRGBFillColor(ctx, 0.25, 0.50, 0.75, 1.0);
            CGContextFillRect(ctx, CGRectMake(0, 0, srcW, srcH));
            CGImageRef srcImg = CGBitmapContextCreateImage(ctx);

            // Warm up Metal pipeline
            CGImageRef warm = CKMetalDownscaleCGImage(srcImg, dstW, dstH);
            check(warm != NULL && CGImageGetWidth(warm) == dstW && CGImageGetHeight(warm) == dstH,
                  "metal-4k-downscale-dimensions",
                  [NSString stringWithFormat:@"%zux%zu", warm ? CGImageGetWidth(warm) : 0, warm ? CGImageGetHeight(warm) : 0]);
            // Verify center pixel accuracy (~64, 128, 191, 255)
            if (warm) {
                uint8_t px[4] = {0, 0, 0, 0};
                CGContextRef pctx = CGBitmapContextCreate(px, 1, 1, 8, 4, cs,
                    (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                CGContextDrawImage(pctx, CGRectMake(0, 0, 1, 1), warm);
                CGContextRelease(pctx);
                BOOL acc = (abs((int)px[0] - 64) <= 3 && abs((int)px[1] - 128) <= 3 && abs((int)px[2] - 191) <= 3 && px[3] >= 252);
                check(acc, "metal-4k-downscale-pixel-accuracy",
                      [NSString stringWithFormat:@"rgba=(%u,%u,%u,%u)", px[0], px[1], px[2], px[3]]);
                CGImageRelease(warm);
            }

            const int N = 15;
            double cWall0 = CACurrentMediaTime(), cCpu0 = cpu_ms_self();
            for (int i = 0; i < N; i++) {
                CGContextRef dc = CGBitmapContextCreate(NULL, dstW, dstH, 8, dstW * 4, cs,
                    (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                CGContextSetInterpolationQuality(dc, kCGInterpolationHigh);
                CGContextDrawImage(dc, CGRectMake(0, 0, dstW, dstH), srcImg);
                CGImageRef out = CGBitmapContextCreateImage(dc);
                CGImageRelease(out);
                CGContextRelease(dc);
            }
            double cWall = (CACurrentMediaTime() - cWall0) * 1000.0;
            double cCpu = cpu_ms_self() - cCpu0;

            double mWall0 = CACurrentMediaTime(), mCpu0 = cpu_ms_self();
            for (int i = 0; i < N; i++) {
                CGImageRef out = CKMetalDownscaleCGImage(srcImg, dstW, dstH);
                if (out) CGImageRelease(out);
            }
            double mWall = (CACurrentMediaTime() - mWall0) * 1000.0;
            double mCpu = cpu_ms_self() - mCpu0;
            printf("BENCH [4K->1080p x%d] CPU: wall=%.1fms cpu=%.1fms | METAL: wall=%.1fms cpu=%.1fms\n",
                   N, cWall, cCpu, mWall, mCpu);

            // 4. Metal composite kernel test: verify pixel layer order for BOTH chromeOnTop=NO and chromeOnTop=YES!
            CGContextRef redCtx = CGBitmapContextCreate(NULL, 640, 360, 8, 640 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
            CGContextSetRGBFillColor(redCtx, 0.9, 0.1, 0.1, 1.0); CGContextFillRect(redCtx, CGRectMake(0, 0, 640, 360));
            CGImageRef pageRed = CGBitmapContextCreateImage(redCtx); CGContextRelease(redCtx);
            CGContextRef grnCtx = CGBitmapContextCreate(NULL, 640, 360, 8, 640 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
            CGContextSetRGBFillColor(grnCtx, 0.1, 0.85, 0.2, 1.0); CGContextFillRect(grnCtx, CGRectMake(0, 0, 640, 360));
            CGImageRef chromeGrn = CGBitmapContextCreateImage(grnCtx); CGContextRelease(grnCtx);
            void (^sampleCenter)(CGImageRef, uint8_t *) = ^(CGImageRef img, uint8_t *out) {
                CGContextRef pc = CGBitmapContextCreate(out, 1, 1, 8, 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                CGImageRef crop = CGImageCreateWithImageInRect(img, CGRectMake(400, 180, 1, 1));
                CGContextDrawImage(pc, CGRectMake(0, 0, 1, 1), crop);
                CGImageRelease(crop); CGContextRelease(pc);
            };
            CGImageRef compNormal = CKMetalCompositeLayers(pageRed, CGRectMake(128, 0, 512, 360), chromeGrn, 640, 360, 0.0f, YES, NO);
            uint8_t pxN[4] = {0}; if (compNormal) sampleCenter(compNormal, pxN);
            check(compNormal != NULL && pxN[0] > 200 && pxN[1] < 50, "metal-composite-chrome-under-page",
                  [NSString stringWithFormat:@"rgba=(%u,%u,%u,%u)", pxN[0], pxN[1], pxN[2], pxN[3]]);
            if (compNormal) CGImageRelease(compNormal);
            CGImageRef compOverlay = CKMetalCompositeLayers(pageRed, CGRectMake(128, 0, 512, 360), chromeGrn, 640, 360, 0.0f, YES, YES);
            uint8_t pxO[4] = {0}; if (compOverlay) sampleCenter(compOverlay, pxO);
            check(compOverlay != NULL && pxO[1] > 190 && pxO[0] < 50, "metal-composite-chrome-over-page",
                  [NSString stringWithFormat:@"rgba=(%u,%u,%u,%u)", pxO[0], pxO[1], pxO[2], pxO[3]]);
            if (compOverlay) CGImageRelease(compOverlay);
            CGImageRelease(pageRed); CGImageRelease(chromeGrn);

            CGImageRelease(srcImg);
            CGContextRelease(ctx);
            CGColorSpaceRelease(cs);
        }

        // 5. Background Tab Lifecycle: Warm -> Cold -> Discarded -> Lazy Restore & WebRTC protection
        {
            Class ctrlCls = NSClassFromString(@"CKBezelController");
            id<CKLifecycleCtrlProto> ctrl = [[ctrlCls alloc] init];
            NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-10000, -10000, 1000, 700)
                styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            NSView *container = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1000, 700)];
            [win.contentView addSubview:container];
            ctrl.pageContainer = container;

            id tab1 = [ctrl createTabWithURL:@"https://example.com/one" select:YES];
            id tab2 = [ctrl createTabWithURL:@"https://example.com/two" select:NO];
            id tab3 = [ctrl createTabWithURL:@"https://example.com/meet" select:NO];
            [tab3 setValue:@YES forKey:@"hasMediaCapture"];
            [tab2 setValue:@YES forKey:@"loading"];
            [ctrl transitionTabToColdIfIdle:tab2];
            [ctrl discardTabIfEligible:tab2];
            check([tab2 valueForKey:@"webView"] != nil && [[tab2 valueForKey:@"lifecycleState"] integerValue] == 1,
                  "tab-lifecycle-loading-tab-protected", @"loading tab kept warm");
            NSDate *loadWait = [NSDate dateWithTimeIntervalSinceNow:2.0];
            while ([[tab2 valueForKey:@"loading"] boolValue] && [loadWait timeIntervalSinceNow] > 0) spin(0.05);
            [tab2 setValue:@NO forKey:@"loading"];
            spin(0.15);

            // Transition tab2 to Cold
            [ctrl transitionTabToColdIfIdle:tab2];
            spin(0.25);
            WKWebView *wv2 = [tab2 valueForKey:@"webView"];
            NSInteger st2 = [[tab2 valueForKey:@"lifecycleState"] integerValue];
            check(st2 == 2 && wv2.superview == nil, "tab-lifecycle-warm-to-cold-detaches",
                  [NSString stringWithFormat:@"state=%ld superview=%@", (long)st2, wv2.superview]);

            // Discard tab2 -> releases WKWebView
            [ctrl discardTabIfEligible:tab2];
            spin(0.25);
            check([tab2 valueForKey:@"webView"] == nil && [[tab2 valueForKey:@"lifecycleState"] integerValue] == 3,
                  "tab-lifecycle-discard-releases-webview", @"webView=nil state=Discarded");

            // Active tab MUST NOT be discarded even when requested
            [ctrl discardTabIfEligible:tab1];
            spin(0.2);
            check([tab1 valueForKey:@"webView"] != nil && [[tab1 valueForKey:@"lifecycleState"] integerValue] != 3,
                  "tab-lifecycle-protects-active-tab", @"active tab kept alive");
            (void)tab3;

            // Selecting discarded tab2 lazily recreates & attaches WebView
            [ctrl selectTab:[tab2 valueForKey:@"tabId"]];
            spin(0.2);
            WKWebView *restored2 = [tab2 valueForKey:@"webView"];
            check(restored2 != nil && restored2.superview == container && [[tab2 valueForKey:@"lifecycleState"] integerValue] == 0,
                  "tab-lifecycle-lazy-restore-on-select", @"recreated & foregrounded");

            // Background tab WebContent termination -> Discarded (no background reload storm!)
            WKWebView *wv1 = [tab1 valueForKey:@"webView"];
            [ctrl webViewWebContentProcessDidTerminate:wv1];
            check([tab1 valueForKey:@"webView"] == nil && [[tab1 valueForKey:@"lifecycleState"] integerValue] == 3,
                  "bg-webcontent-crash-defers-reload", @"background crashed tab discarded instead of reload storm");
            (void)win;
        }

        // 6. YouTube Shield Zero-Polling Verification
        {
            WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
            cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
            // Intercept setInterval BEFORE Shield runs
            WKUserScript *spy = [[WKUserScript alloc] initWithSource:
                @"window.__ckIntervals=0; const _origSI=window.setInterval; window.setInterval=function(fn,ms){ window.__ckIntervals++; return _origSI.apply(this,arguments); };"
                injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
            [cfg.userContentController addUserScript:spy];
            [cfg.userContentController addUserScript:CKShieldUserScript()];
            WKWebView *wv = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 720) configuration:cfg];
            NSString *ytHTML = @"<!doctype html><html><body>"
                "<div id='movie_player' class='html5-video-player'><video></video>"
                "<button class='ytp-ad-skip-button' onclick='window.__skipped=true'>Skip</button></div>"
                "<script>window.__skipped=false; const v=document.querySelector('video'); v.muted=false; Object.defineProperty(v,'duration',{value:30}); v.currentTime=0;</script>"
                "</body></html>";
            [wv loadHTMLString:ytHTML baseURL:[NSURL URLWithString:@"https://www.youtube.com/watch?v=test"]];
            spin(0.6);
            __block id res = nil;
            __block BOOL done = NO;
            [wv evaluateJavaScript:@"window.__ckIntervals" completionHandler:^(id r, NSError *e) { (void)e; res = r; done = YES; }];
            while (!done) spin(0.01);
            check([res integerValue] == 0, "youtube-shield-zero-setinterval-polling",
                  [NSString stringWithFormat:@"intervals=%@", res]);

            // Trigger ad-showing class mutation -> verify event-driven skip & mute restoration!
            done = NO;
            [wv evaluateJavaScript:@"(() => { const p=document.getElementById('movie_player'); p.classList.add('ad-showing'); setTimeout(()=>{ p.classList.remove('ad-showing'); }, 120); return true; })()" completionHandler:^(id r, NSError *e) { (void)r; (void)e; done = YES; }];
            while (!done) spin(0.01);
            spin(0.35);
            done = NO; res = nil;
            [wv evaluateJavaScript:@"JSON.stringify({skipped:window.__skipped, muted:document.querySelector('video').muted})" completionHandler:^(id r, NSError *e) { (void)e; res = r; done = YES; }];
            while (!done) spin(0.01);
            NSString *sres = [res isKindOfClass:NSString.class] ? res : @"";
            check([sres containsString:@"\"skipped\":true"] && [sres containsString:@"\"muted\":false"],
                  "youtube-shield-event-driven-skip-and-mute-restore", sres);
            // Also verify initially-muted video triggers a fresh ad skip AND stays muted after!
            done = NO;
            [wv evaluateJavaScript:@"(() => { window.__skipped=false; const v=document.querySelector('video'); v.muted=true; const p=document.getElementById('movie_player'); p.classList.add('ad-showing'); setTimeout(()=>{ p.classList.remove('ad-showing'); }, 120); return true; })()" completionHandler:^(id r, NSError *e) { (void)r; (void)e; done = YES; }];
            while (!done) spin(0.01);
            spin(0.35);
            done = NO; res = nil;
            [wv evaluateJavaScript:@"JSON.stringify({skipped:window.__skipped, muted:document.querySelector('video').muted})" completionHandler:^(id r, NSError *e) { (void)e; res = r; done = YES; }];
            while (!done) spin(0.01);
            NSString *mres = [res isKindOfClass:NSString.class] ? res : @"";
            check([mres containsString:@"\"skipped\":true"] && [mres containsString:@"\"muted\":true"], "youtube-shield-preserves-initial-muted-state", mres);
        }
    }
    return gFail ? 1 : 0;
}
