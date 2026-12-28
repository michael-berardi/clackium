// Regression test: Smart Dark Mode boot MutationObserver must never enter a
// synchronous microtask loop when a page declares dark mode mid-parse.
// Build & run:
//   clang -fobjc-arc -framework Cocoa -framework WebKit \
//     tests/darkmode_boot_loop_test.m desktop/native/clackium_darkmode.m -o "$TMPDIR/ck_dm_test"
//   "$TMPDIR/ck_dm_test"

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

extern WKUserScript *CKDarkModeUserScriptWithConfig(BOOL globalEnabled, NSSet<NSString *> * _Nullable disabledHosts, NSSet<NSString *> * _Nullable knownNativeHosts);

@interface CKTestNavDelegate : NSObject <WKNavigationDelegate>
@property(nonatomic) BOOL finished;
@property(nonatomic, copy) NSString *errorText;
@end

@implementation CKTestNavDelegate
- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)nav {
    (void)wv; (void)nav;
    self.finished = YES;
}
- (void)webView:(WKWebView *)wv didFailNavigation:(WKNavigation *)nav withError:(NSError *)error {
    (void)wv; (void)nav;
    self.errorText = error.localizedDescription ?: @"navigation failed";
    self.finished = YES;
}
- (void)webView:(WKWebView *)wv didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)error {
    (void)wv; (void)nav;
    self.errorText = error.localizedDescription ?: @"provisional navigation failed";
    self.finished = YES;
}
@end

static int runCase(NSString *name, NSString *html, BOOL expectNative) {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    [cfg.userContentController addUserScript:CKDarkModeUserScriptWithConfig(YES, nil, nil)];
    WKWebView *wv = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 800) configuration:cfg];
    CKTestNavDelegate *del = [CKTestNavDelegate new];
    wv.navigationDelegate = del;

    [wv loadHTMLString:html baseURL:[NSURL URLWithString:@"https://example.test/search?q=test"]];
    NSDate *start = [NSDate date];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4.0];
    while (!del.finished && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    double ms = -[start timeIntervalSinceNow] * 1000.0;
    if (!del.finished) {
        fprintf(stderr, "FAIL [%s]: timed out after %.0f ms (MutationObserver loop)\n", name.UTF8String, ms);
        return 1;
    }
    if (del.errorText) {
        fprintf(stderr, "FAIL [%s]: %s\n", name.UTF8String, del.errorText.UTF8String);
        return 1;
    }

    NSDate *settle = [NSDate dateWithTimeIntervalSinceNow:0.08];
    while ([settle timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }

    __block BOOL evalDone = NO;
    __block NSDictionary *resDict = nil;
    __block NSError *evalErr = nil;
    // Read immediately after each transition, before any delayed load retries.
    NSString *check = @"(() => {"
        "const dm = window.__clackiumDark, html = document.documentElement;"
        "const sample = () => {"
        "  const r = getComputedStyle(html), b = getComputedStyle(document.body);"
        "  return {state:dm.state, native:html.hasAttribute('data-clackium-native-dark'),"
        "    pre:!!document.getElementById('__clackium-dm-pre'),"
        "    visible:[r,b].every(s => +s.opacity === 1 && s.visibility === 'visible' && s.display !== 'none'),"
        "    root:r.backgroundColor, body:b.backgroundColor, ink:b.color};"
        "};"
        "const boot = sample(); dm.setEnabled(false); const off = sample(); dm.setEnabled(true);"
        "return {boot, off, on:sample(), textLen:document.body.innerText.trim().length};"
        "})()";
    [wv evaluateJavaScript:check
         completionHandler:^(id res, NSError *err) {
             if ([res isKindOfClass:NSDictionary.class]) resDict = (NSDictionary *)res;
             evalErr = err;
             evalDone = YES;
         }];
    NSDate *evalDeadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (!evalDone && [evalDeadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    if (!evalDone || evalErr || !resDict) {
        fprintf(stderr, "FAIL [%s]: JS eval failed (%s)\n", name.UTF8String, evalErr.localizedDescription.UTF8String ?: "timeout");
        return 1;
    }
    NSDictionary *boot = resDict[@"boot"], *off = resDict[@"off"], *on = resDict[@"on"];
    NSInteger textLen = [resDict[@"textLen"] integerValue];
    BOOL visible = YES;
    for (NSDictionary *sample in @[boot, off, on]) {
        visible &= [sample[@"visible"] boolValue] && ![sample[@"pre"] boolValue];
    }
    BOOL paint = expectNative
        ? [boot[@"root"] isEqual:off[@"root"]] && [boot[@"body"] isEqual:off[@"body"]] && [boot[@"ink"] isEqual:off[@"ink"]]
        : [boot[@"root"] isEqual:@"rgb(18, 19, 23)"] && [boot[@"body"] isEqual:@"rgb(18, 19, 23)"] &&
          [off[@"root"] isEqual:@"rgb(255, 255, 255)"] && [off[@"body"] isEqual:@"rgb(255, 255, 255)"] &&
          ![boot[@"ink"] isEqual:off[@"ink"]];
    if (textLen < 5 || !visible || !paint || ![boot isEqual:on] ||
        ![off[@"state"] isEqual:@"off"] || [off[@"native"] boolValue] ||
        [boot[@"native"] boolValue] != expectNative || ![boot[@"state"] isEqual:(expectNative ? @"native-dark" : @"themed")]) {
        fprintf(stderr, "FAIL [%s]: %s\n", name.UTF8String, resDict.description.UTF8String);
        return 1;
    }
    printf("PASS [%s] (%.0f ms, native=%d, textLen=%ld)\n", name.UTF8String, ms, expectNative, (long)textLen);
    return 0;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        int rc = 0;
        rc |= runCase(@"meta-color-scheme-dark",
                      @"<!doctype html><html><head><meta charset=utf-8><script>0</script><meta name='color-scheme' content='dark'><style>html,body{background:#202124;color:#e8eaed;min-height:100vh;margin:0}</style></head><body><main><h1>Search</h1><p>Results loaded</p></main></body></html>",
                      YES);
        rc |= runCase(@"meta-theme-color-dark",
                      @"<!doctype html><html><head><meta charset=utf-8><script>0</script><meta name='theme-color' content='#111214'><style>html,body{background:#111214;color:#eee;min-height:100vh;margin:0}</style></head><body><main><p>Dark theme color</p></main></body></html>",
                      YES);
        rc |= runCase(@"inline-dark-body-style",
                      @"<!doctype html><html><head><meta charset=utf-8><script>0</script><style>html,body{min-height:100vh;margin:0}</style></head><body style='background-color:#181a1f;color:#f1f3f5'><main><p>Inline dark body</p></main></body></html>",
                      YES);
        rc |= runCase(@"root-data-theme-dark",
                      @"<!doctype html><html data-theme='dark'><head><meta charset=utf-8><script>0</script><style>html,body{background:#121316;color:#eee;min-height:100vh;margin:0}</style></head><body><main><p>Data theme dark</p></main></body></html>",
                      YES);
        rc |= runCase(@"light-page-themed",
                      @"<!doctype html><html><head><meta charset=utf-8><script>0</script><style>html,body{background:#ffffff;color:#111111;min-height:100vh;margin:0}</style></head><body><main><p>Standard light page</p></main></body></html>",
                      NO);
        return rc;
    }
}
