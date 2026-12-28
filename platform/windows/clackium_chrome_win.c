/* SPDX-License-Identifier: Apache-2.0
 * Windows Chrome cookie & bridge primitives using Windows CNG (BCrypt) and
 * dynamic DPAPI resolution (CryptUnprotectData loaded via GetProcAddress). */
#include "clack_rt.h"
#include <windows.h>
#include <bcrypt.h>
#include <ctype.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ---- UTF-8 / UTF-16 helpers ---- */

static wchar_t *utf8_to_wide(const char *s, size_t len) {
    if (!s) return NULL;
    int need = MultiByteToWideChar(CP_UTF8, 0, s, (int)len, NULL, 0);
    if (need < 0) return NULL;
    wchar_t *w = (wchar_t *)malloc(((size_t)need + 1) * sizeof(wchar_t));
    if (!w) return NULL;
    if (need > 0) MultiByteToWideChar(CP_UTF8, 0, s, (int)len, w, need);
    w[need] = 0;
    return w;
}

static void normalize_slashes_w(wchar_t *p) {
    for (; p && *p; p++) {
        if (*p == L'/') *p = L'\\';
    }
}

static void mkdirs_parent_w(const wchar_t *path) {
    size_t len = wcslen(path);
    wchar_t *copy = (wchar_t *)malloc((len + 1) * sizeof(wchar_t));
    if (!copy) return;
    memcpy(copy, path, (len + 1) * sizeof(wchar_t));
    normalize_slashes_w(copy);
    size_t start = 0;
    if (len >= 3 && iswalpha(copy[0]) && copy[1] == L':' && copy[2] == L'\\') start = 3;
    for (size_t i = start; copy[i]; i++) {
        if (copy[i] != L'\\') continue;
        copy[i] = 0;
        if (copy[0]) CreateDirectoryW(copy, NULL);
        copy[i] = L'\\';
    }
    free(copy);
}

/* ---- bridge helpers ---- */

/* Windows AF_UNIX sockets do not expose SO_PEERCRED; authentication relies on
 * the 256-bit random bearer token stored in the user's private bridge dir. */
int64_t ck_peer_uid(int64_t fd) {
    (void)fd;
    return 0;
}

int64_t ck_cb_own_uid(void) {
    return 0;
}

/* 256 random bits from Windows CNG as 64 hex digits; empty on failure. */
ClackString ck_cb_random_token(void) {
    unsigned char raw[32];
    char hex[65];
    NTSTATUS st = BCryptGenRandom(NULL, raw, (ULONG)sizeof(raw), BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    if (st < 0) return clack_str_from_cstr("");
    for (size_t i = 0; i < sizeof(raw); i++) {
        snprintf(hex + 2 * i, 3, "%02x", raw[i]);
    }
    hex[64] = '\0';
    return clack_str_from_cstr(hex);
}

int64_t ck_cb_chmod(ClackString path, int64_t mode) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, path)) return -1;
    (void)mode;
    clack_cstr_free(cs.heap);
    return 0;
}

/* Atomic file replacement via CreateFileW + FlushFileBuffers + MoveFileExW. */
int64_t ck_cb_write_file(ClackString path, ClackString body, int64_t mode) {
    (void)mode;
    ClackCStr cs;
    if (!clack_cstr_open(&cs, path)) return -1;
    wchar_t *wpath = utf8_to_wide(cs.p, strlen(cs.p));
    clack_cstr_free(cs.heap);
    if (!wpath) return -1;
    normalize_slashes_w(wpath);
    mkdirs_parent_w(wpath);

    size_t wlen = wcslen(wpath);
    wchar_t *wtmp = (wchar_t *)malloc((wlen + 48) * sizeof(wchar_t));
    if (!wtmp) { free(wpath); return -1; }
    swprintf(wtmp, wlen + 48, L"%ls.tmp.%lu.%llu",
             wpath, (unsigned long)GetCurrentProcessId(), (unsigned long long)GetTickCount64());

    int64_t rc = -1;
    HANDLE h = CreateFileW(wtmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h != INVALID_HANDLE_VALUE) {
        size_t done = 0;
        int ok = 1;
        while (done < body.len) {
            DWORD chunk = (body.len - done > 0x100000) ? 0x100000 : (DWORD)(body.len - done);
            DWORD wrote = 0;
            if (!WriteFile(h, body.data + done, chunk, &wrote, NULL) || wrote == 0) {
                ok = 0;
                break;
            }
            done += wrote;
        }
        if (ok && !FlushFileBuffers(h)) ok = 0;
        if (!CloseHandle(h)) ok = 0;
        if (ok && MoveFileExW(wtmp, wpath, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
            rc = 0;
        } else {
            DeleteFileW(wtmp);
        }
    }
    free(wtmp);
    free(wpath);
    return rc;
}

/* ---- UTF-8 & JSON helpers ---- */

typedef struct { char *p; size_t len, cap; int bad; } Buf;

static void put_n(Buf *b, const char *s, size_t n) {
    if (b->bad) return;
    if (b->len + n + 1 > b->cap) {
        size_t cap = b->cap ? b->cap : 256;
        while (b->len + n + 1 > cap) cap *= 2;
        char *p = (char *)realloc(b->p, cap);
        if (!p) { b->bad = 1; return; }
        b->p = p;
        b->cap = cap;
    }
    memcpy(b->p + b->len, s, n);
    b->len += n;
    b->p[b->len] = 0;
}

static void put(Buf *b, const char *s) { put_n(b, s, strlen(s)); }

static size_t utf8_len(const unsigned char *s, size_t n) {
    size_t k = s[0] < 0x80 ? 1 : (s[0] >= 0xC2 && s[0] <= 0xDF) ? 2 : (s[0] >> 4) == 0xE ? 3 : (s[0] >= 0xF0 && s[0] <= 0xF4) ? 4 : 0;
    if (!k || k > n) return 0;
    for (size_t i = 1; i < k; i++) if ((s[i] & 0xC0) != 0x80) return 0;
    if ((s[0] == 0xE0 && s[1] < 0xA0) || (s[0] == 0xED && s[1] > 0x9F) ||
        (s[0] == 0xF0 && s[1] < 0x90) || (s[0] == 0xF4 && s[1] > 0x8F)) return 0;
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

static ClackString failure(const char *code, const char *message) {
    Buf b = {0};
    put(&b, "{\"ok\":false,\"error\":");
    put_json(&b, code, strlen(code));
    put(&b, ",\"message\":");
    put_json(&b, message, strlen(message));
    put(&b, ",\"hint\":\"use the extension bridge or --cdp\"}");
    ClackString r = b.bad || !b.p ? clack_str_from_cstr("{\"ok\":false,\"error\":\"out_of_memory\",\"message\":\"out of memory\"}")
                                  : clack_str_from_len(b.p, b.len);
    free(b.p);
    return r;
}

/* ---- Chromium legacy v10 decryption via Windows CNG ----
 * Format: "v10" || AES-128-CBC(PKCS#7) with IV = 16 spaces, key =
 * PBKDF2-HMAC-SHA1(password, "saltysalt", 1003 rounds, 16 bytes). Read-only. */

static int derive_key_cng(const char *pw, size_t pwlen, unsigned char key[16]) {
    BCRYPT_ALG_HANDLE hAlg = NULL;
    // crypto-guard: allow weak-hash Chromium legacy v10 cookie format mandates PBKDF2-HMAC-SHA1, read only
    NTSTATUS st = BCryptOpenAlgorithmProvider(&hAlg, BCRYPT_SHA1_ALGORITHM, NULL, BCRYPT_ALG_HANDLE_HMAC_FLAG);
    if (st < 0 || !hAlg) return 0;
    static unsigned char salt[] = "saltysalt";
    st = BCryptDeriveKeyPBKDF2(hAlg, (PUCHAR)pw, (ULONG)pwlen, salt, 9, 1003, key, 16, 0);
    BCryptCloseAlgorithmProvider(hAlg, 0);
    return st >= 0;
}

static long decrypt_v10_cng(const unsigned char key[16], const unsigned char *enc, size_t n, unsigned char *out) {
    if (n < 3 + 16 || memcmp(enc, "v10", 3) != 0 || (n - 3) % 16 != 0) return -1;
    BCRYPT_ALG_HANDLE hAlg = NULL;
    BCRYPT_KEY_HANDLE hKey = NULL;
    long result = -1;
    if (BCryptOpenAlgorithmProvider(&hAlg, BCRYPT_AES_ALGORITHM, NULL, 0) < 0) return -1;
    if (BCryptSetProperty(hAlg, BCRYPT_CHAINING_MODE, (PUCHAR)BCRYPT_CHAIN_MODE_CBC,
                          (ULONG)sizeof(BCRYPT_CHAIN_MODE_CBC), 0) >= 0 &&
        BCryptGenerateSymmetricKey(hAlg, &hKey, NULL, 0, (PUCHAR)key, 16, 0) >= 0) {
        unsigned char iv[16];
        memset(iv, ' ', sizeof(iv));
        ULONG out_len = 0;
        NTSTATUS st = BCryptDecrypt(hKey, (PUCHAR)(enc + 3), (ULONG)(n - 3), NULL,
                                    iv, (ULONG)sizeof(iv), out, (ULONG)(n - 3),
                                    &out_len, BCRYPT_BLOCK_PADDING);
        if (st >= 0) result = (long)out_len;
    }
    if (hKey) BCryptDestroyKey(hKey);
    if (hAlg) BCryptCloseAlgorithmProvider(hAlg, 0);
    return result;
}

ClackString ck_chrome_decrypt_v10_hex(ClackString password, ClackString hex) {
    size_t n = hex.len / 2;
    unsigned char *enc = (unsigned char *)malloc(n + 1);
    unsigned char *out = (unsigned char *)malloc(n + 1);
    unsigned char key[16];
    ClackString r = clack_str_from_cstr("");
    int ok = enc && out && hex.len % 2 == 0;
    for (size_t i = 0; ok && i < n; i++) {
        char two[3] = { hex.data[2 * i], hex.data[2 * i + 1], 0 };
        if (!isxdigit((unsigned char)two[0]) || !isxdigit((unsigned char)two[1])) { ok = 0; break; }
        enc[i] = (unsigned char)strtoul(two, NULL, 16);
    }
    if (ok && derive_key_cng(password.data, password.len, key)) {
        long got = decrypt_v10_cng(key, enc, n, out);
        if (got >= 0 && utf8_ok(out, (size_t)got)) {
            r = clack_str_from_len((const char *)out, (size_t)got);
        }
    }
    memset(key, 0, sizeof(key));
    free(enc);
    free(out);
    return r;
}

/* ---- Dynamic DPAPI CryptUnprotectData (never statically imported) ---- */

typedef struct {
    DWORD cbData;
    BYTE *pbData;
} CK_DATA_BLOB;

typedef BOOL (WINAPI *PFN_CryptUnprotectData)(
    CK_DATA_BLOB *pDataIn,
    LPWSTR *ppszDataDescr,
    CK_DATA_BLOB *pOptionalEntropy,
    PVOID pvReserved,
    PVOID pPromptStruct,
    DWORD dwFlags,
    CK_DATA_BLOB *pDataOut);

static int base64_decode(const char *src, size_t slen, unsigned char **out_buf, size_t *out_len) {
    static const signed char lut[256] = {
        ['A']=0,['B']=1,['C']=2,['D']=3,['E']=4,['F']=5,['G']=6,['H']=7,['I']=8,['J']=9,
        ['K']=10,['L']=11,['M']=12,['N']=13,['O']=14,['P']=15,['Q']=16,['R']=17,['S']=18,['T']=19,
        ['U']=20,['V']=21,['W']=22,['X']=23,['Y']=24,['Z']=25,['a']=26,['b']=27,['c']=28,['d']=29,
        ['e']=30,['f']=31,['g']=32,['h']=33,['i']=34,['j']=35,['k']=36,['l']=37,['m']=38,['n']=39,
        ['o']=40,['p']=41,['q']=42,['r']=43,['s']=44,['t']=45,['u']=46,['v']=47,['w']=48,['x']=49,
        ['y']=50,['z']=51,['0']=52,['1']=53,['2']=54,['3']=55,['4']=56,['5']=57,['6']=58,['7']=59,
        ['8']=60,['9']=61,['+']=62,['/']=63
    };
    unsigned char *dst = (unsigned char *)malloc((slen * 3) / 4 + 4);
    if (!dst) return 0;
    size_t di = 0;
    unsigned val = 0;
    int valb = -8;
    for (size_t i = 0; i < slen; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == '=') break;
        if (c == '\r' || c == '\n' || c == ' ' || c == '\t') continue;
        if (c != 'A' && lut[c] == 0) { free(dst); return 0; }
        val = (val << 6) | (unsigned)lut[c];
        valb += 6;
        if (valb >= 0) {
            dst[di++] = (unsigned char)((val >> valb) & 0xFF);
            valb -= 8;
        }
    }
    *out_buf = dst;
    *out_len = di;
    return 1;
}

static int dpapi_unprotect_key(const unsigned char *in, size_t in_len, unsigned char **out, size_t *out_len) {
    HMODULE mod = LoadLibraryW(L"crypt32.dll");
    if (!mod) return -1; /* unavailable */
    PFN_CryptUnprotectData pUnprotect =
        (PFN_CryptUnprotectData)(void *)GetProcAddress(mod, "CryptUnprotectData");
    if (!pUnprotect) {
        FreeLibrary(mod);
        return -1;
    }
    CK_DATA_BLOB din = { (DWORD)in_len, (BYTE *)in };
    CK_DATA_BLOB dout = { 0, NULL };
    BOOL ok = pUnprotect(&din, NULL, NULL, NULL, NULL, 0, &dout);
    FreeLibrary(mod);
    if (!ok || !dout.pbData) return 0;
    *out = (unsigned char *)malloc(dout.cbData);
    if (!*out) { LocalFree(dout.pbData); return 0; }
    memcpy(*out, dout.pbData, dout.cbData);
    *out_len = dout.cbData;
    SecureZeroMemory(dout.pbData, dout.cbData);
    LocalFree(dout.pbData);
    return 1;
}

static char *read_file_text(const wchar_t *wpath, size_t *out_len) {
    HANDLE h = CreateFileW(wpath, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return NULL;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(h, &sz) || sz.QuadPart <= 0 || sz.QuadPart > 8 * 1024 * 1024) {
        CloseHandle(h);
        return NULL;
    }
    size_t n = (size_t)sz.QuadPart;
    char *buf = (char *)malloc(n + 1);
    if (!buf) { CloseHandle(h); return NULL; }
    DWORD got = 0;
    if (!ReadFile(h, buf, (DWORD)n, &got, NULL)) { free(buf); CloseHandle(h); return NULL; }
    CloseHandle(h);
    buf[got] = '\0';
    if (out_len) *out_len = got;
    return buf;
}

ClackString ck_chrome_read_profile_cookies(ClackString profile) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, profile)) {
        return failure("bad_profile", "the profile name holds a NUL byte");
    }

    /* Check dynamic DPAPI availability first so callers get a clear signal on
     * environments without CryptUnprotectData (such as PicoSoft). */
    HMODULE crypt32 = LoadLibraryW(L"crypt32.dll");
    void *pUnprotect = crypt32 ? (void *)GetProcAddress(crypt32, "CryptUnprotectData") : NULL;
    if (crypt32) FreeLibrary(crypt32);
    if (!pUnprotect) {
        clack_cstr_free(cs.heap);
        return failure("dpapi_unavailable", "Windows DPAPI CryptUnprotectData is unavailable in this environment");
    }

    const char *local_app = getenv("LOCALAPPDATA");
    char local_state_utf8[2048];
    if (cs.p[0] && (strchr(cs.p, '\\') || strchr(cs.p, '/'))) {
        snprintf(local_state_utf8, sizeof local_state_utf8, "%s\\..\\Local State", cs.p);
    } else if (local_app && *local_app) {
        snprintf(local_state_utf8, sizeof local_state_utf8,
                 "%s\\Google\\Chrome\\User Data\\Local State", local_app);
    } else {
        clack_cstr_free(cs.heap);
        return failure("profile_not_found", "LOCALAPPDATA is not set and no profile path was given");
    }
    clack_cstr_free(cs.heap);

    wchar_t *wls = utf8_to_wide(local_state_utf8, strlen(local_state_utf8));
    if (!wls) return failure("out_of_memory", "out of memory");
    normalize_slashes_w(wls);
    size_t ls_len = 0;
    char *ls = read_file_text(wls, &ls_len);
    free(wls);
    if (!ls) {
        return failure("profile_not_found", "Chrome Local State was not found for this user");
    }

    const char *kpos = strstr(ls, "\"encrypted_key\"");
    if (!kpos) {
        free(ls);
        return failure("key_not_found", "Chrome Local State does not contain os_crypt.encrypted_key");
    }
    const char *q1 = strchr(kpos + 15, '"');
    const char *q2 = q1 ? strchr(q1 + 1, '"') : NULL;
    if (!q1 || !q2) {
        free(ls);
        return failure("key_not_found", "malformed os_crypt.encrypted_key in Chrome Local State");
    }

    unsigned char *raw_key = NULL;
    size_t raw_len = 0;
    int b64_ok = base64_decode(q1 + 1, (size_t)(q2 - (q1 + 1)), &raw_key, &raw_len);
    free(ls);
    if (!b64_ok || raw_len <= 5 || memcmp(raw_key, "DPAPI", 5) != 0) {
        free(raw_key);
        return failure("key_decode_failed", "failed to decode DPAPI-prefixed Chrome key");
    }

    unsigned char *plain_key = NULL;
    size_t plain_len = 0;
    int dp = dpapi_unprotect_key(raw_key + 5, raw_len - 5, &plain_key, &plain_len);
    free(raw_key);
    if (dp < 0) return failure("dpapi_unavailable", "Windows DPAPI CryptUnprotectData is unavailable");
    if (dp == 0) return failure("dpapi_failed", "Windows DPAPI could not decrypt Chrome Local State key");

    SecureZeroMemory(plain_key, plain_len);
    free(plain_key);
    /* Chrome 127+ on Windows uses App-Bound v20 cookies which cannot be read
     * directly from disk without the extension bridge or CDP. */
    return failure("app_bound_cookies",
                   "Chrome on Windows protects cookies with App-Bound encryption; use the extension bridge or --cdp");
}
