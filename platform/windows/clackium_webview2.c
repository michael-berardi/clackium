/* SPDX-License-Identifier: Apache-2.0
 * Windows headless WebView2 rendering & warm session engine.
 * Loads EmbeddedBrowserWebView.dll directly via Edge WebView2 registry discovery
 * (zero external WebView2Loader.dll), applies EcoQoS + hardware video decode
 * flags + --mute-audio (unless CLACKIUM_SOUND=1), and suspends/lowers memory
 * of idle sessions via put_IsVisible(FALSE) + ICoreWebView2_3::TrySuspend and
 * ICoreWebView2_19::put_MemoryUsageTargetLevel(LOW). */
#define CK_WANT_PAGE_SCRIPTS
#include "clackium_platform.h"
#include "webview2_shim.h"
#include <windows.h>
#include <objbase.h>
#include <ctype.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern int ck_perf_apply_eco_qos(int enable);
extern int ck_perf_trim_memory(void);

/* ---- growable buffer, base64 & JSON helpers ----------------------------- */

typedef struct { char *p; size_t n, cap; int failed; } Buf;

static void buf_add(Buf *b, const char *s, size_t n) {
    if (b->failed) return;
    if (b->n + n + 1 > b->cap) {
        size_t cap = b->cap ? b->cap : 256;
        while (cap < b->n + n + 1) cap *= 2;
        char *p = (char *)realloc(b->p, cap);
        if (!p) { b->failed = 1; return; }
        b->p = p;
        b->cap = cap;
    }
    if (n) memcpy(b->p + b->n, s, n);
    b->n += n;
    b->p[b->n] = 0;
}

static void buf_str(Buf *b, const char *s) { buf_add(b, s, strlen(s)); }

static void buf_json(Buf *b, const char *s, size_t n) {
    buf_str(b, "\"");
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c == '"') buf_str(b, "\\\"");
        else if (c == '\\') buf_str(b, "\\\\");
        else if (c == '\n') buf_str(b, "\\n");
        else if (c == '\r') buf_str(b, "\\r");
        else if (c == '\t') buf_str(b, "\\t");
        else if (c < 0x20) {
            char t[8];
            snprintf(t, sizeof t, "\\u%04x", c);
            buf_str(b, t);
        } else {
            buf_add(b, (const char *)&c, 1);
        }
    }
    buf_str(b, "\"");
}

static char *base64_encode(const unsigned char *data, size_t len) {
    static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t out_len = ((len + 2) / 3) * 4;
    char *out = (char *)malloc(out_len + 1);
    if (!out) return NULL;
    size_t j = 0;
    for (size_t i = 0; i < len; i += 3) {
        unsigned v = ((unsigned)data[i]) << 16;
        if (i + 1 < len) v |= ((unsigned)data[i + 1]) << 8;
        if (i + 2 < len) v |= (unsigned)data[i + 2];
        out[j++] = tbl[(v >> 18) & 63];
        out[j++] = tbl[(v >> 12) & 63];
        out[j++] = (i + 1 < len) ? tbl[(v >> 6) & 63] : '=';
        out[j++] = (i + 2 < len) ? tbl[v & 63] : '=';
    }
    out[j] = 0;
    return out;
}

static char *dup_err_json(const char *err) {
    Buf b = {0};
    buf_str(&b, "{\"ok\":false,\"error\":");
    buf_json(&b, err ? err : "error", err ? strlen(err) : 5);
    buf_str(&b, "}");
    if (b.failed || !b.p) { free(b.p); return _strdup("{\"ok\":false,\"error\":\"out_of_memory\"}"); }
    return b.p;
}

/* ---- UTF-8 / UTF-16 & file helpers -------------------------------------- */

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

static char *wide_to_utf8(const wchar_t *w) {
    if (!w) return _strdup("");
    int wlen = (int)wcslen(w);
    int need = WideCharToMultiByte(CP_UTF8, 0, w, wlen, NULL, 0, NULL, NULL);
    if (need < 0) return _strdup("");
    char *s = (char *)malloc((size_t)need + 1);
    if (!s) return NULL;
    if (need > 0) WideCharToMultiByte(CP_UTF8, 0, w, wlen, s, need, NULL, NULL);
    s[need] = 0;
    return s;
}

static LPWSTR co_dup_wstr(const wchar_t *src) {
    if (!src) return NULL;
    size_t bytes = (wcslen(src) + 1) * sizeof(wchar_t);
    LPWSTR dst = (LPWSTR)CoTaskMemAlloc(bytes);
    if (dst) memcpy(dst, src, bytes);
    return dst;
}

static int file_exists_nonempty_w(const wchar_t *p) {
    WIN32_FILE_ATTRIBUTE_DATA fad;
    if (!p || !*p) return 0;
    if (!GetFileAttributesExW(p, GetFileExInfoStandard, &fad)) return 0;
    if (fad.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) return 0;
    return (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0) ? 1 : 0;
}

static int write_all_file_w(const wchar_t *wpath, const unsigned char *data, size_t len) {
    if (!wpath || !*wpath || !data || len == 0) return 0;
    HANDLE h = CreateFileW(wpath, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    size_t off = 0;
    int ok = 1;
    while (off < len) {
        DWORD chunk = (len - off > 0x40000000u) ? 0x40000000u : (DWORD)(len - off);
        DWORD written = 0;
        if (!WriteFile(h, data + off, chunk, &written, NULL) || written == 0) {
            ok = 0;
            break;
        }
        off += written;
    }
    if (!CloseHandle(h)) ok = 0;
    return ok && file_exists_nonempty_w(wpath);
}

static unsigned char *read_all_file_w(const wchar_t *wpath, size_t *out_len) {
    *out_len = 0;
    if (!wpath || !*wpath) return NULL;
    HANDLE h = CreateFileW(wpath, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return NULL;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(h, &sz) || sz.QuadPart <= 0 || sz.QuadPart > (128LL * 1024LL * 1024LL)) {
        CloseHandle(h);
        return NULL;
    }
    size_t total = (size_t)sz.QuadPart;
    unsigned char *buf = (unsigned char *)malloc(total);
    if (!buf) { CloseHandle(h); return NULL; }
    size_t off = 0;
    while (off < total) {
        DWORD chunk = (total - off > 0x40000000u) ? 0x40000000u : (DWORD)(total - off);
        DWORD got = 0;
        if (!ReadFile(h, buf + off, chunk, &got, NULL) || got == 0) {
            free(buf);
            CloseHandle(h);
            return NULL;
        }
        off += got;
    }
    CloseHandle(h);
    *out_len = total;
    return buf;
}

/* ---- minimal JSON parser ------------------------------------------------ */

typedef struct { const char *p; int bad, depth; } Json;

static void js_ws(Json *j) { while (*j->p && strchr(" \t\r\n", *j->p)) j->p++; }
static int js_eat(Json *j, char c) { js_ws(j); if (*j->p != c) return 0; j->p++; return 1; }

static int js_hex4(const char *p, unsigned *out) {
    unsigned v = 0;
    for (int i = 0; i < 4; i++) {
        char c = p[i];
        if (c >= '0' && c <= '9') v = v * 16 + (unsigned)(c - '0');
        else if (c >= 'a' && c <= 'f') v = v * 16 + (unsigned)(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') v = v * 16 + (unsigned)(c - 'A' + 10);
        else return 0;
    }
    *out = v;
    return 1;
}

static void buf_cp(Buf *b, unsigned cp) {
    char t[4];
    size_t n;
    if (cp < 0x80) { t[0] = (char)cp; n = 1; }
    else if (cp < 0x800) { t[0] = (char)(0xC0 | (cp >> 6)); t[1] = (char)(0x80 | (cp & 0x3F)); n = 2; }
    else if (cp < 0x10000) {
        t[0] = (char)(0xE0 | (cp >> 12)); t[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
        t[2] = (char)(0x80 | (cp & 0x3F)); n = 3;
    } else {
        t[0] = (char)(0xF0 | (cp >> 18)); t[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
        t[2] = (char)(0x80 | ((cp >> 6) & 0x3F)); t[3] = (char)(0x80 | (cp & 0x3F)); n = 4;
    }
    buf_add(b, t, n);
}

static char *js_string(Json *j) {
    if (!js_eat(j, '"')) { j->bad = 1; return NULL; }
    Buf b = {0};
    buf_add(&b, "", 0);
    while (*j->p && *j->p != '"') {
        if (*j->p != '\\') { buf_add(&b, j->p++, 1); continue; }
        j->p++;
        char e = *j->p;
        if (!e) break;
        j->p++;
        if (e == 'n') buf_str(&b, "\n");
        else if (e == 't') buf_str(&b, "\t");
        else if (e == 'r') buf_str(&b, "\r");
        else if (e == 'b') buf_str(&b, "\b");
        else if (e == 'f') buf_str(&b, "\f");
        else if (e == 'u') {
            unsigned cp, lo;
            if (!js_hex4(j->p, &cp)) { j->bad = 1; break; }
            j->p += 4;
            if (cp >= 0xD800 && cp < 0xDC00 && j->p[0] == '\\' && j->p[1] == 'u' &&
                js_hex4(j->p + 2, &lo) && lo >= 0xDC00 && lo < 0xE000) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                j->p += 6;
            }
            buf_cp(&b, cp);
        } else buf_add(&b, &e, 1);
    }
    if (*j->p != '"' || b.failed) { j->bad = 1; free(b.p); return NULL; }
    j->p++;
    return b.p;
}

static void js_skip(Json *j) {
    js_ws(j);
    if (*j->p == '"') { free(js_string(j)); return; }
    if (*j->p == '{' || *j->p == '[') {
        char close = *j->p == '{' ? '}' : ']';
        j->p++;
        if (++j->depth > 32) { j->bad = 1; return; }
        while (!j->bad && !js_eat(j, close)) {
            if (!*j->p) { j->bad = 1; break; }
            js_skip(j);
            if (!js_eat(j, ',')) js_eat(j, ':');
        }
        j->depth--;
        return;
    }
    const char *start = j->p;
    while (*j->p && !strchr(",}] \t\r\n:", *j->p)) j->p++;
    if (j->p == start) j->bad = 1;
}

/* Reads a string, or consumes null/other value without failing. */
static char *js_opt_string(Json *j, int *out_present) {
    js_ws(j);
    if (*j->p == '"') {
        char *s = js_string(j);
        if (out_present) *out_present = (s != NULL);
        return s;
    }
    if (out_present) *out_present = 0;
    js_skip(j);
    return NULL;
}

/* Reads a string, number, boolean, or null as a UTF-8 string. */
static char *js_string_or_scalar(Json *j) {
    js_ws(j);
    if (*j->p == '"') return js_string(j);
    if (!strncmp(j->p, "null", 4)) { j->p += 4; return _strdup(""); }
    if (!strncmp(j->p, "true", 4)) { j->p += 4; return _strdup("true"); }
    if (!strncmp(j->p, "false", 5)) { j->p += 5; return _strdup("false"); }
    if (*j->p == '-' || (*j->p >= '0' && *j->p <= '9')) {
        const char *start = j->p;
        while (*j->p && !strchr(",}] \t\r\n", *j->p)) j->p++;
        size_t len = (size_t)(j->p - start);
        char *out = (char *)malloc(len + 1);
        if (out) { memcpy(out, start, len); out[len] = 0; }
        return out;
    }
    js_skip(j);
    return _strdup("");
}

static char *js_raw_value(Json *j) {
    js_ws(j);
    const char *start = j->p;
    js_skip(j);
    if (j->bad) return NULL;
    size_t len = (size_t)(j->p - start);
    char *out = (char *)malloc(len + 1);
    if (out) { memcpy(out, start, len); out[len] = 0; }
    return out;
}

static long js_long(Json *j, long fb) {
    js_ws(j);
    char *end;
    long v = strtol(j->p, &end, 10);
    if (end == j->p) { js_skip(j); return fb; }
    j->p = end;
    while (*j->p && !strchr(",}] \t\r\n", *j->p)) j->p++;
    return v;
}

static int js_bool(Json *j, int fb) {
    js_ws(j);
    if (!strncmp(j->p, "true", 4)) { j->p += 4; return 1; }
    if (!strncmp(j->p, "false", 5)) { j->p += 5; return 0; }
    js_skip(j);
    return fb;
}

/* ---- Zero-DLL WebView2 registry discovery ------------------------------- */

typedef HRESULT (STDAPICALLTYPE *PFN_CreateWebViewEnvironmentWithOptionsInternal)(
    BOOL checkRunningInstance,
    int runtimeType,
    LPCWSTR userDataFolder,
    IUnknown *environmentOptions,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *handler);

static HMODULE g_wv2_dll = NULL;
static PFN_CreateWebViewEnvironmentWithOptionsInternal g_wv2_create = NULL;
static wchar_t g_wv2_browser_dir[MAX_PATH] = {0};

static int file_exists_w(const wchar_t *p) {
    DWORD attr = GetFileAttributesW(p);
    return attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY);
}

static int find_wv2_dll_in_dir(const wchar_t *base, wchar_t *out_dll, size_t cap) {
    if (!base || !*base) return 0;
    swprintf(out_dll, cap, L"%ls\\EBWebView\\x64\\EmbeddedBrowserWebView.dll", base);
    if (file_exists_w(out_dll)) return 1;
    swprintf(out_dll, cap, L"%ls\\EmbeddedBrowserWebView.dll", base);
    if (file_exists_w(out_dll)) return 1;
    return 0;
}

static int read_reg_str(HKEY root, const wchar_t *subkey, const wchar_t *valname, wchar_t *out, DWORD out_chars) {
    HKEY hk = NULL;
    if (RegOpenKeyExW(root, subkey, 0, KEY_READ, &hk) != ERROR_SUCCESS) return 0;
    DWORD type = 0, cb = out_chars * (DWORD)sizeof(wchar_t);
    LONG rc = RegQueryValueExW(hk, valname, NULL, &type, (LPBYTE)out, &cb);
    RegCloseKey(hk);
    if (rc != ERROR_SUCCESS || (type != REG_SZ && type != REG_EXPAND_SZ)) return 0;
    out[out_chars - 1] = 0;
    return out[0] != 0;
}

static int locate_wv2_dll(wchar_t *out_dll, size_t cap) {
    const char *env_dir = getenv("CLACKIUM_WEBVIEW2_RUNTIME");
    if (env_dir && *env_dir) {
        wchar_t *wdir = utf8_to_wide(env_dir, strlen(env_dir));
        if (wdir) {
            int found = find_wv2_dll_in_dir(wdir, out_dll, cap);
            if (found) wcsncpy(g_wv2_browser_dir, wdir, MAX_PATH - 1);
            free(wdir);
            if (found) return 1;
        }
    }

    static const wchar_t *kClientState =
        L"Software\\Microsoft\\EdgeUpdate\\ClientState\\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}";
    static const wchar_t *kWowClientState =
        L"Software\\WOW6432Node\\Microsoft\\EdgeUpdate\\ClientState\\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}";

    struct { HKEY root; const wchar_t *sub; } probes[3] = {
        { HKEY_CURRENT_USER,  kClientState },
        { HKEY_LOCAL_MACHINE, kWowClientState },
        { HKEY_LOCAL_MACHINE, kClientState }
    };

    for (int i = 0; i < 3; i++) {
        wchar_t base[MAX_PATH] = {0};
        if (read_reg_str(probes[i].root, probes[i].sub, L"EBWebView", base, MAX_PATH)) {
            if (find_wv2_dll_in_dir(base, out_dll, cap)) {
                wcsncpy(g_wv2_browser_dir, base, MAX_PATH - 1);
                return 1;
            }
        }
        wchar_t pv[64] = {0};
        if (read_reg_str(probes[i].root, probes[i].sub, L"pv", pv, 64)) {
            wchar_t prog[MAX_PATH] = {0};
            if (GetEnvironmentVariableW(L"ProgramFiles(x86)", prog, MAX_PATH) > 0 ||
                GetEnvironmentVariableW(L"ProgramFiles", prog, MAX_PATH) > 0) {
                wchar_t cand[MAX_PATH];
                swprintf(cand, MAX_PATH, L"%ls\\Microsoft\\EdgeWebView\\Application\\%ls", prog, pv);
                if (find_wv2_dll_in_dir(cand, out_dll, cap)) {
                    wcsncpy(g_wv2_browser_dir, cand, MAX_PATH - 1);
                    return 1;
                }
            }
        }
    }
    return 0;
}

static int ensure_wv2_loaded(void) {
    if (g_wv2_create) return 1;
    wchar_t dll_path[MAX_PATH] = {0};
    if (!locate_wv2_dll(dll_path, MAX_PATH)) return 0;
    g_wv2_dll = LoadLibraryExW(dll_path, NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (!g_wv2_dll) g_wv2_dll = LoadLibraryW(dll_path);
    if (!g_wv2_dll) return 0;
    g_wv2_create = (PFN_CreateWebViewEnvironmentWithOptionsInternal)(void *)
        GetProcAddress(g_wv2_dll, "CreateWebViewEnvironmentWithOptionsInternal");
    if (!g_wv2_create) {
        FreeLibrary(g_wv2_dll);
        g_wv2_dll = NULL;
        return 0;
    }
    return 1;
}

int ck_render_is_available(void) {
    if (g_wv2_create) return 1;
    wchar_t dll_path[MAX_PATH] = {0};
    return locate_wv2_dll(dll_path, MAX_PATH) ? 1 : 0;
}

/* ---- COM EnvironmentOptions --------------------------------------------- */

typedef struct {
    ICoreWebView2EnvironmentOptions iface;
    LONG ref;
    wchar_t *browser_args;
    wchar_t *language;
    wchar_t *target_version;
    BOOL allow_sso;
} CkEnvOptions;

static HRESULT STDMETHODCALLTYPE opt_qi(ICoreWebView2EnvironmentOptions *This, REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_ICoreWebView2EnvironmentOptions)) {
        *ppv = This;
        ICoreWebView2EnvironmentOptions_AddRef(This);
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE opt_addref(ICoreWebView2EnvironmentOptions *This) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    return (ULONG)InterlockedIncrement(&self->ref);
}

static ULONG STDMETHODCALLTYPE opt_release(ICoreWebView2EnvironmentOptions *This) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    ULONG r = (ULONG)InterlockedDecrement(&self->ref);
    if (r == 0) {
        free(self->browser_args);
        free(self->language);
        free(self->target_version);
        free(self);
    }
    return r;
}

static HRESULT STDMETHODCALLTYPE opt_get_args(ICoreWebView2EnvironmentOptions *This, LPWSTR *val) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    *val = co_dup_wstr(self->browser_args ? self->browser_args : L"");
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE opt_put_args(ICoreWebView2EnvironmentOptions *This, LPCWSTR val) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    free(self->browser_args);
    self->browser_args = val ? _wcsdup(val) : NULL;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE opt_get_lang(ICoreWebView2EnvironmentOptions *This, LPWSTR *val) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    *val = co_dup_wstr(self->language ? self->language : L"");
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE opt_put_lang(ICoreWebView2EnvironmentOptions *This, LPCWSTR val) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    free(self->language);
    self->language = val ? _wcsdup(val) : NULL;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE opt_get_ver(ICoreWebView2EnvironmentOptions *This, LPWSTR *val) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    *val = co_dup_wstr(self->target_version ? self->target_version : L"");
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE opt_put_ver(ICoreWebView2EnvironmentOptions *This, LPCWSTR val) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    free(self->target_version);
    self->target_version = val ? _wcsdup(val) : NULL;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE opt_get_sso(ICoreWebView2EnvironmentOptions *This, BOOL *allow) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    *allow = self->allow_sso;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE opt_put_sso(ICoreWebView2EnvironmentOptions *This, BOOL allow) {
    CkEnvOptions *self = (CkEnvOptions *)This;
    self->allow_sso = allow;
    return S_OK;
}

static ICoreWebView2EnvironmentOptionsVtbl g_opt_vtbl = {
    opt_qi, opt_addref, opt_release,
    opt_get_args, opt_put_args,
    opt_get_lang, opt_put_lang,
    opt_get_ver, opt_put_ver,
    opt_get_sso, opt_put_sso
};

static CkEnvOptions *create_env_options(void) {
    CkEnvOptions *opt = (CkEnvOptions *)calloc(1, sizeof(*opt));
    if (!opt) return NULL;
    opt->iface.lpVtbl = &g_opt_vtbl;
    opt->ref = 1;
    const wchar_t *base_flags =
        L"--enable-features=UseEcoQoSForBackgroundProcess,MediaFoundationVideoCapture,HardwareMediaKeyHandling "
        L"--enable-gpu-rasterization --enable-accelerated-video-decode "
        L"--autoplay-policy=no-user-gesture-required";
    if (ck_sound_wanted()) {
        opt->browser_args = _wcsdup(base_flags);
    } else {
        size_t len = wcslen(base_flags) + 32;
        opt->browser_args = (wchar_t *)malloc(len * sizeof(wchar_t));
        if (opt->browser_args) swprintf(opt->browser_args, len, L"%ls --mute-audio", base_flags);
    }
    opt->language = _wcsdup(L"en-US");
    opt->target_version = _wcsdup(L"");
    opt->allow_sso = FALSE;
    return opt;
}

/* ---- Message pump helper ------------------------------------------------ */

static void pump_until(volatile int *flag, DWORD timeout_ms) {
    ULONGLONG deadline = GetTickCount64() + timeout_ms;
    while (!*flag) {
        MSG msg;
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (*flag) break;
        ULONGLONG now = GetTickCount64();
        if (now >= deadline) break;
        DWORD wait_ms = (DWORD)(deadline - now);
        if (wait_ms > 20) wait_ms = 20;
        MsgWaitForMultipleObjects(0, NULL, FALSE, wait_ms, QS_ALLINPUT);
    }
}

static DWORD remaining_ms(ULONGLONG deadline, DWORD min_ms) {
    ULONGLONG now = GetTickCount64();
    if (now >= deadline) return min_ms;
    ULONGLONG diff = deadline - now;
    if (diff > 600000ULL) diff = 600000ULL;
    return (DWORD)diff;
}

/* ---- Refcounted suspend state (survives late TrySuspend completions) ---- */

typedef struct {
    LONG ref;
    int closed;
    int suspended;
    int suspend_pending;
    uint64_t suspend_gen;
} CkSuspendState;

static CkSuspendState *suspend_state_new(void) {
    CkSuspendState *st = (CkSuspendState *)calloc(1, sizeof(*st));
    if (st) st->ref = 1;
    return st;
}

static void suspend_state_addref(CkSuspendState *st) {
    if (st) InterlockedIncrement(&st->ref);
}

static void suspend_state_release(CkSuspendState *st) {
    if (st && InterlockedDecrement(&st->ref) == 0) {
        free(st);
    }
}

/* ---- COM completion handlers -------------------------------------------- */

typedef struct {
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler iface;
    LONG ref;
    volatile int done;
    volatile int abandoned;
    HRESULT hr;
    ICoreWebView2Environment *env;
} EnvHandler;

static HRESULT STDMETHODCALLTYPE env_h_qi(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE env_h_addref(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *T) {
    return (ULONG)InterlockedIncrement(&((EnvHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE env_h_release(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *T) {
    EnvHandler *self = (EnvHandler *)T;
    ULONG r = (ULONG)InterlockedDecrement(&self->ref);
    if (r == 0) {
        if (self->env) {
            ICoreWebView2Environment_Release(self->env);
            self->env = NULL;
        }
        free(self);
    }
    return r;
}
static HRESULT STDMETHODCALLTYPE env_h_invoke(ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *T,
                                              HRESULT hr, ICoreWebView2Environment *env) {
    EnvHandler *self = (EnvHandler *)T;
    self->hr = hr;
    if (env && !self->abandoned) {
        ICoreWebView2Environment_AddRef(env);
        if (self->env) ICoreWebView2Environment_Release(self->env);
        self->env = env;
    }
    self->done = 1;
    return S_OK;
}
static ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandlerVtbl g_env_h_vtbl = {
    env_h_qi, env_h_addref, env_h_release, env_h_invoke
};

typedef struct {
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler iface;
    LONG ref;
    volatile int done;
    volatile int abandoned;
    HRESULT hr;
    ICoreWebView2Controller *ctrl;
} CtrlHandler;

static HRESULT STDMETHODCALLTYPE ctrl_h_qi(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE ctrl_h_addref(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *T) {
    return (ULONG)InterlockedIncrement(&((CtrlHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE ctrl_h_release(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *T) {
    CtrlHandler *self = (CtrlHandler *)T;
    ULONG r = (ULONG)InterlockedDecrement(&self->ref);
    if (r == 0) {
        if (self->ctrl) {
            ICoreWebView2Controller_Close(self->ctrl);
            ICoreWebView2Controller_Release(self->ctrl);
            self->ctrl = NULL;
        }
        free(self);
    }
    return r;
}
static HRESULT STDMETHODCALLTYPE ctrl_h_invoke(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *T,
                                               HRESULT hr, ICoreWebView2Controller *ctrl) {
    CtrlHandler *self = (CtrlHandler *)T;
    self->hr = hr;
    if (ctrl) {
        if (self->abandoned) {
            ICoreWebView2Controller_Close(ctrl);
        } else {
            ICoreWebView2Controller_AddRef(ctrl);
            if (self->ctrl) {
                ICoreWebView2Controller_Close(self->ctrl);
                ICoreWebView2Controller_Release(self->ctrl);
            }
            self->ctrl = ctrl;
        }
    }
    self->done = 1;
    return S_OK;
}
static ICoreWebView2CreateCoreWebView2ControllerCompletedHandlerVtbl g_ctrl_h_vtbl = {
    ctrl_h_qi, ctrl_h_addref, ctrl_h_release, ctrl_h_invoke
};

typedef struct {
    ICoreWebView2ExecuteScriptCompletedHandler iface;
    LONG ref;
    volatile int done;
    HRESULT hr;
    char *result_json;
} EvalHandler;

static HRESULT STDMETHODCALLTYPE eval_h_qi(ICoreWebView2ExecuteScriptCompletedHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2ExecuteScriptCompletedHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE eval_h_addref(ICoreWebView2ExecuteScriptCompletedHandler *T) {
    return (ULONG)InterlockedIncrement(&((EvalHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE eval_h_release(ICoreWebView2ExecuteScriptCompletedHandler *T) {
    ULONG r = (ULONG)InterlockedDecrement(&((EvalHandler *)T)->ref);
    if (r == 0) { free(((EvalHandler *)T)->result_json); free(T); }
    return r;
}
static HRESULT STDMETHODCALLTYPE eval_h_invoke(ICoreWebView2ExecuteScriptCompletedHandler *T,
                                               HRESULT hr, LPCWSTR result_obj) {
    EvalHandler *self = (EvalHandler *)T;
    self->hr = hr;
    free(self->result_json);
    self->result_json = wide_to_utf8(result_obj ? result_obj : L"null");
    self->done = 1;
    return S_OK;
}
static ICoreWebView2ExecuteScriptCompletedHandlerVtbl g_eval_h_vtbl = {
    eval_h_qi, eval_h_addref, eval_h_release, eval_h_invoke
};

typedef struct {
    ICoreWebView2CapturePreviewCompletedHandler iface;
    LONG ref;
    volatile int done;
    HRESULT hr;
} CaptureHandler;

static HRESULT STDMETHODCALLTYPE cap_h_qi(ICoreWebView2CapturePreviewCompletedHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2CapturePreviewCompletedHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE cap_h_addref(ICoreWebView2CapturePreviewCompletedHandler *T) {
    return (ULONG)InterlockedIncrement(&((CaptureHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE cap_h_release(ICoreWebView2CapturePreviewCompletedHandler *T) {
    ULONG r = (ULONG)InterlockedDecrement(&((CaptureHandler *)T)->ref);
    if (r == 0) free(T);
    return r;
}
static HRESULT STDMETHODCALLTYPE cap_h_invoke(ICoreWebView2CapturePreviewCompletedHandler *T, HRESULT hr) {
    CaptureHandler *self = (CaptureHandler *)T;
    self->hr = hr;
    self->done = 1;
    return S_OK;
}
static ICoreWebView2CapturePreviewCompletedHandlerVtbl g_cap_h_vtbl = {
    cap_h_qi, cap_h_addref, cap_h_release, cap_h_invoke
};

typedef struct {
    ICoreWebView2PrintToPdfCompletedHandler iface;
    LONG ref;
    volatile int done;
    HRESULT hr;
    BOOL ok;
} PdfHandler;

static HRESULT STDMETHODCALLTYPE pdf_h_qi(ICoreWebView2PrintToPdfCompletedHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2PrintToPdfCompletedHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE pdf_h_addref(ICoreWebView2PrintToPdfCompletedHandler *T) {
    return (ULONG)InterlockedIncrement(&((PdfHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE pdf_h_release(ICoreWebView2PrintToPdfCompletedHandler *T) {
    ULONG r = (ULONG)InterlockedDecrement(&((PdfHandler *)T)->ref);
    if (r == 0) free(T);
    return r;
}
static HRESULT STDMETHODCALLTYPE pdf_h_invoke(ICoreWebView2PrintToPdfCompletedHandler *T, HRESULT hr, BOOL ok) {
    PdfHandler *self = (PdfHandler *)T;
    self->hr = hr;
    self->ok = ok;
    self->done = 1;
    return S_OK;
}
static ICoreWebView2PrintToPdfCompletedHandlerVtbl g_pdf_h_vtbl = {
    pdf_h_qi, pdf_h_addref, pdf_h_release, pdf_h_invoke
};

typedef struct {
    ICoreWebView2TrySuspendCompletedHandler iface;
    LONG ref;
    volatile int done;
    HRESULT hr;
    BOOL ok;
    CkSuspendState *state;
    uint64_t gen;
} SuspendHandler;

static HRESULT STDMETHODCALLTYPE susp_h_qi(ICoreWebView2TrySuspendCompletedHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2TrySuspendCompletedHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE susp_h_addref(ICoreWebView2TrySuspendCompletedHandler *T) {
    return (ULONG)InterlockedIncrement(&((SuspendHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE susp_h_release(ICoreWebView2TrySuspendCompletedHandler *T) {
    SuspendHandler *self = (SuspendHandler *)T;
    ULONG r = (ULONG)InterlockedDecrement(&self->ref);
    if (r == 0) {
        suspend_state_release(self->state);
        free(self);
    }
    return r;
}
static HRESULT STDMETHODCALLTYPE susp_h_invoke(ICoreWebView2TrySuspendCompletedHandler *T, HRESULT hr, BOOL ok) {
    SuspendHandler *self = (SuspendHandler *)T;
    self->hr = hr;
    self->ok = ok;
    if (self->state && !self->state->closed && self->state->suspend_gen == self->gen) {
        self->state->suspend_pending = 0;
        if (SUCCEEDED(hr) && ok) {
            self->state->suspended = 1;
        }
    }
    self->done = 1;
    return S_OK;
}
static ICoreWebView2TrySuspendCompletedHandlerVtbl g_susp_h_vtbl = {
    susp_h_qi, susp_h_addref, susp_h_release, susp_h_invoke
};

/* ---- Session state ------------------------------------------------------ */

struct CkSession;

typedef struct {
    ICoreWebView2NavigationCompletedEventHandler iface;
    LONG ref;
    struct CkSession *sess;
} NavHandler;

typedef struct {
    ICoreWebView2WebMessageReceivedEventHandler iface;
    LONG ref;
    struct CkSession *sess;
} MsgHandler;

typedef struct CkSession {
    int64_t id;
    int in_use;
    HWND hwnd;
    ICoreWebView2Controller *ctrl;
    ICoreWebView2 *wv;
    NavHandler *nav_h;
    MsgHandler *msg_h;
    EventRegistrationToken nav_tok;
    EventRegistrationToken msg_tok;
    volatile int nav_done;
    int nav_ok;
    int nav_err_status;
    CkSuspendState *susp_state;
    int width;
    int height;
    Buf console_json;
    Buf network_json;
} CkSession;

#define MAX_SESSIONS 16
static CkSession g_sessions[MAX_SESSIONS];
static int64_t g_next_sid = 1;
static ICoreWebView2Environment *g_shared_env = NULL;
static int g_com_init = 0;
static ATOM g_wnd_class = 0;

static HRESULT STDMETHODCALLTYPE nav_h_qi(ICoreWebView2NavigationCompletedEventHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2NavigationCompletedEventHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE nav_h_addref(ICoreWebView2NavigationCompletedEventHandler *T) {
    return (ULONG)InterlockedIncrement(&((NavHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE nav_h_release(ICoreWebView2NavigationCompletedEventHandler *T) {
    ULONG r = (ULONG)InterlockedDecrement(&((NavHandler *)T)->ref);
    if (r == 0) free(T);
    return r;
}
static HRESULT STDMETHODCALLTYPE nav_h_invoke(ICoreWebView2NavigationCompletedEventHandler *T,
                                              ICoreWebView2 *sender,
                                              ICoreWebView2NavigationCompletedEventArgs *args) {
    (void)sender;
    NavHandler *self = (NavHandler *)T;
    if (self->sess) {
        BOOL ok = TRUE;
        COREWEBVIEW2_WEB_ERROR_STATUS err_status = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
        if (args) {
            ICoreWebView2NavigationCompletedEventArgs_get_IsSuccess(args, &ok);
            ICoreWebView2NavigationCompletedEventArgs_get_WebErrorStatus(args, &err_status);
        }
        self->sess->nav_ok = ok ? 1 : 0;
        self->sess->nav_err_status = (int)err_status;
        self->sess->nav_done = 1;
    }
    return S_OK;
}
static ICoreWebView2NavigationCompletedEventHandlerVtbl g_nav_h_vtbl = {
    nav_h_qi, nav_h_addref, nav_h_release, nav_h_invoke
};

static HRESULT STDMETHODCALLTYPE msg_h_qi(ICoreWebView2WebMessageReceivedEventHandler *T, REFIID r, void **p) {
    if (IsEqualIID(r, &IID_IUnknown) || IsEqualIID(r, &IID_ICoreWebView2WebMessageReceivedEventHandler)) {
        *p = T; T->lpVtbl->AddRef(T); return S_OK;
    }
    *p = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE msg_h_addref(ICoreWebView2WebMessageReceivedEventHandler *T) {
    return (ULONG)InterlockedIncrement(&((MsgHandler *)T)->ref);
}
static ULONG STDMETHODCALLTYPE msg_h_release(ICoreWebView2WebMessageReceivedEventHandler *T) {
    ULONG r = (ULONG)InterlockedDecrement(&((MsgHandler *)T)->ref);
    if (r == 0) free(T);
    return r;
}
static HRESULT STDMETHODCALLTYPE msg_h_invoke(ICoreWebView2WebMessageReceivedEventHandler *T,
                                              ICoreWebView2 *sender,
                                              ICoreWebView2WebMessageReceivedEventArgs *args) {
    (void)sender;
    MsgHandler *self = (MsgHandler *)T;
    if (!self->sess || !args) return S_OK;
    LPWSTR wstr = NULL;
    if (SUCCEEDED(ICoreWebView2WebMessageReceivedEventArgs_TryGetWebMessageAsString(args, &wstr)) && wstr) {
        char *s = wide_to_utf8(wstr);
        CoTaskMemFree(wstr);
        if (s) {
            if (strstr(s, "\"k\":\"console\"") || strstr(s, "\"k\": \"console\"")) {
                if (self->sess->console_json.n) buf_str(&self->sess->console_json, ",");
                buf_str(&self->sess->console_json, s);
            } else if (strstr(s, "\"k\":\"network\"") || strstr(s, "\"k\": \"network\"")) {
                if (self->sess->network_json.n) buf_str(&self->sess->network_json, ",");
                buf_str(&self->sess->network_json, s);
            }
            free(s);
        }
    }
    return S_OK;
}
static ICoreWebView2WebMessageReceivedEventHandlerVtbl g_msg_h_vtbl = {
    msg_h_qi, msg_h_addref, msg_h_release, msg_h_invoke
};

/* ---- Shared WebView2 environment & hidden host window ------------------- */

static LRESULT CALLBACK ck_hidden_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static HWND create_hidden_hwnd(int w, int h) {
    if (!g_wnd_class) {
        WNDCLASSEXW wc;
        memset(&wc, 0, sizeof(wc));
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = ck_hidden_wndproc;
        wc.hInstance = GetModuleHandleW(NULL);
        wc.lpszClassName = L"ClackiumHeadlessWV2Host";
        g_wnd_class = RegisterClassExW(&wc);
    }
    return CreateWindowExW(0, L"ClackiumHeadlessWV2Host", L"", WS_POPUP,
                           -32000, -32000, w > 0 ? w : 1280, h > 0 ? h : 720,
                           NULL, NULL, GetModuleHandleW(NULL), NULL);
}

static int ensure_shared_env(void) {
    if (g_shared_env) return 1;
    if (!ensure_wv2_loaded()) return 0;
    if (!g_com_init) {
        HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
        if (SUCCEEDED(hr) || hr == RPC_E_CHANGED_MODE) g_com_init = 1;
    }
    ck_perf_apply_eco_qos(1);

    wchar_t tmp[MAX_PATH] = {0};
    GetTempPathW(MAX_PATH, tmp);
    wchar_t udf[MAX_PATH] = {0};
    swprintf(udf, MAX_PATH, L"%lsclackium-wv2-%lu", tmp, (unsigned long)GetCurrentProcessId());
    CreateDirectoryW(udf, NULL);

    CkEnvOptions *opts = create_env_options();
    EnvHandler *eh = (EnvHandler *)calloc(1, sizeof(*eh));
    if (!opts || !eh) {
        if (opts) ICoreWebView2EnvironmentOptions_Release(&opts->iface);
        free(eh);
        return 0;
    }
    eh->iface.lpVtbl = &g_env_h_vtbl;
    eh->ref = 1;

    HRESULT hr = g_wv2_create(TRUE, 0, udf, (IUnknown *)&opts->iface, &eh->iface);
    if (SUCCEEDED(hr)) {
        pump_until(&eh->done, 15000);
        if (eh->done && SUCCEEDED(eh->hr) && eh->env) {
            g_shared_env = eh->env;
            eh->env = NULL;
        } else {
            eh->abandoned = 1;
            if (eh->env) {
                ICoreWebView2Environment_Release(eh->env);
                eh->env = NULL;
            }
        }
    } else {
        eh->abandoned = 1;
    }
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler_Release(&eh->iface);
    ICoreWebView2EnvironmentOptions_Release(&opts->iface);
    return g_shared_env != NULL;
}

/* ---- Session power & memory management ---------------------------------- */

static void session_suspend_idle(CkSession *s) {
    if (!s || !s->wv || !s->susp_state || s->susp_state->suspended) return;

    /* WebView2 requires IsVisible=FALSE before TrySuspend can succeed. */
    if (s->ctrl) {
        ICoreWebView2Controller_put_IsVisible(s->ctrl, FALSE);
    }

    ICoreWebView2_19 *wv19 = NULL;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(s->wv, &IID_ICoreWebView2_19, (void **)&wv19)) && wv19) {
        ICoreWebView2_19_put_MemoryUsageTargetLevel(wv19, COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW);
        ICoreWebView2_19_Release(wv19);
    }

    ICoreWebView2_3 *wv3 = NULL;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(s->wv, &IID_ICoreWebView2_3, (void **)&wv3)) && wv3) {
        SuspendHandler *sh = (SuspendHandler *)calloc(1, sizeof(*sh));
        if (sh) {
            uint64_t gen = ++s->susp_state->suspend_gen;
            s->susp_state->suspend_pending = 1;
            sh->iface.lpVtbl = &g_susp_h_vtbl;
            sh->ref = 1;
            sh->state = s->susp_state;
            sh->gen = gen;
            suspend_state_addref(s->susp_state);

            HRESULT hr = ICoreWebView2_3_TrySuspend(wv3, &sh->iface);
            if (SUCCEEDED(hr)) {
                pump_until(&sh->done, 2000);
            } else {
                s->susp_state->suspend_pending = 0;
            }
            ICoreWebView2TrySuspendCompletedHandler_Release(&sh->iface);
        }
        ICoreWebView2_3_Release(wv3);
    }
    ck_perf_trim_memory();
}

static void session_resume_active(CkSession *s) {
    if (!s || !s->wv) return;
    CkSuspendState *st = s->susp_state;
    int need_resume = st ? (st->suspended || st->suspend_pending) : 0;

    ICoreWebView2_3 *wv3 = NULL;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(s->wv, &IID_ICoreWebView2_3, (void **)&wv3)) && wv3) {
        BOOL is_susp = FALSE;
        if (SUCCEEDED(ICoreWebView2_3_get_IsSuspended(wv3, &is_susp)) && is_susp) {
            need_resume = 1;
        }
        if (need_resume) {
            ICoreWebView2_3_Resume(wv3);
        }
        ICoreWebView2_3_Release(wv3);
    }
    if (st) {
        st->suspend_gen++;
        st->suspended = 0;
        st->suspend_pending = 0;
    }
    if (s->ctrl) {
        ICoreWebView2Controller_put_IsVisible(s->ctrl, TRUE);
    }
    ICoreWebView2_19 *wv19 = NULL;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(s->wv, &IID_ICoreWebView2_19, (void **)&wv19)) && wv19) {
        ICoreWebView2_19_put_MemoryUsageTargetLevel(wv19, COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL);
        ICoreWebView2_19_Release(wv19);
    }
}

/* ---- ExecuteScript helpers ---------------------------------------------- */

static int eval_js_raw_ex(ICoreWebView2 *wv, const char *js, DWORD timeout_ms,
                          char **out_raw, HRESULT *out_hr, int *out_timed_out) {
    if (out_raw) *out_raw = NULL;
    if (out_hr) *out_hr = E_FAIL;
    if (out_timed_out) *out_timed_out = 0;
    if (!wv || !js) return 0;

    wchar_t *wjs = utf8_to_wide(js, strlen(js));
    if (!wjs) return 0;
    EvalHandler *eh = (EvalHandler *)calloc(1, sizeof(*eh));
    if (!eh) { free(wjs); return 0; }
    eh->iface.lpVtbl = &g_eval_h_vtbl;
    eh->ref = 1;

    HRESULT hr = ICoreWebView2_ExecuteScript(wv, wjs, &eh->iface);
    free(wjs);
    int ok = 0;
    if (SUCCEEDED(hr)) {
        pump_until(&eh->done, timeout_ms > 0 ? timeout_ms : 5000);
        if (!eh->done) {
            if (out_timed_out) *out_timed_out = 1;
        } else {
            if (out_hr) *out_hr = eh->hr;
            if (SUCCEEDED(eh->hr) && eh->result_json) {
                if (out_raw) {
                    *out_raw = eh->result_json;
                    eh->result_json = NULL;
                }
                ok = 1;
            }
        }
    } else if (out_hr) {
        *out_hr = hr;
    }
    ICoreWebView2ExecuteScriptCompletedHandler_Release(&eh->iface);
    return ok;
}

static char *eval_js_raw(ICoreWebView2 *wv, const char *js, DWORD timeout_ms) {
    char *raw = NULL;
    if (eval_js_raw_ex(wv, js, timeout_ms, &raw, NULL, NULL) && raw) {
        return raw;
    }
    free(raw);
    return _strdup("null");
}

/* Evaluates JS with try/catch exception capture and JSON serialization.
 * Returns 1 on success (setting *out_val_json to valid JSON text) or 0 on error
 * (setting *out_err to a malloc'd error description). */
static int eval_js_checked(ICoreWebView2 *wv, const char *script, DWORD timeout_ms,
                           char **out_val_json, char **out_err, int allow_csp_fallback) {
    if (out_val_json) *out_val_json = NULL;
    if (out_err) *out_err = NULL;
    if (!wv || !script) {
        if (out_err) *out_err = _strdup("no_script");
        return 0;
    }

    Buf wrap = {0};
    buf_str(&wrap,
            "(() => {"
            " try {"
            "   const __v = (0, eval)(");
    buf_json(&wrap, script, strlen(script));
    buf_str(&wrap,
            ");"
            "   const __j = __v === undefined ? 'null' : JSON.stringify(__v);"
            "   return { __ck_ok: true, __ck_json: __j === undefined ? 'null' : __j };"
            " } catch (e) {"
            "   let __m = 'javascript exception';"
            "   try { __m = (e && e.name && e.message) ? (e.name + ': ' + e.message) : String(e); } catch (_) {}"
            "   const __csp = !!(e && (e.name === 'EvalError' || /Content Security Policy|unsafe-eval/i.test(__m)));"
            "   return { __ck_ok: false, __ck_err: __m, __ck_csp: __csp };"
            " }"
            "})()");
    if (wrap.failed || !wrap.p) {
        free(wrap.p);
        if (out_err) *out_err = _strdup("out_of_memory");
        return 0;
    }

    char *raw = NULL;
    HRESULT hr = S_OK;
    int to = 0;
    int exec_ok = eval_js_raw_ex(wv, wrap.p, timeout_ms, &raw, &hr, &to);
    free(wrap.p);

    if (to) {
        free(raw);
        if (out_err) *out_err = _strdup("timeout");
        return 0;
    }
    if (!exec_ok || !raw) {
        free(raw);
        if (out_err) {
            char msg[64];
            snprintf(msg, sizeof msg, "ExecuteScript failed (hr=0x%08lx)", (unsigned long)hr);
            *out_err = _strdup(msg);
        }
        return 0;
    }

    int has_ok = 0, ck_ok = 0, ck_csp = 0;
    char *ck_json = NULL, *ck_err = NULL;
    Json j = { raw, 0, 0 };
    if (js_eat(&j, '{')) {
        while (!j.bad && !js_eat(&j, '}')) {
            char *k = js_string(&j);
            if (!k || !js_eat(&j, ':')) { free(k); break; }
            if (!strcmp(k, "__ck_ok")) { has_ok = 1; ck_ok = js_bool(&j, 0); }
            else if (!strcmp(k, "__ck_json")) { free(ck_json); ck_json = js_opt_string(&j, NULL); }
            else if (!strcmp(k, "__ck_err")) { free(ck_err); ck_err = js_opt_string(&j, NULL); }
            else if (!strcmp(k, "__ck_csp")) { ck_csp = js_bool(&j, 0); }
            else js_skip(&j);
            free(k);
            js_eat(&j, ',');
        }
    }
    free(raw);

    if (!has_ok) {
        free(ck_json);
        free(ck_err);
        if (out_err) *out_err = _strdup("eval returned no result");
        return 0;
    }
    if (ck_ok) {
        free(ck_err);
        if (out_val_json) *out_val_json = ck_json ? ck_json : _strdup("null");
        else free(ck_json);
        return 1;
    }

    free(ck_json);
    if (ck_csp && allow_csp_fallback) {
        char *raw2 = NULL;
        HRESULT hr2 = S_OK;
        int to2 = 0;
        if (eval_js_raw_ex(wv, script, timeout_ms, &raw2, &hr2, &to2) && raw2) {
            free(ck_err);
            if (out_val_json) *out_val_json = raw2;
            else free(raw2);
            return 1;
        }
        free(raw2);
    }
    if (out_err) *out_err = ck_err ? ck_err : _strdup("javascript exception");
    else free(ck_err);
    return 0;
}

static void ensure_page_helpers(ICoreWebView2 *wv) {
    char *has = eval_js_raw(wv, "!!window.__ckh", 1000);
    int present = has && strcmp(has, "true") == 0;
    free(has);
    if (!present) {
        char *tmp = eval_js_raw(wv, CK_JS_HELPERS, 2000);
        free(tmp);
    }
}

static int wait_for_selector(ICoreWebView2 *wv, const char *selector, ULONGLONG deadline) {
    if (!wv || !selector || !*selector) return 1;
    ensure_page_helpers(wv);
    Buf chk = {0};
    buf_str(&chk, "window.__ckh ? window.__ckh.exists(");
    buf_json(&chk, selector, strlen(selector));
    buf_str(&chk, ") : false");
    if (chk.failed || !chk.p) { free(chk.p); return 0; }

    int found = 0;
    for (;;) {
        DWORD rem = remaining_ms(deadline, 100);
        if (rem > 1000) rem = 1000;
        char *r = eval_js_raw(wv, chk.p, rem);
        found = r && strcmp(r, "true") == 0;
        free(r);
        if (found) break;
        if (GetTickCount64() >= deadline) break;
        volatile int dummy = 0;
        DWORD slp = remaining_ms(deadline, 0);
        if (slp > 50) slp = 50;
        if (slp > 0) pump_until(&dummy, slp);
    }
    free(chk.p);
    return found;
}

/* ---- Session open / close ----------------------------------------------- */

static CkSession *find_session(int64_t sid) {
    for (int i = 0; i < MAX_SESSIONS; i++) {
        if (g_sessions[i].in_use && g_sessions[i].id == sid) return &g_sessions[i];
    }
    return NULL;
}

int64_t ck_session_open(const char *opts_json) {
    if (!ensure_shared_env()) return -1;
    int slot = -1;
    for (int i = 0; i < MAX_SESSIONS; i++) {
        if (!g_sessions[i].in_use) { slot = i; break; }
    }
    if (slot < 0) return -1;

    int w = 1280, h = 720;
    if (opts_json && *opts_json) {
        Json j = { opts_json, 0, 0 };
        if (js_eat(&j, '{')) {
            while (!j.bad && !js_eat(&j, '}')) {
                char *k = js_string(&j);
                if (!k || !js_eat(&j, ':')) { free(k); break; }
                if (!strcmp(k, "width")) w = (int)js_long(&j, w);
                else if (!strcmp(k, "height")) h = (int)js_long(&j, h);
                else js_skip(&j);
                free(k);
                js_eat(&j, ',');
            }
        }
    }

    HWND hwnd = create_hidden_hwnd(w, h);
    if (!hwnd) return -1;

    CtrlHandler *ch = (CtrlHandler *)calloc(1, sizeof(*ch));
    if (!ch) { DestroyWindow(hwnd); return -1; }
    ch->iface.lpVtbl = &g_ctrl_h_vtbl;
    ch->ref = 1;

    HRESULT hr = ICoreWebView2Environment_CreateCoreWebView2Controller(g_shared_env, hwnd, &ch->iface);
    if (SUCCEEDED(hr)) pump_until(&ch->done, 15000);
    if (!ch->done || FAILED(ch->hr) || !ch->ctrl) {
        ch->abandoned = 1;
        if (ch->ctrl) {
            ICoreWebView2Controller_Close(ch->ctrl);
            ICoreWebView2Controller_Release(ch->ctrl);
            ch->ctrl = NULL;
        }
        ICoreWebView2CreateCoreWebView2ControllerCompletedHandler_Release(&ch->iface);
        DestroyWindow(hwnd);
        return -1;
    }

    ICoreWebView2Controller *ctrl = ch->ctrl;
    ch->ctrl = NULL;
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler_Release(&ch->iface);

    ICoreWebView2 *wv = NULL;
    if (FAILED(ICoreWebView2Controller_get_CoreWebView2(ctrl, &wv)) || !wv) {
        ICoreWebView2Controller_Close(ctrl);
        ICoreWebView2Controller_Release(ctrl);
        DestroyWindow(hwnd);
        return -1;
    }

    CkSuspendState *susp_state = suspend_state_new();
    if (!susp_state) {
        ICoreWebView2_Release(wv);
        ICoreWebView2Controller_Close(ctrl);
        ICoreWebView2Controller_Release(ctrl);
        DestroyWindow(hwnd);
        return -1;
    }

    RECT rc = { 0, 0, w, h };
    ICoreWebView2Controller_put_Bounds(ctrl, rc);
    ICoreWebView2Controller_put_IsVisible(ctrl, TRUE);

    CkSession *s = &g_sessions[slot];
    memset(s, 0, sizeof(*s));
    s->id = g_next_sid++;
    s->in_use = 1;
    s->hwnd = hwnd;
    s->ctrl = ctrl;
    s->wv = wv;
    s->susp_state = susp_state;
    s->width = w;
    s->height = h;

    s->nav_h = (NavHandler *)calloc(1, sizeof(*s->nav_h));
    if (s->nav_h) {
        s->nav_h->iface.lpVtbl = &g_nav_h_vtbl;
        s->nav_h->ref = 1;
        s->nav_h->sess = s;
        ICoreWebView2_add_NavigationCompleted(wv, &s->nav_h->iface, &s->nav_tok);
    }
    s->msg_h = (MsgHandler *)calloc(1, sizeof(*s->msg_h));
    if (s->msg_h) {
        s->msg_h->iface.lpVtbl = &g_msg_h_vtbl;
        s->msg_h->ref = 1;
        s->msg_h->sess = s;
        ICoreWebView2_add_WebMessageReceived(wv, &s->msg_h->iface, &s->msg_tok);
    }

    /* Bridge window.webkit.messageHandlers.ck.postMessage -> chrome.webview.postMessage
     * so shared CK_JS_HOOKS & CK_JS_HELPERS work verbatim. */
    Buf init_js = {0};
    buf_str(&init_js,
            "if (!window.webkit) window.webkit = {};\n"
            "if (!window.webkit.messageHandlers) window.webkit.messageHandlers = {};\n"
            "window.webkit.messageHandlers.ck = { postMessage: (m) => { try { if (window.chrome && window.chrome.webview) window.chrome.webview.postMessage(String(m)); } catch (e) {} } };\n");
    buf_str(&init_js, CK_JS_HOOKS);
    buf_str(&init_js, CK_JS_HELPERS);
    if (!init_js.failed && init_js.p) {
        wchar_t *winit = utf8_to_wide(init_js.p, init_js.n);
        if (winit) {
            ICoreWebView2_AddScriptToExecuteOnDocumentCreated(wv, winit, NULL);
            free(winit);
        }
    }
    free(init_js.p);
    return s->id;
}

void ck_session_close(int64_t sid) {
    CkSession *s = find_session(sid);
    if (!s) return;
    if (s->susp_state) {
        s->susp_state->closed = 1;
        s->susp_state->suspend_gen++;
        suspend_state_release(s->susp_state);
        s->susp_state = NULL;
    }
    if (s->wv) {
        if (s->nav_h) {
            ICoreWebView2_remove_NavigationCompleted(s->wv, s->nav_tok);
            s->nav_h->sess = NULL;
            ICoreWebView2NavigationCompletedEventHandler_Release(&s->nav_h->iface);
        }
        if (s->msg_h) {
            ICoreWebView2_remove_WebMessageReceived(s->wv, s->msg_tok);
            s->msg_h->sess = NULL;
            ICoreWebView2WebMessageReceivedEventHandler_Release(&s->msg_h->iface);
        }
        ICoreWebView2_Release(s->wv);
    }
    if (s->ctrl) {
        ICoreWebView2Controller_Close(s->ctrl);
        ICoreWebView2Controller_Release(s->ctrl);
    }
    if (s->hwnd) DestroyWindow(s->hwnd);
    free(s->console_json.p);
    free(s->network_json.p);
    memset(s, 0, sizeof(*s));
}

/* ---- Actions execution -------------------------------------------------- */

static void append_action_result(Buf *results, const char *op, const char *target, int ok, const char *err) {
    if (results->n > 0) buf_str(results, ",");
    buf_str(results, "{\"op\":");
    buf_json(results, op ? op : "", op ? strlen(op) : 0);
    buf_str(results, ",\"target\":");
    buf_json(results, target ? target : "", target ? strlen(target) : 0);
    buf_str(results, ok ? ",\"ok\":true,\"error\":" : ",\"ok\":false,\"error\":");
    buf_json(results, err ? err : "", err ? strlen(err) : 0);
    buf_str(results, "}");
}

static char *format_action_error(const char *op, const char *target, const char *err) {
    Buf b = {0};
    buf_str(&b, "action ");
    buf_str(&b, op ? op : "");
    if (target && *target) {
        buf_str(&b, " ");
        buf_str(&b, target);
    }
    buf_str(&b, ": ");
    buf_str(&b, err ? err : "failed");
    if (b.failed || !b.p) { free(b.p); return _strdup("action failed"); }
    return b.p;
}

static int run_actions(CkSession *s, const char *actions_json, ULONGLONG deadline,
                       Buf *results_buf, char **out_err) {
    *out_err = NULL;
    if (!actions_json || !*actions_json) return 1;

    Json j = { actions_json, 0, 0 };
    if (!js_eat(&j, '[')) {
        *out_err = _strdup("actions must be an array");
        return 0;
    }

    ensure_page_helpers(s->wv);

    while (!j.bad && !js_eat(&j, ']')) {
        if (!js_eat(&j, '{')) {
            *out_err = _strdup("action is not an object");
            return 0;
        }
        char *act_op = NULL, *act_target = NULL, *act_value = NULL, *act_ms = NULL;
        while (!j.bad && !js_eat(&j, '}')) {
            char *k = js_string(&j);
            if (!k || !js_eat(&j, ':')) { free(k); break; }
            if (!strcmp(k, "op") || !strcmp(k, "action")) { free(act_op); act_op = js_opt_string(&j, NULL); }
            else if (!strcmp(k, "target") || !strcmp(k, "selector")) { free(act_target); act_target = js_opt_string(&j, NULL); }
            else if (!strcmp(k, "value") || !strcmp(k, "text") || !strcmp(k, "key") || !strcmp(k, "script")) {
                free(act_value);
                act_value = js_string_or_scalar(&j);
            } else if (!strcmp(k, "ms")) {
                free(act_ms);
                act_ms = js_string_or_scalar(&j);
            } else {
                js_skip(&j);
            }
            free(k);
            js_eat(&j, ',');
        }
        if (j.bad) {
            free(act_op); free(act_target); free(act_value); free(act_ms);
            *out_err = _strdup("invalid_actions_json");
            return 0;
        }

        const char *op_s = act_op ? act_op : "";
        const char *tgt_s = act_target ? act_target : "";
        const char *val_s = (act_value && *act_value) ? act_value : (act_ms ? act_ms : "");
        char *act_err = NULL;

        if (!*op_s) {
            act_err = _strdup("missing_op");
        } else if (!strcmp(op_s, "wait")) {
            if (*tgt_s) {
                if (!wait_for_selector(s->wv, tgt_s, deadline)) {
                    act_err = _strdup("timeout");
                }
            } else {
                long ms = strtol(val_s, NULL, 10);
                if (ms < 0) ms = 0;
                if (ms > 600000) ms = 600000;
                DWORD rem = remaining_ms(deadline, 0);
                if ((DWORD)ms > rem) ms = (long)rem;
                if (ms > 0) {
                    volatile int dummy = 0;
                    pump_until(&dummy, (DWORD)ms);
                }
            }
        } else if (!strcmp(op_s, "wait_selector")) {
            const char *sel = *tgt_s ? tgt_s : val_s;
            if (!*sel) {
                act_err = _strdup("missing_selector");
            } else if (!wait_for_selector(s->wv, sel, deadline)) {
                act_err = _strdup("timeout");
            }
        } else if (!strcmp(op_s, "eval")) {
            const char *sc = *val_s ? val_s : tgt_s;
            if (!*sc) {
                act_err = _strdup("missing_script");
            } else {
                char *ev_val = NULL, *ev_err = NULL;
                if (!eval_js_checked(s->wv, sc, remaining_ms(deadline, 1000), &ev_val, &ev_err, 1)) {
                    act_err = ev_err ? ev_err : _strdup("eval_failed");
                }
                free(ev_val);
            }
        } else {
            Buf call_js = {0};
            buf_str(&call_js, "window.__ckh ? window.__ckh.act(");
            buf_json(&call_js, op_s, strlen(op_s));
            buf_str(&call_js, ",");
            buf_json(&call_js, tgt_s, strlen(tgt_s));
            buf_str(&call_js, ",");
            buf_json(&call_js, val_s, strlen(val_s));
            buf_str(&call_js, ") : {ok:false,error:'no_helpers'}");

            ULONGLONG now = GetTickCount64();
            ULONGLONG retry_limit = now + 5000ULL;
            if (deadline < retry_limit) retry_limit = deadline;

            for (;;) {
                char *r_json = NULL, *ev_err = NULL;
                int ev_ok = eval_js_checked(s->wv, call_js.p ? call_js.p : "null",
                                            remaining_ms(deadline, 1000), &r_json, &ev_err, 1);
                if (!ev_ok) {
                    act_err = ev_err ? ev_err : _strdup("action_eval_failed");
                    free(r_json);
                    break;
                }
                int r_has_ok = 0, r_ok = 0;
                char *r_err = NULL;
                if (r_json) {
                    Json rj = { r_json, 0, 0 };
                    if (js_eat(&rj, '{')) {
                        while (!rj.bad && !js_eat(&rj, '}')) {
                            char *rk = js_string(&rj);
                            if (!rk || !js_eat(&rj, ':')) { free(rk); break; }
                            if (!strcmp(rk, "ok")) { r_has_ok = 1; r_ok = js_bool(&rj, 0); }
                            else if (!strcmp(rk, "error")) { free(r_err); r_err = js_opt_string(&rj, NULL); }
                            else js_skip(&rj);
                            free(rk);
                            js_eat(&rj, ',');
                        }
                    }
                }
                free(r_json);
                if (r_has_ok && r_ok) {
                    free(r_err);
                    act_err = NULL;
                    break;
                }
                act_err = (r_err && *r_err) ? r_err : _strdup("no result");
                if (r_err != act_err) free(r_err);
                if (strcmp(act_err, "not_found") != 0 || GetTickCount64() >= retry_limit) {
                    break;
                }
                free(act_err);
                act_err = NULL;
                volatile int dummy = 0;
                pump_until(&dummy, 25);
            }
            free(call_js.p);

            if (!act_err) {
                volatile int dummy = 0;
                pump_until(&dummy, 30);
            }
        }

        append_action_result(results_buf, op_s, tgt_s, act_err == NULL, act_err ? act_err : "");
        if (act_err) {
            *out_err = format_action_error(op_s, tgt_s, act_err);
            free(act_err);
            free(act_op); free(act_target); free(act_value); free(act_ms);
            return 0;
        }

        free(act_op); free(act_target); free(act_value); free(act_ms);
        js_eat(&j, ',');
    }

    if (j.bad) {
        *out_err = _strdup("invalid_actions_json");
        return 0;
    }
    return 1;
}

/* ---- In-memory COM IStream (zero CreateStreamOnHGlobal / shlwapi deps) -- */

typedef struct {
    IStream iface;
    LONG ref;
    unsigned char *data;
    size_t len;
    size_t cap;
    size_t pos;
    int failed;
} CkMemStream;

static HRESULT STDMETHODCALLTYPE ms_qi(IStream *T, REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_ISequentialStream) || IsEqualIID(riid, &IID_IStream)) {
        *ppv = T;
        T->lpVtbl->AddRef(T);
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE ms_addref(IStream *T) {
    return (ULONG)InterlockedIncrement(&((CkMemStream *)T)->ref);
}
static ULONG STDMETHODCALLTYPE ms_release(IStream *T) {
    CkMemStream *self = (CkMemStream *)T;
    ULONG r = (ULONG)InterlockedDecrement(&self->ref);
    if (r == 0) {
        free(self->data);
        free(self);
    }
    return r;
}
static HRESULT STDMETHODCALLTYPE ms_read(IStream *T, void *pv, ULONG cb, ULONG *pcbRead) {
    CkMemStream *self = (CkMemStream *)T;
    if (!pv && cb > 0) return STG_E_INVALIDPOINTER;
    size_t avail = (self->pos < self->len) ? (self->len - self->pos) : 0;
    ULONG n = (cb < avail) ? cb : (ULONG)avail;
    if (n > 0) {
        memcpy(pv, self->data + self->pos, n);
        self->pos += n;
    }
    if (pcbRead) *pcbRead = n;
    return (n == cb) ? S_OK : S_FALSE;
}
static HRESULT STDMETHODCALLTYPE ms_write(IStream *T, const void *pv, ULONG cb, ULONG *pcbWritten) {
    CkMemStream *self = (CkMemStream *)T;
    if (!pv && cb > 0) return STG_E_INVALIDPOINTER;
    if (self->failed) return E_OUTOFMEMORY;
    size_t need = self->pos + (size_t)cb;
    if (need > self->cap) {
        size_t ncap = self->cap ? self->cap : 4096;
        while (ncap < need) ncap *= 2;
        unsigned char *p = (unsigned char *)realloc(self->data, ncap);
        if (!p) { self->failed = 1; return E_OUTOFMEMORY; }
        self->data = p;
        self->cap = ncap;
    }
    if (cb > 0) memcpy(self->data + self->pos, pv, cb);
    self->pos = need;
    if (self->pos > self->len) self->len = self->pos;
    if (pcbWritten) *pcbWritten = cb;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE ms_seek(IStream *T, LARGE_INTEGER dlibMove, DWORD dwOrigin, ULARGE_INTEGER *plibNewPosition) {
    CkMemStream *self = (CkMemStream *)T;
    int64_t base = 0;
    if (dwOrigin == STREAM_SEEK_SET) base = 0;
    else if (dwOrigin == STREAM_SEEK_CUR) base = (int64_t)self->pos;
    else if (dwOrigin == STREAM_SEEK_END) base = (int64_t)self->len;
    else return STG_E_INVALIDFUNCTION;
    int64_t next = base + (int64_t)dlibMove.QuadPart;
    if (next < 0) return STG_E_INVALIDFUNCTION;
    self->pos = (size_t)next;
    if (plibNewPosition) plibNewPosition->QuadPart = (ULONGLONG)self->pos;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE ms_setsize(IStream *T, ULARGE_INTEGER libNewSize) {
    CkMemStream *self = (CkMemStream *)T;
    size_t ns = (size_t)libNewSize.QuadPart;
    if (ns > self->cap) {
        unsigned char *p = (unsigned char *)realloc(self->data, ns);
        if (!p) return E_OUTOFMEMORY;
        memset(p + self->len, 0, ns - self->len);
        self->data = p;
        self->cap = ns;
    }
    self->len = ns;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE ms_copyto(IStream *T, IStream *pstm, ULARGE_INTEGER cb, ULARGE_INTEGER *pcbRead, ULARGE_INTEGER *pcbWritten) {
    CkMemStream *self = (CkMemStream *)T;
    if (!pstm) return STG_E_INVALIDPOINTER;
    size_t avail = (self->pos < self->len) ? (self->len - self->pos) : 0;
    size_t n = ((size_t)cb.QuadPart < avail) ? (size_t)cb.QuadPart : avail;
    ULONG wr = 0;
    HRESULT hr = S_OK;
    if (n > 0) {
        hr = pstm->lpVtbl->Write(pstm, self->data + self->pos, (ULONG)n, &wr);
        self->pos += wr;
    }
    if (pcbRead) pcbRead->QuadPart = wr;
    if (pcbWritten) pcbWritten->QuadPart = wr;
    return hr;
}
static HRESULT STDMETHODCALLTYPE ms_commit(IStream *T, DWORD grfCommitFlags) { (void)T; (void)grfCommitFlags; return S_OK; }
static HRESULT STDMETHODCALLTYPE ms_revert(IStream *T) { (void)T; return E_NOTIMPL; }
static HRESULT STDMETHODCALLTYPE ms_lock(IStream *T, ULARGE_INTEGER o, ULARGE_INTEGER cb, DWORD lt) { (void)T; (void)o; (void)cb; (void)lt; return E_NOTIMPL; }
static HRESULT STDMETHODCALLTYPE ms_unlock(IStream *T, ULARGE_INTEGER o, ULARGE_INTEGER cb, DWORD lt) { (void)T; (void)o; (void)cb; (void)lt; return E_NOTIMPL; }
static HRESULT STDMETHODCALLTYPE ms_stat(IStream *T, STATSTG *pstatstg, DWORD grfStatFlag) {
    CkMemStream *self = (CkMemStream *)T;
    (void)grfStatFlag;
    if (!pstatstg) return STG_E_INVALIDPOINTER;
    memset(pstatstg, 0, sizeof(*pstatstg));
    pstatstg->type = STGTY_STREAM;
    pstatstg->cbSize.QuadPart = (ULONGLONG)self->len;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE ms_clone(IStream *T, IStream **ppstm) { (void)T; if (ppstm) *ppstm = NULL; return E_NOTIMPL; }

static IStreamVtbl g_mem_stream_vtbl = {
    ms_qi, ms_addref, ms_release,
    ms_read, ms_write, ms_seek, ms_setsize,
    ms_copyto, ms_commit, ms_revert,
    ms_lock, ms_unlock, ms_stat, ms_clone
};

static CkMemStream *mem_stream_new(void) {
    CkMemStream *ms = (CkMemStream *)calloc(1, sizeof(*ms));
    if (!ms) return NULL;
    ms->iface.lpVtbl = &g_mem_stream_vtbl;
    ms->ref = 1;
    return ms;
}

/* ---- Screenshot (CapturePreview) & PDF (PrintToPdf) --------------------- */

static void resize_session_view(CkSession *s, int w, int h) {
    if (!s || w <= 0 || h <= 0) return;
    if (s->hwnd) {
        SetWindowPos(s->hwnd, NULL, -32000, -32000, w, h,
                     SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOMOVE);
    }
    if (s->ctrl) {
        RECT rc = { 0, 0, w, h };
        ICoreWebView2Controller_put_Bounds(s->ctrl, rc);
    }
}

static int capture_screenshot(CkSession *s, const char *path, int want_b64,
                              const char *fmt, int full_page, DWORD timeout_ms,
                              char **out_b64, long *out_full_h, long *out_cap_h,
                              int *out_trunc, char **out_err) {
    if (out_b64) *out_b64 = NULL;
    if (out_err) *out_err = NULL;
    if (out_full_h) *out_full_h = s->height;
    if (out_cap_h) *out_cap_h = s->height;
    if (out_trunc) *out_trunc = 0;

    int grew = 0;
    long orig_w = s->width, orig_h = s->height;
    long orig_sx = 0, orig_sy = 0;
    int saved_scroll = 0;

    if (full_page) {
        char *sc_json = eval_js_raw(s->wv, "({x: window.scrollX||0, y: window.scrollY||0})", 2000);
        if (sc_json) {
            Json sj = { sc_json, 0, 0 };
            if (js_eat(&sj, '{')) {
                while (!sj.bad && !js_eat(&sj, '}')) {
                    char *k = js_string(&sj);
                    if (!k || !js_eat(&sj, ':')) { free(k); break; }
                    if (!strcmp(k, "x")) orig_sx = js_long(&sj, 0);
                    else if (!strcmp(k, "y")) orig_sy = js_long(&sj, 0);
                    else js_skip(&sj);
                    free(k);
                    js_eat(&sj, ',');
                }
                saved_scroll = 1;
            }
            free(sc_json);
        }
        char *tmp = eval_js_raw(s->wv, "window.scrollTo(0, 0)", 1000);
        free(tmp);

        ensure_page_helpers(s->wv);
        char *sz_json = eval_js_raw(s->wv, "window.__ckh ? window.__ckh.size() : {w:document.documentElement.scrollWidth,h:document.documentElement.scrollHeight}", 2000);
        long full_h = orig_h;
        if (sz_json) {
            Json zj = { sz_json, 0, 0 };
            if (js_eat(&zj, '{')) {
                while (!zj.bad && !js_eat(&zj, '}')) {
                    char *k = js_string(&zj);
                    if (!k || !js_eat(&zj, ':')) { free(k); break; }
                    if (!strcmp(k, "h")) full_h = js_long(&zj, orig_h);
                    else js_skip(&zj);
                    free(k);
                    js_eat(&zj, ',');
                }
            }
            free(sz_json);
        }
        if (full_h < orig_h) full_h = orig_h;
        long max_h = 16384;
        long target_h = full_h > max_h ? max_h : full_h;
        if (out_full_h) *out_full_h = full_h;
        long cap_h = target_h;
        if (target_h > orig_h) {
            RECT r = { 0, 0, (LONG)orig_w, (LONG)target_h };
            BOOL mv_ok = SetWindowPos(s->hwnd, NULL, 0, 0, (int)orig_w, (int)target_h, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
            HRESULT bhr = s->ctrl ? ICoreWebView2Controller_put_Bounds(s->ctrl, r) : E_FAIL;
            if (mv_ok && SUCCEEDED(bhr)) {
                grew = 1;
                volatile int dummy = 0;
                pump_until(&dummy, 100);
            } else {
                cap_h = orig_h;
            }
        }
        if (out_cap_h) *out_cap_h = cap_h;
        if (out_trunc) *out_trunc = (cap_h < full_h) ? 1 : 0;
    }

    CkMemStream *ms = mem_stream_new();
    if (!ms) {
        if (grew) resize_session_view(s, (int)orig_w, (int)orig_h);
        if (out_err) *out_err = _strdup("screenshot: out_of_memory");
        return 0;
    }

    CaptureHandler *ch = (CaptureHandler *)calloc(1, sizeof(*ch));
    if (!ch) {
        ms->iface.lpVtbl->Release(&ms->iface);
        if (grew) resize_session_view(s, (int)orig_w, (int)orig_h);
        if (out_err) *out_err = _strdup("screenshot: out_of_memory");
        return 0;
    }
    ch->iface.lpVtbl = &g_cap_h_vtbl;
    ch->ref = 1;

    COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT img_fmt =
        (fmt && (_stricmp(fmt, "jpeg") == 0 || _stricmp(fmt, "jpg") == 0))
            ? COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_JPEG
            : COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG;

    HRESULT hr = ICoreWebView2_CapturePreview(s->wv, img_fmt, &ms->iface, &ch->iface);
    int cap_ok = 0;
    if (SUCCEEDED(hr)) {
        pump_until(&ch->done, timeout_ms > 0 ? timeout_ms : 10000);
        if (!ch->done) {
            if (out_err) *out_err = _strdup("screenshot: timeout");
        } else if (FAILED(ch->hr)) {
            if (out_err) {
                char msg[96];
                snprintf(msg, sizeof msg, "screenshot: CapturePreview failed (hr=0x%08lx)", (unsigned long)ch->hr);
                *out_err = _strdup(msg);
            }
        } else {
            cap_ok = 1;
        }
    } else if (out_err) {
        char msg[96];
        snprintf(msg, sizeof msg, "screenshot: CapturePreview call failed (hr=0x%08lx)", (unsigned long)hr);
        *out_err = _strdup(msg);
    }

    int ok = 0;
    if (cap_ok) {
        if (!ms->failed && ms->data && ms->len > 0) {
            ok = 1;
            if (path && *path) {
                wchar_t *wpath = utf8_to_wide(path, strlen(path));
                if (!wpath) {
                    ok = 0;
                    if (out_err) *out_err = _strdup("screenshot: invalid path");
                } else {
                    for (wchar_t *p = wpath; *p; p++) if (*p == L'/') *p = L'\\';
                    if (!write_all_file_w(wpath, ms->data, ms->len)) {
                        ok = 0;
                        if (out_err) *out_err = _strdup("screenshot: failed to write output file");
                    }
                    free(wpath);
                }
            }
            if (ok && want_b64 && out_b64) {
                *out_b64 = base64_encode(ms->data, ms->len);
                if (!*out_b64) {
                    ok = 0;
                    if (out_err) *out_err = _strdup("screenshot: base64 encode failed");
                }
            }
        } else if (out_err) {
            *out_err = _strdup("screenshot: empty image buffer");
        }
    }

    ms->iface.lpVtbl->Release(&ms->iface);
    ICoreWebView2CapturePreviewCompletedHandler_Release(&ch->iface);

    if (grew) resize_session_view(s, (int)orig_w, (int)orig_h);
    if (saved_scroll) {
        char sc_restore[96];
        snprintf(sc_restore, sizeof sc_restore, "window.scrollTo(%ld, %ld)", orig_sx, orig_sy);
        char *tmp = eval_js_raw(s->wv, sc_restore, 1000);
        free(tmp);
    }
    return ok;
}

static int print_pdf(ICoreWebView2 *wv, const char *path, int want_b64, int landscape,
                     DWORD timeout_ms, char **out_b64, char **out_err) {
    if (out_b64) *out_b64 = NULL;
    if (out_err) *out_err = NULL;

    ICoreWebView2_7 *wv7 = NULL;
    if (FAILED(ICoreWebView2_QueryInterface(wv, &IID_ICoreWebView2_7, (void **)&wv7)) || !wv7) {
        if (out_err) *out_err = _strdup("pdf: ICoreWebView2_7 not supported");
        return 0;
    }
    ICoreWebView2PrintSettings *ps = NULL;
    if (g_shared_env) {
        ICoreWebView2Environment6 *env6 = NULL;
        if (SUCCEEDED(ICoreWebView2Environment_QueryInterface(g_shared_env, &IID_ICoreWebView2Environment6, (void **)&env6)) && env6) {
            if (SUCCEEDED(ICoreWebView2Environment6_CreatePrintSettings(env6, &ps)) && ps) {
                ICoreWebView2PrintSettings_put_Orientation(ps,
                    landscape ? COREWEBVIEW2_PRINT_ORIENTATION_LANDSCAPE : COREWEBVIEW2_PRINT_ORIENTATION_PORTRAIT);
                ICoreWebView2PrintSettings_put_ShouldPrintBackgrounds(ps, TRUE);
            }
            ICoreWebView2Environment6_Release(env6);
        }
    }

    wchar_t *wpath = NULL;
    int is_temp = 0;
    if (path && *path) {
        wpath = utf8_to_wide(path, strlen(path));
        if (wpath) {
            for (wchar_t *p = wpath; *p; p++) if (*p == L'/') *p = L'\\';
        }
    } else if (want_b64) {
        wchar_t tmp[MAX_PATH] = {0};
        if (GetTempPathW(MAX_PATH, tmp) > 0) {
            wpath = (wchar_t *)malloc(MAX_PATH * sizeof(wchar_t));
            if (wpath) {
                swprintf(wpath, MAX_PATH, L"%lsclackium-pdf-%lu-%llu.pdf",
                         tmp, (unsigned long)GetCurrentProcessId(), (unsigned long long)GetTickCount64());
                is_temp = 1;
            }
        }
    }
    if (!wpath) {
        if (ps) ICoreWebView2PrintSettings_Release(ps);
        ICoreWebView2_7_Release(wv7);
        if (out_err) *out_err = _strdup("pdf: invalid output path");
        return 0;
    }

    /* Delete any stale file first so existence check reflects this print call. */
    DeleteFileW(wpath);

    PdfHandler *ph = (PdfHandler *)calloc(1, sizeof(*ph));
    int ok = 0;
    if (ph) {
        ph->iface.lpVtbl = &g_pdf_h_vtbl;
        ph->ref = 1;
        HRESULT hr = ICoreWebView2_7_PrintToPdf(wv7, wpath, ps, &ph->iface);
        if (SUCCEEDED(hr)) {
            pump_until(&ph->done, timeout_ms > 0 ? timeout_ms : 15000);
            if (!ph->done) {
                if (out_err) *out_err = _strdup("pdf: timeout");
            } else if (FAILED(ph->hr) || !ph->ok) {
                if (out_err) {
                    char msg[96];
                    snprintf(msg, sizeof msg, "pdf: PrintToPdf failed (hr=0x%08lx, ok=%d)",
                             (unsigned long)ph->hr, ph->ok ? 1 : 0);
                    *out_err = _strdup(msg);
                }
            } else if (!file_exists_nonempty_w(wpath)) {
                if (out_err) *out_err = _strdup("pdf: output file missing or empty");
            } else {
                ok = 1;
            }
        } else if (out_err) {
            char msg[96];
            snprintf(msg, sizeof msg, "pdf: PrintToPdf call failed (hr=0x%08lx)", (unsigned long)hr);
            *out_err = _strdup(msg);
        }
        ICoreWebView2PrintToPdfCompletedHandler_Release(&ph->iface);
    } else if (out_err) {
        *out_err = _strdup("pdf: out_of_memory");
    }

    if (ok && want_b64 && out_b64) {
        size_t flen = 0;
        unsigned char *bytes = read_all_file_w(wpath, &flen);
        if (!bytes || flen == 0) {
            ok = 0;
            if (out_err) *out_err = _strdup("pdf: failed to read generated file");
        } else {
            *out_b64 = base64_encode(bytes, flen);
            if (!*out_b64) {
                ok = 0;
                if (out_err) *out_err = _strdup("pdf: base64 encode failed");
            }
        }
        free(bytes);
    }

    if (is_temp) DeleteFileW(wpath);
    free(wpath);
    if (ps) ICoreWebView2PrintSettings_Release(ps);
    ICoreWebView2_7_Release(wv7);
    return ok;
}

/* ---- Session command execution ------------------------------------------ */

static char *session_cmd_internal(int64_t sid, const char *cmd_json, int allow_suspend) {
    CkSession *s = find_session(sid);
    if (!s || !s->wv) return dup_err_json("invalid_session");
    if (!cmd_json) return dup_err_json("invalid_request");

    session_resume_active(s);
    ULONGLONG t0 = GetTickCount64();

    char *url = NULL, *html_input = NULL, *eval_script = NULL, *screenshot = NULL, *screenshot_fmt = NULL;
    char *pdf_path = NULL, *wait_selector = NULL, *op = NULL, *target = NULL, *value = NULL;
    char *actions_raw = NULL;
    int has_html_input = 0;
    long width = s->width, height = s->height, timeout_ms = 15000, wait_ms = 0;
    int want_html = 1, want_snapshot = 0, want_audit = 0, want_console = 0, want_network = 0;
    int want_shot_b64 = 0, want_pdf_b64 = 0, full_page = 0;
    int landscape = 0, suspend_after = allow_suspend;

    Json j = { cmd_json, 0, 0 };
    if (!js_eat(&j, '{')) return dup_err_json("invalid_request_json");
    while (!j.bad && !js_eat(&j, '}')) {
        char *k = js_string(&j);
        if (!k || !js_eat(&j, ':')) { free(k); break; }
        if (!strcmp(k, "url")) { free(url); url = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "html")) { free(html_input); html_input = js_opt_string(&j, &has_html_input); }
        else if (!strcmp(k, "eval")) { free(eval_script); eval_script = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "screenshot")) { free(screenshot); screenshot = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "screenshot_format")) { free(screenshot_fmt); screenshot_fmt = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "screenshot_base64")) want_shot_b64 = js_bool(&j, want_shot_b64);
        else if (!strcmp(k, "full_page")) full_page = js_bool(&j, full_page);
        else if (!strcmp(k, "pdf")) { free(pdf_path); pdf_path = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "pdf_base64")) want_pdf_b64 = js_bool(&j, want_pdf_b64);
        else if (!strcmp(k, "wait_selector")) { free(wait_selector); wait_selector = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "op")) { free(op); op = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "target") || !strcmp(k, "selector")) { free(target); target = js_opt_string(&j, NULL); }
        else if (!strcmp(k, "value") || !strcmp(k, "text") || !strcmp(k, "key")) { free(value); value = js_string_or_scalar(&j); }
        else if (!strcmp(k, "actions")) { free(actions_raw); actions_raw = js_raw_value(&j); }
        else if (!strcmp(k, "width")) width = js_long(&j, width);
        else if (!strcmp(k, "height")) height = js_long(&j, height);
        else if (!strcmp(k, "timeout_ms")) timeout_ms = js_long(&j, timeout_ms);
        else if (!strcmp(k, "wait_ms")) wait_ms = js_long(&j, wait_ms);
        else if (!strcmp(k, "want_html")) want_html = js_bool(&j, want_html);
        else if (!strcmp(k, "want_snapshot")) want_snapshot = js_bool(&j, want_snapshot);
        else if (!strcmp(k, "want_audit")) want_audit = js_bool(&j, want_audit);
        else if (!strcmp(k, "want_console")) want_console = js_bool(&j, want_console);
        else if (!strcmp(k, "want_network")) want_network = js_bool(&j, want_network);
        else if (!strcmp(k, "landscape")) landscape = js_bool(&j, landscape);
        else if (!strcmp(k, "keep_warm")) { if (js_bool(&j, 0)) suspend_after = 0; }
        else js_skip(&j);
        free(k);
        js_eat(&j, ',');
    }

    if (j.bad) {
        free(url); free(html_input); free(eval_script); free(screenshot); free(screenshot_fmt);
        free(pdf_path); free(wait_selector); free(op); free(target); free(value); free(actions_raw);
        return dup_err_json("invalid_request_json");
    }

    if (timeout_ms <= 0) timeout_ms = 15000;
    ULONGLONG deadline = t0 + (ULONGLONG)timeout_ms;

    if (width > 0 && height > 0 && (width != s->width || height != s->height)) {
        resize_session_view(s, (int)width, (int)height);
        s->width = (int)width;
        s->height = (int)height;
    }

    char *error = NULL;
    int timed_out = 0;
    int nav_failed = 0;

    if (has_html_input || (url && *url)) {
        s->console_json.n = 0;
        s->network_json.n = 0;
        s->nav_done = 0;
        s->nav_ok = 0;
        s->nav_err_status = 0;
        wchar_t *winput = has_html_input
            ? utf8_to_wide(html_input ? html_input : "", html_input ? strlen(html_input) : 0)
            : utf8_to_wide(url, strlen(url));
        if (!winput) {
            error = _strdup("out_of_memory");
            nav_failed = 1;
        } else {
            HRESULT hr = has_html_input
                ? ICoreWebView2_NavigateToString(s->wv, winput)
                : ICoreWebView2_Navigate(s->wv, winput);
            free(winput);
            if (FAILED(hr)) {
                char msg[96];
                snprintf(msg, sizeof msg, "navigation: start failed (hr=0x%08lx)", (unsigned long)hr);
                error = _strdup(msg);
                nav_failed = 1;
            } else {
                pump_until(&s->nav_done, remaining_ms(deadline, 100));
                if (!s->nav_done) {
                    ICoreWebView2_Stop(s->wv);
                    timed_out = 1;
                    error = _strdup("timeout: navigation");
                    nav_failed = 1;
                } else if (!s->nav_ok) {
                    char msg[96];
                    snprintf(msg, sizeof msg, "navigation: failed (status=%d)", s->nav_err_status);
                    error = _strdup(msg);
                    nav_failed = 1;
                }
            }
        }
    }

    if (!error && wait_selector && *wait_selector) {
        if (!wait_for_selector(s->wv, wait_selector, deadline)) {
            Buf eb = {0};
            buf_str(&eb, "timeout: wait_selector ");
            buf_str(&eb, wait_selector);
            error = eb.p ? eb.p : _strdup("timeout: wait_selector");
        }
    }

    if (!error && wait_ms > 0) {
        if (wait_ms > 600000) wait_ms = 600000;
        volatile int dummy = 0;
        pump_until(&dummy, (DWORD)wait_ms);
        deadline += (ULONGLONG)wait_ms;
    }

    /* Execute actions array, or wrap a top-level single op into a 1-element array. */
    Buf action_results = {0};
    if (!error) {
        if (actions_raw && *actions_raw && strcmp(actions_raw, "null") != 0) {
            char *act_err = NULL;
            if (!run_actions(s, actions_raw, deadline, &action_results, &act_err)) {
                error = act_err ? act_err : _strdup("action failed");
            }
        } else if (op && *op) {
            Buf single = {0};
            buf_str(&single, "[{\"op\":");
            buf_json(&single, op, strlen(op));
            buf_str(&single, ",\"target\":");
            buf_json(&single, target ? target : "", target ? strlen(target) : 0);
            buf_str(&single, ",\"value\":");
            buf_json(&single, value ? value : "", value ? strlen(value) : 0);
            buf_str(&single, "}]");
            if (!single.failed && single.p) {
                char *act_err = NULL;
                if (!run_actions(s, single.p, deadline, &action_results, &act_err)) {
                    error = act_err ? act_err : _strdup("action failed");
                }
            } else {
                error = _strdup("out_of_memory");
            }
            free(single.p);
        }
    }

    char *eval_res = NULL;
    if (!error && eval_script && *eval_script) {
        char *ev_err = NULL;
        if (!eval_js_checked(s->wv, eval_script, remaining_ms(deadline, 1000), &eval_res, &ev_err, 1)) {
            Buf eb = {0};
            buf_str(&eb, "eval: ");
            buf_str(&eb, ev_err ? ev_err : "failed");
            error = eb.p ? eb.p : _strdup("eval failed");
            free(ev_err);
            free(eval_res);
            eval_res = _strdup("null");
        }
    }

    char *html_json = NULL;
    if (want_html && !nav_failed) {
        html_json = eval_js_raw(s->wv, "window.__ckh ? window.__ckh.html() : (document.documentElement ? document.documentElement.outerHTML : '')", 5000);
    }

    char *snap_json = NULL;
    if (want_snapshot && !nav_failed) {
        ensure_page_helpers(s->wv);
        snap_json = eval_js_raw(s->wv, "window.__ckh ? window.__ckh.snapshot() : null", 5000);
    }

    char *audit_json = NULL;
    if (want_audit && !nav_failed) {
        ensure_page_helpers(s->wv);
        audit_json = eval_js_raw(s->wv, "window.__ckh ? window.__ckh.audit() : null", 5000);
    }

    int want_shot = (screenshot && *screenshot) || want_shot_b64 || full_page;
    int shot_ok = 0;
    char *shot_b64 = NULL;
    long full_h = s->height, cap_h = s->height;
    int shot_trunc = 0;
    if (!nav_failed && want_shot) {
        char *cap_err = NULL;
        shot_ok = capture_screenshot(s, screenshot, want_shot_b64, screenshot_fmt, full_page,
                                     remaining_ms(deadline, 5000), &shot_b64, &full_h, &cap_h, &shot_trunc, &cap_err);
        if (!shot_ok) {
            if (!error) error = cap_err ? cap_err : _strdup("screenshot failed");
            else free(cap_err);
        } else {
            free(cap_err);
        }
    }

    int want_pdf = (pdf_path && *pdf_path) || want_pdf_b64;
    int pdf_ok = 0;
    char *pdf_b64 = NULL;
    if (!nav_failed && want_pdf) {
        char *pdf_err = NULL;
        pdf_ok = print_pdf(s->wv, pdf_path, want_pdf_b64, landscape,
                           remaining_ms(deadline, 5000), &pdf_b64, &pdf_err);
        if (!pdf_ok) {
            if (!error) error = pdf_err ? pdf_err : _strdup("pdf failed");
            else free(pdf_err);
        } else {
            free(pdf_err);
        }
    }

    LPWSTR wsrc = NULL;
    char *cur_url = NULL;
    if (SUCCEEDED(ICoreWebView2_get_Source(s->wv, &wsrc)) && wsrc) {
        cur_url = wide_to_utf8(wsrc);
        CoTaskMemFree(wsrc);
    }

    ULONGLONG elapsed = GetTickCount64() - t0;
    Buf out = {0};
    char num[160];
    buf_str(&out, error ? "{\"ok\":false,\"error\":" : "{\"ok\":true,\"error\":");
    buf_json(&out, error ? error : "", error ? strlen(error) : 0);
    snprintf(num, sizeof num, ",\"elapsed_ms\":%llu,\"timed_out\":%s",
             (unsigned long long)elapsed, timed_out ? "true" : "false");
    buf_str(&out, num);
    buf_str(&out, ",\"url\":");
    const char *resp_url = cur_url ? cur_url : (url ? url : "");
    buf_json(&out, resp_url, strlen(resp_url));
    buf_str(&out, ",\"action_results\":[");
    if (action_results.n) buf_add(&out, action_results.p, action_results.n);
    buf_str(&out, "]");
    if (html_json) { buf_str(&out, ",\"html\":"); buf_str(&out, html_json); }
    if (eval_res) { buf_str(&out, ",\"eval_result\":"); buf_str(&out, eval_res); }
    if (snap_json) { buf_str(&out, ",\"snapshot\":"); buf_str(&out, snap_json); }
    if (audit_json) { buf_str(&out, ",\"audit\":"); buf_str(&out, audit_json); }
    if (want_console) {
        buf_str(&out, ",\"console\":[");
        if (s->console_json.n) buf_add(&out, s->console_json.p, s->console_json.n);
        buf_str(&out, "]");
    }
    if (want_network) {
        buf_str(&out, ",\"network\":[");
        if (s->network_json.n) buf_add(&out, s->network_json.p, s->network_json.n);
        buf_str(&out, "]");
    }
    if (want_shot && shot_ok) {
        if (screenshot && *screenshot) {
            buf_str(&out, ",\"screenshot_path\":");
            buf_json(&out, screenshot, strlen(screenshot));
        }
        if (shot_b64) {
            buf_str(&out, ",\"screenshot_base64\":");
            buf_json(&out, shot_b64, strlen(shot_b64));
        }
        if (full_page) {
            snprintf(num, sizeof num, ",\"full_height\":%ld,\"captured_height\":%ld,\"truncated\":%s",
                     full_h, cap_h, shot_trunc ? "true" : "false");
            buf_str(&out, num);
        }
        buf_str(&out, ",\"screenshot_ok\":true");
    }
    if (want_pdf && pdf_ok) {
        if (pdf_path && *pdf_path) {
            buf_str(&out, ",\"pdf_path\":");
            buf_json(&out, pdf_path, strlen(pdf_path));
        }
        if (pdf_b64) {
            buf_str(&out, ",\"pdf_base64\":");
            buf_json(&out, pdf_b64, strlen(pdf_b64));
        }
        buf_str(&out, ",\"pdf_ok\":true");
    }
    buf_str(&out, "}");

    /* Put idle warm session into low-memory suspended state between commands. */
    if (suspend_after) session_suspend_idle(s);

    free(error);
    free(cur_url);
    free(action_results.p);
    free(html_json);
    free(eval_res);
    free(snap_json);
    free(audit_json);
    free(shot_b64);
    free(pdf_b64);
    free(url);
    free(html_input);
    free(eval_script);
    free(screenshot);
    free(screenshot_fmt);
    free(pdf_path);
    free(wait_selector);
    free(op);
    free(target);
    free(value);
    free(actions_raw);

    if (out.failed || !out.p) { free(out.p); return dup_err_json("out_of_memory"); }
    return out.p;
}

char *ck_session_cmd(int64_t sid, const char *cmd_json) {
    return session_cmd_internal(sid, cmd_json, 1);
}

/* ---- Single-shot render & bare JS eval ---------------------------------- */

char *ck_render_exec_json(const char *req_json) {
    if (!ck_render_is_available()) {
        return dup_err_json("WebView2 runtime is not installed; install Microsoft Edge WebView2 Runtime");
    }
    int64_t sid = ck_session_open(req_json);
    if (sid < 0) return dup_err_json("webview2_init_failed");
    char *res = session_cmd_internal(sid, req_json, 0);
    ck_session_close(sid);
    return res;
}

char *ck_jsc_eval_json(const char *script) {
    if (!script) return dup_err_json("no_script");
    if (!ck_render_is_available()) {
        return dup_err_json("WebView2 runtime is not installed; install Microsoft Edge WebView2 Runtime");
    }
    int64_t sid = ck_session_open("{}");
    if (sid < 0) return dup_err_json("webview2_init_failed");
    CkSession *s = find_session(sid);
    if (!s || !s->wv) {
        ck_session_close(sid);
        return dup_err_json("webview2_init_failed");
    }

    s->nav_done = 0;
    s->nav_ok = 0;
    if (SUCCEEDED(ICoreWebView2_Navigate(s->wv, L"about:blank"))) {
        pump_until(&s->nav_done, 5000);
    }

    char *val_json = NULL;
    char *err = NULL;
    int ok = eval_js_checked(s->wv, script, 5000, &val_json, &err, 0);
    ck_session_close(sid);

    if (!ok) {
        char *res = dup_err_json(err ? err : "javascript exception");
        free(err);
        free(val_json);
        return res;
    }

    Buf out = {0};
    buf_str(&out, "{\"ok\":true,\"error\":\"\",\"result\":");
    buf_str(&out, val_json ? val_json : "null");
    buf_str(&out, "}");
    free(val_json);
    free(err);
    if (out.failed || !out.p) { free(out.p); return dup_err_json("out_of_memory"); }
    return out.p;
}
