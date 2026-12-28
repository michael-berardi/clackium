// A headless page must never reach the speakers, while its own audio keeps running.
// Build & run:
//   clang -fobjc-arc -Iplatform -framework Cocoa -framework WebKit -framework JavaScriptCore -framework Security \
//     tests/headless_mute_test.m desktop/native/clackium_shield.m -Idesktop/native -o "$TMPDIR/ck_mute_test" && "$TMPDIR/ck_mute_test"
// WebKit zeroes the output of a muted page after rendering it, so `_isPlayingAudio` stays true either way;
// the page's mute flag is what decides. Everything here plays at -80 dB, so the test itself cannot be heard.
#import "../platform/macos/clackium_webkit.m"

static void spin(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

static BOOL muted(CKSession *s) { return ([[s.web valueForKey:@"_mediaMutedState"] integerValue] & 1) != 0; }

static NSString *play(CKSession *s, NSString *origin) {
    [s.web loadHTMLString:@"<script>const c=new AudioContext(),o=c.createOscillator(),g=c.createGain();g.gain.value=.0001;o.connect(g).connect(c.destination);o.start();c.resume();</script>" baseURL:[NSURL URLWithString:origin]];
    spin(3);
    __block NSString *seen = @"no answer";
    [s.web evaluateJavaScript:@"c.state + ' ' + (c.currentTime > 1) + ' ' + !!window.__ckAudio" completionHandler:^(id v, NSError *e) { seen = v ? [v description] : [e localizedDescription]; }];
    spin(0.5);
    return seen;
}

int main(void) {
    @autoreleasepool {
        int bad = 0;
        for (int sound = 0; sound < 2; sound++) {
            if (sound) setenv("CLACKIUM_SOUND", "1", 1); else unsetenv("CLACKIUM_SOUND");
            CKSession *s = CKCreate();
            [s.window orderBack:nil];
            s.web.configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
            NSString *a = play(s, @"https://one.test/"), *b = play(s, @"https://two.test/");
            BOOL ok = muted(s) == !sound && [a isEqualToString:@"running true true"] && [b isEqualToString:a];
            printf("%s: muted=%d, page audio: %s, after moving to another site: %s: %s\n", sound ? "--sound" : "default", muted(s), a.UTF8String, b.UTF8String, ok ? "PASS" : "FAIL");
            bad += !ok;
            [s.window close];
        }
        return bad;
    }
}
