// Clackium In-App Self-Updater (Update Contract v1).
// Anonymous daily check, streaming SHA-256 verification, codesign verification,
// atomic .app bundle swap with durable rollback, and instant NSWorkspace relaunch.

#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
#include <errno.h>
#include <stdio.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *CKUpdaterCacheDir(void) {
    NSString *xdg = NSProcessInfo.processInfo.environment[@"XDG_CACHE_HOME"];
    if (xdg.length) return [xdg stringByAppendingPathComponent:@"clackium"];
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/clackium"];
}

static NSString *CKUpdaterCachePath(void) {
    return [CKUpdaterCacheDir() stringByAppendingPathComponent:@"update.json"];
}

static NSString *CKUpdaterRollbackDir(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/clackium/rollback"];
}

static BOOL CKUpdaterParseSemver(NSString *raw, int out[3]) {
    if (![raw isKindOfClass:NSString.class]) return NO;
    NSString *s = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) s = [s substringFromIndex:1];
    NSArray<NSString *> *parts = [s componentsSeparatedByString:@"."];
    if (parts.count != 3) return NO;
    NSCharacterSet *nonDigit = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
    for (int i = 0; i < 3; i++) {
        if (!parts[i].length || [parts[i] rangeOfCharacterFromSet:nonDigit].location != NSNotFound) return NO;
        out[i] = parts[i].intValue;
    }
    return YES;
}

BOOL CKUpdaterIsNewer(NSString *candidate, NSString *current) {
    int a[3], b[3];
    if (!CKUpdaterParseSemver(candidate, a) || !CKUpdaterParseSemver(current, b)) return NO;
    for (int i = 0; i < 3; i++) {
        if (a[i] != b[i]) return a[i] > b[i];
    }
    return NO;
}

NSMutableDictionary *CKUpdaterLoadCache(void) {
    NSData *d = [NSData dataWithContentsOfFile:CKUpdaterCachePath()];
    if (d.length) {
        id obj = [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil];
        if ([obj isKindOfClass:NSMutableDictionary.class]) return obj;
    }
    return [NSMutableDictionary dictionary];
}

void CKUpdaterSaveCache(NSDictionary *dict) {
    NSString *dir = CKUpdaterCacheDir();
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @(0700)} error:nil];
    NSData *d = [NSJSONSerialization dataWithJSONObject:dict options:0 error:nil];
    if (!d) return;
    NSString *path = CKUpdaterCachePath();
    NSString *tmp = [NSString stringWithFormat:@"%@.%d.tmp", path, (int)getpid()];
    if ([d writeToFile:tmp atomically:NO]) {
        chmod(tmp.fileSystemRepresentation, 0600);
        rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation);
    }
}

BOOL CKUpdaterChecksDisabled(void) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    if ([env[@"CLACKIUM_NO_UPDATE_CHECK"] isEqualToString:@"1"]) return YES;
    if ([env[@"CI"] length] > 0) return YES;
    return NO;
}

void CKUpdaterSkipVersion(NSString *version) {
    if (!version.length) return;
    NSMutableDictionary *c = CKUpdaterLoadCache();
    c[@"skipped"] = version;
    CKUpdaterSaveCache(c);
}

static NSString * _Nullable CKUpdaterSHA256File(NSString *path) {
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    if (!stream) return nil;
    [stream open];
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint8_t buf[65536];
    NSInteger n = 0;
    while ((n = [stream read:buf maxLength:sizeof(buf)]) > 0) {
        CC_SHA256_Update(&ctx, buf, (CC_LONG)n);
    }
    BOOL ok = (stream.streamStatus != NSStreamStatusError);
    [stream close];
    if (!ok) return nil;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSString * _Nullable CKUpdaterExpectedHash(NSString *sumsText, NSString *filename) {
    for (NSString *line in [sumsText componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *t = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!t.length) continue;
        NSArray<NSString *> *parts = [t componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSMutableArray<NSString *> *clean = [NSMutableArray array];
        for (NSString *p in parts) if (p.length) [clean addObject:p];
        if (clean.count >= 2) {
            NSString *name = clean[1];
            if ([name hasPrefix:@"*"]) name = [name substringFromIndex:1];
            if ([name isEqualToString:filename]) return clean[0].lowercaseString;
        }
    }
    return nil;
}

static BOOL CKUpdaterRunTool(NSString *launchPath, NSArray<NSString *> *args, NSString * _Nullable *outErr) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:launchPath];
    task.arguments = args;
    NSPipe *errPipe = [NSPipe pipe];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = errPipe;
    NSError *err = nil;
    if (![task launchAndReturnError:&err]) {
        if (outErr) *outErr = err.localizedDescription ?: @"launch failed";
        return NO;
    }
    NSData *ed = [errPipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0) {
        if (outErr) {
            NSString *msg = ed.length ? [[NSString alloc] initWithData:ed encoding:NSUTF8StringEncoding] : @"";
            *outErr = [msg stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        }
        return NO;
    }
    return YES;
}

void CKUpdaterCheckLatest(NSString *repo, NSString *currentVersion, BOOL force,
                          void (^completion)(NSDictionary *result)) {
    if (!force && CKUpdaterChecksDisabled()) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(@{@"available": @NO, @"latest": currentVersion, @"notes": @"", @"status": @"Not checked"});
        });
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableDictionary *cache = CKUpdaterLoadCache();
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        double checkedAt = [cache[@"checked_at"] doubleValue];
        NSString *cachedLatest = [cache[@"latest"] isKindOfClass:NSString.class] ? cache[@"latest"] : @"";
        NSString *cachedErr = [cache[@"error"] isKindOfClass:NSString.class] ? cache[@"error"] : @"";
        NSString *skipped = [cache[@"skipped"] isKindOfClass:NSString.class] ? cache[@"skipped"] : @"";

        if (!force && cachedLatest.length && !cachedErr.length && (now - checkedAt) < 86400.0) {
            BOOL newer = CKUpdaterIsNewer(cachedLatest, currentVersion);
            BOOL show = newer && ![skipped isEqualToString:cachedLatest];
            NSString *notes = [cache[@"notes"] isKindOfClass:NSString.class] ? cache[@"notes"] : @"";
            NSString *status = newer ? [NSString stringWithFormat:@"Clackium %@ available", cachedLatest] : @"Up to date";
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@{@"available": @(show), @"latest": newer ? cachedLatest : currentVersion, @"notes": notes, @"status": status});
            });
            return;
        }

        NSString *urlStr = [NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", repo];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:15.0];
        [req setValue:@"clackium-update-check" forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];

        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
        [[session dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable resp, NSError * _Nullable err) {
            [session finishTasksAndInvalidate];
            if (err || !data.length) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(@{@"available": @NO, @"latest": currentVersion, @"notes": @"", @"status": force ? (err.localizedDescription ?: @"Update check failed") : @"Up to date"});
                });
                return;
            }
            NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSString *tag = [obj isKindOfClass:NSDictionary.class] && [obj[@"tag_name"] isKindOfClass:NSString.class] ? obj[@"tag_name"] : @"";
            NSString *ver = ([tag hasPrefix:@"v"] || [tag hasPrefix:@"V"]) ? [tag substringFromIndex:1] : tag;
            NSString *notes = [obj isKindOfClass:NSDictionary.class] && [obj[@"body"] isKindOfClass:NSString.class] ? obj[@"body"] : @"";
            if (notes.length > 800) notes = [[notes substringToIndex:800] stringByAppendingString:@"…"];

            int parsed[3];
            if (!CKUpdaterParseSemver(ver, parsed)) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(@{@"available": @NO, @"latest": currentVersion, @"notes": @"", @"status": @"Up to date"});
                });
                return;
            }

            NSMutableDictionary *nextCache = CKUpdaterLoadCache();
            nextCache[@"checked_at"] = @((long long)now);
            nextCache[@"latest"] = ver;
            nextCache[@"notes"] = notes;
            nextCache[@"error"] = @"";
            CKUpdaterSaveCache(nextCache);

            BOOL newer = CKUpdaterIsNewer(ver, currentVersion);
            NSString *curSkipped = [nextCache[@"skipped"] isKindOfClass:NSString.class] ? nextCache[@"skipped"] : @"";
            BOOL show = newer && (force || ![curSkipped isEqualToString:ver]);
            NSString *status = newer ? [NSString stringWithFormat:@"Clackium %@ available", ver] : [NSString stringWithFormat:@"Clackium %@ is current", currentVersion];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@{@"available": @(show), @"latest": newer ? ver : currentVersion, @"notes": notes, @"status": status});
            });
        }] resume];
    });
}

@interface CKUpdateDownloader : NSObject <NSURLSessionDownloadDelegate>
@property(nonatomic, copy) NSString *version;
@property(nonatomic, copy) NSString *destZipPath;
@property(nonatomic, copy) void (^onProgress)(double fraction);
@property(nonatomic, copy, nullable) void (^onComplete)(BOOL ok, NSString * _Nullable errMsg);
@property(nonatomic) CFAbsoluteTime lastEmit;
@end

@implementation CKUpdateDownloader
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    (void)session; (void)task; (void)bytesWritten;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - self.lastEmit < 0.08 && totalBytesWritten < totalBytesExpectedToWrite) return;
    self.lastEmit = now;
    double frac = totalBytesExpectedToWrite > 0
        ? MIN(1.0, MAX(0.0, (double)totalBytesWritten / (double)totalBytesExpectedToWrite))
        : 0.35;
    if (self.onProgress) {
        dispatch_async(dispatch_get_main_queue(), ^{ self.onProgress(frac); });
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
didFinishDownloadingToURL:(NSURL *)location {
    (void)session;
    NSHTTPURLResponse *http = [task.response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)task.response : nil;
    if (http && (http.statusCode < 200 || http.statusCode >= 300)) {
        if (self.onComplete) self.onComplete(NO, [NSString stringWithFormat:@"Download HTTP %ld", (long)http.statusCode]);
        self.onComplete = nil;
        return;
    }
    NSError *err = nil;
    [NSFileManager.defaultManager removeItemAtPath:self.destZipPath error:nil];
    BOOL moved = [NSFileManager.defaultManager moveItemAtURL:location toURL:[NSURL fileURLWithPath:self.destZipPath] error:&err];
    if (self.onComplete) {
        self.onComplete(moved, moved ? nil : (err.localizedDescription ?: @"Cannot save downloaded update"));
        self.onComplete = nil;
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError * _Nullable)error {
    (void)session; (void)task;
    if (error && self.onComplete) {
        self.onComplete(NO, error.localizedDescription ?: @"Download failed");
        self.onComplete = nil;
    }
}
@end

static NSString * _Nullable CKUpdaterCurrentAppBundlePath(void) {
    NSString *bp = NSBundle.mainBundle.bundlePath;
    if ([bp.lowercaseString hasSuffix:@".app"] &&
        [NSFileManager.defaultManager fileExistsAtPath:[bp stringByAppendingPathComponent:@"Contents/Info.plist"]]) {
        return bp;
    }
    return nil;
}

void CKUpdaterInstallAndRelaunch(NSString *repo, NSString *version,
                                 void (^onStatus)(NSString *stage, double progress, NSString *status),
                                 void (^onBeforeRelaunch)(void),
                                 void (^onError)(NSString *errMsg)) {
    NSString *appPath = CKUpdaterCurrentAppBundlePath();
    if (!appPath) {
        dispatch_async(dispatch_get_main_queue(), ^{
            onError(@"In-app update requires running from Clackium.app");
        });
        return;
    }
    NSString *parentDir = appPath.stringByDeletingLastPathComponent;
    if (![NSFileManager.defaultManager isWritableFileAtPath:parentDir]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            onError([NSString stringWithFormat:@"Cannot write to %@", parentDir]);
        });
        return;
    }

    NSString *cleanVer = ([version hasPrefix:@"v"] || [version hasPrefix:@"V"]) ? [version substringFromIndex:1] : version;
    int parsed[3];
    if (!CKUpdaterParseSemver(cleanVer, parsed)) {
        dispatch_async(dispatch_get_main_queue(), ^{ onError(@"Invalid release version"); });
        return;
    }
    NSString *runningVer = [NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] isKindOfClass:NSString.class] ? NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] : @"0.0.0";
    if (!CKUpdaterIsNewer(cleanVer, runningVer)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            onError([NSString stringWithFormat:@"Already running Clackium v%@", runningVer]);
        });
        return;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        onStatus(@"downloading", 0.04, [NSString stringWithFormat:@"Preparing Clackium v%@…", cleanVer]);
    });

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *stageDir = [CKUpdaterCacheDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"update-stage-%d-%llu", (int)getpid(), (unsigned long long)arc4random()]];
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:stageDir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @(0700)} error:nil];

        void (^fail)(NSString *) = ^(NSString *msg) {
            [fm removeItemAtPath:stageDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{ onError(msg); });
        };

        NSString *assetName = [NSString stringWithFormat:@"Clackium-%@-macos-arm64.zip", cleanVer];
        NSString *base = [NSString stringWithFormat:@"https://github.com/%@/releases/download/v%@", repo, cleanVer];
        NSURL *sumsURL = [NSURL URLWithString:[NSString stringWithFormat:@"%@/SHA256SUMS", base]];
        NSURL *zipURL = [NSURL URLWithString:[NSString stringWithFormat:@"%@/%@", base, assetName]];

        // 1. Fetch SHA256SUMS first so we fail fast before downloading the app bundle.
        NSMutableURLRequest *sumsReq = [NSMutableURLRequest requestWithURL:sumsURL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20.0];
        [sumsReq setValue:@"clackium-update-check" forHTTPHeaderField:@"User-Agent"];
        NSURLSession *metaSession = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]];
        [[metaSession dataTaskWithRequest:sumsReq completionHandler:^(NSData * _Nullable sumsData, NSURLResponse * _Nullable sumsResp, NSError * _Nullable sumsErr) {
            [metaSession finishTasksAndInvalidate];
            NSHTTPURLResponse *http = [sumsResp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)sumsResp : nil;
            if (sumsErr || !sumsData.length || (http && (http.statusCode < 200 || http.statusCode >= 300))) {
                fail(@"Could not fetch release checksums");
                return;
            }
            NSString *sumsText = [[NSString alloc] initWithData:sumsData encoding:NSUTF8StringEncoding] ?: @"";
            NSString *expectedHash = CKUpdaterExpectedHash(sumsText, assetName);
            if (!expectedHash.length) {
                fail([NSString stringWithFormat:@"Checksum entry missing for %@", assetName]);
                return;
            }

            // 2. Stream Clackium.app zip with live progress
            NSString *zipPath = [stageDir stringByAppendingPathComponent:assetName];
            CKUpdateDownloader *dl = [CKUpdateDownloader new];
            dl.version = cleanVer;
            dl.destZipPath = zipPath;
            dl.onProgress = ^(double frac) {
                double p = 0.06 + frac * 0.66;
                int pct = (int)llround(frac * 100.0);
                onStatus(@"downloading", p, [NSString stringWithFormat:@"Downloading v%@ · %d%%", cleanVer, pct]);
            };
            NSURLSession *dlSession = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                                    delegate:dl
                                                               delegateQueue:nil];
            dl.onComplete = ^(BOOL ok, NSString * _Nullable dlErr) {
                [dlSession finishTasksAndInvalidate];
                if (!ok) {
                    fail(dlErr ?: @"Download failed");
                    return;
                }
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    // 3. Verify SHA-256 checksum
                    dispatch_async(dispatch_get_main_queue(), ^{
                        onStatus(@"verifying", 0.76, @"Verifying SHA-256 checksum…");
                    });
                    NSString *actualHash = CKUpdaterSHA256File(zipPath);
                    if (!actualHash || ![actualHash isEqualToString:expectedHash]) {
                        fail(@"Update checksum mismatch — aborted safely");
                        return;
                    }

                    // 4. Unpack via ditto
                    dispatch_async(dispatch_get_main_queue(), ^{
                        onStatus(@"verifying", 0.82, @"Unpacking & checking signature…");
                    });
                    NSString *unpackDir = [stageDir stringByAppendingPathComponent:@"unpacked"];
                    [fm createDirectoryAtPath:unpackDir withIntermediateDirectories:YES attributes:nil error:nil];
                    NSString *toolErr = nil;
                    if (!CKUpdaterRunTool(@"/usr/bin/ditto", @[@"-x", @"-k", zipPath, unpackDir], &toolErr)) {
                        fail(toolErr.length ? toolErr : @"Failed to unpack update archive");
                        return;
                    }
                    NSString *stagedApp = [unpackDir stringByAppendingPathComponent:@"Clackium.app"];
                    if (![fm fileExistsAtPath:[stagedApp stringByAppendingPathComponent:@"Contents/Info.plist"]]) {
                        fail(@"Update archive did not contain Clackium.app");
                        return;
                    }

                    // 5. Verify code signature strictly against Apple Developer ID + Team ID + bundle identifier
                    NSString *reqExpr = @"=anchor apple generic and identifier \"dev.clackium.browser\" and certificate leaf[subject.OU] = \"T63VT9UAY2\"";
                    if (!CKUpdaterRunTool(@"/usr/bin/codesign", @[@"--verify", @"--deep", @"--strict", @"-R", reqExpr, stagedApp], &toolErr)) {
                        fail(@"Code signature or signing identity check failed — aborted safely");
                        return;
                    }
                    NSDictionary *stagedPlist = [NSDictionary dictionaryWithContentsOfFile:[stagedApp stringByAppendingPathComponent:@"Contents/Info.plist"]];
                    NSString *stagedVer = [stagedPlist[@"CFBundleShortVersionString"] isKindOfClass:NSString.class] ? stagedPlist[@"CFBundleShortVersionString"] : @"";
                    if (![stagedVer isEqualToString:cleanVer]) {
                        fail([NSString stringWithFormat:@"Unpacked update version mismatch (expected %@, got %@) — aborted safely", cleanVer, stagedVer.length ? stagedVer : @"unknown"]);
                        return;
                    }
                    if (!CKUpdaterIsNewer(stagedVer, runningVer)) {
                        fail([NSString stringWithFormat:@"Already running Clackium v%@", runningVer]);
                        return;
                    }

                    // 6. Atomic swap with durable rollback
                    dispatch_async(dispatch_get_main_queue(), ^{
                        onStatus(@"installing", 0.92, [NSString stringWithFormat:@"Installing Clackium v%@…", cleanVer]);
                    });
                    // Both exchanges are same-volume. A failed swap leaves both names intact;
                    // on success the unique sibling is the previous app until rollback is durable.
                    NSString *token = NSUUID.UUID.UUIDString;
                    NSString *siblingStage = [parentDir stringByAppendingPathComponent:
                        [NSString stringWithFormat:@".Clackium-%@.app", token]];
                    NSError *fsErr = nil;
                    if (![fm moveItemAtPath:stagedApp toPath:siblingStage error:&fsErr]) {
                        [fm removeItemAtPath:siblingStage error:nil];
                        if (!CKUpdaterRunTool(@"/usr/bin/ditto", @[stagedApp, siblingStage], &toolErr)) {
                            [fm removeItemAtPath:siblingStage error:nil];
                            fail(toolErr.length ? toolErr : fsErr.localizedDescription);
                            return;
                        }
                    }
                    if (renamex_np(siblingStage.fileSystemRepresentation, appPath.fileSystemRepresentation, RENAME_SWAP) != 0) {
                        NSString *reason = [NSString stringWithUTF8String:strerror(errno)];
                        [fm removeItemAtPath:siblingStage error:nil];
                        fail([NSString stringWithFormat:@"Update swap failed (original unchanged): %@", reason]);
                        return;
                    }

                    NSString *rbDir = CKUpdaterRollbackDir();
                    NSString *rbApp = [rbDir stringByAppendingPathComponent:@"Clackium.app"];
                    NSString *rbStage = [rbDir stringByAppendingPathComponent:token];
                    fsErr = nil;
                    toolErr = nil;
                    BOOL archived = [fm createDirectoryAtPath:rbDir withIntermediateDirectories:YES
                        attributes:@{NSFilePosixPermissions: @(0700)} error:&fsErr] &&
                        CKUpdaterRunTool(@"/usr/bin/ditto", @[siblingStage, rbStage], &toolErr);
                    if (archived && renamex_np(rbStage.fileSystemRepresentation, rbApp.fileSystemRepresentation,
                                               [fm fileExistsAtPath:rbApp] ? RENAME_SWAP : RENAME_EXCL) != 0) {
                        archived = NO;
                        toolErr = [NSString stringWithUTF8String:strerror(errno)];
                    }
                    [fm removeItemAtPath:rbStage error:nil]; // partial copy or superseded rollback
                    if (!archived) {
                        fail([NSString stringWithFormat:@"Update installed but rollback could not be archived (%@). Previous app retained at %@",
                              toolErr.length ? toolErr : (fsErr.localizedDescription ?: @"copy failed"), siblingStage]);
                        return;
                    }
                    [fm removeItemAtPath:siblingStage error:nil];

                    // Refresh installed standalone Web Apps quickly (best-effort)
                    NSString *newCli = [appPath stringByAppendingPathComponent:@"Contents/MacOS/clackium"];
                    if ([fm isExecutableFileAtPath:newCli]) {
                        CKUpdaterRunTool(newCli, @[@"webapp", @"refresh"], nil);
                    }
                    [fm removeItemAtPath:stageDir error:nil];

                    // 7. Smooth instant relaunch via NSWorkspace
                    dispatch_async(dispatch_get_main_queue(), ^{
                        onStatus(@"relaunching", 1.0, [NSString stringWithFormat:@"Relaunching Clackium v%@…", cleanVer]);
                        if (onBeforeRelaunch) onBeforeRelaunch();

                        NSWorkspaceOpenConfiguration *openCfg = [NSWorkspaceOpenConfiguration configuration];
                        openCfg.createsNewApplicationInstance = YES;
                        openCfg.activates = YES;
                        [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:appPath]
                                                            configuration:openCfg
                                                        completionHandler:^(NSRunningApplication * _Nullable app, NSError * _Nullable openErr) {
                            dispatch_async(dispatch_get_main_queue(), ^{
                                if (openErr || !app || app.terminated || app.processIdentifier == getpid()) {
                                    onError([NSString stringWithFormat:@"Could not launch the update (%@). Previous app: %@",
                                             openErr.localizedDescription ?: @"no running replacement", rbApp]);
                                    return;
                                }
                                [NSApp terminate:nil];
                            });
                        }];
                    });
                });
            };
            NSMutableURLRequest *zipReq = [NSMutableURLRequest requestWithURL:zipURL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:300.0];
            [zipReq setValue:@"clackium-update-check" forHTTPHeaderField:@"User-Agent"];
            [[dlSession downloadTaskWithRequest:zipReq] resume];
        }] resume];
    });
}

NS_ASSUME_NONNULL_END
