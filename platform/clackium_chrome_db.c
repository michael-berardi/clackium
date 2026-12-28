/* Chrome profile cookie reader and the small POSIX helpers of the cookie bridge. */
#include "clack_rt.h"
#include <errno.h>
#include <fcntl.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonCryptor.h>
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonKeyDerivation.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#endif

/* ---- helpers ---- */

/* Effective uid of the process at the other end of a Unix socket, or -1. */
int64_t ck_peer_uid(int64_t fd) {
#if defined(__APPLE__) || defined(__FreeBSD__)
    uid_t uid;
    gid_t gid;
    return getpeereid((int)fd, &uid, &gid) == 0 ? (int64_t)uid : -1;
#elif defined(SO_PEERCRED)
    struct { pid_t pid; uid_t uid; gid_t gid; } cred;
    socklen_t len = sizeof cred;
    return getsockopt((int)fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) == 0 ? (int64_t)cred.uid : -1;
#else
    (void)fd;
    return -1;
#endif
}

int64_t ck_cb_own_uid(void) { return (int64_t)geteuid(); }

/* 256 random bits from the kernel as 64 hex digits; empty on failure. */
ClackString ck_cb_random_token(void) {
    unsigned char raw[32];
    char hex[65];
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd < 0) return clack_str_from_cstr("");
    size_t got = 0;
    while (got < sizeof raw) {
        ssize_t n = read(fd, raw + got, sizeof raw - got);
        if (n <= 0) { close(fd); return clack_str_from_cstr(""); }
        got += (size_t)n;
    }
    close(fd);
    for (size_t i = 0; i < sizeof raw; i++) snprintf(hex + 2 * i, 3, "%02x", raw[i]);
    return clack_str_from_cstr(hex);
}

int64_t ck_cb_chmod(ClackString path, int64_t mode) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, path)) return -1;
    int rc = chmod(cs.p, (mode_t)mode);
    clack_cstr_free(cs.heap);
    return rc == 0 ? 0 : -1;
}

/* Creates the file with `mode` from the start and renames it into place, so it is never readable by others. */
int64_t ck_cb_write_file(ClackString path, ClackString body, int64_t mode) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, path)) return -1;
    int64_t rc = -1;
    size_t n = strlen(cs.p) + 32;
    char *tmp = malloc(n);
    if (tmp) {
        snprintf(tmp, n, "%s.tmp.%ld", cs.p, (long)getpid());
        unlink(tmp);
        int fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, (mode_t)mode);
        if (fd >= 0) {
            size_t done = 0;
            while (done < body.len) {
                ssize_t w = write(fd, body.data + done, body.len - done);
                if (w <= 0) break;
                done += (size_t)w;
            }
            int ok = done == body.len && fchmod(fd, (mode_t)mode) == 0;
            if (close(fd) != 0) ok = 0;
            if (ok && rename(tmp, cs.p) == 0) rc = 0;
            else unlink(tmp);
        }
        free(tmp);
    }
    clack_cstr_free(cs.heap);
    return rc;
}

/* ---- growable JSON text ---- */

typedef struct { char *p; size_t len, cap; int bad; } Buf;

static void put_n(Buf *b, const char *s, size_t n) {
    if (b->bad) return;
    if (b->len + n + 1 > b->cap) {
        size_t cap = (b->cap ? b->cap : 256);
        while (b->len + n + 1 > cap) cap *= 2;
        char *p = realloc(b->p, cap);
        if (!p) { b->bad = 1; return; }
        b->p = p;
        b->cap = cap;
    }
    memcpy(b->p + b->len, s, n);
    b->len += n;
    b->p[b->len] = 0;
}

static void put(Buf *b, const char *s) { put_n(b, s, strlen(s)); }

/* Length of the valid UTF-8 sequence at s, or 0. */
static size_t utf8_len(const unsigned char *s, size_t n) {
    size_t k = s[0] < 0x80 ? 1 : (s[0] >= 0xC2 && s[0] <= 0xDF) ? 2 : (s[0] >> 4) == 0xE ? 3 : (s[0] >= 0xF0 && s[0] <= 0xF4) ? 4 : 0;
    if (!k || k > n) return 0;
    for (size_t i = 1; i < k; i++) if ((s[i] & 0xC0) != 0x80) return 0;
    if ((s[0] == 0xE0 && s[1] < 0xA0) || (s[0] == 0xED && s[1] > 0x9F) || (s[0] == 0xF0 && s[1] < 0x90) || (s[0] == 0xF4 && s[1] > 0x8F)) return 0;
    return k;
}

static int utf8_ok(const unsigned char *s, size_t n) {
    for (size_t i = 0; i < n;) {
        size_t k = utf8_len(s + i, n - i);
        if (!k) return 0;
        i += k;
    }
    return 1;
}

/* A JSON string; bytes that are not UTF-8 become U+FFFD. */
static void put_json(Buf *b, const char *s, size_t n) {
    put(b, "\"");
    for (size_t i = 0; i < n;) {
        unsigned char c = (unsigned char)s[i];
        if (c == '"' || c == '\\') { char e[2] = {'\\', (char)c}; put_n(b, e, 2); i++; }
        else if (c < 0x20) { char e[8]; snprintf(e, sizeof e, "\\u%04x", c); put(b, e); i++; }
        else {
            size_t k = utf8_len((const unsigned char *)s + i, n - i);
            if (k) { put_n(b, s + i, k); i += k; }
            else { put(b, "\xEF\xBF\xBD"); i++; }
        }
    }
    put(b, "\"");
}

static ClackString take(Buf *b) {
    ClackString r = b->bad || !b->p ? clack_str_from_cstr("{\"ok\":false,\"error\":\"out_of_memory\",\"message\":\"out of memory\"}")
                                    : clack_str_from_len(b->p, b->len);
    free(b->p);
    return r;
}

static ClackString failure(const char *code, const char *message) {
    Buf b = {0};
    put(&b, "{\"ok\":false,\"error\":");
    put_json(&b, code, strlen(code));
    put(&b, ",\"message\":");
    put_json(&b, message, strlen(message));
    put(&b, ",\"hint\":\"use the extension bridge or --cdp\"}");
    return take(&b);
}

#ifdef __APPLE__

/* ---- Chromium "v10" cookie values ----
 * The on-disk format is fixed by the browser: "v10" || AES-128-CBC(PKCS#7) with an IV of 16 spaces, under a key of
 * PBKDF2-HMAC-SHA1(safe storage password, "saltysalt", 1003 rounds). This code only reads it; it never writes it.
 * Database version 24 and later put SHA-256(host_key) in front of the plaintext. */
static int derive_key(const char *pw, size_t pwlen, unsigned char key[16]) {
    // crypto-guard: allow weak-hash Chromium legacy v10 cookie format mandates PBKDF2-HMAC-SHA1, read only
    return CCKeyDerivationPBKDF(kCCPBKDF2, pw, pwlen, (const uint8_t *)"saltysalt", 9, kCCPRFHmacAlgSHA1, 1003, key, 16) == kCCSuccess;
}

/* Plaintext length, or -1. `out` needs room for n bytes. */
static long decrypt_v10(const unsigned char key[16], const unsigned char *enc, size_t n, unsigned char *out) {
    if (n < 3 + 16 || memcmp(enc, "v10", 3) != 0 || (n - 3) % 16 != 0) return -1;
    unsigned char iv[16];
    memset(iv, ' ', sizeof iv);
    size_t got = 0;
    // crypto-guard: allow weak-cipher Chromium legacy v10 cookie format mandates AES-128-CBC, decrypt only
    CCCryptorStatus st = CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding, key, 16, iv, enc + 3, n - 3, out, n, &got);
    return st == kCCSuccess ? (long)got : -1;
}

/* The password of the "Chrome Safe Storage" Keychain item. CLACKIUM_KEYCHAIN_NO_PROMPT=1 fails instead of showing a dialog. */
static OSStatus safe_storage(CFDataRef *out) {
    const void *keys[] = {kSecClass, kSecAttrService, kSecAttrAccount, kSecReturnData, kSecMatchLimit, kSecUseAuthenticationUI};
    const void *vals[] = {kSecClassGenericPassword, CFSTR("Chrome Safe Storage"), CFSTR("Chrome"), kCFBooleanTrue, kSecMatchLimitOne, kSecUseAuthenticationUIFail};
    const char *quiet = getenv("CLACKIUM_KEYCHAIN_NO_PROMPT");
    CFIndex count = quiet && strcmp(quiet, "1") == 0 ? 6 : 5;
    CFDictionaryRef q = CFDictionaryCreate(NULL, keys, vals, count, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!q) return errSecAllocate;
    CFTypeRef item = NULL;
    /* Page sessions switch Keychain dialogs off for the whole process. This one is asked for, so allow it for this call only. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Boolean shown = true;
    SecKeychainGetUserInteractionAllowed(&shown);
    if (count == 5 && !shown) SecKeychainSetUserInteractionAllowed(true);
    OSStatus st = SecItemCopyMatching(q, &item);
    if (count == 5 && !shown) SecKeychainSetUserInteractionAllowed(false);
#pragma clang diagnostic pop
    CFRelease(q);
    if (st == errSecSuccess) *out = (CFDataRef)item;
    return st;
}

static int open_db(const char *path, sqlite3 **db) {
    if (sqlite3_open_v2(path, db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK) {
        sqlite3_busy_timeout(*db, 500);
        int rc = sqlite3_exec(*db, "SELECT 1 FROM sqlite_master LIMIT 1", NULL, NULL, NULL);
        if (rc == SQLITE_OK) return 1;
        sqlite3_close(*db);
        *db = NULL;
        if (rc != SQLITE_BUSY && rc != SQLITE_LOCKED) return 0;
    } else {
        sqlite3_close(*db);
        *db = NULL;
    }
    /* A running browser holds the lock: read the file as it is. */
    Buf uri = {0};
    put(&uri, "file:");
    for (const char *p = path; *p; p++) {
        if (*p == '%' || *p == '?' || *p == '#') { char e[4]; snprintf(e, sizeof e, "%%%02X", (unsigned char)*p); put(&uri, e); }
        else put_n(&uri, p, 1);
    }
    put(&uri, "?immutable=1");
    int ok = !uri.bad && sqlite3_open_v2(uri.p, db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, NULL) == SQLITE_OK;
    if (!ok) { sqlite3_close(*db); *db = NULL; }
    free(uri.p);
    return ok;
}

static ClackString read_cookies(const char *dir) {
    char path[2048];
    struct stat sb;
    snprintf(path, sizeof path, "%s/Network/Cookies", dir);
    if (stat(path, &sb) != 0) {
        if (errno == EPERM || errno == EACCES) return failure("access_denied", "the system denied access to the browser profile");
        snprintf(path, sizeof path, "%s/Cookies", dir);
        if (stat(path, &sb) != 0) {
            if (errno == EPERM || errno == EACCES) return failure("access_denied", "the system denied access to the browser profile");
            return failure("profile_not_found", "no Cookies database in the browser profile");
        }
    }
    int probe_fd = open(path, O_RDONLY);
    if (probe_fd < 0) {
        if (errno == EPERM || errno == EACCES)
            return failure("access_denied", "macOS blocked direct read of Chrome Cookies; connect the Clackium Bridge extension in Chrome");
    } else {
        close(probe_fd);
    }
    sqlite3 *db = NULL;
    if (!open_db(path, &db)) return failure("db_open_failed", "the Cookies database cannot be opened (access denied, locked or damaged)");

    int version = 0;
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key='version'", -1, &st, NULL) == SQLITE_OK && sqlite3_step(st) == SQLITE_ROW)
        version = sqlite3_column_int(st, 0);
    sqlite3_finalize(st);
    st = NULL;
    if (sqlite3_prepare_v2(db, "SELECT host_key,name,value,encrypted_value,path,expires_utc,is_secure,is_httponly,samesite FROM cookies",
                           -1, &st, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return failure("db_query_failed", "the Cookies database has an unknown layout");
    }

    unsigned char key[16];
    int have_key = 0;
    long count = 0, skipped = 0;
    int rc;
    Buf b = {0};
    ClackString err = {0};
    int failed = 0;
    put(&b, "{\"ok\":true,\"cookies\":[");
    while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
        const char *host = (const char *)sqlite3_column_text(st, 0);
        size_t host_len = (size_t)sqlite3_column_bytes(st, 0);
        const char *name = (const char *)sqlite3_column_text(st, 1);
        size_t name_len = (size_t)sqlite3_column_bytes(st, 1);
        const char *value = (const char *)sqlite3_column_text(st, 2);
        size_t value_len = (size_t)sqlite3_column_bytes(st, 2);
        const unsigned char *enc = sqlite3_column_blob(st, 3);
        size_t enc_len = (size_t)sqlite3_column_bytes(st, 3);
        const char *cpath = (const char *)sqlite3_column_text(st, 4);
        size_t path_len = (size_t)sqlite3_column_bytes(st, 4);
        unsigned char *plain = NULL;
        if (!host || !name || !cpath) { skipped++; continue; }
        if (enc_len) {
            if (enc_len < 3 || memcmp(enc, "v10", 3) != 0) { skipped++; continue; }
            if (!have_key) {
                CFDataRef pw = NULL;
                OSStatus ks = safe_storage(&pw);
                if (ks != errSecSuccess) {
                    char msg[160];
                    snprintf(msg, sizeof msg, "the Keychain did not give out 'Chrome Safe Storage' (status %d)", (int)ks);
                    err = failure("keychain_denied", msg);
                    failed = 1;
                    break;
                }
                have_key = derive_key((const char *)CFDataGetBytePtr(pw), (size_t)CFDataGetLength(pw), key);
                CFRelease(pw);
                if (!have_key) { err = failure("key_derivation_failed", "the cookie key cannot be derived"); failed = 1; break; }
            }
            plain = malloc(enc_len);
            long n = plain ? decrypt_v10(key, enc, enc_len, plain) : -1;
            size_t off = 0;
            if (n >= 0 && version >= 24) {
                unsigned char digest[CC_SHA256_DIGEST_LENGTH];
                CC_SHA256(host, (CC_LONG)host_len, digest);
                if (n >= (long)sizeof digest && memcmp(plain, digest, sizeof digest) == 0) off = sizeof digest;
                else n = -1;
            }
            if (n < 0) { free(plain); skipped++; continue; }
            value = (const char *)plain + off;
            value_len = (size_t)n - off;
        }
        /* Microseconds since 1601 to Unix seconds; 0 marks a session cookie. */
        int64_t expires = sqlite3_column_int64(st, 5);
        if (expires > 0) expires = expires / 1000000 - 11644473600LL;
        int same = sqlite3_column_int(st, 8);
        if (count++) put(&b, ",");
        put(&b, "{\"name\":");
        put_json(&b, name, name_len);
        put(&b, ",\"value\":");
        put_json(&b, value ? value : "", value ? value_len : 0);
        put(&b, ",\"domain\":");
        put_json(&b, host, host_len);
        put(&b, ",\"path\":");
        put_json(&b, cpath, path_len);
        char tail[160];
        snprintf(tail, sizeof tail, ",\"expires\":%lld,\"secure\":%s,\"http_only\":%s,\"same_site\":\"%s\"}", (long long)expires,
                 sqlite3_column_int(st, 6) ? "true" : "false", sqlite3_column_int(st, 7) ? "true" : "false",
                 same == 0 ? "None" : same == 1 ? "Lax" : same == 2 ? "Strict" : "");
        put(&b, tail);
        free(plain);
    }
    sqlite3_finalize(st);
    sqlite3_close(db);
    memset(key, 0, sizeof key);
    if (!failed && rc != SQLITE_DONE) { err = failure("db_read_failed", "reading the Cookies database stopped early"); failed = 1; }
    if (failed) { free(b.p); return err; }
    char tail[64];
    snprintf(tail, sizeof tail, "],\"skipped\":%ld}", skipped);
    put(&b, tail);
    return take(&b);
}

#endif

#ifdef __APPLE__
static int cookie_db_stat(const char *dir, struct stat *out) {
    char p[2048];
    snprintf(p, sizeof p, "%s/Network/Cookies", dir);
    if (stat(p, out) == 0) return 1;
    snprintf(p, sizeof p, "%s/Cookies", dir);
    return stat(p, out) == 0;
}

static void pick_active_chrome_profile(const char *home, char *out, size_t out_sz) {
    char best[1800];
    snprintf(best, sizeof best, "%s/Library/Application Support/Google/Chrome/Default", home ? home : "");
    struct stat best_st;
    int have_best = cookie_db_stat(best, &best_st);
    for (int i = 1; i <= 20; i++) {
        char cand[1800];
        snprintf(cand, sizeof cand, "%s/Library/Application Support/Google/Chrome/Profile %d", home ? home : "", i);
        struct stat st;
        if (!cookie_db_stat(cand, &st)) continue;
        if (!have_best || st.st_mtime > best_st.st_mtime || (st.st_mtime == best_st.st_mtime && st.st_size > best_st.st_size)) {
            snprintf(best, sizeof best, "%s", cand);
            best_st = st;
            have_best = 1;
        }
    }
    snprintf(out, out_sz, "%s", best);
}
#endif

/* `profile` is a profile name ("" picks the most recently active Chrome profile) or the path of a profile directory. */
ClackString ck_chrome_read_profile_cookies(ClackString profile) {
#ifdef __APPLE__
    ClackCStr cs;
    if (!clack_cstr_open(&cs, profile)) return failure("bad_profile", "the profile name holds a NUL byte");
    char dir[1800];
    int n = 0;
    if (!cs.p[0]) {
        pick_active_chrome_profile(getenv("HOME"), dir, sizeof dir);
    } else if (strchr(cs.p, '/')) {
        n = snprintf(dir, sizeof dir, "%s", cs.p);
    } else {
        const char *home = getenv("HOME");
        n = snprintf(dir, sizeof dir, "%s/Library/Application Support/Google/Chrome/%s", home ? home : "", cs.p);
    }
    clack_cstr_free(cs.heap);
    if (n < 0 || (size_t)n >= sizeof dir) return failure("bad_profile", "the profile path is too long");
    return read_cookies(dir);
#else
    (void)profile;
    return failure("unsupported_platform", "reading a browser profile is only supported on macOS");
#endif
}

/* Decrypts one hex-encoded v10 value with the given password; empty on failure. Lets the format be tested without a Keychain. */
ClackString ck_chrome_decrypt_v10_hex(ClackString password, ClackString hex) {
#ifdef __APPLE__
    size_t n = hex.len / 2;
    unsigned char *enc = malloc(n + 1), *out = malloc(n + 1), key[16];
    ClackString r = clack_str_from_cstr("");
    int ok = enc && out && hex.len % 2 == 0;
    for (size_t i = 0; ok && i < n; i++) {
        char two[3] = {hex.data[2 * i], hex.data[2 * i + 1], 0};
        enc[i] = (unsigned char)strtoul(two, NULL, 16);
    }
    if (ok && derive_key(password.data, password.len, key)) {
        long got = decrypt_v10(key, enc, n, out);
        if (got >= 0 && utf8_ok(out, (size_t)got)) r = clack_str_from_len((const char *)out, (size_t)got);
    }
    free(enc);
    free(out);
    return r;
#else
    (void)password;
    (void)hex;
    return clack_str_from_cstr("");
#endif
}
