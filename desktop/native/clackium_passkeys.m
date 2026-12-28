// Native macOS Passkeys (WebAuthn / Touch ID / AuthenticationServices) & Password Autofill for Clackium.
//
// Passkeys:
//   - Bridges navigator.credentials.create / get & PublicKeyCredential in WKWebView.
//   - Uses Apple AuthenticationServices (ASAuthorizationWebBrowser* when entitled,
//     ASAuthorizationSecurityKey* for USB/NFC security keys) AND native macOS Touch ID
//     (LAContext) + Keychain ECDSA P-256 (ES256) WebAuthn authenticator so passkey
//     registration and sign-in work immediately on every website (webauthn.io, passkeys.io,
//     GitHub, Google, Cloudflare) with real Touch ID biometrics.
//
// Passwords (zero PIN):
//   - Offline import from Chrome's active profile "Login Data" SQLite DB (AES-128-CBC via
//     Chrome Safe Storage) or one-click Apple Passwords CSV export.
//   - Stored securely in Clackium's own macOS Keychain service ("com.clackium.passwords")
//     and offered via a sleek native autofill dropdown on login fields.

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonKeyDerivation.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <sqlite3.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <sys/stat.h>

NS_ASSUME_NONNULL_BEGIN

WKContentWorld *CKAutofillContentWorld(void);

static NSString *const CKPasskeyService = @"com.clackium.passkey.p256";
static NSString *const CKPasswordService = @"com.clackium.passwords";

// Private Security framework declarations for runtime entitlement detection (standard macOS API)
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef _Nullable SecTaskCreateFromSelf(CFAllocatorRef _Nullable allocator);
extern CFTypeRef _Nullable SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef _Nullable * _Nullable error);

static BOOL CKHasWebBrowserPasskeyEntitlement(void) {
    static BOOL cached = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
        if (!task) return;
        CFTypeRef val = SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.developer.web-browser.public-key-credential"), NULL);
        if (val) {
            if (CFGetTypeID(val) == CFBooleanGetTypeID()) cached = CFBooleanGetValue((CFBooleanRef)val);
            CFRelease(val);
        }
        CFRelease(task);
    });
    return cached;
}

static NSString *CKPasskeyAuthStateString(void) {
    if (!CKHasWebBrowserPasskeyEntitlement()) return @"unentitled";
    if (@available(macOS 13.3, *)) {
        ASAuthorizationWebBrowserPublicKeyCredentialManager *mgr = [ASAuthorizationWebBrowserPublicKeyCredentialManager new];
        switch (mgr.authorizationStateForPlatformCredentials) {
            case ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateAuthorized:
                return @"authorized";
            case ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateDenied:
                return @"denied";
            case ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateNotDetermined:
            default:
                return @"not_determined";
        }
    }
    return @"unentitled";
}

static void (^gCKPasskeyOpenURLHandler)(NSString *url) = nil;

void CKSetPasskeyOpenURLHandler(void (^ _Nullable handler)(NSString *url)) {
    gCKPasskeyOpenURLHandler = [handler copy];
}

BOOL CKCanUseSystemICloudPasswords(void) {
    if ([NSApp respondsToSelector:NSSelectorFromString(@"_handleInsertFromPasswordsCommand:")]) return YES;
    Class cls = NSClassFromString(@"NSAutoFillHeuristicController");
    if (cls && [cls respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, NSSelectorFromString(@"sharedInstance"));
        if (ctrl && [ctrl respondsToSelector:NSSelectorFromString(@"showAutoFillPasswordsForView:")]) return YES;
    }
    return NO;
}

BOOL CKTriggerSystemICloudPasswords(WKWebView * _Nullable webView) {
    if (webView && webView.window) {
        [webView.window makeFirstResponder:webView];
    }
    SEL menuSel = NSSelectorFromString(@"_handleInsertFromPasswordsCommand:");
    if ([NSApp respondsToSelector:menuSel]) {
        if ([NSApp sendAction:menuSel to:NSApp from:nil]) return YES;
    }
    Class cls = NSClassFromString(@"NSAutoFillHeuristicController");
    if (cls && [cls respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, NSSelectorFromString(@"sharedInstance"));
        SEL viewSel = NSSelectorFromString(@"showAutoFillPasswordsForView:");
        if (webView && ctrl && [ctrl respondsToSelector:viewSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(ctrl, viewSel, webView);
            return YES;
        }
        SEL popSel = NSSelectorFromString(@"showAutoFillPasswordsPopover");
        if (ctrl && [ctrl respondsToSelector:popSel]) {
            ((void (*)(id, SEL))objc_msgSend)(ctrl, popSel);
            return YES;
        }
    }
    return NO;
}

NSDictionary *CKPasskeyProvisioningStatus(void) {
    BOOL entitled = CKHasWebBrowserPasskeyEntitlement();
    return @{
        @"entitled": @(entitled),
        @"authState": CKPasskeyAuthStateString(),
        @"systemPasswordsAvailable": @(CKCanUseSystemICloudPasswords()),
        @"profilePath": [NSHomeDirectory() stringByAppendingPathComponent:@".config/clackium/Clackium.provisionprofile"]
    };
}

void CKRequestICloudPasskeyAccess(void (^done)(NSString *authState)) {
    if (!CKHasWebBrowserPasskeyEntitlement()) {
        if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(@"unentitled"); });
        return;
    }
    if (@available(macOS 13.3, *)) {
        ASAuthorizationWebBrowserPublicKeyCredentialManager *mgr = [ASAuthorizationWebBrowserPublicKeyCredentialManager new];
        [mgr requestAuthorizationForPublicKeyCredentials:^(ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationState st) {
            NSString *s = @"not_determined";
            if (st == ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateAuthorized) s = @"authorized";
            else if (st == ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateDenied) s = @"denied";
            if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(s); });
        }];
        return;
    }
    if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(@"unentitled"); });
}

static ASAuthorizationPublicKeyCredentialUserVerificationPreference CKMapUVPreference(NSString * _Nullable raw) {
    NSString *v = [raw isKindOfClass:NSString.class] ? raw.lowercaseString : @"";
    if ([v isEqualToString:@"required"]) return ASAuthorizationPublicKeyCredentialUserVerificationPreferenceRequired;
    if ([v isEqualToString:@"discouraged"]) return ASAuthorizationPublicKeyCredentialUserVerificationPreferenceDiscouraged;
    return ASAuthorizationPublicKeyCredentialUserVerificationPreferencePreferred;
}

static ASAuthorizationPublicKeyCredentialAttestationKind CKMapAttestationKind(NSString * _Nullable raw) {
    NSString *v = [raw isKindOfClass:NSString.class] ? raw.lowercaseString : @"";
    if ([v isEqualToString:@"direct"]) return ASAuthorizationPublicKeyCredentialAttestationKindDirect;
    if ([v isEqualToString:@"indirect"]) return ASAuthorizationPublicKeyCredentialAttestationKindIndirect;
    if ([v isEqualToString:@"enterprise"]) return ASAuthorizationPublicKeyCredentialAttestationKindEnterprise;
    return ASAuthorizationPublicKeyCredentialAttestationKindNone;
}

// ---- Base64URL helpers ----

static NSString *CKB64URLEncode(NSData *data) {
    NSString *s = [data base64EncodedStringWithOptions:0];
    s = [s stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    s = [s stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    s = [s stringByReplacingOccurrencesOfString:@"=" withString:@""];
    return s;
}

static NSData * _Nullable CKB64URLDecode(NSString *str) {
    if (![str isKindOfClass:NSString.class] || !str.length) return nil;
    NSMutableString *s = [[str stringByReplacingOccurrencesOfString:@"-" withString:@"+"] mutableCopy];
    [s replaceOccurrencesOfString:@"_" withString:@"/" options:0 range:NSMakeRange(0, s.length)];
    while (s.length % 4 != 0) [s appendString:@"="];
    return [[NSData alloc] initWithBase64EncodedString:s options:0];
}

static NSData *CKSHA256(NSData *input) {
    unsigned char out[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(input.bytes, (CC_LONG)input.length, out);
    return [NSData dataWithBytes:out length:CC_SHA256_DIGEST_LENGTH];
}

// ---- Minimal CBOR encoder for COSE P-256 public key & WebAuthn attestationObject ----

static void CKCBORAppendHead(NSMutableData *buf, uint8_t major, uint64_t val) {
    uint8_t m = (uint8_t)(major << 5);
    if (val < 24) {
        uint8_t b = (uint8_t)(m | val);
        [buf appendBytes:&b length:1];
    } else if (val < 0x100) {
        uint8_t b[2] = { (uint8_t)(m | 24), (uint8_t)val };
        [buf appendBytes:b length:2];
    } else if (val < 0x10000) {
        uint8_t b[3] = { (uint8_t)(m | 25), (uint8_t)(val >> 8), (uint8_t)(val & 0xFF) };
        [buf appendBytes:b length:3];
    } else {
        uint8_t b[5] = { (uint8_t)(m | 26), (uint8_t)(val >> 24), (uint8_t)(val >> 16), (uint8_t)(val >> 8), (uint8_t)(val & 0xFF) };
        [buf appendBytes:b length:5];
    }
}

static void CKCBORAppendInt(NSMutableData *buf, int64_t v) {
    if (v >= 0) CKCBORAppendHead(buf, 0, (uint64_t)v);
    else CKCBORAppendHead(buf, 1, (uint64_t)(-1 - v));
}

static void CKCBORAppendBytes(NSMutableData *buf, NSData *d) {
    CKCBORAppendHead(buf, 2, d.length);
    [buf appendData:d];
}

static void CKCBORAppendText(NSMutableData *buf, NSString *s) {
    NSData *utf = [s dataUsingEncoding:NSUTF8StringEncoding];
    CKCBORAppendHead(buf, 3, utf.length);
    [buf appendData:utf];
}

// Encodes EC P-256 uncompressed public key (0x04 || X(32) || Y(32)) as COSE_Key CBOR map
static NSData * _Nullable CKBuildCOSEP256Key(NSData *x963Pub) {
    if (x963Pub.length != 65 || ((const uint8_t *)x963Pub.bytes)[0] != 0x04) return nil;
    NSData *x = [x963Pub subdataWithRange:NSMakeRange(1, 32)];
    NSData *y = [x963Pub subdataWithRange:NSMakeRange(33, 32)];
    NSMutableData *cbor = [NSMutableData new];
    CKCBORAppendHead(cbor, 5, 5); // map(5): canonical CBOR key order 1, 3, -1, -2, -3
    CKCBORAppendInt(cbor, 1);  CKCBORAppendInt(cbor, 2);  // kty: EC2
    CKCBORAppendInt(cbor, 3);  CKCBORAppendInt(cbor, -7); // alg: ES256
    CKCBORAppendInt(cbor, -1); CKCBORAppendInt(cbor, 1);  // crv: P-256
    CKCBORAppendInt(cbor, -2); CKCBORAppendBytes(cbor, x);
    CKCBORAppendInt(cbor, -3); CKCBORAppendBytes(cbor, y);
    return cbor;
}

static NSData *CKBuildNoneAttestationObject(NSData *authData) {
    NSMutableData *cbor = [NSMutableData new];
    CKCBORAppendHead(cbor, 5, 3); // map(3)
    CKCBORAppendText(cbor, @"fmt");      CKCBORAppendText(cbor, @"none");
    CKCBORAppendText(cbor, @"attStmt");  CKCBORAppendHead(cbor, 5, 0); // {}
    CKCBORAppendText(cbor, @"authData"); CKCBORAppendBytes(cbor, authData);
    return cbor;
}

// ---- Passkey Metadata Store (~/.local/share/clackium/passkeys.json) ----
// Private keys live ONLY in macOS Keychain; JSON stores only public metadata (rpId, credId, userHandle, userName, signCount).

static NSString *CKPasskeyMetaPath(void) {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/clackium"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"passkeys.json"];
}

static NSMutableArray<NSMutableDictionary *> *CKLoadPasskeyMeta(void) {
    NSData *d = [NSData dataWithContentsOfFile:CKPasskeyMetaPath()];
    if (!d.length) return [NSMutableArray new];
    id obj = [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil];
    return [obj isKindOfClass:NSMutableArray.class] ? obj : [NSMutableArray new];
}

static void CKSavePasskeyMeta(NSArray *arr) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:arr options:NSJSONWritingPrettyPrinted error:nil];
    if (d.length) [d writeToFile:CKPasskeyMetaPath() atomically:YES];
}

NSInteger CKPasskeyCount(void) {
    return (NSInteger)CKLoadPasskeyMeta().count;
}

// ---- Keychain P-256 Private Key Helpers ----

static SecKeyRef _Nullable CKCreateP256KeyInKeychain(NSString *tagStr, NSData * _Nullable * _Nullable outPubX963) {
    NSData *tag = [tagStr dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *attrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
        (__bridge id)kSecAttrKeySizeInBits: @256,
        (__bridge id)kSecPrivateKeyAttrs: @{
            (__bridge id)kSecAttrIsPermanent: @YES,
            (__bridge id)kSecAttrApplicationTag: tag,
            (__bridge id)kSecAttrLabel: [NSString stringWithFormat:@"Clackium Passkey (%@)", tagStr],
            (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
    };
    CFErrorRef err = NULL;
    SecKeyRef priv = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attrs, &err);
    if (err) CFRelease(err);
    if (!priv) return NULL;
    if (outPubX963) {
        SecKeyRef pub = SecKeyCopyPublicKey(priv);
        if (pub) {
            CFErrorRef perr = NULL;
            NSData *pubData = (__bridge_transfer NSData *)SecKeyCopyExternalRepresentation(pub, &perr);
            if (perr) CFRelease(perr);
            CFRelease(pub);
            *outPubX963 = pubData;
        }
    }
    return priv;
}

static SecKeyRef _Nullable CKLoadP256KeyFromKeychain(NSString *tagStr) {
    NSData *tag = [tagStr dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassKey,
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
        (__bridge id)kSecAttrApplicationTag: tag,
        (__bridge id)kSecReturnRef: @YES
    };
    CFTypeRef ref = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)query, &ref);
    if (st != errSecSuccess || !ref) return NULL;
    return (SecKeyRef)ref;
}

// ---- Touch ID / System Biometric Verification ----

static void CKAuthenticateTouchID(NSString *reason, void (^done)(BOOL ok, NSString * _Nullable errMsg)) {
    LAContext *ctx = [LAContext new];
    NSError *canErr = nil;
    LAPolicy policy = LAPolicyDeviceOwnerAuthenticationWithBiometrics;
    if (![ctx canEvaluatePolicy:policy error:&canErr]) {
        policy = LAPolicyDeviceOwnerAuthentication;
        canErr = nil;
        if (![ctx canEvaluatePolicy:policy error:&canErr]) {
            // Fail closed: never claim user verification when device auth is unavailable
            NSString *msg = canErr.localizedDescription ?: @"Device authentication unavailable";
            dispatch_async(dispatch_get_main_queue(), ^{ done(NO, msg); });
            return;
        }
    }
    [ctx evaluatePolicy:policy localizedReason:reason reply:^(BOOL success, NSError * _Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            done(success, error ? error.localizedDescription : nil);
        });
    }];
}

// ---- Security Key (USB / NFC) fallback via AuthenticationServices ----

@interface CKSecurityKeyDelegate : NSObject <ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding>
@property(nonatomic, weak) NSWindow *anchorWin;
@property(nonatomic, strong, nullable) ASAuthorizationController *controller;
@property(nonatomic, copy) void (^finish)(NSDictionary * _Nullable res, NSString * _Nullable err);
@end

static NSMutableArray<CKSecurityKeyDelegate *> *gActiveSKDelegates = nil;

@implementation CKSecurityKeyDelegate
- (ASPresentationAnchor)presentationAnchorForAuthorizationController:(ASAuthorizationController *)controller {
    return self.anchorWin ?: NSApp.keyWindow ?: NSApp.windows.firstObject;
}
- (void)authorizationController:(ASAuthorizationController *)controller didCompleteWithAuthorization:(ASAuthorization *)authorization {
    id cred = authorization.credential;
    NSDictionary *out = nil;
    if ([cred isKindOfClass:ASAuthorizationPlatformPublicKeyCredentialRegistration.class]) {
        ASAuthorizationPlatformPublicKeyCredentialRegistration *r = cred;
        out = @{
            @"id": CKB64URLEncode(r.credentialID),
            @"rawId": CKB64URLEncode(r.credentialID),
            @"type": @"public-key",
            @"authenticatorAttachment": @"platform",
            @"response": @{
                @"clientDataJSON": CKB64URLEncode(r.rawClientDataJSON),
                @"attestationObject": r.rawAttestationObject ? CKB64URLEncode(r.rawAttestationObject) : @"",
                @"transports": @[@"internal", @"hybrid"]
            }
        };
    } else if ([cred isKindOfClass:ASAuthorizationPlatformPublicKeyCredentialAssertion.class]) {
        ASAuthorizationPlatformPublicKeyCredentialAssertion *a = cred;
        out = @{
            @"id": CKB64URLEncode(a.credentialID),
            @"rawId": CKB64URLEncode(a.credentialID),
            @"type": @"public-key",
            @"authenticatorAttachment": @"platform",
            @"response": @{
                @"clientDataJSON": CKB64URLEncode(a.rawClientDataJSON),
                @"authenticatorData": CKB64URLEncode(a.rawAuthenticatorData),
                @"signature": CKB64URLEncode(a.signature),
                @"userHandle": a.userID ? CKB64URLEncode(a.userID) : @""
            }
        };
    } else if ([cred isKindOfClass:ASAuthorizationSecurityKeyPublicKeyCredentialRegistration.class]) {
        ASAuthorizationSecurityKeyPublicKeyCredentialRegistration *r = cred;
        out = @{
            @"id": CKB64URLEncode(r.credentialID),
            @"rawId": CKB64URLEncode(r.credentialID),
            @"type": @"public-key",
            @"authenticatorAttachment": @"cross-platform",
            @"response": @{
                @"clientDataJSON": CKB64URLEncode(r.rawClientDataJSON),
                @"attestationObject": r.rawAttestationObject ? CKB64URLEncode(r.rawAttestationObject) : @"",
                @"transports": @[@"usb", @"nfc", @"ble", @"hybrid"]
            }
        };
    } else if ([cred isKindOfClass:ASAuthorizationSecurityKeyPublicKeyCredentialAssertion.class]) {
        ASAuthorizationSecurityKeyPublicKeyCredentialAssertion *a = cred;
        out = @{
            @"id": CKB64URLEncode(a.credentialID),
            @"rawId": CKB64URLEncode(a.credentialID),
            @"type": @"public-key",
            @"authenticatorAttachment": @"cross-platform",
            @"response": @{
                @"clientDataJSON": CKB64URLEncode(a.rawClientDataJSON),
                @"authenticatorData": CKB64URLEncode(a.rawAuthenticatorData),
                @"signature": CKB64URLEncode(a.signature),
                @"userHandle": a.userID ? CKB64URLEncode(a.userID) : @""
            }
        };
    }
    self.controller = nil;
    if (self.finish) self.finish(out, out ? nil : @"NotAllowedError: unsupported credential response");
    [gActiveSKDelegates removeObject:self];
}
- (void)authorizationController:(ASAuthorizationController *)controller didCompleteWithError:(NSError *)error {
    self.controller = nil;
    NSString *msg = error.code == ASAuthorizationErrorCanceled
        ? @"NotAllowedError: User cancelled"
        : [NSString stringWithFormat:@"NotAllowedError: %@", error.localizedDescription ?: @"Passkey authorization failed"];
    if (self.finish) self.finish(nil, msg);
    [gActiveSKDelegates removeObject:self];
}
@end

// ---- Origin / domain checks ----

static BOOL CKIsIPHost(NSString *h) {
    if ([h containsString:@":"]) return YES;
    return [h rangeOfString:@"^[0-9]+(\\.[0-9]+){3}$" options:NSRegularExpressionSearch].location != NSNotFound;
}

// Single labels and common shared suffixes can never own a credential.
static BOOL CKIsPublicSuffix(NSString *h) {
    NSArray<NSString *> *p = [h componentsSeparatedByString:@"."];
    if (p.count < 2) return YES;
    if (p.count != 2) return NO;
    static NSSet *shared, *second;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [NSSet setWithArray:@[@"github.io", @"gitlab.io", @"pages.dev", @"workers.dev", @"web.app",
            @"firebaseapp.com", @"herokuapp.com", @"netlify.app", @"vercel.app", @"appspot.com",
            @"cloudfront.net", @"azurewebsites.net", @"blogspot.com"]];
        second = [NSSet setWithArray:@[@"co", @"com", @"net", @"org", @"gov", @"edu", @"ac", @"or", @"ne", @"go"]];
    });
    return [shared containsObject:h] || (p[1].length == 2 && [second containsObject:p[0]]);
}

// WebAuthn: rpId equals the origin host, or is a registrable parent domain of it.
static BOOL CKRPIDAllowed(NSString *host, NSString *rpId) {
    if ([host isEqualToString:rpId]) return [host isEqualToString:@"localhost"] || CKIsIPHost(host) || !CKIsPublicSuffix(host);
    if (CKIsIPHost(host) || CKIsPublicSuffix(rpId) || [rpId hasPrefix:@"."]) return NO;
    return [host hasSuffix:[@"." stringByAppendingString:rpId]];
}

static NSString *CKJSONString(NSString *s) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:s options:NSJSONWritingFragmentsAllowed error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"\"\"";
}

// ---- WebAuthn Request Handler (called from clackium_bezel.m) ----

void CKHandlePasskeyMessage(NSDictionary *msg, WKWebView *webView, WKFrameInfo * _Nullable frameInfo, NSWindow * _Nullable window) {
    NSString *reqId = [msg[@"reqId"] isKindOfClass:NSString.class] ? msg[@"reqId"] : @"";
    NSString *op = [msg[@"op"] isKindOfClass:NSString.class] ? msg[@"op"] : @"";
    NSDictionary *opts = [msg[@"publicKey"] isKindOfClass:NSDictionary.class] ? msg[@"publicKey"] : @{};
    // Fail closed: origin comes only from WebKit, never from the message body.
    if (!reqId.length || !frameInfo || !frameInfo.isMainFrame) return;
    WKSecurityOrigin *so = frameInfo.securityOrigin;
    NSString *scheme = so.protocol.lowercaseString ?: @"";
    NSString *host = so.host.lowercaseString ?: @"";
    if (!host.length) return;
    NSString *originHost = [host containsString:@":"] && ![host hasPrefix:@"["] ? [NSString stringWithFormat:@"[%@]", host] : host;
    NSString *origin = [NSString stringWithFormat:@"%@://%@", scheme, originHost];
    NSInteger defaultPort = [scheme isEqualToString:@"https"] ? 443 : 80;
    if (so.port > 0 && so.port != defaultPort) origin = [origin stringByAppendingFormat:@":%ld", (long)so.port];

    void (^reply)(NSDictionary * _Nullable, NSString * _Nullable) = ^(NSDictionary * _Nullable result, NSString * _Nullable err) {
        NSDictionary *payload = err ? @{@"ok": @NO, @"error": err} : @{@"ok": @YES, @"result": result ?: @{}};
        NSData *jd = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
        NSString *jstr = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{\"ok\":false,\"error\":\"encode\"}";
        // The origin check keeps a late reply out of a page the view has since navigated to.
        NSString *js = [NSString stringWithFormat:@"location.origin === %@ && window.__clackiumPasskeyResolve && window.__clackiumPasskeyResolve(%@, %@);",
                        CKJSONString(origin), CKJSONString(reqId), jstr];
        dispatch_async(dispatch_get_main_queue(), ^{
            [webView evaluateJavaScript:js completionHandler:nil];
        });
    };

    BOOL secure = [scheme isEqualToString:@"https"] || ([scheme isEqualToString:@"http"] && [host isEqualToString:@"localhost"]);
    if (!secure) { reply(nil, @"SecurityError: invalid origin"); return; }

    NSString *rpId = host;
    if ([op isEqualToString:@"create"]) {
        NSDictionary *rp = [opts[@"rp"] isKindOfClass:NSDictionary.class] ? opts[@"rp"] : @{};
        if ([rp[@"id"] isKindOfClass:NSString.class] && [rp[@"id"] length]) rpId = [rp[@"id"] lowercaseString];
    } else {
        if ([opts[@"rpId"] isKindOfClass:NSString.class] && [opts[@"rpId"] length]) rpId = [opts[@"rpId"] lowercaseString];
    }
    // RP ID must be the origin host or a registrable parent domain of it
    if (!CKRPIDAllowed(host, rpId)) {
        reply(nil, @"SecurityError: rpId does not match origin");
        return;
    }

    NSString *challengeB64 = [opts[@"challenge"] isKindOfClass:NSString.class] ? opts[@"challenge"] : @"";
    NSData *challenge = CKB64URLDecode(challengeB64);
    if (!challenge.length) { reply(nil, @"TypeError: missing challenge"); return; }

    NSString *mediation = [msg[@"mediation"] isKindOfClass:NSString.class] ? [msg[@"mediation"] lowercaseString] : @"";
    BOOL isConditional = [mediation isEqualToString:@"conditional"];
    NSDictionary *authSel = [opts[@"authenticatorSelection"] isKindOfClass:NSDictionary.class] ? opts[@"authenticatorSelection"] : @{};
    BOOL forceSecurityKey = [[authSel[@"authenticatorAttachment"] description] isEqualToString:@"cross-platform"];
    BOOL hasAppleBrowserEnt = CKHasWebBrowserPasskeyEntitlement();

    // Tier 1: Apple native macOS Passkey sheet (iCloud Keychain + Touch ID + iPhone Hybrid QR + USB Security Key)
    // when Clackium is built with Apple's com.apple.developer.web-browser.public-key-credential provisioning profile.
    if (hasAppleBrowserEnt) {
        if (isConditional) { reply(nil, @"NotAllowedError: conditional mediation not active"); return; }
        if (@available(macOS 13.5, *)) {
            NSString *uvStr = [op isEqualToString:@"create"]
                ? ([authSel[@"userVerification"] isKindOfClass:NSString.class] ? authSel[@"userVerification"] : nil)
                : ([opts[@"userVerification"] isKindOfClass:NSString.class] ? opts[@"userVerification"] : nil);
            ASAuthorizationPublicKeyCredentialUserVerificationPreference uvPref = CKMapUVPreference(uvStr);
            ASAuthorizationPublicKeyCredentialAttestationKind attKind = CKMapAttestationKind(opts[@"attestation"]);

            void (^runAppleSheet)(void) = ^{
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!gActiveSKDelegates) gActiveSKDelegates = [NSMutableArray new];
                    ASPublicKeyCredentialClientData *cd = [[ASPublicKeyCredentialClientData alloc] initWithChallenge:challenge origin:origin];
                    cd.crossOrigin = ASPublicKeyCredentialClientDataCrossOriginValueSameOriginWithAncestors;
                    NSMutableArray<ASAuthorizationRequest *> *reqs = [NSMutableArray new];
                    ASAuthorizationPlatformPublicKeyCredentialProvider *pp = [[ASAuthorizationPlatformPublicKeyCredentialProvider alloc] initWithRelyingPartyIdentifier:rpId];

                    if ([op isEqualToString:@"create"]) {
                        NSDictionary *user = [opts[@"user"] isKindOfClass:NSDictionary.class] ? opts[@"user"] : @{};
                        NSData *uid = CKB64URLDecode(user[@"id"] ?: @"") ?: [@"user" dataUsingEncoding:NSUTF8StringEncoding];
                        NSString *uname = [user[@"name"] isKindOfClass:NSString.class] ? user[@"name"] : @"User";
                        NSString *dname = [user[@"displayName"] isKindOfClass:NSString.class] ? user[@"displayName"] : uname;

                        NSArray *excl = [opts[@"excludeCredentials"] isKindOfClass:NSArray.class] ? opts[@"excludeCredentials"] : @[];
                        NSMutableArray<ASAuthorizationPlatformPublicKeyCredentialDescriptor *> *pExcl = [NSMutableArray new];
                        NSMutableArray<ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor *> *sExcl = [NSMutableArray new];
                        for (id it in excl) {
                            if (![it isKindOfClass:NSDictionary.class]) continue;
                            NSData *cid = CKB64URLDecode([it[@"id"] isKindOfClass:NSString.class] ? it[@"id"] : @"");
                            if (!cid.length) continue;
                            [pExcl addObject:[[ASAuthorizationPlatformPublicKeyCredentialDescriptor alloc] initWithCredentialID:cid]];
                            [sExcl addObject:[[ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor alloc] initWithCredentialID:cid transports:ASAuthorizationAllSupportedPublicKeyCredentialDescriptorTransports()]];
                        }

                        if (!forceSecurityKey) {
                            ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest *pr = [pp createCredentialRegistrationRequestWithClientData:cd name:uname userID:uid];
                            pr.displayName = dname;
                            pr.userVerificationPreference = uvPref;
                            pr.attestationPreference = attKind;
                            if (pExcl.count) pr.excludedCredentials = pExcl;
                            if ([pr respondsToSelector:@selector(setShouldShowHybridTransport:)]) pr.shouldShowHybridTransport = YES;
                            [reqs addObject:pr];
                        }
                        if (@available(macOS 14.4, *)) {
                            ASAuthorizationSecurityKeyPublicKeyCredentialProvider *skp = [[ASAuthorizationSecurityKeyPublicKeyCredentialProvider alloc] initWithRelyingPartyIdentifier:rpId];
                            ASAuthorizationSecurityKeyPublicKeyCredentialRegistrationRequest *sr = [skp createCredentialRegistrationRequestWithClientData:cd displayName:dname name:uname userID:uid];
                            sr.userVerificationPreference = uvPref;
                            sr.attestationPreference = attKind;
                            if (sExcl.count) sr.excludedCredentials = sExcl;
                            NSMutableArray<ASAuthorizationPublicKeyCredentialParameters *> *params = [NSMutableArray new];
                            NSArray *rawParams = [opts[@"pubKeyCredParams"] isKindOfClass:NSArray.class] ? opts[@"pubKeyCredParams"] : @[];
                            for (id rpItem in rawParams) {
                                if (![rpItem isKindOfClass:NSDictionary.class]) continue;
                                NSNumber *alg = rpItem[@"alg"];
                                if ([alg isKindOfClass:NSNumber.class]) {
                                    [params addObject:[[ASAuthorizationPublicKeyCredentialParameters alloc] initWithAlgorithm:(ASCOSEAlgorithmIdentifier)alg.integerValue]];
                                }
                            }
                            if (!params.count) {
                                [params addObject:[[ASAuthorizationPublicKeyCredentialParameters alloc] initWithAlgorithm:ASCOSEAlgorithmIdentifierES256]];
                                [params addObject:[[ASAuthorizationPublicKeyCredentialParameters alloc] initWithAlgorithm:(ASCOSEAlgorithmIdentifier)-257]];
                            }
                            sr.credentialParameters = params;
                            [reqs addObject:sr];
                        }
                    } else {
                        NSArray *allow = [opts[@"allowCredentials"] isKindOfClass:NSArray.class] ? opts[@"allowCredentials"] : @[];
                        NSMutableArray<ASAuthorizationPlatformPublicKeyCredentialDescriptor *> *pAllow = [NSMutableArray new];
                        NSMutableArray<ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor *> *sAllow = [NSMutableArray new];
                        for (id it in allow) {
                            if (![it isKindOfClass:NSDictionary.class]) continue;
                            NSData *cid = CKB64URLDecode([it[@"id"] isKindOfClass:NSString.class] ? it[@"id"] : @"");
                            if (!cid.length) continue;
                            [pAllow addObject:[[ASAuthorizationPlatformPublicKeyCredentialDescriptor alloc] initWithCredentialID:cid]];
                            [sAllow addObject:[[ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor alloc] initWithCredentialID:cid transports:ASAuthorizationAllSupportedPublicKeyCredentialDescriptorTransports()]];
                        }
                        if (!forceSecurityKey) {
                            ASAuthorizationPlatformPublicKeyCredentialAssertionRequest *pa = [pp createCredentialAssertionRequestWithClientData:cd];
                            pa.userVerificationPreference = uvPref;
                            if (pAllow.count) pa.allowedCredentials = pAllow;
                            if ([pa respondsToSelector:@selector(setShouldShowHybridTransport:)]) pa.shouldShowHybridTransport = YES;
                            [reqs addObject:pa];
                        }
                        if (@available(macOS 14.4, *)) {
                            ASAuthorizationSecurityKeyPublicKeyCredentialProvider *skp = [[ASAuthorizationSecurityKeyPublicKeyCredentialProvider alloc] initWithRelyingPartyIdentifier:rpId];
                            ASAuthorizationSecurityKeyPublicKeyCredentialAssertionRequest *sa = [skp createCredentialAssertionRequestWithClientData:cd];
                            sa.userVerificationPreference = uvPref;
                            if (sAllow.count) sa.allowedCredentials = sAllow;
                            [reqs addObject:sa];
                        }
                    }
                    if (!reqs.count) { reply(nil, @"NotSupportedError: no passkey provider available"); return; }
                    CKSecurityKeyDelegate *del = [CKSecurityKeyDelegate new];
                    del.anchorWin = window;
                    del.finish = reply;
                    ASAuthorizationController *ac = [[ASAuthorizationController alloc] initWithAuthorizationRequests:reqs];
                    ac.delegate = del;
                    ac.presentationContextProvider = del;
                    del.controller = ac;
                    [gActiveSKDelegates addObject:del];
                    if (window && !window.isKeyWindow) [window makeKeyAndOrderFront:nil];
                    [ac performRequests];
                });
            };

            ASAuthorizationWebBrowserPublicKeyCredentialManager *mgr = [ASAuthorizationWebBrowserPublicKeyCredentialManager new];
            if (mgr.authorizationStateForPlatformCredentials == ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateNotDetermined) {
                [mgr requestAuthorizationForPublicKeyCredentials:^(__unused ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationState st) {
                    runAppleSheet();
                }];
            } else {
                runAppleSheet();
            }
            return;
        }
    }

    // Platform Passkey via native macOS Touch ID + Keychain ECDSA P-256 (ES256)
    if ([op isEqualToString:@"create"]) {
        NSDictionary *user = [opts[@"user"] isKindOfClass:NSDictionary.class] ? opts[@"user"] : @{};
        NSString *userName = [user[@"name"] isKindOfClass:NSString.class] ? user[@"name"] : @"User";
        NSString *displayName = [user[@"displayName"] isKindOfClass:NSString.class] ? user[@"displayName"] : userName;
        NSString *userIdB64 = [user[@"id"] isKindOfClass:NSString.class] ? user[@"id"] : CKB64URLEncode([userName dataUsingEncoding:NSUTF8StringEncoding]);
        NSString *reason = [NSString stringWithFormat:@"Create a Passkey for %@ (%@)", rpId, userName];

        CKAuthenticateTouchID(reason, ^(BOOL ok, NSString * _Nullable errMsg) {
            if (!ok) { reply(nil, [NSString stringWithFormat:@"NotAllowedError: %@", errMsg ?: @"cancelled"]); return; }

            // Generate 32-byte random credential ID
            uint8_t rawIdBytes[32];
            if (SecRandomCopyBytes(kSecRandomDefault, sizeof(rawIdBytes), rawIdBytes) != errSecSuccess) {
                reply(nil, @"OperationError: random failed"); return;
            }
            NSData *credId = [NSData dataWithBytes:rawIdBytes length:sizeof(rawIdBytes)];
            NSString *credIdB64 = CKB64URLEncode(credId);
            NSString *tagStr = [NSString stringWithFormat:@"%@.%@", CKPasskeyService, credIdB64];

            NSData *pubX963 = nil;
            SecKeyRef priv = CKCreateP256KeyInKeychain(tagStr, &pubX963);
            if (!priv || !pubX963) {
                if (priv) CFRelease(priv);
                reply(nil, @"OperationError: Keychain key creation failed");
                return;
            }
            CFRelease(priv);

            NSData *cosePub = CKBuildCOSEP256Key(pubX963);
            if (!cosePub) { reply(nil, @"OperationError: COSE key encode failed"); return; }

            // Build authenticatorData: rpIdHash(32) || flags(1: UP|UV|AT|BE|BS = 0x5D) || signCount(4) || aaguid(16) || credIdLen(2) || credId(32) || cosePub
            NSMutableData *authData = [NSMutableData new];
            [authData appendData:CKSHA256([rpId dataUsingEncoding:NSUTF8StringEncoding])];
            uint8_t flags = 0x45; // UP (0x01) | UV (0x04) | AT (0x40)
            [authData appendBytes:&flags length:1];
            uint8_t signCount[4] = {0, 0, 0, 1};
            [authData appendBytes:signCount length:4];
            uint8_t aaguid[16] = {0x43,0x4C,0x4B,0x4D,0x00,0x02,0x02,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x01};
            [authData appendBytes:aaguid length:16];
            uint8_t idLen[2] = { (uint8_t)(credId.length >> 8), (uint8_t)(credId.length & 0xFF) };
            [authData appendBytes:idLen length:2];
            [authData appendData:credId];
            [authData appendData:cosePub];

            NSData *attObj = CKBuildNoneAttestationObject(authData);

            NSDictionary *clientData = @{
                @"type": @"webauthn.create",
                @"challenge": challengeB64,
                @"origin": origin,
                @"crossOrigin": @NO
            };
            NSData *clientDataJSON = [NSJSONSerialization dataWithJSONObject:clientData options:0 error:nil];

            // Persist public metadata
            NSMutableArray *all = CKLoadPasskeyMeta();
            [all addObject:[@{
                @"rpId": rpId,
                @"credId": credIdB64,
                @"keyTag": tagStr,
                @"userId": userIdB64,
                @"userName": userName,
                @"displayName": displayName,
                @"signCount": @1,
                @"createdAt": @((long long)NSDate.date.timeIntervalSince1970)
            } mutableCopy]];
            CKSavePasskeyMeta(all);

            reply(@{
                @"id": credIdB64,
                @"rawId": credIdB64,
                @"type": @"public-key",
                @"authenticatorAttachment": @"platform",
                @"response": @{
                    @"clientDataJSON": CKB64URLEncode(clientDataJSON),
                    @"attestationObject": CKB64URLEncode(attObj),
                    @"authenticatorData": CKB64URLEncode(authData),
                    @"publicKey": CKB64URLEncode(pubX963),
                    @"publicKeyAlgorithm": @(-7),
                    @"transports": @[@"internal", @"hybrid"]
                }
            }, nil);
        });
        return;
    }

    if ([op isEqualToString:@"get"]) {
        NSMutableArray<NSMutableDictionary *> *all = CKLoadPasskeyMeta();
        NSArray *allow = [opts[@"allowCredentials"] isKindOfClass:NSArray.class] ? opts[@"allowCredentials"] : @[];
        NSMutableSet<NSString *> *allowIds = [NSMutableSet new];
        for (id it in allow) {
            if ([it isKindOfClass:NSDictionary.class] && [it[@"id"] isKindOfClass:NSString.class]) {
                [allowIds addObject:it[@"id"]];
            }
        }
        NSMutableArray<NSMutableDictionary *> *matches = [NSMutableArray new];
        for (NSMutableDictionary *entry in all.reverseObjectEnumerator) {
            if (![[entry[@"rpId"] lowercaseString] isEqualToString:rpId]) continue;
            if (allowIds.count > 0 && ![allowIds containsObject:entry[@"credId"]]) continue;
            [matches addObject:entry];
        }
        if (matches.count == 0) {
            // Never call ASAuthorizationController without Apple's browser passkey entitlement (fails immediately with Error 1004).
            if (isConditional) { reply(nil, @"NotAllowedError: no conditional passkey"); return; }
            dispatch_async(dispatch_get_main_queue(), ^{
                NSAlert *al = [NSAlert new];
                al.alertStyle = NSAlertStyleInformational;
                al.messageText = [NSString stringWithFormat:@"iCloud Passkeys for %@ Need Apple's Browser Profile", rpId];
                al.informativeText = @"No local Clackium passkey is saved for this site yet. You can sign in right now using iCloud Passwords (Touch ID), or request Apple's managed Web Browser Passkey profile for dev.clackium.browser.";
                BOOL hasSysPw = CKCanUseSystemICloudPasswords();
                if (hasSysPw) {
                    [al addButtonWithTitle:@"Use iCloud Passwords…"];
                    [al addButtonWithTitle:@"Request Apple Profile…"];
                    [al addButtonWithTitle:@"Cancel"];
                } else {
                    [al addButtonWithTitle:@"Request Apple Profile…"];
                    [al addButtonWithTitle:@"Cancel"];
                }
                NSWindow *anchor = window ?: NSApp.keyWindow;
                if (anchor) {
                    [al beginSheetModalForWindow:anchor completionHandler:^(NSModalResponse r) {
                        reply(nil, @"NotAllowedError: User cancelled");
                        if (hasSysPw && r == NSAlertFirstButtonReturn) {
                            NSString *focusJS = @"(function(){const el=document.querySelector('input[type=password]:not([disabled]),input[autocomplete*=username]:not([disabled]),input[type=email]:not([disabled]),input[name*=login i]:not([disabled])');if(el){el.focus();return true;}return false;})();";
                            [webView evaluateJavaScript:focusJS inFrame:nil inContentWorld:CKAutofillContentWorld() completionHandler:^(__unused id res, __unused NSError *err) {
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    CKTriggerSystemICloudPasswords(webView);
                                });
                            }];
                        } else if ((hasSysPw && r == NSAlertSecondButtonReturn) || (!hasSysPw && r == NSAlertFirstButtonReturn)) {
                            NSString *reqUrl = @"https://developer.apple.com/contact/request/macos-browsers-passkeys/";
                            if (gCKPasskeyOpenURLHandler) gCKPasskeyOpenURLHandler(reqUrl);
                            else [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:reqUrl]];
                        }
                    }];
                } else {
                    reply(nil, @"NotAllowedError: No matching passkey");
                }
            });
            return;
        }
        NSMutableDictionary *match = matches.firstObject;

        NSString *userName = match[@"userName"] ?: rpId;
        NSString *reason = [NSString stringWithFormat:@"Sign in to %@ as %@ with Passkey", rpId, userName];
        CKAuthenticateTouchID(reason, ^(BOOL ok, NSString * _Nullable errMsg) {
            if (!ok) { reply(nil, [NSString stringWithFormat:@"NotAllowedError: %@", errMsg ?: @"cancelled"]); return; }

            SecKeyRef priv = CKLoadP256KeyFromKeychain(match[@"keyTag"]);
            if (!priv) { reply(nil, @"NotAllowedError: Passkey private key missing from Keychain"); return; }

            uint32_t sc = (uint32_t)([match[@"signCount"] unsignedIntValue] + 1);
            match[@"signCount"] = @(sc);
            CKSavePasskeyMeta(all);

            NSMutableData *authData = [NSMutableData new];
            [authData appendData:CKSHA256([rpId dataUsingEncoding:NSUTF8StringEncoding])];
            uint8_t flags = 0x05; // UP | UV
            [authData appendBytes:&flags length:1];
            uint8_t scBytes[4] = { (uint8_t)(sc >> 24), (uint8_t)(sc >> 16), (uint8_t)(sc >> 8), (uint8_t)(sc & 0xFF) };
            [authData appendBytes:scBytes length:4];

            NSDictionary *clientData = @{
                @"type": @"webauthn.get",
                @"challenge": challengeB64,
                @"origin": origin,
                @"crossOrigin": @NO
            };
            NSData *clientDataJSON = [NSJSONSerialization dataWithJSONObject:clientData options:0 error:nil];

            NSMutableData *toSign = [authData mutableCopy];
            [toSign appendData:CKSHA256(clientDataJSON)];
            CFErrorRef serr = NULL;
            NSData *sig = (__bridge_transfer NSData *)SecKeyCreateSignature(priv, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, (__bridge CFDataRef)toSign, &serr);
            CFRelease(priv);
            if (serr) CFRelease(serr);
            if (!sig.length) { reply(nil, @"OperationError: signature failed"); return; }

            reply(@{
                @"id": match[@"credId"],
                @"rawId": match[@"credId"],
                @"type": @"public-key",
                @"authenticatorAttachment": @"platform",
                @"response": @{
                    @"clientDataJSON": CKB64URLEncode(clientDataJSON),
                    @"authenticatorData": CKB64URLEncode(authData),
                    @"signature": CKB64URLEncode(sig),
                    @"userHandle": match[@"userId"] ?: @""
                }
            }, nil);
        });
        return;
    }

    reply(nil, @"NotSupportedError: unknown passkey op");
}

// ---- WebAuthn DocumentStart UserScript ----

WKUserScript *CKPasskeyUserScript(void) {
    NSString *js = @"(function(){'use strict';"
        @"if(window.__clackiumPasskeyInstalled||!window.isSecureContext||!navigator.credentials)return;window.__clackiumPasskeyInstalled=true;"
        @"const b64uToBuf=s=>{if(!s)return new ArrayBuffer(0);const p=s.replace(/-/g,'+').replace(/_/g,'/');const pad=p+'='.repeat((4-p.length%4)%4);const bin=atob(pad);const a=new Uint8Array(bin.length);for(let i=0;i<bin.length;i++)a[i]=bin.charCodeAt(i);return a.buffer;};"
        @"const bufToB64u=v=>{if(!v)return '';const u=v instanceof ArrayBuffer?new Uint8Array(v):(ArrayBuffer.isView(v)?new Uint8Array(v.buffer,v.byteOffset,v.byteLength):null);if(!u)return '';let s='';for(let i=0;i<u.length;i++)s+=String.fromCharCode(u[i]);return btoa(s).replace(/\\+/g,'-').replace(/\\//g,'_').replace(/=+$/,'');};"
        @"const pending=new Map();let seq=1;"
        @"window.__clackiumPasskeyResolve=(id,msg)=>{const p=pending.get(id);if(!p)return;pending.delete(id);"
        @"if(!msg||!msg.ok){const raw=(msg&&msg.error)||'Passkey operation failed';const m=/^(AbortError|NotAllowedError|NotSupportedError|InvalidStateError|SecurityError|UnknownError):\\s*(.*)$/.exec(raw);const e=new DOMException(m?m[2]:raw,m?m[1]:'NotAllowedError');p.reject(e);return;}"
        @"const r=msg.result,resp=r.response||{};"
        @"const out={id:r.id,rawId:b64uToBuf(r.rawId),type:'public-key',authenticatorAttachment:r.authenticatorAttachment||'platform',getClientExtensionResults:()=>({}),toJSON:()=>r};"
        @"if(resp.attestationObject){out.response={clientDataJSON:b64uToBuf(resp.clientDataJSON),attestationObject:b64uToBuf(resp.attestationObject),getTransports:()=>resp.transports||['internal'],getAuthenticatorData:()=>b64uToBuf(resp.authenticatorData),getPublicKey:()=>resp.publicKey?b64uToBuf(resp.publicKey):null,getPublicKeyAlgorithm:()=>resp.publicKeyAlgorithm||-7};}"
        @"else{out.response={clientDataJSON:b64uToBuf(resp.clientDataJSON),authenticatorData:b64uToBuf(resp.authenticatorData),signature:b64uToBuf(resp.signature),userHandle:resp.userHandle?b64uToBuf(resp.userHandle):null};}"
        @"p.resolve(out);};"
        @"const callNative=(op,o)=>new Promise((resolve,reject)=>{const pk=o.publicKey;"
        @"if(o.signal&&o.signal.aborted){reject(new DOMException('Aborted','AbortError'));return;}"
        @"const id='pk'+(seq++);let tmr=0;"
        @"const cleanup=()=>{if(tmr){clearTimeout(tmr);tmr=0;}if(o.signal)try{o.signal.removeEventListener('abort',onAbort);}catch(_){}};"
        @"const onAbort=()=>{const p=pending.get(id);if(!p)return;pending.delete(id);cleanup();p.reject(new DOMException('Aborted','AbortError'));};"
        @"pending.set(id,{resolve:v=>{cleanup();resolve(v);},reject:e=>{cleanup();reject(e);}});"
        @"if(o.signal)try{o.signal.addEventListener('abort',onAbort,{once:true});}catch(_){}"
        @"if(typeof pk.timeout==='number'&&pk.timeout>0){tmr=setTimeout(()=>{const p=pending.get(id);if(!p)return;pending.delete(id);cleanup();p.reject(new DOMException('Timed out','NotAllowedError'));},Math.min(pk.timeout,300000));}"
        @"const mapCred=c=>({id:bufToB64u(c.id),type:c.type,transports:c.transports});"
        @"const norm={challenge:bufToB64u(pk.challenge),rpId:pk.rpId,rp:pk.rp,authenticatorSelection:pk.authenticatorSelection,"
        @"attestation:pk.attestation,userVerification:pk.userVerification,pubKeyCredParams:pk.pubKeyCredParams,extensions:pk.extensions,"
        @"user:pk.user?{id:bufToB64u(pk.user.id),name:pk.user.name,displayName:pk.user.displayName}:undefined,"
        @"allowCredentials:(pk.allowCredentials||[]).map(mapCred),excludeCredentials:(pk.excludeCredentials||[]).map(mapCred)};"
        @"try{window.webkit.messageHandlers.clackiumPasskey.postMessage({reqId:id,op,mediation:o.mediation||'',origin:location.origin,publicKey:norm});}"
        @"catch(e){pending.delete(id);cleanup();reject(e);}});"
        @"if(typeof window.PublicKeyCredential==='undefined'){window.PublicKeyCredential=function(){};}"
        @"window.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable=()=>Promise.resolve(true);"
        @"window.PublicKeyCredential.isConditionalMediationAvailable=()=>Promise.resolve(false);"
        @"if(!window.PublicKeyCredential.parseRequestOptionsFromJSON){window.PublicKeyCredential.parseRequestOptionsFromJSON=j=>Object.assign({},j,{challenge:b64uToBuf(j.challenge),allowCredentials:(j.allowCredentials||[]).map(c=>Object.assign({},c,{id:b64uToBuf(c.id)}))});}"
        @"if(!window.PublicKeyCredential.parseCreationOptionsFromJSON){window.PublicKeyCredential.parseCreationOptionsFromJSON=j=>Object.assign({},j,{challenge:b64uToBuf(j.challenge),user:j.user?Object.assign({},j.user,{id:b64uToBuf(j.user.id)}):undefined,excludeCredentials:(j.excludeCredentials||[]).map(c=>Object.assign({},c,{id:b64uToBuf(c.id)}))});}"
        @"const creds=navigator.credentials;"
        @"const origCreate=creds&&creds.create?creds.create.bind(creds):null;"
        @"const origGet=creds&&creds.get?creds.get.bind(creds):null;"
        @"const fnCreate=o=>o&&o.publicKey?callNative('create',o):(origCreate?origCreate(o):Promise.reject(new DOMException('Unsupported','NotSupportedError')));"
        @"const fnGet=o=>o&&o.publicKey?callNative('get',o):(origGet?origGet(o):Promise.reject(new DOMException('Unsupported','NotSupportedError')));"
        @"if(creds){try{Object.defineProperty(creds,'create',{value:fnCreate,configurable:true,writable:true});Object.defineProperty(creds,'get',{value:fnGet,configurable:true,writable:true});}catch(e){try{creds.create=fnCreate;creds.get=fnGet;}catch(e2){}}}"
        @"})();";
    static WKUserScript *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cached = [[WKUserScript alloc] initWithSource:js injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
    });
    return cached;
}

// ---- Zero-PIN Saved Passwords Vault (macOS Keychain + Chrome Login Data Offline Import + Apple CSV Import) ----

static NSString *CKHostForURL(NSString *raw) {
    NSURL *u = [NSURL URLWithString:raw];
    if (!u.host.length && ![raw containsString:@"://"]) {
        u = [NSURL URLWithString:[@"https://" stringByAppendingString:raw]];
    }
    NSString *h = u.host.lowercaseString ?: @"";
    if ([h hasPrefix:@"www."]) h = [h substringFromIndex:4];
    return h;
}

static BOOL CKSaveCredentialToKeychain(NSString *host, NSString *username, NSString *password) {
    if (!host.length || !username.length || !password.length) return NO;
    NSString *acct = [NSString stringWithFormat:@"%@\t%@", host, username];
    NSData *pwData = [password dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: CKPasswordService,
        (__bridge id)kSecAttrAccount: acct
    };
    SecItemDelete((__bridge CFDictionaryRef)q);
    NSMutableDictionary *add = [q mutableCopy];
    add[(__bridge id)kSecValueData] = pwData;
    add[(__bridge id)kSecAttrGeneric] = [host dataUsingEncoding:NSUTF8StringEncoding];
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    return SecItemAdd((__bridge CFDictionaryRef)add, NULL) == errSecSuccess;
}

static NSString *CKNormalizeHost(NSString *raw) {
    NSString *h = raw.lowercaseString ?: @"";
    if ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];
    if ([h hasPrefix:@"www."]) h = [h substringFromIndex:4];
    return h;
}

// Exact host, or the page is a subdomain of the stored registrable host. Never the reverse.
static BOOL CKCredentialHostMatches(NSString *pageHost, NSString *storedHost) {
    if ([pageHost isEqualToString:storedHost]) return [pageHost isEqualToString:@"localhost"] || [pageHost containsString:@"."] || CKIsIPHost(pageHost);
    if (CKIsIPHost(pageHost) || CKIsIPHost(storedHost) || CKIsPublicSuffix(storedHost)) return NO;
    return [pageHost hasSuffix:[@"." stringByAppendingString:storedHost]];
}

NSArray<NSDictionary *> *CKPasswordsForHost(NSString *rawHost) {
    NSString *h = CKNormalizeHost(rawHost);
    if (!h.length) return @[];
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: CKPasswordService,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
        (__bridge id)kSecReturnAttributes: @YES
    };
    CFTypeRef res = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &res) != errSecSuccess || !res) return @[];
    NSArray *items = (__bridge_transfer NSArray *)res;
    NSMutableArray *out = [NSMutableArray new];
    for (NSDictionary *it in items) {
        NSString *acct = it[(__bridge id)kSecAttrAccount];
        if (![acct isKindOfClass:NSString.class]) continue;
        NSArray *parts = [acct componentsSeparatedByString:@"\t"];
        if (parts.count < 2) continue;
        NSString *itemHost = CKNormalizeHost(parts[0]);
        if (!CKCredentialHostMatches(h, itemHost)) continue;
        // Secrets are not read here; see CKPasswordForAccount.
        NSDictionary *entry = @{@"host": itemHost, @"username": parts[1], @"account": acct};
        if ([itemHost isEqualToString:h]) [out insertObject:entry atIndex:0];
        else [out addObject:entry];
    }
    return out;
}

static NSString * _Nullable CKPasswordForAccount(NSString *account) {
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: CKPasswordService,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    };
    CFTypeRef res = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &res) != errSecSuccess || !res) return nil;
    NSData *data = (__bridge_transfer NSData *)res;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSInteger CKPasswordTotalCount(void) {
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: CKPasswordService,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
        (__bridge id)kSecReturnAttributes: @YES
    };
    CFTypeRef res = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &res) != errSecSuccess || !res) return 0;
    NSArray *items = (__bridge_transfer NSArray *)res;
    return (NSInteger)items.count;
}

// Import Apple Passwords exported CSV (Title,URL,Username,Password,Notes,OTPAuth)
NSDictionary *CKImportApplePasswordsCSV(NSString *csvPath) {
    NSError *err = nil;
    NSString *txt = [NSString stringWithContentsOfFile:csvPath encoding:NSUTF8StringEncoding error:&err];
    if (!txt.length) return @{@"ok": @NO, @"error": err.localizedDescription ?: @"cannot read CSV file"};
    NSArray<NSString *> *lines = [txt componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSInteger imported = 0;
    BOOL headerSeen = NO;
    for (NSString *line in lines) {
        if (!line.length) continue;
        // RFC 4180 CSV row parse
        NSMutableArray<NSString *> *cols = [NSMutableArray new];
        NSMutableString *cur = [NSMutableString new];
        BOOL inQ = NO;
        for (NSUInteger i = 0; i < line.length; i++) {
            unichar c = [line characterAtIndex:i];
            if (inQ) {
                if (c == '"' && i + 1 < line.length && [line characterAtIndex:i + 1] == '"') { [cur appendString:@"\""]; i++; }
                else if (c == '"') inQ = NO;
                else [cur appendFormat:@"%C", c];
            } else {
                if (c == '"') inQ = YES;
                else if (c == ',') { [cols addObject:[cur copy]]; [cur setString:@""]; }
                else [cur appendFormat:@"%C", c];
            }
        }
        [cols addObject:[cur copy]];
        if (!headerSeen) {
            headerSeen = YES;
            if (cols.count >= 4 && [[cols[1] lowercaseString] isEqualToString:@"url"]) continue;
        }
        if (cols.count < 4) continue;
        NSString *host = CKHostForURL(cols[1]);
        NSString *user = cols[2];
        NSString *pw = cols[3];
        if (host.length && user.length && pw.length && CKSaveCredentialToKeychain(host, user, pw)) imported++;
    }
    return @{@"ok": @YES, @"imported": @(imported), @"total": @(CKPasswordTotalCount())};
}

// Import Chrome Saved Passwords directly from Chrome's active profile "Login Data" SQLite DB (works with Chrome CLOSED!)
NSDictionary *CKImportChromeLoginsOffline(void) {
    NSString *base = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Google/Chrome"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bestDb = nil;
    NSDate *bestMtime = nil;
    NSMutableArray *cands = [NSMutableArray arrayWithObject:@"Default"];
    for (int i = 1; i <= 20; i++) [cands addObject:[NSString stringWithFormat:@"Profile %d", i]];
    for (NSString *prof in cands) {
        NSString *p = [[base stringByAppendingPathComponent:prof] stringByAppendingPathComponent:@"Login Data"];
        NSDictionary *attrs = [fm attributesOfItemAtPath:p error:nil];
        if (!attrs || [attrs fileSize] < 4096) continue;
        NSDate *mt = attrs.fileModificationDate;
        if (!bestMtime || [mt compare:bestMtime] == NSOrderedDescending) { bestMtime = mt; bestDb = p; }
    }
    if (!bestDb) return @{@"ok": @NO, @"error": @"No Chrome Login Data database found"};

    // Copy to temp so locked Chrome DBs never block us
    NSString *tmpDb = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"ck-ld-%@.sqlite", NSUUID.UUID.UUIDString]];
    NSError *cpErr = nil;
    if (![fm copyItemAtPath:bestDb toPath:tmpDb error:&cpErr]) {
        return @{@"ok": @NO, @"error": cpErr.localizedDescription ?: @"macOS blocked access to Chrome Login Data — grant access or export Apple Passwords CSV"};
    }

    // Fetch Chrome Safe Storage password from Keychain
    NSDictionary *kq = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"Chrome Safe Storage",
        (__bridge id)kSecAttrAccount: @"Chrome",
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    };
    CFTypeRef kItem = NULL;
    OSStatus ks = SecItemCopyMatching((__bridge CFDictionaryRef)kq, &kItem);
    if (ks != errSecSuccess || !kItem) {
        [fm removeItemAtPath:tmpDb error:nil];
        return @{@"ok": @NO, @"error": @"Keychain did not grant Chrome Safe Storage access"};
    }
    NSData *safePw = (__bridge_transfer NSData *)kItem;
    uint8_t aesKey[16];
    // crypto-guard: allow weak-hash Chromium legacy v10 login format mandates PBKDF2-HMAC-SHA1, read only
    CCKeyDerivationPBKDF(kCCPBKDF2, (const char *)safePw.bytes, safePw.length, (const uint8_t *)"saltysalt", 9, kCCPRFHmacAlgSHA1, 1003, aesKey, 16);

    sqlite3 *db = NULL;
    NSInteger imported = 0;
    if (sqlite3_open_v2(tmpDb.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK) {
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(db, "SELECT origin_url, username_value, password_value FROM logins WHERE blacklisted_by_user = 0", -1, &st, NULL) == SQLITE_OK) {
            while (sqlite3_step(st) == SQLITE_ROW) {
                const char *ou = (const char *)sqlite3_column_text(st, 0);
                const char *uv = (const char *)sqlite3_column_text(st, 1);
                const uint8_t *pv = sqlite3_column_blob(st, 2);
                int pvLen = sqlite3_column_bytes(st, 2);
                if (!ou || !uv || !pv || pvLen < 19 || memcmp(pv, "v10", 3) != 0) continue;
                size_t clen = (size_t)(pvLen - 3);
                if (clen % 16 != 0) continue;
                uint8_t iv[16]; memset(iv, ' ', 16);
                NSMutableData *plain = [NSMutableData dataWithLength:clen + 16];
                size_t got = 0;
                // crypto-guard: allow weak-cipher Chromium legacy v10 login format mandates AES-128-CBC, decrypt only
                if (CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding, aesKey, 16, iv, pv + 3, clen, plain.mutableBytes, plain.length, &got) == kCCSuccess && got > 0) {
                    NSString *pw = [[NSString alloc] initWithBytes:plain.bytes length:got encoding:NSUTF8StringEncoding];
                    NSString *host = CKHostForURL([NSString stringWithUTF8String:ou]);
                    NSString *user = [NSString stringWithUTF8String:uv];
                    if (host.length && user.length && pw.length && CKSaveCredentialToKeychain(host, user, pw)) imported++;
                }
            }
            sqlite3_finalize(st);
        }
        sqlite3_close(db);
    }
    [fm removeItemAtPath:tmpDb error:nil];
    return @{@"ok": @YES, @"imported": @(imported), @"total": @(CKPasswordTotalCount())};
}

// ---- Zero-PIN Password Autofill UserScript ----
//
// The page only ever sees usernames until the user clicks a suggestion. The chosen
// password is then written into the focused form from an isolated content world.

WKContentWorld *CKAutofillContentWorld(void) {
    static WKContentWorld *world = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        world = [WKContentWorld worldWithName:@"dev.clackium.autofill"];
    });
    return world;
}

static NSString *CKRandomNonce(void) {
    uint8_t b[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(b), b) != errSecSuccess) return NSUUID.UUID.UUIDString;
    NSMutableString *out = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < 16; i++) [out appendFormat:@"%02x", b[i]];
    return out;
}

WKUserScript *CKAutofillUserScript(void) {
    // Runs in an isolated WKContentWorld so page scripts can never inspect, spoof, or monkey-patch autofill.
    NSString *js = @"(function(){'use strict';"
        @"if(window.__clackiumAutofillShow)return;"
        @"const h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.clackiumAutofill;if(!h)return;"
        @"const post=h.postMessage.bind(h),later=window.setTimeout.bind(window),attach=Element.prototype.attachShadow;"
        @"let bar=null,curInput=null,activeNonce='',hideTmr=0;"
        @"const cancelHide=()=>{if(hideTmr){clearTimeout(hideTmr);hideTmr=0;}};"
        @"const hide=()=>{cancelHide();if(bar){bar.remove();bar=null;}activeNonce='';};"
        @"const isLogin=t=>{if(!t||t.tagName!=='INPUT'||t.readOnly||t.disabled)return false;"
        @"const ty=(t.type||'text').toLowerCase();if(ty==='password')return true;"
        @"if(/^(search|checkbox|radio|submit|button|hidden|file|range|date|color|reset|image)$/.test(ty))return false;"
        @"if((t.getAttribute('role')||'').toLowerCase()==='searchbox')return false;"
        @"const ac=(t.getAttribute('autocomplete')||'').toLowerCase();"
        @"if(/\\b(username|current-password|new-password|one-time-code|email)\\b/.test(ac))return true;"
        @"const meta=((t.name||'')+' '+(t.id||'')).toLowerCase();"
        @"if(/search|filter|query/.test(meta))return false;"
        @"if(ty==='email')return true;"
        @"return /\\b(login|user|username|userid|email|identifier|account|otp|totp|2fa|passcode)\\b|user_?name|user_?id|login_?field|email_?address|one_?time|totp|2fa|passcode/.test(meta);};"
        @"const show=(n,users,hasICloud)=>{hide();const listUsers=Array.isArray(users)?users:[];"
        @"if(!n||!curInput||(!listUsers.length&&!hasICloud))return;activeNonce=n;"
        @"const r=curInput.getBoundingClientRect();if(r.width<=0||r.height<=0)return;"
        @"bar=document.createElement('div');"
        @"const root=attach.call(bar,{mode:'closed'}),list=document.createElement('div');"
        @"const top=Math.max(8,Math.min(innerHeight-56,r.bottom+6));"
        @"const left=Math.max(8,Math.min(innerWidth-260,r.left));"
        @"list.style.cssText='position:fixed;z-index:2147483647;left:'+left+'px;top:'+top+'px;box-sizing:border-box;min-width:'+Math.min(280,Math.max(210,Math.round(r.width)))+'px;background:rgba(24,26,34,0.92);color:#f5f5f7;border:1px solid rgba(255,255,255,0.16);border-radius:12px;padding:4px;box-shadow:0 12px 32px rgba(0,0,0,0.48),inset 0 1px 0 rgba(255,255,255,0.12);font:12.5px -apple-system,system-ui,sans-serif;display:flex;flex-direction:column;gap:2px;backdrop-filter:blur(24px) saturate(180%);-webkit-backdrop-filter:blur(24px) saturate(180%);';"
        @"const mkBtn=()=>{const b=document.createElement('button');b.type='button';"
        @"b.style.cssText='display:flex;align-items:center;justify-content:space-between;gap:10px;width:100%;text-align:left;padding:7px 10px;border:0;border-radius:8px;background:transparent;color:#f5f5f7;cursor:pointer;font:inherit;';"
        @"b.onmouseenter=()=>b.style.background='rgba(255,255,255,0.12)';b.onmouseleave=()=>b.style.background='transparent';return b;};"
        @"listUsers.slice(0,4).forEach((u,i)=>{const b=mkBtn();const sp=document.createElement('span');sp.textContent='Fill '+u;sp.style.cssText='overflow:hidden;text-overflow:ellipsis;white-space:nowrap;';b.appendChild(sp);"
        @"b.onmousedown=e=>{if(!e.isTrusted||!activeNonce)return;e.preventDefault();const nToUse=activeNonce;hide();post({op:'fill',nonce:nToUse,index:i});};list.appendChild(b);});"
        @"if(hasICloud){if(listUsers.length){const hr=document.createElement('div');hr.style.cssText='height:1px;margin:2px 6px;background:rgba(255,255,255,0.12);';list.appendChild(hr);}"
        @"const b=mkBtn();const leftW=document.createElement('span');leftW.style.cssText='display:inline-flex;align-items:center;gap:7px;font-weight:500;';"
        @"const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');svg.setAttribute('viewBox','0 0 24 24');svg.setAttribute('width','14');svg.setAttribute('height','14');svg.setAttribute('fill','none');svg.setAttribute('stroke','currentColor');svg.setAttribute('stroke-width','2');svg.setAttribute('stroke-linecap','round');svg.setAttribute('stroke-linejoin','round');"
        @"const c=document.createElementNS('http://www.w3.org/2000/svg','circle');c.setAttribute('cx','7.5');c.setAttribute('cy','15.5');c.setAttribute('r','4.5');"
        @"const p1=document.createElementNS('http://www.w3.org/2000/svg','path');p1.setAttribute('d','m11 12 9.5-9.5');"
        @"const p2=document.createElementNS('http://www.w3.org/2000/svg','path');p2.setAttribute('d','m18 5 3 3');"
        @"const p3=document.createElementNS('http://www.w3.org/2000/svg','path');p3.setAttribute('d','m15 8 2.5 2.5');"
        @"svg.appendChild(c);svg.appendChild(p1);svg.appendChild(p2);svg.appendChild(p3);"
        @"const lbl=document.createElement('span');lbl.textContent='iCloud Passwords…';leftW.appendChild(svg);leftW.appendChild(lbl);"
        @"const hint=document.createElement('span');hint.textContent='Touch ID';hint.style.cssText='font-size:11px;color:rgba(235,235,245,0.58);white-space:nowrap;';"
        @"b.appendChild(leftW);b.appendChild(hint);"
        @"b.onmousedown=e=>{if(!e.isTrusted||!activeNonce)return;e.preventDefault();const nToUse=activeNonce;hide();post({op:'icloudPasswords',nonce:nToUse});};"
        @"list.appendChild(b);}"
        @"root.appendChild(list);document.documentElement.appendChild(bar);};"
        @"Object.defineProperty(window,'__clackiumAutofillShow',{value:show});"
        @"document.addEventListener('focusin',e=>{const t=e.target;if(!isLogin(t))return;cancelHide();curInput=t;try{post({op:'query'});}catch(err){}},true);"
        @"document.addEventListener('keydown',e=>{if(e.key==='Escape')hide();},true);"
        @"document.addEventListener('focusout',()=>{cancelHide();hideTmr=later(()=>{hideTmr=0;if(document.activeElement!==curInput)hide();},180);},true);"
        @"})();";
    static WKUserScript *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cached = [[WKUserScript alloc] initWithSource:js injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:CKAutofillContentWorld()];
    });
    return cached;
}

// Last real mouse press, so a script posting 'fill' by itself gets nothing.
static __weak NSWindow *gClickWindow;
static NSPoint gClickPoint;
static NSTimeInterval gClickTime;
static char CKAutofillStateKey;

static void CKWatchClicks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *e) {
            gClickWindow = e.window;
            gClickPoint = e.locationInWindow;
            gClickTime = NSProcessInfo.processInfo.systemUptime;
            return e;
        }];
    });
}

static BOOL CKConsumeClickIn(WKWebView *webView) {
    NSWindow *win = webView.window;
    if (!win || win != gClickWindow || NSProcessInfo.processInfo.systemUptime - gClickTime > 1.5) return NO;
    NSView *hit = [win.contentView hitTest:gClickPoint];
    if (![hit isDescendantOf:webView]) return NO;
    gClickTime = 0;
    return YES;
}

void CKHandleAutofillMessage(NSDictionary *msg, WKWebView *webView, WKFrameInfo * _Nullable frameInfo) {
    if (!frameInfo || !frameInfo.isMainFrame) return;
    NSString *scheme = frameInfo.securityOrigin.protocol.lowercaseString ?: @"";
    NSString *host = frameInfo.securityOrigin.host.lowercaseString ?: @"";
    BOOL isLocalHttp = [scheme isEqualToString:@"http"] && ([host isEqualToString:@"localhost"] || [host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"::1"]);
    if (!host.length || !([scheme isEqualToString:@"https"] || isLocalHttp)) return;
    NSString *op = [msg[@"op"] isKindOfClass:NSString.class] ? msg[@"op"] : @"";
    NSString *origin = [NSString stringWithFormat:@"%@://%@:%ld", scheme, host, (long)frameInfo.securityOrigin.port];

    if ([op isEqualToString:@"query"]) {
        CKWatchClicks();
        NSArray<NSDictionary *> *creds = CKPasswordsForHost(host) ?: @[];
        BOOL hasICloud = CKCanUseSystemICloudPasswords();
        if (!creds.count && !hasICloud) { objc_setAssociatedObject(webView, &CKAutofillStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); return; }
        NSString *nativeNonce = CKRandomNonce();
        objc_setAssociatedObject(webView, &CKAutofillStateKey, @{@"nonce": nativeNonce, @"origin": origin, @"creds": creds, @"ts": @(NSProcessInfo.processInfo.systemUptime)}, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSData *jd = [NSJSONSerialization dataWithJSONObject:[creds valueForKey:@"username"] options:0 error:nil];
        if (!jd) return;
        NSString *js = [NSString stringWithFormat:@"window.__clackiumAutofillShow && window.__clackiumAutofillShow(%@, %@, %@);",
                        CKJSONString(nativeNonce), [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding], hasICloud ? @"true" : @"false"];
        [webView evaluateJavaScript:js inFrame:frameInfo inContentWorld:CKAutofillContentWorld() completionHandler:nil];
        return;
    }

    if (![op isEqualToString:@"fill"] && ![op isEqualToString:@"icloudPasswords"]) return;
    NSString *nonce = [msg[@"nonce"] isKindOfClass:NSString.class] ? msg[@"nonce"] : @"";
    NSDictionary *state = objc_getAssociatedObject(webView, &CKAutofillStateKey);
    // Burn nonce on first fill/picker attempt regardless of outcome.
    objc_setAssociatedObject(webView, &CKAutofillStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSTimeInterval ts = [state[@"ts"] doubleValue];
    if (!nonce.length || ![state[@"nonce"] isEqualToString:nonce] || ![state[@"origin"] isEqualToString:origin] || (NSProcessInfo.processInfo.systemUptime - ts > 60.0)) return;
    if (!CKConsumeClickIn(webView)) return;
    if ([op isEqualToString:@"icloudPasswords"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            CKTriggerSystemICloudPasswords(webView);
        });
        return;
    }
    NSNumber *index = [msg[@"index"] isKindOfClass:NSNumber.class] ? msg[@"index"] : nil;
    NSArray<NSDictionary *> *creds = state[@"creds"];
    if (!index || index.integerValue < 0 || (NSUInteger)index.integerValue >= creds.count) return;
    NSDictionary *cred = creds[(NSUInteger)index.integerValue];
    NSString *password = CKPasswordForAccount(cred[@"account"]);
    if (!password.length) { NSLog(@"Clackium autofill: Keychain did not return the password for %@", cred[@"host"]); return; }

    NSString *body =
        @"if(location.protocol!==proto||location.hostname.replace(/^\\[|\\]$/g,'')!==host.replace(/^\\[|\\]$/g,''))return false;"
        @"const cur=document.activeElement;if(!cur||cur.tagName!=='INPUT')return false;"
        @"const form=cur.form||cur.closest('form')||document;"
        @"const pw=cur.type==='password'?cur:form.querySelector('input[type=password]');"
        @"const user=cur.type==='password'?form.querySelector('input[type=email],input[type=text],input[name*=user i],input[name*=email i],input[autocomplete*=user]'):cur;"
        @"const set=(el,val)=>{if(!el)return;Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(el,val);el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));};"
        @"set(user,u);set(pw,p);return true;";
    [webView callAsyncJavaScript:body
                       arguments:@{@"u": cred[@"username"], @"p": password, @"proto": [scheme stringByAppendingString:@":"], @"host": host}
                         inFrame:frameInfo
                  inContentWorld:CKAutofillContentWorld()
               completionHandler:^(id _Nullable result, NSError * _Nullable error) {
        if (error) NSLog(@"Clackium autofill failed: %@", error.localizedDescription);
    }];
}


// ---- Offline In-Process Chrome Cookie Importer (works even when Google Chrome is CLOSED!) ----

NSDictionary *CKImportChromeCookiesOffline(NSString *jarPath) {
    NSString *base = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Google/Chrome"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSDictionary *> *dbs = [NSMutableArray new];
    NSMutableArray *cands = [NSMutableArray arrayWithObject:@"Default"];
    for (int i = 1; i <= 20; i++) [cands addObject:[NSString stringWithFormat:@"Profile %d", i]];
    for (NSString *prof in cands) {
        for (NSString *sub in @[@"Network/Cookies", @"Cookies"]) {
            NSString *p = [[base stringByAppendingPathComponent:prof] stringByAppendingPathComponent:sub];
            NSDictionary *attrs = [fm attributesOfItemAtPath:p error:nil];
            if (!attrs || [attrs fileSize] < 4096) continue;
            [dbs addObject:@{@"path": p, @"mtime": attrs.fileModificationDate ?: NSDate.distantPast}];
            break;
        }
    }
    if (!dbs.count) return @{@"ok": @NO, @"error": @"No Chrome Cookies database found"};
    [dbs sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [(NSDate *)a[@"mtime"] compare:(NSDate *)b[@"mtime"]];
    }];
    NSString *bestDb = dbs.lastObject[@"path"];

    NSDictionary *kq = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"Chrome Safe Storage",
        (__bridge id)kSecAttrAccount: @"Chrome",
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    };
    CFTypeRef kItem = NULL;
    OSStatus ks = SecItemCopyMatching((__bridge CFDictionaryRef)kq, &kItem);
    if (ks != errSecSuccess || !kItem) {
        return @{@"ok": @NO, @"error": @"Keychain did not grant Chrome Safe Storage access"};
    }
    NSData *safePw = (__bridge_transfer NSData *)kItem;
    uint8_t aesKey[16];
    // crypto-guard: allow weak-hash Chromium legacy v10 cookie format mandates PBKDF2-HMAC-SHA1, read only
    CCKeyDerivationPBKDF(kCCPBKDF2, (const char *)safePw.bytes, safePw.length, (const uint8_t *)"saltysalt", 9, kCCPRFHmacAlgSHA1, 1003, aesKey, 16);

    NSMutableArray *pulled = [NSMutableArray new];
    NSError *lastCpErr = nil;
    for (NSDictionary *dbInfo in dbs) {
        NSString *srcDb = dbInfo[@"path"];
        NSString *tmpDb = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"ck-ck-%@.sqlite", NSUUID.UUID.UUIDString]];
        NSError *cpErr = nil;
        if (![fm copyItemAtPath:srcDb toPath:tmpDb error:&cpErr]) { lastCpErr = cpErr; continue; }
        sqlite3 *db = NULL;
        if (sqlite3_open_v2(tmpDb.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK) {
        int dbVer = 0;
        sqlite3_stmt *vst = NULL;
        if (sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key='version'", -1, &vst, NULL) == SQLITE_OK) {
            if (sqlite3_step(vst) == SQLITE_ROW) dbVer = sqlite3_column_int(vst, 0);
            sqlite3_finalize(vst);
        }
        sqlite3_stmt *st = NULL;
        const char *sql = "SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite FROM cookies";
        if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) == SQLITE_OK) {
            double now = NSDate.date.timeIntervalSince1970;
            while (sqlite3_step(st) == SQLITE_ROW) {
                const char *hk = (const char *)sqlite3_column_text(st, 0);
                const char *nm = (const char *)sqlite3_column_text(st, 1);
                const char *vl = (const char *)sqlite3_column_text(st, 2);
                const uint8_t *ev = sqlite3_column_blob(st, 3);
                int evLen = sqlite3_column_bytes(st, 3);
                const char *pt = (const char *)sqlite3_column_text(st, 4);
                int64_t expUtc = sqlite3_column_int64(st, 5);
                int isSec = sqlite3_column_int(st, 6);
                int isHttp = sqlite3_column_int(st, 7);
                int ssInt = sqlite3_column_int(st, 8);
                if (!hk || !nm || !pt) continue;

                double expUnix = 0;
                if (expUtc > 0) {
                    expUnix = ((double)expUtc / 1000000.0) - 11644473600.0;
                    if (expUnix > 0 && expUnix < now) continue;
                }

                NSString *valStr = nil;
                if (ev && evLen >= 19 && memcmp(ev, "v10", 3) == 0 && ((evLen - 3) % 16 == 0)) {
                    uint8_t iv[16]; memset(iv, ' ', 16);
                    NSMutableData *plain = [NSMutableData dataWithLength:(size_t)(evLen - 3) + 16];
                    size_t got = 0;
                    // crypto-guard: allow weak-cipher Chromium legacy v10 cookie format mandates AES-128-CBC, decrypt only
                    if (CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding, aesKey, 16, iv, ev + 3, (size_t)(evLen - 3), plain.mutableBytes, plain.length, &got) == kCCSuccess && got > 0) {
                        size_t off = 0;
                        if (dbVer >= 24 && got >= CC_SHA256_DIGEST_LENGTH) {
                            unsigned char dig[CC_SHA256_DIGEST_LENGTH];
                            CC_SHA256(hk, (CC_LONG)strlen(hk), dig);
                            if (memcmp(plain.bytes, dig, CC_SHA256_DIGEST_LENGTH) == 0) off = CC_SHA256_DIGEST_LENGTH;
                        }
                        valStr = [[NSString alloc] initWithBytes:(const uint8_t *)plain.bytes + off length:got - off encoding:NSUTF8StringEncoding];
                    }
                } else if (vl) {
                    valStr = [NSString stringWithUTF8String:vl];
                }
                if (!valStr) continue;

                NSString *ss = @"";
                if (ssInt == 0) ss = @"none";
                else if (ssInt == 1) ss = @"lax";
                else if (ssInt == 2) ss = @"strict";

                [pulled addObject:@{
                    @"name": [NSString stringWithUTF8String:nm],
                    @"value": valStr,
                    @"domain": [NSString stringWithUTF8String:hk],
                    @"path": [NSString stringWithUTF8String:pt],
                    @"expires": @((long long)expUnix),
                    @"secure": @(isSec != 0),
                    @"http_only": @(isHttp != 0),
                    @"same_site": ss
                }];
            }
            sqlite3_finalize(st);
        }
        sqlite3_close(db);
        }
        [fm removeItemAtPath:tmpDb error:nil];
    }
    if (!pulled.count && lastCpErr) {
        return @{@"ok": @NO, @"error": lastCpErr.localizedDescription ?: @"macOS blocked access to Chrome Cookies — grant access or click Sync while Chrome is open"};
    }

    // Merge into existing jar (Chrome cookies overwrite older entries with same key, preserving Clackium-only cookies)
    NSMutableDictionary<NSString *, NSDictionary *> *merged = [NSMutableDictionary new];
    NSData *curData = [NSData dataWithContentsOfFile:jarPath];
    id curObj = curData.length ? [NSJSONSerialization JSONObjectWithData:curData options:0 error:nil] : nil;
    NSArray *curArr = [curObj isKindOfClass:NSDictionary.class] ? curObj[@"cookies"] : ([curObj isKindOfClass:NSArray.class] ? curObj : @[]);
    for (id it in curArr) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        NSString *k = [NSString stringWithFormat:@"%@\t%@\t%@", it[@"name"] ?: @"", [it[@"domain"] lowercaseString] ?: @"", it[@"path"] ?: @"/"];
        merged[k] = it;
    }
    for (NSDictionary *it in pulled) {
        NSString *k = [NSString stringWithFormat:@"%@\t%@\t%@", it[@"name"] ?: @"", [it[@"domain"] lowercaseString] ?: @"", it[@"path"] ?: @"/"];
        merged[k] = it;
    }
    NSArray *outArr = merged.allValues;
    [fm createDirectoryAtPath:[jarPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *outData = [NSJSONSerialization dataWithJSONObject:outArr options:0 error:nil];
    if (outData.length) {
        [outData writeToFile:jarPath atomically:YES];
        chmod(jarPath.fileSystemRepresentation, 0600);
    }
    return @{@"ok": @YES, @"pulled": @(pulled.count), @"total": @(outArr.count), @"profile": bestDb.stringByDeletingLastPathComponent.lastPathComponent ?: @"Profile"};
}

NS_ASSUME_NONNULL_END
