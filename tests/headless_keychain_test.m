// A headless page that stores a CryptoKey must never touch the login Keychain or show a dialog.
// clang -fobjc-arc -O2 -Iplatform -Idesktop/native -framework Cocoa -framework WebKit -framework Security \
//   -framework JavaScriptCore -framework ImageIO -framework UniformTypeIdentifiers -framework QuartzCore \
//   tests/headless_keychain_test.m desktop/native/clackium_shield.m -o "$TMPDIR/kc" && "$TMPDIR/kc"
#include "../platform/macos/clackium_webkit.m"
#import <objc/runtime.h>

static int failures, asked, keyBytes;
static void check(BOOL ok, const char *name) { printf("%s [%s]\n", ok ? "PASS" : "FAIL", name); if (!ok) failures++; }

static void (*realKey)(id, SEL, void (^)(NSData *));
static void countingKey(id self, SEL cmd, void (^done)(NSData *)) {
    asked++;
    realKey(self, cmd, ^(NSData *k) { keyBytes = (int)k.length; done(k); });
}

int main(void) {
    @autoreleasepool {
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        Method m = class_getInstanceMethod(CKStoreDelegate.class, @selector(webCryptoMasterKey:));
        realKey = (void *)method_setImplementation(m, (IMP)countingKey);

        CKSession *s = CKCreate();
        Boolean allowed = true;
        SecKeychainGetUserInteractionAllowed(&allowed);
        check(s != nil && !allowed, "dialogs-off");
        if (failures) return 1; // never go on to store a key while a dialog is possible
        [s.web loadHTMLString:@"<!doctype html><title>k</title>" baseURL:[NSURL URLWithString:@"https://keys.example/"]];
        CKSleep(800);
        __block id out = nil; __block BOOL done = NO;
        [s.web callAsyncJavaScript:
            @"const k=await crypto.subtle.generateKey({name:'AES-GCM',length:256},false,['encrypt','decrypt']);"
            "const db=await new Promise((ok,no)=>{const r=indexedDB.open('k',1);r.onupgradeneeded=()=>r.result.createObjectStore('s');r.onsuccess=()=>ok(r.result);r.onerror=()=>no(r.error)});"
            "await new Promise((ok,no)=>{const t=db.transaction('s','readwrite');t.objectStore('s').put(k,1);t.oncomplete=ok;t.onerror=()=>no(t.error)});"
            "const b=await new Promise((ok,no)=>{const r=db.transaction('s').objectStore('s').get(1);r.onsuccess=()=>ok(r.result);r.onerror=()=>no(r.error)});"
            "const iv=new Uint8Array(12),c=await crypto.subtle.encrypt({name:'AES-GCM',iv},k,new Uint8Array([7]));"
            "return new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM',iv},b,c))[0];"
            arguments:nil inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id v, NSError *e) {
                if (e) fprintf(stderr, "%s\n", e.description.UTF8String);
                out = v; done = YES;
            }];
        CKPump([NSDate dateWithTimeIntervalSinceNow:15], ^BOOL { return done; });
        check([out isEqual:@7], "stored-key-round-trips");
        check(asked > 0 && keyBytes == 16, "key-comes-from-the-process-not-the-keychain");
        CKDestroy(s);
    }
    return failures != 0;
}
