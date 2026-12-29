/* SPDX-License-Identifier: Apache-2.0
 *
 * clackium_bezel_win.c - Windows Desktop Host for Clackium (Bezel + WebView2).
 *
 * - Shares Bezel's single ICoreWebView2Environment (zero duplicate Chromium process).
 * - Configures Windows GPU/AV/CPU efficiency browser args (EcoQoS, native occlusion,
 *   MediaFoundation D3D11 video capture & HEVC hardware decode).
 * - Dynamically probes DirectComposition (dcomp.dll) with clean fallback to standard
 *   ICoreWebView2Controller (zero static dcomp.dll / crypt32.dll / SetProcessInformation IAT imports).
 * - Manages background tab lifecycle: put_IsVisible(FALSE), MemoryUsageTargetLevel::LOW,
 *   and idle TrySuspend() (skipping tabs playing audio), resuming on tab switch.
 * - Toggles EcoQoS via bezel_win_set_eco_qos() on minimize/blur vs foreground focus.
 * - Implements all 14 native.* IPC namespaces + Liquid Glass link hover preview bridge +
 *   bookmarks/history/settings persistence in %LOCALAPPDATA%\Clackium\.
 */
#include "clackium_win_internal.h"
#include "clackium_youtube_ffi.h"

extern void bezel_win_set_ephemeral_user_data_dir(const WCHAR *dir);

#define CK_HOST_CLASS L"ClackiumTabHostWindow"
#define CK_HOVER_CLASS L"ClackiumLinkHoverPill"
#define CK_TIMER_LIFECYCLE 701
#define CK_WM_SB_LOOKUP_DONE (WM_APP + 101)
#define CK_WM_SB_UPDATE_DONE (WM_APP + 102)
#define CK_DEFAULT_SUSPEND_GRACE_MS 60000ULL

static const char *const k_browser_efficiency_args =
    "--disable-background-networking "
    "--disable-component-update "
    "--disable-domain-reliability "
    "--metrics-recording-only "
    "--enable-features=UseEcoQoSForBackgroundProcess,CalculateNativeWinOcclusion,"
    "MediaFoundationD3D11VideoCapture,PlatformHEVCDecoderSupport";

/* ======================================================================== *
 * Shared Utilities (declared in clackium_win_internal.h)
 * ======================================================================== */

void ck_buf_init(CKBuf *b)
{
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

void ck_buf_free(CKBuf *b)
{
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

int ck_buf_reserve(CKBuf *b, size_t extra)
{
    size_t need = b->len + extra + 1;
    size_t ncap;
    char *p;
    if (need <= b->cap) return 1;
    ncap = b->cap ? b->cap * 2 : 256;
    while (ncap < need) ncap *= 2;
    p = (char *)realloc(b->data, ncap);
    if (!p) return 0;
    b->data = p;
    b->cap = ncap;
    return 1;
}

int ck_buf_append_n(CKBuf *b, const char *s, size_t n)
{
    if (!s || n == 0) return 1;
    if (!ck_buf_reserve(b, n)) return 0;
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
    return 1;
}

int ck_buf_append(CKBuf *b, const char *s)
{
    return s ? ck_buf_append_n(b, s, strlen(s)) : 1;
}

int ck_buf_append_char(CKBuf *b, char c)
{
    return ck_buf_append_n(b, &c, 1);
}

int ck_buf_appendf(CKBuf *b, const char *fmt, ...)
{
    va_list ap, ap2;
    int need;
    va_start(ap, fmt);
    va_copy(ap2, ap);
    need = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (need < 0) {
        va_end(ap2);
        return 0;
    }
    if (!ck_buf_reserve(b, (size_t)need)) {
        va_end(ap2);
        return 0;
    }
    vsnprintf(b->data + b->len, (size_t)need + 1, fmt, ap2);
    va_end(ap2);
    b->len += (size_t)need;
    return 1;
}

int ck_buf_append_json_str(CKBuf *b, const char *s)
{
    const unsigned char *p = (const unsigned char *)(s ? s : "");
    if (!ck_buf_append_char(b, '"')) return 0;
    for (; *p; p++) {
        unsigned char c = *p;
        switch (c) {
        case '"':  if (!ck_buf_append(b, "\\\"")) return 0; break;
        case '\\': if (!ck_buf_append(b, "\\\\")) return 0; break;
        case '\b': if (!ck_buf_append(b, "\\b")) return 0; break;
        case '\f': if (!ck_buf_append(b, "\\f")) return 0; break;
        case '\n': if (!ck_buf_append(b, "\\n")) return 0; break;
        case '\r': if (!ck_buf_append(b, "\\r")) return 0; break;
        case '\t': if (!ck_buf_append(b, "\\t")) return 0; break;
        default:
            if (c < 0x20) {
                if (!ck_buf_appendf(b, "\\u%04x", (unsigned)c)) return 0;
            } else {
                if (!ck_buf_append_char(b, (char)c)) return 0;
            }
            break;
        }
    }
    return ck_buf_append_char(b, '"');
}

char *ck_buf_take_bezel(CKBuf *b)
{
    char *out = (char *)bezel_alloc(b->len + 1);
    if (!out) {
        ck_buf_free(b);
        return NULL;
    }
    if (b->data && b->len > 0) memcpy(out, b->data, b->len);
    out[b->len] = '\0';
    ck_buf_free(b);
    return out;
}

char *ck_strdup(const char *s)
{
    size_t n;
    char *p;
    if (!s) return NULL;
    n = strlen(s);
    p = (char *)malloc(n + 1);
    if (p) memcpy(p, s, n + 1);
    return p;
}

LPWSTR ck_wcsdup(const WCHAR *s)
{
    size_t n;
    LPWSTR p;
    if (!s) return NULL;
    n = (size_t)lstrlenW(s);
    p = (LPWSTR)malloc((n + 1) * sizeof(WCHAR));
    if (p) memcpy(p, s, (n + 1) * sizeof(WCHAR));
    return p;
}

WCHAR *ck_utf8_to_wide(const char *s)
{
    int n;
    WCHAR *w;
    if (!s) s = "";
    n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
    if (n <= 0) return NULL;
    w = (WCHAR *)malloc((size_t)n * sizeof(WCHAR));
    if (!w) return NULL;
    if (MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n) <= 0) {
        free(w);
        return NULL;
    }
    return w;
}

char *ck_wide_to_utf8(const WCHAR *w)
{
    int n;
    char *s;
    if (!w) w = L"";
    n = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
    if (n <= 0) return NULL;
    s = (char *)malloc((size_t)n);
    if (!s) return NULL;
    if (WideCharToMultiByte(CP_UTF8, 0, w, -1, s, n, NULL, NULL) <= 0) {
        free(s);
        return NULL;
    }
    return s;
}

int ck_win_ensure_dir_w(const WCHAR *path)
{
    WCHAR tmp[MAX_PATH];
    size_t i, len;
    if (!path || !*path) return 0;
    _snwprintf(tmp, MAX_PATH, L"%ls", path);
    tmp[MAX_PATH - 1] = 0;
    len = wcslen(tmp);
    for (i = 0; i < len; i++) {
        if (tmp[i] == L'\\' || tmp[i] == L'/') {
            if (i > 0 && tmp[i - 1] != L':') {
                WCHAR ch = tmp[i];
                tmp[i] = 0;
                CreateDirectoryW(tmp, NULL);
                tmp[i] = ch;
            }
        }
    }
    CreateDirectoryW(tmp, NULL);
    {
        DWORD attr = GetFileAttributesW(tmp);
        return (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY)) ? 1 : 0;
    }
}

int ck_win_data_dir_w(WCHAR *out, size_t cap)
{
    WCHAR env[MAX_PATH];
    DWORD n;
    if (!out || cap < 16) return 0;
    n = GetEnvironmentVariableW(L"CLACKIUM_DATA_DIR", env, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        _snwprintf(out, cap, L"%ls", env);
        out[cap - 1] = 0;
        ck_win_ensure_dir_w(out);
        return 1;
    }
    n = GetEnvironmentVariableW(L"LOCALAPPDATA", env, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        _snwprintf(out, cap, L"%ls\\Clackium", env);
        out[cap - 1] = 0;
        ck_win_ensure_dir_w(out);
        return 1;
    }
    n = GetEnvironmentVariableW(L"TEMP", env, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        _snwprintf(out, cap, L"%ls\\Clackium", env);
        out[cap - 1] = 0;
        ck_win_ensure_dir_w(out);
        return 1;
    }
    _snwprintf(out, cap, L".\\ClackiumData");
    out[cap - 1] = 0;
    ck_win_ensure_dir_w(out);
    return 1;
}

char *ck_read_file_utf8_w(const WCHAR *path, size_t *out_len)
{
    HANDLE fh;
    LARGE_INTEGER sz;
    char *buf;
    DWORD got = 0;
    if (out_len) *out_len = 0;
    fh = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                     NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fh == INVALID_HANDLE_VALUE) return NULL;
    if (!GetFileSizeEx(fh, &sz) || sz.QuadPart < 0 || sz.QuadPart > (16LL * 1024LL * 1024LL)) {
        CloseHandle(fh);
        return NULL;
    }
    buf = (char *)malloc((size_t)sz.QuadPart + 1);
    if (!buf) {
        CloseHandle(fh);
        return NULL;
    }
    if (sz.QuadPart > 0 && !ReadFile(fh, buf, (DWORD)sz.QuadPart, &got, NULL)) {
        free(buf);
        CloseHandle(fh);
        return NULL;
    }
    buf[got] = '\0';
    CloseHandle(fh);
    if (out_len) *out_len = got;
    return buf;
}

int ck_write_file_atomic_w(const WCHAR *path, const void *bytes, size_t len)
{
    WCHAR tmp[MAX_PATH];
    HANDLE fh;
    DWORD written = 0;
    _snwprintf(tmp, MAX_PATH, L"%ls.%lu.tmp", path, (unsigned long)GetCurrentProcessId());
    tmp[MAX_PATH - 1] = 0;
    fh = CreateFileW(tmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fh == INVALID_HANDLE_VALUE) return 0;
    if (len > 0 && (!WriteFile(fh, bytes, (DWORD)len, &written, NULL) || written != (DWORD)len)) {
        CloseHandle(fh);
        DeleteFileW(tmp);
        return 0;
    }
    CloseHandle(fh);
    if (!MoveFileExW(tmp, path, MOVEFILE_REPLACE_EXISTING)) {
        DeleteFileW(tmp);
        return 0;
    }
    return 1;
}

void ck_extract_host(const char *url, char *out, size_t cap)
{
    const char *p, *end;
    size_t n;
    if (!out || cap == 0) return;
    out[0] = '\0';
    if (!url || !*url) return;
    p = strstr(url, "://");
    if (!p) return;
    p += 3;
    end = p + strcspn(p, "/?#");
    for (const char *q = p; q < end; ++q) if (*q == '@') p = q + 1;
    if (p < end && *p == '[') {
        const char *close = memchr(p, ']', (size_t)(end - p));
        if (!close) return;
        end = close + 1;
    } else {
        const char *port = memchr(p, ':', (size_t)(end - p));
        if (port) end = port;
    }
    n = (size_t)(end - p);
    if (!n || n >= cap) return;
    memcpy(out, p, n);
    out[n] = '\0';
}

void ck_normalize_host(const char *raw, char *out, size_t cap)
{
    size_t i = 0, j = 0;
    if (!out || cap == 0) return;
    out[0] = '\0';
    if (!raw) return;
    while (*raw && (*raw == ' ' || *raw == '\t')) raw++;
    if (!strncmp(raw, "*.", 2)) raw += 2;
    if (!_strnicmp(raw, "www.", 4)) raw += 4;
    for (i = 0; raw[i]; i++) {
        unsigned char c = (unsigned char)raw[i];
        if ((c == ':' && raw[0] != '[') || c == '/' || c == '?' || c == '#') break;
        if (j + 1 >= cap) { out[0] = '\0'; return; }
        out[j++] = (char)tolower(c);
        if (c == ']') break;
    }
    while (j > 0 && (out[j - 1] == '.' || out[j - 1] == ' ')) j--;
    out[j] = '\0';
}

char *ck_base64_encode(const uint8_t *data, size_t len)
{
    static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t out_len = 4 * ((len + 2) / 3);
    char *out = (char *)malloc(out_len + 1);
    size_t i = 0, j = 0;
    if (!out) return NULL;
    while (i < len) {
        uint32_t a = i < len ? data[i++] : 0;
        uint32_t b = i < len ? data[i++] : 0;
        uint32_t c = i < len ? data[i++] : 0;
        uint32_t tri = (a << 16) | (b << 8) | c;
        out[j++] = tbl[(tri >> 18) & 0x3F];
        out[j++] = tbl[(tri >> 12) & 0x3F];
        out[j++] = tbl[(tri >> 6) & 0x3F];
        out[j++] = tbl[tri & 0x3F];
    }
    if (len % 3 == 1) { out[out_len - 1] = '='; out[out_len - 2] = '='; }
    else if (len % 3 == 2) { out[out_len - 1] = '='; }
    out[out_len] = '\0';
    return out;
}

/* ---- Lightweight JSON value finder (handles escaped strings cleanly) ---- */

static const char *ck_json_find_val(const char *json, const char *key)
{
    size_t klen;
    const char *p = json;
    if (!json || !key || !*key) return NULL;
    klen = strlen(key);
    while (*p) {
        if (*p == '"') {
            const char *ks = ++p;
            while (*p && *p != '"') {
                if (*p == '\\' && p[1]) p += 2;
                else p++;
            }
            if (*p == '"') {
                size_t len = (size_t)(p - ks);
                const char *q = p + 1;
                while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n') q++;
                if (*q == ':' && len == klen && memcmp(ks, key, klen) == 0) {
                    q++;
                    while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n') q++;
                    return q;
                }
                p++;
            }
        } else {
            p++;
        }
    }
    return NULL;
}

int ck_json_get_string(const char *json, const char *key, char *out, size_t cap)
{
    const char *v = ck_json_find_val(json, key);
    size_t j = 0;
    if (!out || cap == 0) return 0;
    out[0] = '\0';
    if (!v || *v != '"') return 0;
    v++;
    while (*v && *v != '"' && j + 1 < cap) {
        if (*v == '\\' && v[1]) {
            v++;
            switch (*v) {
            case 'n': out[j++] = '\n'; break;
            case 'r': out[j++] = '\r'; break;
            case 't': out[j++] = '\t'; break;
            case '\\': out[j++] = '\\'; break;
            case '"': out[j++] = '"'; break;
            case '/': out[j++] = '/'; break;
            default: out[j++] = *v; break;
            }
            v++;
        } else {
            out[j++] = *v++;
        }
    }
    if (*v != '"' && (!strcmp(key, "url") || !strcmp(key, "homepage") || !strcmp(key, "host"))) {
        out[0] = '\0';
        return 0;
    }
    out[j] = '\0';
    return 1;
}

static char *ck_navigation_input(const char *json)
{
    const char *raw = ck_json_find_val(json, "url");
    if (!raw) return ck_strdup("");
    size_t cap = strlen(raw) + 1;
    char *url = malloc(cap);
    if (url && ck_json_get_string(json, "url", url, cap)) return url;
    free(url);
    return NULL;
}

int ck_json_get_bool(const char *json, const char *key, int fallback)
{
    const char *v = ck_json_find_val(json, key);
    if (!v) return fallback;
    if (strncmp(v, "true", 4) == 0) return 1;
    if (strncmp(v, "false", 5) == 0) return 0;
    if (*v == '1') return 1;
    if (*v == '0') return 0;
    return fallback;
}

double ck_json_get_double(const char *json, const char *key, double fallback)
{
    const char *v = ck_json_find_val(json, key);
    char *end = NULL;
    double d;
    if (!v) return fallback;
    d = strtod(v, &end);
    return (end != v) ? d : fallback;
}

int ck_json_get_int(const char *json, const char *key, int fallback)
{
    const char *v = ck_json_find_val(json, key);
    char *end = NULL;
    long n;
    if (!v) return fallback;
    n = strtol(v, &end, 10);
    return (end != v) ? (int)n : fallback;
}

/* ======================================================================== *
 * Browser State & Tab Model
 * ======================================================================== */

typedef struct CKBookmark {
    char title[256];
    char url[512];
    char folder[96];
} CKBookmark;

typedef struct CKHistoryItem {
    char title[256];
    char url[512];
    double ts;
} CKHistoryItem;

typedef struct CKTab {
    uint64_t tab_uid;
    uint64_t lifecycle_gen;
    int suspend_pending;
    char id[32];
    char title[256];
    char *url;
    char host[256];
    WCHAR *pending_navigation;
    int registering, shield_pending, dark_pending, shield_failed;
    int shield_needs_reload, document_shield, loading_shield;
    uint64_t loading_gen;
    UINT64 navigation_id;
    int navigating, navigation_failed, is_start_page;
    char loading_host[256];
    int loading_blocked;
    ULONGLONG script_deadline;
    ICoreWebView2NewWindowRequestedEventArgs *popup;
    ICoreWebView2Deferral *popup_deferral;
    int loading;
    double progress;
    int can_go_back;
    int can_go_forward;
    int blocked_count;
    int suspended;
    int discarded;
    int low_memory;
    double zoom_factor;
    ULONGLONG last_active_ms;
    ICoreWebView2Controller *controller;
    ICoreWebView2 *webview;
    int creating;
    LPWSTR shield_script_id;
    LPWSTR darkmode_script_id;
    uint64_t shield_script_gen;
    uint64_t darkmode_script_gen;
    uint64_t installed_darkmode_script_gen;
    uint64_t loading_dark_gen;
    uint64_t dark_sync_gen;
    uint64_t dark_inject_retry_gen;
    int dark_mode_dirty;
    int dark_needs_inject;
    int document_dark;
    int loading_dark;
    int loading_dark_has_script;
} CKTab;

static struct {
    int initialized;
    int ready_for_events;
    int shutting_down;
    int private_mode;
    WCHAR private_data_dir[MAX_PATH * 2];
    int compact_mode;
    int system_dark;
    int eco_qos_active;
    int dcomp_available;
    HMODULE dcomp_mod;
    int overlay_open;
    RECT layout_rect;
    double layout_css_x;
    double layout_css_y;
    double layout_css_w;
    double layout_css_h;
    double layout_radius;
    ULONGLONG suspend_grace_ms;

    char mode[16];
    char webapp_arg[128];
    char webapp_id[96];
    char webapp_name[128];
    char webapp_url[512];
    char *initial_url;
    char homepage[512];
    char hover_url[512];

    HWND host_hwnd;
    HWND hover_hwnd;
    HFONT hover_font;

    /* Shield & Dark Mode */
    int shield_enabled;
    char *shield_disabled[CK_MAX_HOSTS];
    int shield_disabled_count;

    char dark_mode[16]; /* "auto" | "on" | "off" */
    char *dark_disabled[CK_MAX_HOSTS];
    int dark_disabled_count;

    /* Tabs */
    CKTab *tabs[CK_MAX_TABS];
    int tab_count;
    char active_tab_id[32];
    unsigned long tab_seq;
    uint64_t next_tab_uid;

    /* Bookmarks & History */
    CKBookmark bookmarks[CK_MAX_BOOKMARKS];
    int bookmark_count;
    char folders[CK_MAX_FOLDERS][96];
    int folder_count;
    CKHistoryItem history[CK_MAX_HISTORY];
    int history_count;

    /* Update state */
    int update_available;
    int update_auto;
    int update_checking;
    int update_installing;
    char update_latest[64];
    char update_notes[1024];
    char update_status[256];
    HANDLE startup_check;
    CKUpdateInfo startup_result;

    /* Bridge state */
    int bridge_connected;
    int bridge_host_installed;
    int bridge_cookie_count;
    char bridge_last_error[256];
} g;

/* Forward declarations */
static void ck_emit_state_tabs(void);
static void ck_emit_state_shield(void);
static void ck_emit_partial_json(const char *json);
static void ck_emit_toast(const char *msg, const char *kind);
static void ck_refresh_sponsorblock_across_tabs(const char *state_json);
static void ck_ensure_host_hwnd(void);
static CKTab *ck_create_tab(const char *url, int select);
static void ck_select_tab(const char *id);
static void ck_update_layout(void);
static void ck_navigate_tab(CKTab *t, const char *raw_url);
static void ck_history_add(const char *title, const char *url);
static void ck_save_bookmarks(void);
static void ck_save_history(void);
static void ck_save_settings(void);
static void ck_update_hover_pill(const char *href);
static void ck_check_tab_lifecycle(void);
static void ck_ensure_tab_webview(CKTab *t);
static int ck_dark_for_host(const char *host);
static int ck_tab_is_active_visible(CKTab *t);
static void ck_tab_apply_bg_color(CKTab *t);
static void ck_tab_apply_profile_color_scheme(CKTab *t);
static void ck_tab_execute_dark_sync(CKTab *t, int include_fallback_init);
static void ck_tab_flush_darkmode_if_dirty(CKTab *t);
static void ck_append_string_array(CKBuf *b, char **list, int count);

/* ---- Diagnostic lifecycle log (for headless PicoSoft verification) ---- */

static void ck_log_lifecycle(const char *line)
{
    WCHAR log_path[MAX_PATH];
    HANDLE fh;
    DWORD n, written = 0;
    n = GetEnvironmentVariableW(L"CLACKIUM_WIN_LIFECYCLE_LOG", log_path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return;
    fh = CreateFileW(log_path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                     NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fh == INVALID_HANDLE_VALUE) return;
    WriteFile(fh, line, (DWORD)strlen(line), &written, NULL);
    WriteFile(fh, "\n", 1, &written, NULL);
    CloseHandle(fh);
}

/* ---- Dynamic DirectComposition probe (NEVER static dcomp.dll import!) ---- */

static void ck_probe_direct_composition(void)
{
    HMODULE mod = LoadLibraryW(L"dcomp.dll");
    g.dcomp_available = 0;
    g.dcomp_mod = NULL;
    if (!mod) return;
    if (GetProcAddress(mod, "DCompositionCreateDevice") != NULL) {
        g.dcomp_available = 1;
        g.dcomp_mod = mod;
    } else {
        FreeLibrary(mod);
    }
}

/* ---- System theme detection ---- */

static int ck_detect_system_dark(void)
{
    HKEY key = NULL;
    DWORD val = 1, sz = sizeof(val), type = 0;
    if (RegOpenKeyExW(HKEY_CURRENT_USER,
                      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                      0, KEY_READ, &key) == ERROR_SUCCESS) {
        if (RegQueryValueExW(key, L"AppsUseLightTheme", NULL, &type, (LPBYTE)&val, &sz) == ERROR_SUCCESS &&
            type == REG_DWORD) {
            RegCloseKey(key);
            return val == 0 ? 1 : 0;
        }
        RegCloseKey(key);
    }
    return 1;
}

static int ck_effective_dark_global(void)
{
    if (strcmp(g.dark_mode, "on") == 0) return 1;
    if (strcmp(g.dark_mode, "off") == 0) return 0;
    return g.system_dark ? 1 : 0;
}

static int ck_is_blank_url(const char *url)
{
    return (!url || !*url || strcmp(url, "about:blank") == 0);
}

static char *ck_resolve_input_url(const char *raw)
{
    const char *p = raw ? raw : "";
    while (isspace((unsigned char)*p)) ++p;
    if (ck_is_blank_url(p)) return ck_strdup("about:blank");
    if (!_strnicmp(p, "http://", 7) || !_strnicmp(p, "https://", 8) || !_strnicmp(p, "file://", 7))
        return ck_strdup(p);
    CKBuf b;
    ck_buf_init(&b);
    if (!ck_buf_reserve(&b, 40 + 3 * strlen(p))) return NULL;
    if (!strchr(p, ' ') && strchr(p, '.')) {
        ck_buf_append(&b, "https://");
        ck_buf_append(&b, p);
    } else {
        ck_buf_append(&b, "https://duckduckgo.com/?q=");
        for (; *p; p++) {
            unsigned char c = (unsigned char)*p;
            if (isalnum(c) || strchr("-_.~", c)) ck_buf_append_char(&b, (char)c);
            else if (c == ' ') ck_buf_append_char(&b, '+');
            else ck_buf_appendf(&b, "%%%02X", c);
        }
    }
    return b.data;
}

/* ---- Host-list helpers ---- */

static int ck_host_list_toggle(char **list, int *count, const char *raw_host)
{
    char norm[256];
    int i;
    ck_normalize_host(raw_host, norm, sizeof(norm));
    if (!norm[0]) return 0;
    int removed = 0;
    for (i = *count - 1; i >= 0; --i) {
        if (!ck_shield_host_in_list(norm, &list[i], 1)) continue;
        free(list[i]);
        if (i + 1 < *count) memmove(&list[i], &list[i + 1], sizeof(char *) * (size_t)(*count - i - 1));
        (*count)--;
        removed = 1;
    }
    if (removed) return 1;
    if (*count >= CK_MAX_HOSTS) return -1;
    {
        char *dup = ck_strdup(norm);
        if (!dup) return -1;
        list[(*count)++] = dup;
    }
    return 1;
}

static int ck_host_list_remove_exact(char **list, int *count, const char *raw_host)
{
    char norm[256], entry[256];
    int i, removed = 0;
    ck_normalize_host(raw_host, norm, sizeof(norm));
    if (!norm[0]) return 0;
    for (i = *count - 1; i >= 0; --i) {
        ck_normalize_host(list[i], entry, sizeof(entry));
        if (!entry[0] || strcmp(entry, norm) != 0) continue;
        free(list[i]);
        if (i + 1 < *count) memmove(&list[i], &list[i + 1], sizeof(char *) * (size_t)(*count - i - 1));
        (*count)--;
        removed = 1;
    }
    return removed;
}

/* ---- Persistence (%LOCALAPPDATA%\Clackium\settings.json, bookmarks.json, history.json) ---- */

static void ck_data_file_w(const WCHAR *name, WCHAR *out, size_t cap)
{
    WCHAR dir[MAX_PATH];
    if (ck_win_data_dir_w(dir, MAX_PATH)) {
        _snwprintf(out, cap, L"%ls\\%ls", dir, name);
    } else {
        _snwprintf(out, cap, L"%ls", name);
    }
    out[cap - 1] = 0;
}

static void ck_json_load_host_array(const char *json, const char *key,
                                    char **list, int *count, int max_count)
{
    const char *p = ck_json_find_val(json, key);
    if (!p || *p != '[') return;
    p++;
    while (*p && *count < max_count) {
        char raw[256], norm[256];
        size_t i = 0;
        int j, exists = 0;
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n' || *p == ',') p++;
        if (*p == ']' || !*p) break;
        if (*p != '"') break;
        p++;
        while (*p && *p != '"') {
            if (*p == '\\' && p[1]) p++;
            if (i + 1 < sizeof(raw)) raw[i++] = *p;
            p++;
        }
        raw[i] = '\0';
        if (*p == '"') p++;
        ck_normalize_host(raw, norm, sizeof(norm));
        if (!norm[0]) continue;
        for (j = 0; j < *count; j++) {
            if (strcmp(list[j], norm) == 0) { exists = 1; break; }
        }
        if (!exists) {
            char *dup = ck_strdup(norm);
            if (dup) list[(*count)++] = dup;
        }
    }
}

static void ck_load_settings(void)
{
    WCHAR path[MAX_PATH];
    char *json;
    int i;
    ck_data_file_w(L"settings.json", path, MAX_PATH);
    json = ck_read_file_utf8_w(path, NULL);
    if (!json) return;
    g.shield_enabled = ck_json_get_bool(json, "shieldEnabled", 1);
    if (!ck_json_get_string(json, "darkMode", g.dark_mode, sizeof(g.dark_mode)) ||
        (strcmp(g.dark_mode, "auto") != 0 &&
         strcmp(g.dark_mode, "on") != 0 &&
         strcmp(g.dark_mode, "off") != 0)) {
        snprintf(g.dark_mode, sizeof(g.dark_mode), "auto");
    }
    g.compact_mode = ck_json_get_bool(json, "compact", 0);
    g.update_auto = ck_json_get_bool(json, "autoUpdate", 0);
    ck_json_get_string(json, "homepage", g.homepage, sizeof(g.homepage));
    for (i = 0; i < g.shield_disabled_count; i++) free(g.shield_disabled[i]);
    g.shield_disabled_count = 0;
    for (i = 0; i < g.dark_disabled_count; i++) free(g.dark_disabled[i]);
    g.dark_disabled_count = 0;
    ck_json_load_host_array(json, "shieldDisabledHosts", g.shield_disabled, &g.shield_disabled_count, CK_MAX_HOSTS);
    ck_json_load_host_array(json, "darkDisabledHosts", g.dark_disabled, &g.dark_disabled_count, CK_MAX_HOSTS);
    free(json);
}

static void ck_save_settings(void)
{
    WCHAR path[MAX_PATH];
    CKBuf b;
    if (g.private_mode) return;
    ck_buf_init(&b);
    ck_buf_appendf(&b, "{\"shieldEnabled\":%s,\"darkMode\":",
                   g.shield_enabled ? "true" : "false");
    ck_buf_append_json_str(&b, g.dark_mode);
    ck_buf_appendf(&b, ",\"compact\":%s,\"autoUpdate\":%s,\"homepage\":",
                   g.compact_mode ? "true" : "false",
                   g.update_auto ? "true" : "false");
    ck_buf_append_json_str(&b, g.homepage);
    ck_buf_append(&b, ",\"shieldDisabledHosts\":");
    ck_append_string_array(&b, g.shield_disabled, g.shield_disabled_count);
    ck_buf_append(&b, ",\"darkDisabledHosts\":");
    ck_append_string_array(&b, g.dark_disabled, g.dark_disabled_count);
    ck_buf_append_char(&b, '}');
    ck_data_file_w(L"settings.json", path, MAX_PATH);
    if (b.data) ck_write_file_atomic_w(path, b.data, b.len);
    ck_buf_free(&b);
}

static void ck_load_bookmarks(void)
{
    WCHAR path[MAX_PATH];
    char *json;
    const char *p;
    g.bookmark_count = 0;
    ck_data_file_w(L"bookmarks.json", path, MAX_PATH);
    json = ck_read_file_utf8_w(path, NULL);
    if (!json) return;
    p = json;
    while ((p = strchr(p, '{')) != NULL && g.bookmark_count < CK_MAX_BOOKMARKS) {
        const char *end = strchr(p, '}');
        char *obj;
        CKBookmark bm;
        if (!end) break;
        obj = (char *)malloc((size_t)(end - p) + 2);
        if (!obj) break;
        memcpy(obj, p, (size_t)(end - p) + 1);
        obj[(size_t)(end - p) + 1] = '\0';
        memset(&bm, 0, sizeof(bm));
        ck_json_get_string(obj, "title", bm.title, sizeof(bm.title));
        ck_json_get_string(obj, "url", bm.url, sizeof(bm.url));
        ck_json_get_string(obj, "folder", bm.folder, sizeof(bm.folder));
        free(obj);
        if (bm.url[0]) {
            g.bookmarks[g.bookmark_count++] = bm;
            if (bm.folder[0]) {
                int found = 0, i;
                for (i = 0; i < g.folder_count; i++) {
                    if (strcmp(g.folders[i], bm.folder) == 0) { found = 1; break; }
                }
                if (!found && g.folder_count < CK_MAX_FOLDERS) {
                    snprintf(g.folders[g.folder_count++], 96, "%s", bm.folder);
                }
            }
        }
        p = end + 1;
    }
    free(json);
}

static void ck_save_bookmarks(void)
{
    WCHAR path[MAX_PATH];
    CKBuf b;
    int i;
    if (g.private_mode) return;
    ck_buf_init(&b);
    ck_buf_append_char(&b, '[');
    for (i = 0; i < g.bookmark_count; i++) {
        if (i > 0) ck_buf_append_char(&b, ',');
        ck_buf_append(&b, "{\"title\":");
        ck_buf_append_json_str(&b, g.bookmarks[i].title);
        ck_buf_append(&b, ",\"url\":");
        ck_buf_append_json_str(&b, g.bookmarks[i].url);
        if (g.bookmarks[i].folder[0]) {
            ck_buf_append(&b, ",\"folder\":");
            ck_buf_append_json_str(&b, g.bookmarks[i].folder);
        }
        ck_buf_append_char(&b, '}');
    }
    ck_buf_append_char(&b, ']');
    ck_data_file_w(L"bookmarks.json", path, MAX_PATH);
    if (b.data) ck_write_file_atomic_w(path, b.data, b.len);
    ck_buf_free(&b);
}

static void ck_load_history(void)
{
    WCHAR path[MAX_PATH];
    char *json;
    const char *p;
    g.history_count = 0;
    ck_data_file_w(L"history.json", path, MAX_PATH);
    json = ck_read_file_utf8_w(path, NULL);
    if (!json) return;
    p = json;
    while ((p = strchr(p, '{')) != NULL && g.history_count < CK_MAX_HISTORY) {
        const char *end = strchr(p, '}');
        char *obj;
        CKHistoryItem it;
        if (!end) break;
        obj = (char *)malloc((size_t)(end - p) + 2);
        if (!obj) break;
        memcpy(obj, p, (size_t)(end - p) + 1);
        obj[(size_t)(end - p) + 1] = '\0';
        memset(&it, 0, sizeof(it));
        ck_json_get_string(obj, "title", it.title, sizeof(it.title));
        ck_json_get_string(obj, "url", it.url, sizeof(it.url));
        it.ts = ck_json_get_double(obj, "ts", 0.0);
        free(obj);
        if (it.url[0]) g.history[g.history_count++] = it;
        p = end + 1;
    }
    free(json);
}

static void ck_save_history(void)
{
    WCHAR path[MAX_PATH];
    CKBuf b;
    int i;
    if (g.private_mode) return;
    ck_buf_init(&b);
    ck_buf_append_char(&b, '[');
    for (i = 0; i < g.history_count; i++) {
        if (i > 0) ck_buf_append_char(&b, ',');
        ck_buf_append(&b, "{\"title\":");
        ck_buf_append_json_str(&b, g.history[i].title);
        ck_buf_append(&b, ",\"url\":");
        ck_buf_append_json_str(&b, g.history[i].url);
        ck_buf_appendf(&b, ",\"ts\":%.0f}", g.history[i].ts);
    }
    ck_buf_append_char(&b, ']');
    ck_data_file_w(L"history.json", path, MAX_PATH);
    if (b.data) ck_write_file_atomic_w(path, b.data, b.len);
    ck_buf_free(&b);
}

static void ck_history_add(const char *title, const char *url)
{
    int i;
    CKHistoryItem it;
    if (g.private_mode || ck_is_blank_url(url) || strlen(url) >= sizeof(it.url)) return;
    for (i = 0; i < g.history_count; i++) {
        if (strcmp(g.history[i].url, url) == 0) {
            if (i + 1 < g.history_count) {
                memmove(&g.history[i], &g.history[i + 1],
                        sizeof(CKHistoryItem) * (size_t)(g.history_count - i - 1));
            }
            g.history_count--;
            break;
        }
    }
    if (g.history_count >= CK_MAX_HISTORY) g.history_count = CK_MAX_HISTORY - 1;
    if (g.history_count > 0) {
        memmove(&g.history[1], &g.history[0], sizeof(CKHistoryItem) * (size_t)g.history_count);
    }
    memset(&it, 0, sizeof(it));
    snprintf(it.title, sizeof(it.title), "%s", (title && *title) ? title : url);
    snprintf(it.url, sizeof(it.url), "%s", url);
    it.ts = (double)GetTickCount64();
    g.history[0] = it;
    g.history_count++;
    ck_save_history();
}

/* ======================================================================== *
 * Tab Lookup & Host Window / Liquid Glass Link Hover Preview Pill
 * ======================================================================== */

static CKTab *ck_tab_by_id(const char *id)
{
    int i;
    if (!id || !*id) return NULL;
    for (i = 0; i < g.tab_count; i++) {
        if (strcmp(g.tabs[i]->id, id) == 0) return g.tabs[i];
    }
    return NULL;
}

static CKTab *ck_tab_by_uid(uint64_t uid)
{
    int i;
    if (uid == 0) return NULL;
    for (i = 0; i < g.tab_count; i++) {
        if (g.tabs[i] && g.tabs[i]->tab_uid == uid) return g.tabs[i];
    }
    return NULL;
}

static CKTab *ck_active_tab(void)
{
    CKTab *t = ck_tab_by_id(g.active_tab_id);
    if (!t && g.tab_count > 0) t = g.tabs[0];
    return t;
}

static void ck_append_update_json(CKBuf *b);

static DWORD WINAPI ck_startup_check(void *context)
{
    CKUpdateInfo *info = (CKUpdateInfo *)context;
    return ck_updater_check_sync(CLACKIUM_DEFAULT_REPO, CLACKIUM_VERSION, 0, info);
}

static void ck_update_result(const CKUpdateInfo *info, int ok)
{
    if (ok) {
        g.update_available = info->available;
        snprintf(g.update_latest, sizeof(g.update_latest), "%s", info->latest);
        snprintf(g.update_notes, sizeof(g.update_notes), "%s", info->notes);
    }
    snprintf(g.update_status, sizeof(g.update_status), "%s", !ok ? (info->error[0] ? info->error : "Update check failed") :
             info->disabled ? "Not checked" : info->available ? "Update available" : "Clackium is up to date");
}

static int ck_is_youtube_host(const char *host)
{
    static char yt[] = "youtube.com";
    char *list[1] = { yt };
    return host && *host && ck_shield_host_in_list(host, list, 1);
}

static int ck_is_valid_yt_vid(const char *vid)
{
    int i;
    if (!vid || strlen(vid) != 11) return 0;
    for (i = 0; i < 11; i++) {
        unsigned char c = (unsigned char)vid[i];
        if (!isalnum(c) && c != '_' && c != '-') return 0;
    }
    return 1;
}

typedef struct CKSbLookupJob {
    uint64_t tab_uid;
    char video_id[16];
    HWND target_hwnd;
} CKSbLookupJob;

typedef struct CKSbLookupResult {
    uint64_t tab_uid;
    char *json;
} CKSbLookupResult;

typedef struct CKSbUpdateJob {
    char *payload_json;
    int refresh_tabs;
    char toast[128];
    HWND target_hwnd;
} CKSbUpdateJob;

typedef struct CKSbUpdateResult {
    char *state_json;
    int refresh_tabs;
    char toast[128];
} CKSbUpdateResult;

static DWORD WINAPI ck_sb_lookup_thread(void *ctx)
{
    CKSbLookupJob *job = (CKSbLookupJob *)ctx;
    CKSbLookupResult *res;
    char *raw;
    if (!job) return 0;
    raw = ck_yt_ffi_sb_lookup(job->video_id);
    res = (CKSbLookupResult *)calloc(1, sizeof(*res));
    if (res) {
        res->tab_uid = job->tab_uid;
        res->json = raw;
        raw = NULL;
        if (g.shutting_down || !job->target_hwnd ||
            !PostMessageW(job->target_hwnd, CK_WM_SB_LOOKUP_DONE, 0, (LPARAM)res)) {
            free(res->json);
            free(res);
        }
    }
    free(raw);
    free(job);
    return 0;
}

static DWORD WINAPI ck_sb_update_thread(void *ctx)
{
    CKSbUpdateJob *job = (CKSbUpdateJob *)ctx;
    CKSbUpdateResult *res;
    char *raw;
    if (!job) return 0;
    raw = ck_yt_ffi_sb_update(job->payload_json ? job->payload_json : "{}");
    res = (CKSbUpdateResult *)calloc(1, sizeof(*res));
    if (res) {
        res->state_json = raw;
        raw = NULL;
        res->refresh_tabs = job->refresh_tabs;
        snprintf(res->toast, sizeof(res->toast), "%s", job->toast);
        if (g.shutting_down || !job->target_hwnd ||
            !PostMessageW(job->target_hwnd, CK_WM_SB_UPDATE_DONE, 0, (LPARAM)res)) {
            free(res->state_json);
            free(res);
        }
    }
    free(raw);
    free(job->payload_json);
    free(job);
    return 0;
}

static LRESULT CALLBACK ck_host_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    if (msg == CK_WM_SB_LOOKUP_DONE) {
        CKSbLookupResult *res = (CKSbLookupResult *)lp;
        if (res) {
            if (!g.shutting_down) {
                CKTab *t = ck_tab_by_uid(res->tab_uid);
                if (t && t->webview && (ck_is_youtube_host(t->host) || t->loading || !t->host[0])) {
                    CKBuf jsb;
                    WCHAR *wjs;
                    ck_buf_init(&jsb);
                    ck_buf_append(&jsb, "try{window.__ckSBApply&&window.__ckSBApply(");
                    ck_buf_append(&jsb, (res->json && res->json[0]) ? res->json : "{\"ok\":false,\"segments\":[]}");
                    ck_buf_append(&jsb, ");}catch(_){}");
                    wjs = ck_utf8_to_wide(jsb.data ? jsb.data : "");
                    ck_buf_free(&jsb);
                    if (wjs) {
                        ICoreWebView2_ExecuteScript(t->webview, wjs, NULL);
                        free(wjs);
                    }
                }
            }
            free(res->json);
            free(res);
        }
        return 0;
    }
    if (msg == CK_WM_SB_UPDATE_DONE) {
        CKSbUpdateResult *res = (CKSbUpdateResult *)lp;
        if (res) {
            if (!g.shutting_down) {
                if (res->refresh_tabs) {
                    ck_refresh_sponsorblock_across_tabs(res->state_json);
                }
                ck_emit_state_shield();
                if (res->toast[0]) {
                    ck_emit_toast(res->toast, "info");
                }
            }
            free(res->state_json);
            free(res);
        }
        return 0;
    }
    if (msg == WM_TIMER && wp == CK_TIMER_LIFECYCLE) {
        ck_check_tab_lifecycle();
        if (g.startup_check && WaitForSingleObject(g.startup_check, 0) == WAIT_OBJECT_0) {
            DWORD ok = 0;
            GetExitCodeThread(g.startup_check, &ok);
            CloseHandle(g.startup_check);
            g.startup_check = NULL;
            if (g.update_checking) {
                g.update_checking = 0;
                if (g.update_auto) ck_update_result(&g.startup_result, ok != 0);
                CKBuf b;
                ck_buf_init(&b);
                ck_buf_append(&b, "{\"update\":");
                ck_append_update_json(&b);
                ck_buf_append_char(&b, '}');
                if (b.data) ck_emit_partial_json(b.data);
                ck_buf_free(&b);
            }
        }
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static LRESULT CALLBACK ck_hover_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    if (msg == WM_PAINT) {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        RECT rc;
        HBRUSH bg;
        HPEN pen, old_pen;
        HFONT old_font;
        WCHAR *wtxt;
        GetClientRect(hwnd, &rc);
        bg = CreateSolidBrush(g.system_dark ? RGB(28, 32, 42) : RGB(242, 245, 250));
        pen = CreatePen(PS_SOLID, 1, g.system_dark ? RGB(68, 76, 94) : RGB(205, 212, 224));
        old_pen = (HPEN)SelectObject(dc, pen);
        FillRect(dc, &rc, bg);
        MoveToEx(dc, rc.left, rc.top, NULL);
        LineTo(dc, rc.right - 1, rc.top);
        LineTo(dc, rc.right - 1, rc.bottom - 1);
        LineTo(dc, rc.left, rc.bottom - 1);
        LineTo(dc, rc.left, rc.top);
        SelectObject(dc, old_pen);
        DeleteObject(pen);
        DeleteObject(bg);

        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, g.system_dark ? RGB(230, 234, 242) : RGB(28, 32, 40));
        old_font = g.hover_font ? (HFONT)SelectObject(dc, g.hover_font) : NULL;
        wtxt = ck_utf8_to_wide(g.hover_url);
        if (wtxt) {
            RECT tr = rc;
            tr.left += 10;
            tr.right -= 10;
            DrawTextW(dc, wtxt, -1, &tr, DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
            free(wtxt);
        }
        if (old_font) SelectObject(dc, old_font);
        EndPaint(hwnd, &ps);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static void ck_ensure_host_hwnd(void)
{
    HWND main_hwnd;
    HINSTANCE inst;
    WNDCLASSEXW wc;

    if (g.host_hwnd && IsWindow(g.host_hwnd)) return;
    main_hwnd = (HWND)bezel_win_main_hwnd();
    if (!main_hwnd) return;
    inst = GetModuleHandleW(NULL);

    memset(&wc, 0, sizeof(wc));
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = ck_host_wndproc;
    wc.hInstance = inst;
    wc.lpszClassName = CK_HOST_CLASS;
    RegisterClassExW(&wc);

    g.host_hwnd = CreateWindowExW(
        0, CK_HOST_CLASS, L"",
        WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
        0, 0, 0, 0, main_hwnd, NULL, inst, NULL);

    if (g.host_hwnd) {
        SetTimer(g.host_hwnd, CK_TIMER_LIFECYCLE, 5000, NULL);

        memset(&wc, 0, sizeof(wc));
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = ck_hover_wndproc;
        wc.hInstance = inst;
        wc.lpszClassName = CK_HOVER_CLASS;
        RegisterClassExW(&wc);

        g.hover_hwnd = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_NOACTIVATE,
            CK_HOVER_CLASS, L"",
            WS_CHILD | WS_CLIPSIBLINGS,
            0, 0, 0, 0, g.host_hwnd, NULL, inst, NULL);
        if (!g.hover_font) {
            g.hover_font = CreateFontW(-12, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                                       DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                                       CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
        }
    }
}

static void ck_update_hover_pill(const char *href)
{
    snprintf(g.hover_url, sizeof(g.hover_url), "%s", href ? href : "");
    if (!g.hover_hwnd || !IsWindow(g.hover_hwnd) || !g.host_hwnd) return;
    if (!g.hover_url[0] || g.overlay_open) {
        ShowWindow(g.hover_hwnd, SW_HIDE);
        return;
    }
    {
        RECT rc;
        int w, h = 24, max_w;
        GetClientRect(g.host_hwnd, &rc);
        max_w = (rc.right - rc.left) - 24;
        if (max_w < 80) { ShowWindow(g.hover_hwnd, SW_HIDE); return; }
        w = (int)strlen(g.hover_url) * 7 + 24;
        if (w > 460) w = 460;
        if (w > max_w) w = max_w;
        if (w < 80) w = 80;
        SetWindowPos(g.hover_hwnd, HWND_TOP, 8, (rc.bottom - rc.top) - h - 8, w, h,
                     SWP_NOACTIVATE | SWP_SHOWWINDOW);
        InvalidateRect(g.hover_hwnd, NULL, TRUE);
    }
}

/* ======================================================================== *
 * Background Tab Lifecycle (Visibility + LowMemory + TrySuspend + Audio Guard)
 * ======================================================================== */

typedef struct CKSuspendHandler {
    ICoreWebView2TrySuspendCompletedHandler iface;
    LONG ref_count;
    uint64_t tab_uid;
    uint64_t lifecycle_gen;
} CKSuspendHandler;

static HRESULT STDMETHODCALLTYPE ck_suspend_qi(ICoreWebView2TrySuspendCompletedHandler *self,
                                               REFIID riid, void **out)
{
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &CK_IID_IUnknown) ||
        IsEqualGUID(riid, &CK_IID_ICoreWebView2TrySuspendCompletedHandler)) {
        *out = self;
        self->lpVtbl->AddRef(self);
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE ck_suspend_addref(ICoreWebView2TrySuspendCompletedHandler *self)
{
    CKSuspendHandler *h = (CKSuspendHandler *)self;
    return (ULONG)InterlockedIncrement(&h->ref_count);
}

static ULONG STDMETHODCALLTYPE ck_suspend_release(ICoreWebView2TrySuspendCompletedHandler *self)
{
    CKSuspendHandler *h = (CKSuspendHandler *)self;
    ULONG n = (ULONG)InterlockedDecrement(&h->ref_count);
    if (n == 0) free(h);
    return n;
}

static void ck_tab_set_memory_level(CKTab *t, int low);

static HRESULT STDMETHODCALLTYPE ck_suspend_invoke(ICoreWebView2TrySuspendCompletedHandler *self,
                                                   HRESULT err, BOOL is_successful)
{
    CKSuspendHandler *h = (CKSuspendHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    int is_active;
    if (!t) return S_OK;
    is_active = (strcmp(t->id, g.active_tab_id) == 0);
    if (t->lifecycle_gen != h->lifecycle_gen || !t->suspend_pending || is_active) {
        t->suspend_pending = 0;
        if (SUCCEEDED(err) && is_successful && t->webview) {
            ICoreWebView2_3 *wv3 = NULL;
            if (SUCCEEDED(ICoreWebView2_QueryInterface(t->webview, &CK_IID_ICoreWebView2_3, (void **)&wv3)) && wv3) {
                ICoreWebView2_3_Resume(wv3);
                ICoreWebView2_3_Release(wv3);
            }
            t->suspended = 0;
            t->discarded = 0;
            ck_tab_set_memory_level(t, 0);
            ck_update_layout();
        }
        return S_OK;
    }
    t->suspend_pending = 0;
    if (SUCCEEDED(err) && is_successful) {
        t->suspended = 1;
        t->discarded = 1;
        ck_emit_state_tabs();
    }
    return S_OK;
}

static ICoreWebView2TrySuspendCompletedHandlerVtbl k_suspend_vtbl = {
    .QueryInterface = ck_suspend_qi,
    .AddRef = ck_suspend_addref,
    .Release = ck_suspend_release,
    .Invoke = ck_suspend_invoke
};

static void ck_tab_set_memory_level(CKTab *t, int low)
{
    ICoreWebView2_19 *wv19 = NULL;
    if (!t || !t->webview) return;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(t->webview, &CK_IID_ICoreWebView2_19, (void **)&wv19)) && wv19) {
        ICoreWebView2_19_put_MemoryUsageTargetLevel(
            wv19,
            low ? COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW
                : COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL);
        ICoreWebView2_19_Release(wv19);
        t->low_memory = low ? 1 : 0;
    }
}

static int ck_tab_is_playing_audio(CKTab *t)
{
    ICoreWebView2_8 *wv8 = NULL;
    BOOL playing = FALSE;
    if (!t || !t->webview) return 0;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(t->webview, &CK_IID_ICoreWebView2_8, (void **)&wv8)) && wv8) {
        ICoreWebView2_8_get_IsDocumentPlayingAudio(wv8, &playing);
        ICoreWebView2_8_Release(wv8);
    }
    return playing ? 1 : 0;
}

static void ck_tab_try_suspend(CKTab *t)
{
    ICoreWebView2_3 *wv3 = NULL;
    CKSuspendHandler *h;
    HRESULT hr;
    if (!t || !t->webview || t->suspended || t->suspend_pending) return;
    if (strcmp(t->id, g.active_tab_id) == 0) return;
    if (ck_tab_is_playing_audio(t)) return;
    if (t->controller) ICoreWebView2Controller_put_IsVisible(t->controller, FALSE);
    if (FAILED(ICoreWebView2_QueryInterface(t->webview, &CK_IID_ICoreWebView2_3, (void **)&wv3)) || !wv3)
        return;
    h = (CKSuspendHandler *)calloc(1, sizeof(*h));
    if (h) {
        t->suspend_pending = 1;
        h->iface.lpVtbl = &k_suspend_vtbl;
        h->ref_count = 1;
        h->tab_uid = t->tab_uid;
        h->lifecycle_gen = t->lifecycle_gen;
        hr = ICoreWebView2_3_TrySuspend(wv3, &h->iface);
        if (FAILED(hr)) t->suspend_pending = 0;
        ck_suspend_release(&h->iface);
    }
    ICoreWebView2_3_Release(wv3);
}

static void ck_tab_resume(CKTab *t)
{
    ICoreWebView2_3 *wv3 = NULL;
    if (!t) return;
    if (t->suspend_pending) {
        t->suspend_pending = 0;
        t->lifecycle_gen++;
    }
    if (!t->webview) return;
    if (t->suspended) {
        t->lifecycle_gen++;
        if (SUCCEEDED(ICoreWebView2_QueryInterface(t->webview, &CK_IID_ICoreWebView2_3, (void **)&wv3)) && wv3) {
            ICoreWebView2_3_Resume(wv3);
            ICoreWebView2_3_Release(wv3);
        }
        t->suspended = 0;
        t->discarded = 0;
    }
    ck_tab_set_memory_level(t, 0);
    ck_tab_apply_bg_color(t);
    if (t->dark_mode_dirty && !t->pending_navigation) {
        ck_tab_flush_darkmode_if_dirty(t);
    }
}

static void ck_tab_deactivate(CKTab *t)
{
    if (!t) return;
    t->last_active_ms = GetTickCount64();
    if (t->controller) {
        ICoreWebView2Controller_put_IsVisible(t->controller, FALSE);
    }
    ck_tab_set_memory_level(t, 1);
}

static int ck_shield_for_host(const char *host)
{
    return g.shield_enabled && *host && !ck_shield_host_in_list(host, g.shield_disabled, g.shield_disabled_count);
}

/* A new-window event can be a POST or a scripted popup. Assign the actual
 * WebView, never synthesize a GET from the event's URI. On failure leave it
 * unhandled so WebView2 retains the original navigation. */
static void ck_finish_popup(CKTab *t, ICoreWebView2 *target)
{
    if (!t->popup) return;
    ICoreWebView2NewWindowRequestedEventArgs *args = t->popup;
    ICoreWebView2Deferral *deferral = t->popup_deferral;
    t->popup = NULL;
    t->popup_deferral = NULL;
    if (target && SUCCEEDED(ICoreWebView2NewWindowRequestedEventArgs_put_NewWindow(args, target)))
        ICoreWebView2NewWindowRequestedEventArgs_put_Handled(args, TRUE);
    ICoreWebView2Deferral_Complete(deferral);
    ICoreWebView2Deferral_Release(deferral);
    ICoreWebView2NewWindowRequestedEventArgs_Release(args);
}

static void ck_start_pending(CKTab *t)
{
    if (!t->webview || t->registering || t->shield_pending || t->dark_pending) return;
    if (t->popup) { ck_finish_popup(t, t->webview); return; }
    if (!t->pending_navigation) return;
    WCHAR *url = t->pending_navigation;
    t->pending_navigation = NULL;
    if (!url || FAILED(ICoreWebView2_Navigate(t->webview, url))) {
        t->loading = 0;
        ck_emit_toast("Could not open URL", "error");
    }
    free(url);
}

static void ck_check_tab_lifecycle(void)
{
    ULONGLONG now = GetTickCount64();
    int i;
    for (i = 0; i < g.tab_count; i++) {
        CKTab *t = g.tabs[i];
        if (t && (t->shield_pending || t->dark_pending) && now >= t->script_deadline) {
            int sp = t->shield_pending, dp = t->dark_pending;
            if (sp) t->shield_failed = 1;
            t->shield_pending = t->dark_pending = 0;
            if (sp && dp)
                ck_emit_toast("Shield and Dark Mode scripts timed out", "error");
            else if (sp)
                ck_emit_toast("Shield page script timed out; protection may be incomplete", "error");
            else
                ck_emit_toast("Smart Dark Mode script timed out", "error");
            ck_start_pending(t);
            ck_emit_state_tabs();
        }
        if (!t || !t->webview || t->suspended || t->suspend_pending) continue;
        if (strcmp(t->id, g.active_tab_id) == 0) continue;
        if (ck_is_blank_url(t->url)) continue;
        if (now >= t->last_active_ms && (now - t->last_active_ms) >= g.suspend_grace_ms) {
            ck_tab_try_suspend(t);
        }
    }
}

/* ======================================================================== *
 * Child Tab WebView2 Event Handlers (Shared Environment!)
 * ======================================================================== */

typedef struct CKTabEventHandler {
    void *vtbl;
    LONG ref_count;
    uint64_t tab_uid;
    uint64_t lifecycle_gen;
    GUID iid;
} CKTabEventHandler;

static HRESULT STDMETHODCALLTYPE ck_ev_qi(void *self, REFIID riid, void **out)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &CK_IID_IUnknown) || IsEqualGUID(riid, &h->iid)) {
        *out = self;
        InterlockedIncrement(&h->ref_count);
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE ck_ev_addref(void *self)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    return (ULONG)InterlockedIncrement(&h->ref_count);
}

static ULONG STDMETHODCALLTYPE ck_ev_release(void *self)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    ULONG n = (ULONG)InterlockedDecrement(&h->ref_count);
    if (n == 0) free(h);
    return n;
}

/* NavigationStarting */
static HRESULT STDMETHODCALLTYPE ck_on_nav_starting(
    ICoreWebView2NavigationStartingEventHandler *self,
    ICoreWebView2 *sender,
    ICoreWebView2NavigationStartingEventArgs *args)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    LPWSTR wuri = NULL;
    (void)sender;
    UINT64 id;
    if (!t || !args || FAILED(ICoreWebView2NavigationStartingEventArgs_get_NavigationId(args, &id))) return S_OK;
    /* Redirects retain their ID. Do not replace committed page state until success. */
    if (!t->navigating || t->navigation_id != id) t->loading_blocked = 0;
    t->navigation_id = id;
    t->navigating = t->loading = 1;
    t->progress = 0.2;
    t->loading_gen = t->shield_script_gen;
    t->loading_dark_gen = t->installed_darkmode_script_gen;
    t->loading_dark_has_script = (t->darkmode_script_id != NULL && t->installed_darkmode_script_gen != 0);
    t->loading_host[0] = '\0';
    if (SUCCEEDED(ICoreWebView2NavigationStartingEventArgs_get_Uri(args, &wuri)) && wuri) {
        char *u8 = ck_wide_to_utf8(wuri);
        CoTaskMemFree(wuri);
        ck_extract_host(u8, t->loading_host, sizeof(t->loading_host));
        free(u8);
    }
    t->loading_shield = ck_shield_for_host(t->loading_host) && t->shield_script_id && !t->shield_pending;
    t->loading_dark = ck_dark_for_host(t->loading_host);
    ck_tab_apply_bg_color(t);
    if (t == ck_active_tab()) ck_tab_apply_profile_color_scheme(t);
    ck_emit_state_tabs();
    return S_OK;
}

static void ck_on_favicon_ready(const char *host, const char *data_url, void *ctx)
{
    CKBuf b;
    (void)ctx;
    if (!g.ready_for_events || g.shutting_down || !host || !data_url) return;
    ck_buf_init(&b);
    ck_buf_append(&b, "{\"faviconDelta\":{");
    ck_buf_append_json_str(&b, host);
    ck_buf_append_char(&b, ':');
    ck_buf_append_json_str(&b, data_url);
    ck_buf_append(&b, "}}");
    if (b.data) bezel_emit_event_to("main", "state", b.data);
    ck_buf_free(&b);
}

static int ck_read_source(CKTab *t, ICoreWebView2 *sender)
{
    LPWSTR source = NULL;
    if (!sender || FAILED(ICoreWebView2_get_Source(sender, &source)) || !source) return 0;
    char *url = ck_wide_to_utf8(source);
    CoTaskMemFree(source);
    if (!url) return 0;
    free(t->url);
    t->url = url;
    ck_extract_host(url, t->host, sizeof(t->host));
    t->is_start_page = 0;
    return 1;
}

static void ck_read_title(CKTab *t, ICoreWebView2 *sender)
{
    LPWSTR title = NULL;
    if (SUCCEEDED(ICoreWebView2_get_DocumentTitle(sender, &title)) && title) {
        char *u8 = ck_wide_to_utf8(title);
        CoTaskMemFree(title);
        if (u8) snprintf(t->title, sizeof(t->title), "%s", u8);
        free(u8);
    }
}

/* NavigationCompleted */
static HRESULT STDMETHODCALLTYPE ck_on_nav_completed(
    ICoreWebView2NavigationCompletedEventHandler *self,
    ICoreWebView2 *sender,
    ICoreWebView2NavigationCompletedEventArgs *args)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    BOOL back = FALSE, fwd = FALSE;
    UINT64 id;
    BOOL success = FALSE;
    if (!t || !t->navigating || !args ||
        FAILED(ICoreWebView2NavigationCompletedEventArgs_get_NavigationId(args, &id)) || id != t->navigation_id) return S_OK;
    t->navigating = 0;
    t->loading = t->pending_navigation != NULL;
    t->progress = 1.0;
    t->navigation_failed = FAILED(ICoreWebView2NavigationCompletedEventArgs_get_IsSuccess(args, &success)) ||
                           !success || !ck_read_source(t, sender);
    ck_update_layout();
    if (t->navigation_failed) {
        ck_emit_state_tabs();
        return S_OK;
    }
    t->blocked_count = t->loading_blocked;
    t->document_shield = t->loading_shield;
    t->shield_needs_reload = t->loading_gen != t->shield_script_gen || t->document_shield != ck_shield_for_host(t->host);
    t->document_dark = t->loading_dark;
    ck_tab_apply_bg_color(t);
    if (t == ck_active_tab()) ck_tab_apply_profile_color_scheme(t);
    {
        int want_dark = ck_dark_for_host(t->host);
        int need_reconcile = (t->loading_dark_gen != t->darkmode_script_gen) ||
                             (t->document_dark != want_dark) ||
                             !t->loading_dark_has_script;
        t->dark_needs_inject = !t->loading_dark_has_script ? 1 : 0;
        if (need_reconcile) {
            t->dark_mode_dirty = 1;
            t->dark_sync_gen = 0;
            t->dark_inject_retry_gen = 0;
            if (ck_tab_is_active_visible(t)) {
                ck_tab_execute_dark_sync(t, t->dark_needs_inject);
            }
        } else {
            t->dark_mode_dirty = 0;
            t->dark_needs_inject = 0;
        }
    }
    ck_read_title(t, sender);
    if (sender) {
        ICoreWebView2_get_CanGoBack(sender, &back);
        ICoreWebView2_get_CanGoForward(sender, &fwd);
        t->can_go_back = back ? 1 : 0;
        t->can_go_forward = fwd ? 1 : 0;
    }
    if (!ck_is_blank_url(t->url)) {
        ck_history_add(t->title[0] ? t->title : t->host, t->url);
        ck_favicons_prefetch_async(t->url, ck_on_favicon_ready, NULL);
    }
    ck_emit_state_tabs();
    return S_OK;
}

/* SourceChanged */
static HRESULT STDMETHODCALLTYPE ck_on_source_changed(
    ICoreWebView2SourceChangedEventHandler *self,
    ICoreWebView2 *sender,
    ICoreWebView2SourceChangedEventArgs *args)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    BOOL new_document = FALSE;
    /* Same-document changes may have no NavigationCompleted event. */
    if (t && !t->navigating && args &&
        SUCCEEDED(ICoreWebView2SourceChangedEventArgs_get_IsNewDocument(args, &new_document)) && !new_document &&
        ck_read_source(t, sender)) {
        t->navigation_failed = 0;
        ck_update_layout();
        ck_emit_state_tabs();
    }
    return S_OK;
}

/* DocumentTitleChanged */
static HRESULT STDMETHODCALLTYPE ck_on_title_changed(
    ICoreWebView2DocumentTitleChangedEventHandler *self,
    ICoreWebView2 *sender,
    IUnknown *args)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    (void)args;
    if (!t || !sender || t->navigating || t->navigation_failed) return S_OK;
    ck_read_title(t, sender);
    ck_emit_state_tabs();
    return S_OK;
}

/* HistoryChanged */
static HRESULT STDMETHODCALLTYPE ck_on_history_changed(
    ICoreWebView2HistoryChangedEventHandler *self,
    ICoreWebView2 *sender,
    IUnknown *args)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    BOOL back = FALSE, fwd = FALSE;
    (void)args;
    if (!t || !sender || t->navigating || t->navigation_failed) return S_OK;
    ICoreWebView2_get_CanGoBack(sender, &back);
    ICoreWebView2_get_CanGoForward(sender, &fwd);
    t->can_go_back = back ? 1 : 0;
    t->can_go_forward = fwd ? 1 : 0;
    ck_emit_state_tabs();
    return S_OK;
}

/* NewWindowRequested */
static HRESULT STDMETHODCALLTYPE ck_on_new_window(
    ICoreWebView2NewWindowRequestedEventHandler *self,
    ICoreWebView2 *sender,
    ICoreWebView2NewWindowRequestedEventArgs *args)
{
    (void)self;
    (void)sender;
    ICoreWebView2Deferral *deferral = NULL;
    if (!args || g.tab_count >= CK_MAX_TABS || g.shutting_down ||
        FAILED(ICoreWebView2NewWindowRequestedEventArgs_GetDeferral(args, &deferral)) || !deferral) return S_OK;
    CKTab *t = ck_create_tab(NULL, 1); /* WebView2 supplies the child document. */
    if (!t) {
        ICoreWebView2Deferral_Complete(deferral);
        ICoreWebView2Deferral_Release(deferral);
        return S_OK;
    }
    ICoreWebView2NewWindowRequestedEventArgs_AddRef(args);
    t->popup = args;
    t->popup_deferral = deferral;
    ck_ensure_tab_webview(t);
    if (!t->creating && !t->webview) ck_finish_popup(t, NULL);
    return S_OK;
}

/* WebResourceRequested (Shield blocking) */
static HRESULT STDMETHODCALLTYPE ck_on_web_resource(
    ICoreWebView2WebResourceRequestedEventHandler *self,
    ICoreWebView2 *sender,
    ICoreWebView2WebResourceRequestedEventArgs *args)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    ICoreWebView2WebResourceRequest *req = NULL;
    LPWSTR wuri = NULL;
    (void)sender;
    COREWEBVIEW2_WEB_RESOURCE_CONTEXT context;
    if (!g.shield_enabled || !t || !args) return S_OK;
    const char *host = t->navigating ? t->loading_host : t->host;
    if (!host[0] ||
        FAILED(ICoreWebView2WebResourceRequestedEventArgs_get_ResourceContext(args, &context))) return S_OK;
    /* Restrict host and bounded pathname rules to subresources. Never intercept
     * a main-frame or subframe document (including form navigations). */
    switch (context) {
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_SCRIPT:
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_IMAGE:
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_XML_HTTP_REQUEST:
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_FETCH:
    case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_PING:
        break;
    default: return S_OK;
    }
    if (FAILED(ICoreWebView2WebResourceRequestedEventArgs_get_Request(args, &req)) || !req)
        return S_OK;
    if (SUCCEEDED(ICoreWebView2WebResourceRequest_get_Uri(req, &wuri)) && wuri) {
        char *u8 = ck_wide_to_utf8(wuri);
        CoTaskMemFree(wuri);
        if (u8) {
            if (ck_shield_is_blocked_url(u8, host, g.shield_disabled, g.shield_disabled_count)) {
                ICoreWebView2Environment *env = (ICoreWebView2Environment *)bezel_win_webview2_env();
                ICoreWebView2WebResourceResponse *resp = NULL;
                if (env && SUCCEEDED(ICoreWebView2Environment_CreateWebResourceResponse(
                        env, NULL, 204, L"Blocked", L"X-Clackium-Shield: blocked\r\n", &resp)) && resp) {
                    ICoreWebView2WebResourceRequestedEventArgs_put_Response(args, resp);
                    ICoreWebView2WebResourceResponse_Release(resp);
                    if (t->navigating) t->loading_blocked++;
                    else t->blocked_count++;
                }
            }
            free(u8);
        }
    }
    ICoreWebView2WebResourceRequest_Release(req);
    return S_OK;
}

/* WebMessageReceived (Liquid Glass link hover preview bridge) */
static HRESULT STDMETHODCALLTYPE ck_on_web_message(
    ICoreWebView2WebMessageReceivedEventHandler *self,
    ICoreWebView2 *sender,
    ICoreWebView2WebMessageReceivedEventArgs *args)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    LPWSTR wmsg = NULL;
    (void)sender;
    if (!t || !args) return S_OK;
    if (SUCCEEDED(ICoreWebView2WebMessageReceivedEventArgs_get_WebMessageAsJson(args, &wmsg)) && wmsg) {
        char *u8 = ck_wide_to_utf8(wmsg);
        CoTaskMemFree(wmsg);
        if (u8) {
            char type[64] = {0}, href[512] = {0};
            if (ck_json_get_string(u8, "type", type, sizeof(type))) {
                if (strcmp(type, "linkHover") == 0) {
                    ck_json_get_string(u8, "href", href, sizeof(href));
                    if (strcmp(t->id, g.active_tab_id) == 0) {
                        ck_update_hover_pill(href);
                    }
                } else if (strcmp(type, "sbLookup") == 0) {
                    char vid[32] = {0};
                    if (ck_is_youtube_host(t->host) &&
                        ck_json_get_string(u8, "videoId", vid, sizeof(vid)) &&
                        ck_is_valid_yt_vid(vid)) {
                        CKSbLookupJob *job = (CKSbLookupJob *)calloc(1, sizeof(*job));
                        if (job) {
                            HANDLE th;
                            ck_ensure_host_hwnd();
                            job->tab_uid = t->tab_uid;
                            snprintf(job->video_id, sizeof(job->video_id), "%s", vid);
                            job->target_hwnd = g.host_hwnd;
                            th = CreateThread(NULL, 0, ck_sb_lookup_thread, job, 0, NULL);
                            if (th) CloseHandle(th);
                            else free(job);
                        }
                    }
                } else if (strcmp(type, "sbSkipped") == 0) {
                    if (ck_is_youtube_host(t->host)) {
                        double secs = ck_json_get_double(u8, "seconds", 0.0);
                        CKSbUpdateJob *job;
                        if (!(secs >= 0.0)) secs = 0.0;
                        if (secs > 86400.0) secs = 86400.0;
                        t->blocked_count++;
                        ck_emit_state_tabs();
                        job = (CKSbUpdateJob *)calloc(1, sizeof(*job));
                        if (job) {
                            char upd[128];
                            HANDLE th;
                            snprintf(upd, sizeof(upd), "{\"op\":\"recordSkip\",\"seconds\":%.3f}", secs);
                            ck_ensure_host_hwnd();
                            job->payload_json = ck_strdup(upd);
                            job->refresh_tabs = 0;
                            job->target_hwnd = g.host_hwnd;
                            th = CreateThread(NULL, 0, ck_sb_update_thread, job, 0, NULL);
                            if (th) CloseHandle(th);
                            else { free(job->payload_json); free(job); }
                        }
                    }
                }
            }
            free(u8);
        }
    }
    return S_OK;
}

static ICoreWebView2NavigationStartingEventHandlerVtbl k_nav_start_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2NavigationStartingEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2NavigationStartingEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2NavigationStartingEventHandler *))ck_ev_release,
    ck_on_nav_starting
};
static ICoreWebView2NavigationCompletedEventHandlerVtbl k_nav_done_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2NavigationCompletedEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2NavigationCompletedEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2NavigationCompletedEventHandler *))ck_ev_release,
    ck_on_nav_completed
};
static ICoreWebView2SourceChangedEventHandlerVtbl k_src_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2SourceChangedEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2SourceChangedEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2SourceChangedEventHandler *))ck_ev_release,
    ck_on_source_changed
};
static ICoreWebView2DocumentTitleChangedEventHandlerVtbl k_title_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2DocumentTitleChangedEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2DocumentTitleChangedEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2DocumentTitleChangedEventHandler *))ck_ev_release,
    ck_on_title_changed
};
static ICoreWebView2HistoryChangedEventHandlerVtbl k_hist_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2HistoryChangedEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2HistoryChangedEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2HistoryChangedEventHandler *))ck_ev_release,
    ck_on_history_changed
};
static ICoreWebView2NewWindowRequestedEventHandlerVtbl k_newwin_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2NewWindowRequestedEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2NewWindowRequestedEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2NewWindowRequestedEventHandler *))ck_ev_release,
    ck_on_new_window
};
static ICoreWebView2WebResourceRequestedEventHandlerVtbl k_res_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2WebResourceRequestedEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2WebResourceRequestedEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2WebResourceRequestedEventHandler *))ck_ev_release,
    ck_on_web_resource
};
static ICoreWebView2WebMessageReceivedEventHandlerVtbl k_msg_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2WebMessageReceivedEventHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2WebMessageReceivedEventHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2WebMessageReceivedEventHandler *))ck_ev_release,
    ck_on_web_message
};

static CKTabEventHandler *ck_alloc_ev(void *vtbl, CKTab *tab, const GUID *iid)
{
    CKTabEventHandler *h = (CKTabEventHandler *)calloc(1, sizeof(*h));
    if (!h) return NULL;
    h->vtbl = vtbl;
    h->ref_count = 1;
    h->tab_uid = tab ? tab->tab_uid : 0;
    h->lifecycle_gen = tab ? tab->lifecycle_gen : 0;
    h->iid = *iid;
    return h;
}

typedef struct CKAddScriptHandler {
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler iface;
    LONG ref_count;
    uint64_t tab_uid;
    int kind; /* 1 = shield, 2 = darkmode */
    uint64_t script_gen;
} CKAddScriptHandler;

static HRESULT STDMETHODCALLTYPE ck_addscript_qi(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *self,
    REFIID riid, void **out)
{
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &CK_IID_IUnknown) ||
        IsEqualGUID(riid, &CK_IID_ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler)) {
        *out = self;
        InterlockedIncrement(&((CKAddScriptHandler *)self)->ref_count);
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE ck_addscript_addref(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *self)
{
    return (ULONG)InterlockedIncrement(&((CKAddScriptHandler *)self)->ref_count);
}

static ULONG STDMETHODCALLTYPE ck_addscript_release(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *self)
{
    CKAddScriptHandler *h = (CKAddScriptHandler *)self;
    ULONG n = (ULONG)InterlockedDecrement(&h->ref_count);
    if (n == 0) free(h);
    return n;
}

static HRESULT STDMETHODCALLTYPE ck_addscript_invoke(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *self,
    HRESULT err, LPCWSTR id)
{
    CKAddScriptHandler *h = (CKAddScriptHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    if (!t || !t->webview) return S_OK;
    int shield = h->kind == 1;
    int ok = SUCCEEDED(err) && id && *id;
    if (h->script_gen != (shield ? t->shield_script_gen : t->darkmode_script_gen)) {
        if (ok) ICoreWebView2_RemoveScriptToExecuteOnDocumentCreated(t->webview, id);
        return S_OK;
    }
    LPWSTR *script = shield ? &t->shield_script_id : &t->darkmode_script_id;
    int updated = 0;
    if (ok) {
        LPWSTR next_id = ck_wcsdup(id);
        if (next_id) {
            LPWSTR old_id = *script;
            *script = next_id;
            updated = 1;
            if (!shield) t->installed_darkmode_script_gen = h->script_gen;
            if (old_id) {
                ICoreWebView2_RemoveScriptToExecuteOnDocumentCreated(t->webview, old_id);
                free(old_id);
            }
        } else {
            ICoreWebView2_RemoveScriptToExecuteOnDocumentCreated(t->webview, id);
        }
    }
    if (shield) {
        t->shield_pending = 0;
        t->shield_failed = !*script;
    } else t->dark_pending = 0;
    if (!updated) ck_emit_toast(shield ? "Shield page script failed" : "Dark Mode page script failed", "error");
    ck_start_pending(t);
    ck_emit_state_tabs();
    return S_OK;
}

static ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandlerVtbl k_addscript_vtbl = {
    .QueryInterface = ck_addscript_qi,
    .AddRef = ck_addscript_addref,
    .Release = ck_addscript_release,
    .Invoke = ck_addscript_invoke
};

static void ck_register_script(CKTab *t, int kind, WCHAR *js, uint64_t gen)
{
    CKAddScriptHandler *h = js ? calloc(1, sizeof(*h)) : NULL;
    HRESULT hr = E_FAIL;
    if (h) {
        h->iface.lpVtbl = &k_addscript_vtbl;
        h->ref_count = 1;
        h->tab_uid = t->tab_uid;
        h->kind = kind;
        h->script_gen = gen;
        t->script_deadline = GetTickCount64() + 5000;
        hr = ICoreWebView2_AddScriptToExecuteOnDocumentCreated(t->webview, js, &h->iface);
        ck_addscript_release(&h->iface);
    }
    free(js);
    if (FAILED(hr)) {
        if (kind == 1) { t->shield_pending = 0; t->shield_failed = 1; }
        else t->dark_pending = 0;
        ck_emit_toast("Could not register page script", "error");
        ck_start_pending(t);
    }
}

static void ck_tab_update_shield_script(CKTab *t)
{
    ++t->shield_script_gen;
    t->shield_failed = 0;
    t->shield_pending = g.shield_enabled;
    if (t->shield_script_id) {
        ICoreWebView2_RemoveScriptToExecuteOnDocumentCreated(t->webview, t->shield_script_id);
        free(t->shield_script_id);
        t->shield_script_id = NULL;
    }
    if (!g.shield_enabled) { ck_start_pending(t); return; }
    ck_register_script(t, 1, ck_shield_build_user_script_w(g.shield_disabled, g.shield_disabled_count), t->shield_script_gen);
}

static void ck_tab_update_darkmode_script(CKTab *t)
{
    ++t->darkmode_script_gen;
    t->dark_pending = 1;
    /* Keep existing darkmode_script_id until the new registration succeeds
     * in ck_addscript_invoke so navigations never commit without a script. */
    ck_register_script(t, 2, ck_darkmode_build_user_script_w(ck_effective_dark_global(),
                       g.dark_disabled, g.dark_disabled_count), t->darkmode_script_gen);
}

static void ck_inject_tab_scripts(CKTab *t)
{
    static const WCHAR k_hover_js[] =
        L"(function(){if(window.__ckHover)return;window.__ckHover=1;var last='';"
        L"var send=function(u){u=u||'';if(u===last)return;last=u;"
        L"try{if(window.chrome&&window.chrome.webview)window.chrome.webview.postMessage({type:'linkHover',href:u});}catch(_){}};"
        L"var linkOf=function(e){var t=e&&e.target;return(t&&t.closest)?t.closest('a[href],area[href]'):null;};"
        L"var urlOf=function(a){if(!a)return'';var h=a.href||'';return /^javascript:/i.test(h)?'':h;};"
        L"document.addEventListener('mouseover',function(e){send(urlOf(linkOf(e)));},true);"
        L"document.addEventListener('mouseout',function(e){var r=e.relatedTarget;if(!r){send('');return;}send(urlOf(r.closest?r.closest('a[href],area[href]'):null));},true);"
        L"window.addEventListener('blur',function(){send('');});"
        L"})();";

    if (!t || !t->webview) return;
    ICoreWebView2_AddScriptToExecuteOnDocumentCreated(t->webview, k_hover_js, NULL);
    ck_tab_update_shield_script(t);
    ck_tab_update_darkmode_script(t);
}

/* Controller creation completion handler */
static HRESULT STDMETHODCALLTYPE ck_on_ctrl_created(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *self,
    HRESULT err,
    ICoreWebView2Controller *controller)
{
    CKTabEventHandler *h = (CKTabEventHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    ICoreWebView2 *wv = NULL;
    EventRegistrationToken tok;

    if (!t || t->lifecycle_gen != h->lifecycle_gen || t->controller != NULL) {
        /* Borrowed callback argument: Close ONLY, never Release without prior AddRef. */
        if (controller) {
            ICoreWebView2Controller_Close(controller);
        }
        return S_OK;
    }
    t->creating = 0;
    if (FAILED(err) || !controller) { ck_finish_popup(t, NULL); return S_OK; }

    ICoreWebView2Controller_AddRef(controller);
    t->controller = controller;
    if (SUCCEEDED(ICoreWebView2Controller_get_CoreWebView2(controller, &wv)) && wv) {
        t->webview = wv;
        ck_tab_apply_bg_color(t);
        ck_tab_apply_profile_color_scheme(t);

        /* Attach Shield resource filter & event handlers */
        ICoreWebView2_AddWebResourceRequestedFilter(wv, L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);

        {
            CKTabEventHandler *ev;
            if ((ev = ck_alloc_ev(&k_nav_start_vtbl, t, &CK_IID_ICoreWebView2NavigationStartingEventHandler)) != NULL) {
                ICoreWebView2_add_NavigationStarting(wv, (ICoreWebView2NavigationStartingEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
            if ((ev = ck_alloc_ev(&k_nav_done_vtbl, t, &CK_IID_ICoreWebView2NavigationCompletedEventHandler)) != NULL) {
                ICoreWebView2_add_NavigationCompleted(wv, (ICoreWebView2NavigationCompletedEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
            if ((ev = ck_alloc_ev(&k_src_vtbl, t, &CK_IID_ICoreWebView2SourceChangedEventHandler)) != NULL) {
                ICoreWebView2_add_SourceChanged(wv, (ICoreWebView2SourceChangedEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
            if ((ev = ck_alloc_ev(&k_title_vtbl, t, &CK_IID_ICoreWebView2DocumentTitleChangedEventHandler)) != NULL) {
                ICoreWebView2_add_DocumentTitleChanged(wv, (ICoreWebView2DocumentTitleChangedEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
            if ((ev = ck_alloc_ev(&k_hist_vtbl, t, &CK_IID_ICoreWebView2HistoryChangedEventHandler)) != NULL) {
                ICoreWebView2_add_HistoryChanged(wv, (ICoreWebView2HistoryChangedEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
            if ((ev = ck_alloc_ev(&k_newwin_vtbl, t, &CK_IID_ICoreWebView2NewWindowRequestedEventHandler)) != NULL) {
                ICoreWebView2_add_NewWindowRequested(wv, (ICoreWebView2NewWindowRequestedEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
            if ((ev = ck_alloc_ev(&k_res_vtbl, t, &CK_IID_ICoreWebView2WebResourceRequestedEventHandler)) != NULL) {
                ICoreWebView2_add_WebResourceRequested(wv, (ICoreWebView2WebResourceRequestedEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
            if ((ev = ck_alloc_ev(&k_msg_vtbl, t, &CK_IID_ICoreWebView2WebMessageReceivedEventHandler)) != NULL) {
                ICoreWebView2_add_WebMessageReceived(wv, (ICoreWebView2WebMessageReceivedEventHandler *)ev, &tok);
                ck_ev_release(ev);
            }
        }

        t->registering = 1;
        ck_inject_tab_scripts(t);
        t->registering = 0;
        ck_start_pending(t);
    } else ck_finish_popup(t, NULL);
    ck_update_layout();
    return S_OK;
}

static ICoreWebView2CreateCoreWebView2ControllerCompletedHandlerVtbl k_ctrl_vtbl = {
    (HRESULT (STDMETHODCALLTYPE *)(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *, REFIID, void **))ck_ev_qi,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *))ck_ev_addref,
    (ULONG (STDMETHODCALLTYPE *)(ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *))ck_ev_release,
    ck_on_ctrl_created
};

static void ck_ensure_tab_webview(CKTab *t)
{
    ICoreWebView2Environment *env;
    CKTabEventHandler *ev;
    if (!t || t->controller || t->creating) return;
    ck_ensure_host_hwnd();
    if (!g.host_hwnd) return;
    env = (ICoreWebView2Environment *)bezel_win_webview2_env();
    if (!env) return;

    t->creating = 1;
    ev = ck_alloc_ev(&k_ctrl_vtbl, t, &CK_IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler);
    if (!ev) {
        t->creating = 0;
        return;
    }
    /* Share Bezel's single ICoreWebView2Environment (zero duplicate Chromium process).
     * In private mode, also request an in-private controller when Environment10 is available. */
    {
        HRESULT hr = E_FAIL;
        if (g.private_mode) {
            ICoreWebView2Environment10 *env10 = NULL;
            if (SUCCEEDED(ICoreWebView2Environment_QueryInterface(
                    env, &CK_IID_ICoreWebView2Environment10, (void **)&env10)) && env10) {
                ICoreWebView2ControllerOptions *opts = NULL;
                if (SUCCEEDED(ICoreWebView2Environment10_CreateCoreWebView2ControllerOptions(env10, &opts)) && opts) {
                    ICoreWebView2ControllerOptions_put_IsInPrivateModeEnabled(opts, TRUE);
                    hr = ICoreWebView2Environment10_CreateCoreWebView2ControllerWithOptions(
                        env10, g.host_hwnd, opts,
                        (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *)ev);
                    ICoreWebView2ControllerOptions_Release(opts);
                }
                ICoreWebView2Environment10_Release(env10);
            }
        }
        if (FAILED(hr)) {
            hr = ICoreWebView2Environment_CreateCoreWebView2Controller(
                env, g.host_hwnd,
                (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *)ev);
        }
        if (FAILED(hr)) {
            t->creating = 0;
        }
    }
    ck_ev_release(ev);
}

/* ======================================================================== *
 * Tab Operations & Layout
 * ======================================================================== */

static int ck_window_dpi(HWND hwnd)
{
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32 && hwnd) {
        typedef UINT (WINAPI *GetDpiForWindowFn)(HWND);
        GetDpiForWindowFn fn = (GetDpiForWindowFn)(void (*)(void))GetProcAddress(
            user32, "GetDpiForWindow");
        if (fn) {
            UINT dpi = fn(hwnd);
            if (dpi >= 48 && dpi <= 960) return (int)dpi;
        }
    }
    return 96;
}

static int ck_css_to_px(double css_val, int dpi)
{
    return MulDiv((int)llround(css_val), dpi > 0 ? dpi : 96, 96);
}

static void ck_update_layout(void)
{
    CKTab *active = ck_active_tab();
    int show_host = (!g.overlay_open && active && (!active->is_start_page || active->loading));
    HWND parent = (HWND)bezel_win_main_hwnd();
    int dpi = ck_window_dpi(parent ? parent : g.host_hwnd);
    int left = ck_css_to_px(g.layout_css_x, dpi);
    int top = ck_css_to_px(g.layout_css_y, dpi);
    int w = ck_css_to_px(g.layout_css_w, dpi);
    int h = ck_css_to_px(g.layout_css_h, dpi);
    int i;

    g.layout_rect.left = left;
    g.layout_rect.top = top;
    g.layout_rect.right = left + w;
    g.layout_rect.bottom = top + h;

    if (!g.host_hwnd || !IsWindow(g.host_hwnd)) return;
    if (show_host && w > 8 && h > 8) {
        RECT local = { 0, 0, w, h };
        SetWindowPos(g.host_hwnd, HWND_TOP, left, top, w, h,
                     SWP_NOACTIVATE | SWP_SHOWWINDOW);
        for (i = 0; i < g.tab_count; i++) {
            CKTab *t = g.tabs[i];
            if (!t->controller) continue;
            if (t == active) {
                ICoreWebView2Controller_put_Bounds(t->controller, local);
                ICoreWebView2Controller_put_IsVisible(t->controller, TRUE);
            } else {
                ICoreWebView2Controller_put_IsVisible(t->controller, FALSE);
            }
        }
    } else {
        ShowWindow(g.host_hwnd, SW_HIDE);
        if (g.hover_hwnd) ShowWindow(g.hover_hwnd, SW_HIDE);
        for (i = 0; i < g.tab_count; i++) {
            if (g.tabs[i]->controller) {
                ICoreWebView2Controller_put_IsVisible(g.tabs[i]->controller, FALSE);
            }
        }
    }
}

static CKTab *ck_create_tab(const char *url, int select)
{
    CKTab *t;
    if (g.tab_count >= CK_MAX_TABS) return ck_active_tab();
    t = (CKTab *)calloc(1, sizeof(CKTab));
    if (!t) return NULL;
    t->tab_uid = ++g.next_tab_uid;
    t->lifecycle_gen = 1;
    t->suspend_pending = 0;
    snprintf(t->id, sizeof(t->id), "t%lu", ++g.tab_seq);
    t->url = ck_strdup("about:blank");
    if (!t->url) { free(t); return NULL; }
    t->zoom_factor = 1.0;
    t->last_active_ms = GetTickCount64();
    g.tabs[g.tab_count++] = t;

    if (select) {
        CKTab *prev = ck_active_tab();
        if (prev && prev != t) ck_tab_deactivate(prev);
        snprintf(g.active_tab_id, sizeof(g.active_tab_id), "%s", t->id);
    }
    t->is_start_page = url && ck_is_blank_url(url);
    snprintf(t->title, sizeof(t->title), "%s", t->is_start_page ? "New Tab" : "about:blank");
    if (!ck_is_blank_url(url)) ck_navigate_tab(t, url);
    ck_update_layout();
    ck_emit_state_tabs();
    return t;
}

static void ck_select_tab(const char *id)
{
    CKTab *prev = ck_active_tab();
    CKTab *next = ck_tab_by_id(id);
    if (!next) return;
    if (prev && prev != next) ck_tab_deactivate(prev);
    snprintf(g.active_tab_id, sizeof(g.active_tab_id), "%s", next->id);
    next->last_active_ms = GetTickCount64();
    ck_tab_resume(next);
    if (!next->is_start_page || next->loading) ck_ensure_tab_webview(next);
    ck_update_hover_pill("");
    ck_update_layout();
    ck_tab_apply_profile_color_scheme(next);
    ck_tab_flush_darkmode_if_dirty(next);
    ck_emit_state_tabs();
}

static void ck_close_tab(const char *id)
{
    int idx = -1, i;
    CKTab *t;
    for (i = 0; i < g.tab_count; i++) {
        if (strcmp(g.tabs[i]->id, id ? id : g.active_tab_id) == 0) {
            idx = i;
            break;
        }
    }
    if (idx < 0) return;
    t = g.tabs[idx];
    ck_finish_popup(t, NULL);
    free(t->shield_script_id);
    t->shield_script_id = NULL;
    free(t->darkmode_script_id);
    t->darkmode_script_id = NULL;
    if (t->webview) { ICoreWebView2_Release(t->webview); t->webview = NULL; }
    if (t->controller) {
        ICoreWebView2Controller_Close(t->controller);
        ICoreWebView2Controller_Release(t->controller);
        t->controller = NULL;
    }
    free(t->pending_navigation);
    free(t->url);
    free(t);
    if (idx + 1 < g.tab_count) {
        memmove(&g.tabs[idx], &g.tabs[idx + 1], sizeof(CKTab *) * (size_t)(g.tab_count - idx - 1));
    }
    g.tab_count--;
    if (g.tab_count == 0) {
        g.active_tab_id[0] = '\0';
        ck_create_tab("about:blank", 1);
        return;
    }
    if (strcmp(g.active_tab_id, id ? id : "") == 0 || !ck_tab_by_id(g.active_tab_id)) {
        int next_idx = idx < g.tab_count ? idx : (g.tab_count - 1);
        ck_select_tab(g.tabs[next_idx]->id);
    } else {
        ck_update_layout();
        ck_emit_state_tabs();
    }
}

static void ck_navigate_tab(CKTab *t, const char *raw_url)
{
    if (!t) return;
    char *resolved = ck_resolve_input_url(raw_url);
    if (!resolved) { ck_emit_toast("Cannot allocate URL", "error"); return; }
    /* Only this browser-initiated main-frame Navigate call is known to be
     * a fresh GET. Use the destination policy and retain every encoded byte. */
    char host[sizeof(t->host)];
    ck_extract_host(resolved, host, sizeof(host));
    if (ck_shield_for_host(host) && strchr(resolved, '?')) {
        size_t cap = strlen(resolved) + 1;
        char *clean = malloc(cap);
        if (clean && ck_shield_strip_url(resolved, clean, cap)) {
            free(resolved);
            resolved = clean;
        } else free(clean);
    }
    free(t->pending_navigation);
    t->pending_navigation = NULL;
    if (t->popup) ck_finish_popup(t, NULL);
    int blank = ck_is_blank_url(resolved);
    t->loading = !blank;
    t->progress = blank ? 0.0 : 0.1;
    if (!blank || t->webview) {
        t->pending_navigation = ck_utf8_to_wide(resolved);
        if (!t->pending_navigation) {
            t->loading = 0;
            free(resolved);
            ck_emit_toast("Cannot allocate navigation", "error");
            return;
        }
    }
    free(resolved);
    ck_tab_resume(t);
    if (t->webview) ck_start_pending(t);
    else if (!blank) ck_ensure_tab_webview(t);
    ck_update_layout();
}

static void ck_refresh_shield_across_tabs(void)
{
    int i;
    for (i = 0; i < g.tab_count; i++) {
        CKTab *t = g.tabs[i];
        if (!t || !t->webview) continue;
        if (t->host[0] && !t->pending_navigation) {
            int on = ck_shield_for_host(t->host);
            if (t->document_shield && !on) {
                ICoreWebView2_ExecuteScript(t->webview, L"window.__ckShieldDisable?.()", NULL);
                t->document_shield = 0;
                t->shield_needs_reload = 1; /* network effects still require a reload */
            } else if (!t->document_shield && on) t->shield_needs_reload = 1;
        }
        ck_tab_update_shield_script(t);
    }
}

static void ck_refresh_sponsorblock_across_tabs(const char *state_json)
{
    CKBuf jsb;
    WCHAR *wjs = NULL;
    int i;
    ck_buf_init(&jsb);
    ck_buf_append(&jsb, "try{window.__ckSBRefresh&&window.__ckSBRefresh(");
    ck_buf_append(&jsb, (state_json && state_json[0]) ? state_json : "{}");
    ck_buf_append(&jsb, ");}catch(_){}");
    wjs = ck_utf8_to_wide(jsb.data ? jsb.data : "");
    ck_buf_free(&jsb);
    for (i = 0; i < g.tab_count; i++) {
        CKTab *t = g.tabs[i];
        if (!t || !t->webview) continue;
        if (g.shield_enabled) ck_tab_update_shield_script(t);
        if (wjs && ck_is_youtube_host(t->host)) {
            ICoreWebView2_ExecuteScript(t->webview, wjs, NULL);
        }
    }
    free(wjs);
}

static int ck_dark_for_host(const char *host)
{
    if (!ck_effective_dark_global()) return 0;
    if (host && *host && ck_shield_host_in_list(host, g.dark_disabled, g.dark_disabled_count))
        return 0;
    return 1;
}

static int ck_tab_is_active_visible(CKTab *t)
{
    if (!t || !t->webview || t->suspended || t->suspend_pending) return 0;
    if (strcmp(t->id, g.active_tab_id) != 0) return 0;
    if (g.overlay_open || (t->is_start_page && !t->loading)) return 0;
    return 1;
}

static void ck_tab_apply_bg_color(CKTab *t)
{
    ICoreWebView2Controller2 *ctrl2 = NULL;
    if (!t || !t->controller) return;
    if (SUCCEEDED(ICoreWebView2Controller_QueryInterface(
            t->controller, &CK_IID_ICoreWebView2Controller2, (void **)&ctrl2)) && ctrl2) {
        const char *eff_host = (t->navigating && t->loading_host[0]) ? t->loading_host : t->host;
        int dark = ck_dark_for_host(eff_host);
        COREWEBVIEW2_COLOR c;
        if (dark) {
            c.A = 255; c.R = 18; c.G = 20; c.B = 24;
        } else {
            c.A = 255; c.R = 255; c.G = 255; c.B = 255;
        }
        ICoreWebView2Controller2_put_DefaultBackgroundColor(ctrl2, c);
        ICoreWebView2Controller2_Release(ctrl2);
    }
}

static void ck_tab_apply_profile_color_scheme(CKTab *t)
{
    ICoreWebView2_13 *wv13 = NULL;
    ICoreWebView2Profile *profile = NULL;
    ICoreWebView2 *wv = NULL;
    CKTab *active = ck_active_tab();
    const char *eff_host;
    int active_paused = 0;
    if (!active) active = t;
    if (active) {
        eff_host = (active->navigating && active->loading_host[0]) ? active->loading_host : active->host;
        if (eff_host && *eff_host) {
            active_paused = ck_shield_host_in_list(eff_host, g.dark_disabled, g.dark_disabled_count);
        }
        wv = active->webview;
    }
    if (!wv && t) wv = t->webview;
    if (!wv) {
        int i;
        for (i = 0; i < g.tab_count; i++) {
            if (g.tabs[i] && g.tabs[i]->webview) { wv = g.tabs[i]->webview; break; }
        }
    }
    if (!wv) return;
    if (SUCCEEDED(ICoreWebView2_QueryInterface(
            wv, &CK_IID_ICoreWebView2_13, (void **)&wv13)) && wv13) {
        if (SUCCEEDED(ICoreWebView2_13_get_Profile(wv13, &profile)) && profile) {
            COREWEBVIEW2_PREFERRED_COLOR_SCHEME scheme =
                (strcmp(g.dark_mode, "on") == 0 && !active_paused)
                    ? COREWEBVIEW2_PREFERRED_COLOR_SCHEME_DARK
                    : COREWEBVIEW2_PREFERRED_COLOR_SCHEME_AUTO;
            ICoreWebView2Profile_put_PreferredColorScheme(profile, scheme);
            ICoreWebView2Profile_Release(profile);
        }
        ICoreWebView2_13_Release(wv13);
    }
}

typedef struct CKDarkExecHandler {
    ICoreWebView2ExecuteScriptCompletedHandler iface;
    LONG ref_count;
    uint64_t tab_uid;
    uint64_t dark_gen;
    int target_on;
    int did_fallback_inject;
} CKDarkExecHandler;

static int ck_darkexec_result_ok(LPCWSTR result)
{
    if (!result) return 0;
    return wcsstr(result, L"\"ok\":true") != NULL ||
           wcsstr(result, L"\\\"ok\\\":true") != NULL;
}

static HRESULT STDMETHODCALLTYPE ck_darkexec_qi(
    ICoreWebView2ExecuteScriptCompletedHandler *self,
    REFIID riid, void **out)
{
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &CK_IID_IUnknown) ||
        IsEqualGUID(riid, &CK_IID_ICoreWebView2ExecuteScriptCompletedHandler)) {
        *out = self;
        InterlockedIncrement(&((CKDarkExecHandler *)self)->ref_count);
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE ck_darkexec_addref(
    ICoreWebView2ExecuteScriptCompletedHandler *self)
{
    return (ULONG)InterlockedIncrement(&((CKDarkExecHandler *)self)->ref_count);
}

static ULONG STDMETHODCALLTYPE ck_darkexec_release(
    ICoreWebView2ExecuteScriptCompletedHandler *self)
{
    CKDarkExecHandler *h = (CKDarkExecHandler *)self;
    ULONG n = (ULONG)InterlockedDecrement(&h->ref_count);
    if (n == 0) free(h);
    return n;
}

static HRESULT STDMETHODCALLTYPE ck_darkexec_invoke(
    ICoreWebView2ExecuteScriptCompletedHandler *self,
    HRESULT err, LPCWSTR result)
{
    CKDarkExecHandler *h = (CKDarkExecHandler *)self;
    CKTab *t = ck_tab_by_uid(h->tab_uid);
    int ok;
    if (!t) return S_OK;
    ok = SUCCEEDED(err) && ck_darkexec_result_ok(result);
    if (ok) {
        t->document_dark = h->target_on;
        t->dark_needs_inject = 0;
        if (h->dark_gen == t->darkmode_script_gen) {
            t->dark_mode_dirty = 0;
        }
    } else {
        t->dark_mode_dirty = 1;
        if (SUCCEEDED(err)) {
            t->dark_needs_inject = 1;
            if (!h->did_fallback_inject &&
                h->dark_gen == t->darkmode_script_gen &&
                t->dark_inject_retry_gen != h->dark_gen &&
                !t->navigating &&
                ck_tab_is_active_visible(t)) {
                t->dark_inject_retry_gen = h->dark_gen;
                t->dark_sync_gen = 0;
                ck_tab_execute_dark_sync(t, 1);
                return S_OK;
            }
        }
        if (t->dark_sync_gen == h->dark_gen) {
            t->dark_sync_gen = 0;
        }
    }
    return S_OK;
}

static ICoreWebView2ExecuteScriptCompletedHandlerVtbl k_darkexec_vtbl = {
    .QueryInterface = ck_darkexec_qi,
    .AddRef = ck_darkexec_addref,
    .Release = ck_darkexec_release,
    .Invoke = ck_darkexec_invoke
};

static void ck_tab_execute_dark_sync(CKTab *t, int include_fallback_init)
{
    const char *eff_host;
    int on;
    int did_inject = 0;
    WCHAR *js;
    CKDarkExecHandler *h;
    HRESULT hr;
    if (!t || !t->webview) return;
    eff_host = (t->navigating && t->loading_host[0]) ? t->loading_host : t->host;
    on = ck_dark_for_host(eff_host);
    if (include_fallback_init) {
        WCHAR *init_js = ck_darkmode_build_user_script_w(ck_effective_dark_global(),
                                                         g.dark_disabled, g.dark_disabled_count);
        if (init_js) {
            if (SUCCEEDED(ICoreWebView2_ExecuteScript(t->webview, init_js, NULL))) {
                did_inject = 1;
                t->dark_inject_retry_gen = t->darkmode_script_gen;
            }
            free(init_js);
        }
    }
    js = ck_darkmode_toggle_script_w(on);
    if (!js) {
        t->dark_mode_dirty = 1;
        t->dark_sync_gen = 0;
        return;
    }
    h = (CKDarkExecHandler *)calloc(1, sizeof(*h));
    if (!h) {
        free(js);
        t->dark_mode_dirty = 1;
        t->dark_sync_gen = 0;
        return;
    }
    h->iface.lpVtbl = &k_darkexec_vtbl;
    h->ref_count = 1;
    h->tab_uid = t->tab_uid;
    h->dark_gen = t->darkmode_script_gen;
    h->target_on = on;
    h->did_fallback_inject = did_inject;
    t->dark_sync_gen = t->darkmode_script_gen;
    hr = ICoreWebView2_ExecuteScript(t->webview, js, &h->iface);
    ck_darkexec_release(&h->iface);
    free(js);
    if (FAILED(hr)) {
        t->dark_mode_dirty = 1;
        t->dark_sync_gen = 0;
    }
}

static void ck_tab_flush_darkmode_if_dirty(CKTab *t)
{
    if (!t || !t->dark_mode_dirty || !ck_tab_is_active_visible(t) || t->navigating) return;
    if (t->dark_sync_gen && t->dark_sync_gen == t->darkmode_script_gen) return;
    ck_tab_execute_dark_sync(t, t->dark_needs_inject);
}

static void ck_refresh_darkmode_across_tabs(void)
{
    int i;
    ck_tab_apply_profile_color_scheme(ck_active_tab());
    for (i = 0; i < g.tab_count; i++) {
        CKTab *t = g.tabs[i];
        if (!t || !t->webview) continue;
        ck_tab_apply_bg_color(t);
        ck_tab_update_darkmode_script(t);
        t->dark_mode_dirty = 1;
        t->dark_sync_gen = 0;
        t->dark_inject_retry_gen = 0;
        if (ck_tab_is_active_visible(t)) {
            ck_tab_execute_dark_sync(t, t->dark_needs_inject);
        }
    }
}

/* ======================================================================== *
 * JSON Snapshots (100% aligned with desktop/web/app.js)
 * ======================================================================== */

static void ck_append_string_array(CKBuf *b, char **list, int count)
{
    int i;
    ck_buf_append_char(b, '[');
    for (i = 0; i < count; i++) {
        if (i > 0) ck_buf_append_char(b, ',');
        ck_buf_append_json_str(b, list[i] ? list[i] : "");
    }
    ck_buf_append_char(b, ']');
}

static void ck_append_tabs_json(CKBuf *b)
{
    int i;
    int dark_global = ck_effective_dark_global();
    ck_buf_append_char(b, '[');
    for (i = 0; i < g.tab_count; i++) {
        CKTab *t = g.tabs[i];
        int shield_paused = ck_shield_host_in_list(t->host, g.shield_disabled, g.shield_disabled_count);
        int dark_site_off = ck_shield_host_in_list(t->host, g.dark_disabled, g.dark_disabled_count);
        if (i > 0) ck_buf_append_char(b, ',');
        ck_buf_append(b, "{\"id\":");
        ck_buf_append_json_str(b, t->id);
        ck_buf_append(b, ",\"title\":");
        ck_buf_append_json_str(b, t->title[0] ? t->title : (t->host[0] ? t->host : "New Tab"));
        ck_buf_append(b, ",\"url\":");
        ck_buf_append_json_str(b, t->url[0] ? t->url : "about:blank");
        ck_buf_append(b, ",\"host\":");
        ck_buf_append_json_str(b, t->host);
        ck_buf_appendf(b, ",\"isStartPage\":%s", t->is_start_page && !t->loading ? "true" : "false");
        ck_buf_appendf(b, ",\"loading\":%s,\"progress\":%.2f,\"canGoBack\":%s,\"canGoForward\":%s,"
                          "\"favicon\":\"\",\"blockedCount\":%d,\"discarded\":%s,"
                          "\"shieldNeedsReload\":%s,\"shieldPending\":%s,\"shieldFailed\":%s,"
                          "\"shieldPaused\":%s,\"darkModeActive\":%s,\"darkModeSiteOff\":%s}",
                       t->loading ? "true" : "false",
                       t->progress,
                       t->can_go_back ? "true" : "false",
                       t->can_go_forward ? "true" : "false",
                       t->blocked_count,
                       t->discarded ? "true" : "false",
                       t->shield_needs_reload ? "true" : "false",
                       t->shield_pending ? "true" : "false",
                       t->shield_failed ? "true" : "false",
                       shield_paused ? "true" : "false",
                       (dark_global && !dark_site_off) ? "true" : "false",
                       dark_site_off ? "true" : "false");
    }
    ck_buf_append_char(b, ']');
}

static void ck_append_shield_json(CKBuf *b)
{
    char *sb = ck_yt_ffi_sb_state();
    ck_buf_appendf(b, "{\"enabled\":%s,\"ruleCount\":%d,\"disabledHosts\":",
                   g.shield_enabled ? "true" : "false",
                   g.shield_enabled ? ck_shield_rule_count() : 0);
    ck_append_string_array(b, g.shield_disabled, g.shield_disabled_count);
    ck_buf_append(b, ",\"sponsorblock\":");
    ck_buf_append(b, (sb && sb[0]) ? sb : "{}");
    free(sb);
    ck_buf_append_char(b, '}');
}

static void ck_append_darkmode_json(CKBuf *b)
{
    ck_buf_append(b, "{\"mode\":");
    ck_buf_append_json_str(b, g.dark_mode);
    ck_buf_appendf(b, ",\"systemDark\":%s,\"effectiveOn\":%s,\"disabledHosts\":",
                   g.system_dark ? "true" : "false",
                   ck_effective_dark_global() ? "true" : "false");
    ck_append_string_array(b, g.dark_disabled, g.dark_disabled_count);
    ck_buf_append_char(b, '}');
}

static void ck_append_bookmarks_json(CKBuf *b)
{
    int i;
    ck_buf_append_char(b, '[');
    for (i = 0; i < g.bookmark_count; i++) {
        if (i > 0) ck_buf_append_char(b, ',');
        ck_buf_append(b, "{\"title\":");
        ck_buf_append_json_str(b, g.bookmarks[i].title);
        ck_buf_append(b, ",\"url\":");
        ck_buf_append_json_str(b, g.bookmarks[i].url);
        if (g.bookmarks[i].folder[0]) {
            ck_buf_append(b, ",\"folder\":");
            ck_buf_append_json_str(b, g.bookmarks[i].folder);
        }
        ck_buf_append_char(b, '}');
    }
    ck_buf_append_char(b, ']');
}

static void ck_append_folders_json(CKBuf *b)
{
    int i;
    ck_buf_append_char(b, '[');
    for (i = 0; i < g.folder_count; i++) {
        if (i > 0) ck_buf_append_char(b, ',');
        ck_buf_append_json_str(b, g.folders[i]);
    }
    ck_buf_append_char(b, ']');
}

static void ck_append_history_json(CKBuf *b)
{
    int i;
    int limit = g.history_count < 80 ? g.history_count : 80;
    ck_buf_append_char(b, '[');
    for (i = 0; i < limit; i++) {
        if (i > 0) ck_buf_append_char(b, ',');
        ck_buf_append(b, "{\"title\":");
        ck_buf_append_json_str(b, g.history[i].title);
        ck_buf_append(b, ",\"url\":");
        ck_buf_append_json_str(b, g.history[i].url);
        ck_buf_appendf(b, ",\"ts\":%.0f}", g.history[i].ts);
    }
    ck_buf_append_char(b, ']');
}

static void ck_append_update_json(CKBuf *b)
{
    ck_buf_appendf(b, "{\"available\":%s,\"latest\":", g.update_available ? "true" : "false");
    ck_buf_append_json_str(b, g.update_latest);
    ck_buf_append(b, ",\"notes\":");
    ck_buf_append_json_str(b, g.update_notes);
    ck_buf_appendf(b, ",\"autoUpdate\":%s,\"checking\":%s,\"installing\":%s,\"status\":",
                   g.update_auto ? "true" : "false",
                   g.update_checking ? "true" : "false",
                   g.update_installing ? "true" : "false");
    ck_buf_append_json_str(b, g.update_status);
    ck_buf_append_char(b, '}');
}

static void ck_append_bridge_json(CKBuf *b)
{
    ck_buf_appendf(b, "{\"connected\":%s,\"hostInstalled\":%s,\"cookieCount\":%d,\"syncing\":false,\"lastError\":",
                   g.bridge_connected ? "true" : "false",
                   g.bridge_host_installed ? "true" : "false",
                   g.bridge_cookie_count);
    ck_buf_append_json_str(b, g.bridge_last_error);
    ck_buf_append_char(b, '}');
}

static void ck_append_perf_json(CKBuf *b)
{
    int i, suspended = 0;
    for (i = 0; i < g.tab_count; i++) {
        if (g.tabs[i]->suspended) suspended++;
    }
    ck_buf_appendf(
        b,
        "{\"platform\":\"windows\",\"directComposition\":%s,\"ecoQos\":%s,"
        "\"sharedWebView2Env\":%s,\"suspendedTabs\":%d,"
        "\"hwDecode\":{\"backend\":\"MediaFoundation-D3D11\",\"h264\":true,\"hevc\":true,\"vp9\":true,\"av1\":true}}",
        g.dcomp_available ? "true" : "false",
        g.eco_qos_active ? "true" : "false",
        bezel_win_webview2_env() ? "true" : "false",
        suspended);
}

static char *ck_build_full_snapshot(void)
{
    CKBuf b;
    ck_buf_init(&b);
    ck_buf_append(&b, "{\"version\":");
    ck_buf_append_json_str(&b, CLACKIUM_VERSION);
    ck_buf_append(&b, ",\"mode\":");
    ck_buf_append_json_str(&b, g.mode[0] ? g.mode : "browser");
    if (strcmp(g.mode, "webapp") == 0) {
        ck_buf_append(&b, ",\"webapp\":{\"id\":");
        ck_buf_append_json_str(&b, g.webapp_id);
        ck_buf_append(&b, ",\"name\":");
        ck_buf_append_json_str(&b, g.webapp_name);
        ck_buf_append(&b, ",\"url\":");
        ck_buf_append_json_str(&b, g.webapp_url);
        ck_buf_append_char(&b, '}');
    } else {
        ck_buf_append(&b, ",\"webapp\":null");
    }
    ck_buf_appendf(&b, ",\"appearance\":\"%s\",\"compact\":%s,\"fullscreen\":false,"
                       "\"privateMode\":%s,\"homepage\":",
                   g.system_dark ? "dark" : "light",
                   g.compact_mode ? "true" : "false",
                   g.private_mode ? "true" : "false");
    ck_buf_append_json_str(&b, g.homepage);
    ck_buf_append(&b, ",\"shield\":");
    ck_append_shield_json(&b);
    ck_buf_append(&b, ",\"darkMode\":");
    ck_append_darkmode_json(&b);
    ck_buf_append(&b, ",\"bridge\":");
    ck_append_bridge_json(&b);
    ck_buf_append(&b, ",\"tabs\":");
    ck_append_tabs_json(&b);
    ck_buf_append(&b, ",\"activeTabId\":");
    ck_buf_append_json_str(&b, g.active_tab_id);
    ck_buf_append(&b, ",\"bookmarks\":");
    ck_append_bookmarks_json(&b);
    ck_buf_append(&b, ",\"bookmarkFolders\":");
    ck_append_folders_json(&b);
    ck_buf_append(&b, ",\"favicons\":");
    ck_favicons_append_json(&b);
    ck_buf_append(&b, ",\"history\":");
    ck_append_history_json(&b);
    ck_buf_append(&b, ",\"downloads\":[],\"webapps\":");
    ck_webapps_append_json(&b);
    ck_buf_append(&b, ",\"update\":");
    ck_append_update_json(&b);
    ck_buf_append(&b, ",\"passwords\":{\"count\":0,\"passkeys\":0},\"occluded\":false,"
                      "\"lowPower\":");
    ck_buf_append(&b, g.eco_qos_active ? "true" : "false");
    ck_buf_append(&b, ",\"reduceTransparency\":false,\"perf\":");
    ck_append_perf_json(&b);
    ck_buf_append_char(&b, '}');
    return ck_buf_take_bezel(&b);
}

static void ck_emit_partial_json(const char *json)
{
    if (!g.ready_for_events || !json) return;
    bezel_emit_event_to("main", "state", json);
}

static void ck_emit_state_tabs(void)
{
    CKBuf b;
    if (!g.ready_for_events) return;
    ck_buf_init(&b);
    ck_buf_append(&b, "{\"tabs\":");
    ck_append_tabs_json(&b);
    ck_buf_append(&b, ",\"activeTabId\":");
    ck_buf_append_json_str(&b, g.active_tab_id);
    ck_buf_append_char(&b, '}');
    if (b.data) ck_emit_partial_json(b.data);
    ck_buf_free(&b);
}

static void ck_emit_state_shield(void)
{
    CKBuf b;
    if (!g.ready_for_events) return;
    ck_buf_init(&b);
    ck_buf_append(&b, "{\"shield\":");
    ck_append_shield_json(&b);
    ck_buf_append_char(&b, '}');
    if (b.data) ck_emit_partial_json(b.data);
    ck_buf_free(&b);
}

static void ck_emit_toast(const char *msg, const char *kind)
{
    CKBuf b;
    if (!g.ready_for_events || !msg) return;
    ck_buf_init(&b);
    ck_buf_append(&b, "{\"message\":");
    ck_buf_append_json_str(&b, msg);
    ck_buf_append(&b, ",\"kind\":");
    ck_buf_append_json_str(&b, kind ? kind : "info");
    ck_buf_append_char(&b, '}');
    if (b.data) bezel_emit_event_to("main", "toast", b.data);
    ck_buf_free(&b);
}

/* ======================================================================== *
 * Window Events (EcoQoS, Resize, Theme, Menu)
 * ======================================================================== */

static int ck_on_window_event(const char *label, const char *event,
                              const char *json, void *ctx)
{
    HWND hwnd = (HWND)bezel_win_main_hwnd();
    (void)label;
    (void)ctx;
    if (!event) return 0;

    if (strcmp(event, "blur") == 0) {
        g.eco_qos_active = 1;
        bezel_win_set_eco_qos(1);
        ck_update_hover_pill("");
        return 0;
    }
    if (strcmp(event, "focus") == 0) {
        int iconic = (hwnd && IsIconic(hwnd)) ? 1 : 0;
        g.eco_qos_active = iconic;
        bezel_win_set_eco_qos(iconic);
        return 0;
    }
    if (strcmp(event, "resize") == 0) {
        if (hwnd && IsIconic(hwnd)) {
            g.eco_qos_active = 1;
            bezel_win_set_eco_qos(1);
        } else if (g.eco_qos_active) {
            g.eco_qos_active = 0;
            bezel_win_set_eco_qos(0);
        }
        ck_update_layout();
        return 0;
    }
    if (strcmp(event, "theme") == 0) {
        char th[32] = {0};
        if (json && ck_json_get_string(json, "theme", th, sizeof(th))) {
            g.system_dark = (strcmp(th, "dark") == 0) ? 1 : 0;
        } else {
            g.system_dark = ck_detect_system_dark();
        }
        ck_refresh_darkmode_across_tabs();
        if (g.ready_for_events) {
            CKBuf b;
            ck_buf_init(&b);
            ck_buf_appendf(&b, "{\"appearance\":\"%s\",\"darkMode\":", g.system_dark ? "dark" : "light");
            ck_append_darkmode_json(&b);
            ck_buf_append(&b, ",\"tabs\":");
            ck_append_tabs_json(&b);
            ck_buf_append_char(&b, '}');
            if (b.data) ck_emit_partial_json(b.data);
            ck_buf_free(&b);
        }
        return 0;
    }
    if (strcmp(event, "menu") == 0 && json && g.ready_for_events) {
        bezel_emit_event_to("main", "menu", json);
        return 0;
    }
    return 0;
}

/* ======================================================================== *
 * Bezel Native Plugin Entry Points (start / ipc / shutdown)
 * ======================================================================== */

int bezel_app_start(void)
{
    WCHAR env_buf[64];
    DWORD n;

    memset(&g, 0, sizeof(g));
    snprintf(g.mode, sizeof(g.mode), "browser");
    snprintf(g.dark_mode, sizeof(g.dark_mode), "auto");
    g.shield_enabled = 1;
    g.suspend_grace_ms = CK_DEFAULT_SUSPEND_GRACE_MS;

    n = GetEnvironmentVariableW(L"CLACKIUM_SUSPEND_GRACE_MS", env_buf, 64);
    if (n > 0 && n < 64) {
        unsigned long long ms = _wcstoui64(env_buf, NULL, 10);
        if (ms >= 500 && ms <= 3600000) g.suspend_grace_ms = ms;
    }

    /* Configure Windows GPU/AV/CPU efficiency flags on Bezel's single shared WebView2 env. */
    bezel_win_set_browser_args(k_browser_efficiency_args);

    /* Dynamically probe DirectComposition (dcomp.dll) with zero static import. */
    ck_probe_direct_composition();
    g.system_dark = ck_detect_system_dark();

    /* Parse Windows command line (--private/--incognito, --webapp <id>, initial URL). */
    {
        int argc = 0, ai, after_dd = 0;
        LPWSTR *argv = CommandLineToArgvW(GetCommandLineW(), &argc);
        if (argv) {
            for (ai = 1; ai < argc; ai++) {
                char *arg = ck_wide_to_utf8(argv[ai]);
                if (!arg) continue;
                if (!after_dd) {
                    if (strcmp(arg, "--") == 0) {
                        after_dd = 1;
                    } else if (strcmp(arg, "--private") == 0 || strcmp(arg, "--incognito") == 0) {
                        g.private_mode = 1;
                    } else if (strcmp(arg, "--webapp") == 0 && ai + 1 < argc) {
                        char *val = ck_wide_to_utf8(argv[++ai]);
                        if (val) {
                            snprintf(g.webapp_arg, sizeof(g.webapp_arg), "%s", val);
                            free(val);
                        }
                    } else if (strncmp(arg, "--webapp=", 9) == 0) {
                        snprintf(g.webapp_arg, sizeof(g.webapp_arg), "%s", arg + 9);
                    } else if (strcmp(arg, "--eval") == 0 ||
                               strcmp(arg, "--screenshot") == 0 ||
                               strcmp(arg, "--auto-exit-ms") == 0 ||
                               strcmp(arg, "--width") == 0 ||
                               strcmp(arg, "--height") == 0 ||
                               strcmp(arg, "--hot-css") == 0 ||
                               strcmp(arg, "--hot-js") == 0 ||
                               strcmp(arg, "--allow-mirror-read") == 0) {
                        if (ai + 1 < argc) ai++;
                    } else if (arg[0] != '-' && !g.initial_url && arg[0]) {
                        g.initial_url = ck_strdup(arg);
                    }
                } else if (!g.initial_url && arg[0]) {
                    g.initial_url = ck_strdup(arg);
                }
                free(arg);
            }
            LocalFree(argv);
        }
    }

    if (g.private_mode) {
        WCHAR tmp_base[MAX_PATH];
        DWORD tn = GetTempPathW(MAX_PATH, tmp_base);
        uint8_t raw[8];
        static const WCHAR hex[] = L"0123456789abcdef";
        WCHAR wrnd[17];
        int ri;
        if (!tn || tn >= MAX_PATH) lstrcpyW(tmp_base, L".\\");
        if (!BCRYPT_SUCCESS(BCryptGenRandom(NULL, raw, sizeof(raw), BCRYPT_USE_SYSTEM_PREFERRED_RNG))) {
            ULONGLONG tk = GetTickCount64();
            DWORD pid = GetCurrentProcessId();
            for (ri = 0; ri < 8; ri++) raw[ri] = (uint8_t)((tk >> (ri * 8)) ^ (pid >> ((ri & 3) * 8)) ^ (ri * 53));
        }
        for (ri = 0; ri < 8; ri++) {
            wrnd[ri * 2] = hex[raw[ri] >> 4];
            wrnd[ri * 2 + 1] = hex[raw[ri] & 0xF];
        }
        wrnd[16] = 0;
        _snwprintf(g.private_data_dir, ARRAYSIZE(g.private_data_dir),
                   L"%lsclackium-private-%lu-%ls", tmp_base,
                   (unsigned long)GetCurrentProcessId(), wrnd);
        g.private_data_dir[ARRAYSIZE(g.private_data_dir) - 1] = 0;
        ck_win_ensure_dir_w(g.private_data_dir);
        SetEnvironmentVariableW(L"WEBVIEW2_USER_DATA_FOLDER", g.private_data_dir);
        bezel_win_set_ephemeral_user_data_dir(g.private_data_dir);
        ck_favicons_set_private(1);
        ck_load_settings();
        ck_favicons_init();
    } else {
        /* Load persisted state from %LOCALAPPDATA%\Clackium\ */
        ck_favicons_set_private(0);
        ck_load_settings();
        ck_load_bookmarks();
        ck_load_history();
        ck_favicons_init();
    }
    ck_webapps_init();
    if (g.webapp_arg[0]) {
        if (ck_webapps_find_by_id(g.webapp_arg, g.webapp_name, sizeof(g.webapp_name),
                                  g.webapp_url, sizeof(g.webapp_url))) {
            snprintf(g.mode, sizeof(g.mode), "webapp");
            snprintf(g.webapp_id, sizeof(g.webapp_id), "%s", g.webapp_arg);
            if (!g.initial_url && g.webapp_url[0]) {
                g.initial_url = ck_strdup(g.webapp_url);
            }
        }
    }

    /* Register window event handler & desktop keyboard accelerators */
    bezel_set_window_handler(ck_on_window_event, NULL);
    bezel_menu_add("File", "new-tab", "New Tab", "Ctrl+T");
    bezel_menu_add("File", "new-window", "New Window", "Ctrl+N");
    bezel_menu_add("File", "new-private-window", "New Private Window", "Ctrl+Shift+N");
    bezel_menu_add("File", "focus-url", "Search / Open Location...", "Ctrl+K");
    bezel_menu_add("File", "close-tab", "Close Tab", "Ctrl+W");
    bezel_menu_add("Bookmarks", "bookmark", "Bookmark This Page", "Ctrl+D");
    bezel_menu_add("Edit", "find", "Find in Page...", "Ctrl+F");
    bezel_menu_add("View", "reload", "Reload Page", "Ctrl+R");
    bezel_menu_add("View", "toggle-dark", "Toggle Smart Dark Mode", "Ctrl+Shift+D");
    bezel_menu_add("View", "toggle-shield", "Toggle Ad & Tracker Shield", "Ctrl+Shift+S");
    bezel_menu_add("View", "zoom-in", "Zoom In", "Ctrl+=");
    bezel_menu_add("View", "zoom-out", "Zoom Out", "Ctrl+-");
    bezel_menu_add("View", "zoom-reset", "Actual Size", "Ctrl+0");
    bezel_menu_add("View", "devtools", "Web Inspector", "Ctrl+Shift+I");
    bezel_menu_add("File", "print", "Print...", "Ctrl+P");

    /* Start in foreground (normal QoS) */
    g.eco_qos_active = 0;
    bezel_win_set_eco_qos(0);

    ck_log_lifecycle("bezel_app_start:ok");
    {
        char line[512];
        snprintf(line, sizeof(line), "browser_args:%s", k_browser_efficiency_args);
        ck_log_lifecycle(line);
        snprintf(line, sizeof(line), "direct_composition:%d", g.dcomp_available);
        ck_log_lifecycle(line);
        snprintf(line, sizeof(line), "private_mode:%d", g.private_mode);
        ck_log_lifecycle(line);
        snprintf(line, sizeof(line), "mode:%s", g.mode);
        ck_log_lifecycle(line);
        if (g.initial_url) {
            snprintf(line, sizeof(line), "initial_url:%s", g.initial_url);
            ck_log_lifecycle(line);
        }
    }

    g.initialized = 1;
    return 0;
}

static char *ck_ok_json(void)
{
    CKBuf b;
    ck_buf_init(&b);
    ck_buf_append(&b, "{\"ok\":true}");
    return ck_buf_take_bezel(&b);
}

char *bezel_app_ipc(const char *cmd, const char *payload_json)
{
    const char *p = payload_json ? payload_json : "{}";
    if (!cmd) return NULL;

    /* 1. native.init */
    if (strcmp(cmd, "native.init") == 0) {
        g.ready_for_events = 1;
        ck_ensure_host_hwnd();
        if (g.tab_count == 0) {
            const char *initial = g.initial_url ? g.initial_url
                                : (g.webapp_url[0] ? g.webapp_url
                                : (g.homepage[0] ? g.homepage : "about:blank"));
            ck_create_tab(initial, 1);
            if (g.host_hwnd && g.update_auto && !g.private_mode && !strcmp(g.mode, "browser") && !ck_updater_checks_disabled()) {
                g.startup_check = CreateThread(NULL, 0, ck_startup_check, &g.startup_result, 0, NULL);
                g.update_checking = g.startup_check != NULL;
            }
        }
        ck_log_lifecycle("ipc:native.init");
        return ck_build_full_snapshot();
    }

    /* 2. native.layout */
    if (strcmp(cmd, "native.layout") == 0) {
        g.layout_css_x = ck_json_get_double(p, "x", 0.0);
        g.layout_css_y = ck_json_get_double(p, "y", 0.0);
        g.layout_css_w = ck_json_get_double(p, "width", 0.0);
        g.layout_css_h = ck_json_get_double(p, "height", 0.0);
        g.layout_radius = ck_json_get_double(p, "radius", g.layout_radius);
        ck_ensure_host_hwnd();
        ck_update_layout();
        return ck_ok_json();
    }

    /* 3. native.overlay */
    if (strcmp(cmd, "native.overlay") == 0) {
        g.overlay_open = ck_json_get_bool(p, "open", 0);
        ck_update_layout();
        if (!g.overlay_open) ck_tab_flush_darkmode_if_dirty(ck_active_tab());
        return ck_ok_json();
    }

    /* 4. native.tab */
    if (strcmp(cmd, "native.tab") == 0) {
        char op[64] = {0}, id[64] = {0};
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));
        ck_json_get_string(p, "id", id, sizeof(id));

        if (strcmp(op, "new") == 0) {
            char *url = ck_navigation_input(p);
            if (!url) return bezel_ipc_error("invalid URL");
            ck_create_tab(url, 1);
            free(url);
        } else if (strcmp(op, "select") == 0) {
            ck_select_tab(id);
        } else if (strcmp(op, "close") == 0) {
            ck_close_tab(id[0] ? id : g.active_tab_id);
        } else if (strcmp(op, "duplicate") == 0) {
            CKTab *src = ck_tab_by_id(id[0] ? id : g.active_tab_id);
            ck_create_tab(src ? src->url : "about:blank", 1);
        } else if (strcmp(op, "devtools") == 0) {
            CKTab *t = ck_active_tab();
            if (t && t->webview) ICoreWebView2_OpenDevToolsWindow(t->webview);
        } else if (strcmp(op, "find") == 0) {
            CKTab *t = ck_active_tab();
            char q[256] = {0};
            int back = ck_json_get_bool(p, "backwards", 0);
            if (t && t->webview && ck_json_get_string(p, "query", q, sizeof(q)) && q[0]) {
                CKBuf js;
                WCHAR *wjs;
                ck_buf_init(&js);
                ck_buf_append(&js, "window.find(");
                ck_buf_append_json_str(&js, q);
                ck_buf_appendf(&js, ",false,%s,true);", back ? "true" : "false");
                wjs = ck_utf8_to_wide(js.data);
                if (wjs) {
                    ICoreWebView2_ExecuteScript(t->webview, wjs, NULL);
                    free(wjs);
                }
                ck_buf_free(&js);
            }
        } else if (strcmp(op, "zoom") == 0) {
            CKTab *t = ck_active_tab();
            char dir[32] = {0};
            ck_json_get_string(p, "dir", dir, sizeof(dir));
            if (t && t->controller) {
                if (strcmp(dir, "in") == 0) t->zoom_factor = t->zoom_factor + 0.1 > 3.0 ? 3.0 : t->zoom_factor + 0.1;
                else if (strcmp(dir, "out") == 0) t->zoom_factor = t->zoom_factor - 0.1 < 0.5 ? 0.5 : t->zoom_factor - 0.1;
                else t->zoom_factor = 1.0;
                ICoreWebView2Controller_put_ZoomFactor(t->controller, t->zoom_factor);
                {
                    char msg[64];
                    snprintf(msg, sizeof(msg), "Zoom %d%%", (int)llround(t->zoom_factor * 100.0));
                    ck_emit_toast(msg, "info");
                }
            }
        } else if (strcmp(op, "print") == 0) {
            CKTab *t = ck_active_tab();
            if (t && t->webview) ICoreWebView2_ExecuteScript(t->webview, L"window.print();", NULL);
        }

        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"tabs\":");
        ck_append_tabs_json(&b);
        ck_buf_append(&b, ",\"activeTabId\":");
        ck_buf_append_json_str(&b, g.active_tab_id);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 5. native.nav */
    if (strcmp(cmd, "native.nav") == 0) {
        char op[64] = {0}, tab_id[64] = {0};
        CKTab *t;
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));
        ck_json_get_string(p, "tabId", tab_id, sizeof(tab_id));
        t = tab_id[0] ? ck_tab_by_id(tab_id) : ck_active_tab();

        if (strcmp(op, "openExternal") == 0) {
            char *url = ck_navigation_input(p);
            if (!url) return bezel_ipc_error("invalid URL");
            if (*url || t) bezel_open_url(*url ? url : t->url);
            free(url);
            return ck_ok_json();
        }
        if (t) {
            if (strcmp(op, "go") == 0) {
                char *url = ck_navigation_input(p);
                if (!url) return bezel_ipc_error("invalid URL");
                ck_navigate_tab(t, url);
                free(url);
            } else if (strcmp(op, "back") == 0 && t->webview) {
                ICoreWebView2_GoBack(t->webview);
            } else if (strcmp(op, "forward") == 0 && t->webview) {
                ICoreWebView2_GoForward(t->webview);
            } else if (strcmp(op, "reload") == 0 && t->webview) {
                ICoreWebView2_Reload(t->webview);
            } else if (strcmp(op, "stop") == 0) {
                free(t->pending_navigation);
                t->pending_navigation = NULL;
                t->loading = 0;
                if (t->webview) ICoreWebView2_Stop(t->webview);
            }
        }
        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"tabs\":");
        ck_append_tabs_json(&b);
        ck_buf_append(&b, ",\"activeTabId\":");
        ck_buf_append_json_str(&b, g.active_tab_id);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 6. native.shield */
    if (strcmp(cmd, "native.shield") == 0) {
        char op[64] = {0}, host[256] = {0};
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));
        if (strcmp(op, "toggleGlobal") == 0) {
            g.shield_enabled = !g.shield_enabled;
            ck_save_settings();
            ck_refresh_shield_across_tabs();
        } else if (strcmp(op, "toggleSite") == 0) {
            if (!ck_json_get_string(p, "host", host, sizeof(host)) || !host[0]) {
                CKTab *t = ck_active_tab();
                if (t) snprintf(host, sizeof(host), "%s", t->host);
            }
            if (host[0]) {
                int tr = ck_host_list_toggle(g.shield_disabled, &g.shield_disabled_count, host);
                if (tr < 0) {
                    ck_emit_toast("Maximum site exceptions reached", "error");
                    return bezel_ipc_error("maximum site exceptions reached");
                }
                if (tr > 0) {
                    ck_save_settings();
                    ck_refresh_shield_across_tabs();
                }
            }
        } else if (strcmp(op, "toggleSponsorBlock") == 0 ||
                   strcmp(op, "setSponsorBlockEnabled") == 0 ||
                   strcmp(op, "setSponsorCategory") == 0 ||
                   strcmp(op, "setSponsorNotice") == 0 ||
                   strcmp(op, "setAutoRefreshRules") == 0 ||
                   strcmp(op, "clearSponsorCache") == 0) {
            char *raw = ck_yt_ffi_sb_update(p);
            ck_refresh_sponsorblock_across_tabs(raw);
            free(raw);
        } else if (strcmp(op, "refreshYoutubeRules") == 0) {
            CKSbUpdateJob *job = (CKSbUpdateJob *)calloc(1, sizeof(*job));
            if (job) {
                HANDLE th;
                ck_ensure_host_hwnd();
                job->payload_json = ck_strdup("{\"op\":\"refreshYoutubeRules\"}");
                job->refresh_tabs = 1;
                snprintf(job->toast, sizeof(job->toast), "%s", "YouTube ad rules updated");
                job->target_hwnd = g.host_hwnd;
                th = CreateThread(NULL, 0, ck_sb_update_thread, job, 0, NULL);
                if (th) CloseHandle(th);
                else { free(job->payload_json); free(job); }
            }
        }
        ck_log_lifecycle("ipc:native.shield");
        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"shield\":");
        ck_append_shield_json(&b);
        ck_buf_append(&b, ",\"tabs\":");
        ck_append_tabs_json(&b);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 7. native.darkmode */
    if (strcmp(cmd, "native.darkmode") == 0) {
        char op[64] = {0}, mode[16] = {0}, host[256] = {0};
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));
        if (strcmp(op, "setMode") == 0) {
            ck_json_get_string(p, "mode", mode, sizeof(mode));
            if (strcmp(mode, "auto") == 0 || strcmp(mode, "on") == 0 || strcmp(mode, "off") == 0) {
                snprintf(g.dark_mode, sizeof(g.dark_mode), "%s", mode);
                ck_save_settings();
                ck_refresh_darkmode_across_tabs();
            }
        } else if (strcmp(op, "toggleSite") == 0) {
            if (!ck_json_get_string(p, "host", host, sizeof(host)) || !host[0]) {
                CKTab *t = ck_active_tab();
                if (t) snprintf(host, sizeof(host), "%s", t->host);
            }
            if (host[0]) {
                int tr = ck_host_list_toggle(g.dark_disabled, &g.dark_disabled_count, host);
                if (tr < 0) {
                    ck_emit_toast("Maximum site exceptions reached", "error");
                    return bezel_ipc_error("maximum site exceptions reached");
                }
                if (tr > 0) {
                    ck_save_settings();
                    ck_refresh_darkmode_across_tabs();
                }
            }
        } else if (strcmp(op, "removeSite") == 0) {
            if (!ck_json_get_string(p, "host", host, sizeof(host)) || !host[0]) {
                CKTab *t = ck_active_tab();
                if (t) snprintf(host, sizeof(host), "%s", t->host);
            }
            if (host[0] && ck_host_list_remove_exact(g.dark_disabled, &g.dark_disabled_count, host)) {
                ck_save_settings();
                ck_refresh_darkmode_across_tabs();
            }
        }
        ck_log_lifecycle("ipc:native.darkmode");
        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"darkMode\":");
        ck_append_darkmode_json(&b);
        ck_buf_append(&b, ",\"tabs\":");
        ck_append_tabs_json(&b);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 8. native.bridge */
    if (strcmp(cmd, "native.bridge") == 0) {
        char op[64] = {0};
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));
        if (strcmp(op, "copyExtensionsUrl") == 0) {
            bezel_clipboard_set("chrome://extensions");
            ck_emit_toast("Copied chrome://extensions to clipboard", "info");
            return ck_ok_json();
        }
        if (strcmp(op, "revealExtension") == 0) {
            WCHAR dir[MAX_PATH];
            if (ck_win_data_dir_w(dir, MAX_PATH)) {
                ShellExecuteW(NULL, L"open", dir, NULL, NULL, SW_SHOWNORMAL);
            }
            return ck_ok_json();
        }
        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"bridge\":");
        ck_append_bridge_json(&b);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 9. native.webapp */
    if (strcmp(cmd, "native.webapp") == 0) {
        char op[64] = {0}, id[96] = {0};
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));
        ck_json_get_string(p, "id", id, sizeof(id));

        if (strcmp(op, "open") == 0) {
            int ok = ck_webapps_open(id);
            ck_buf_init(&b);
            ck_buf_appendf(&b, "{\"ok\":%s}", ok ? "true" : "false");
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "reveal") == 0) {
            int ok = ck_webapps_reveal(id);
            ck_buf_init(&b);
            ck_buf_appendf(&b, "{\"ok\":%s}", ok ? "true" : "false");
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "remove") == 0) {
            int ok = ck_webapps_remove(id);
            ck_buf_init(&b);
            ck_buf_appendf(&b, "{\"ok\":%s,\"webapps\":", ok ? "true" : "false");
            ck_webapps_append_json(&b);
            ck_buf_append_char(&b, '}');
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "install") == 0) {
            char name[128] = {0}, url[512] = {0}, icon_url[512] = {0}, theme[32] = {0};
            char new_id[96] = {0}, err[256] = {0};
            int open_after = ck_json_get_bool(p, "openAfter", 0);
            int ok;
            CKTab *t = ck_active_tab();
            ck_json_get_string(p, "name", name, sizeof(name));
            if (ck_json_find_val(p, "url") && !ck_json_get_string(p, "url", url, sizeof(url)))
                return bezel_ipc_error("URL does not fit in this record");
            ck_json_get_string(p, "iconUrl", icon_url, sizeof(icon_url));
            ck_json_get_string(p, "themeColor", theme, sizeof(theme));
            if (!url[0] && t) {
                if (strlen(t->url) >= sizeof(url)) return bezel_ipc_error("URL does not fit in this record");
                strcpy(url, t->url);
            }
            if (!name[0] && t) snprintf(name, sizeof(name), "%s", t->title);
            ok = ck_webapps_install(name, url, icon_url, theme, open_after,
                                    new_id, sizeof(new_id), err, sizeof(err));
            ck_buf_init(&b);
            ck_buf_appendf(&b, "{\"ok\":%s,\"id\":", ok ? "true" : "false");
            ck_buf_append_json_str(&b, new_id);
            if (!ok) {
                ck_buf_append(&b, ",\"error\":");
                ck_buf_append_json_str(&b, err);
            }
            ck_buf_append(&b, ",\"webapps\":");
            ck_webapps_append_json(&b);
            ck_buf_append_char(&b, '}');
            return ck_buf_take_bezel(&b);
        }

        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"webapps\":");
        ck_webapps_append_json(&b);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 10. native.qa */
    if (strcmp(cmd, "native.qa") == 0) {
        char op[64] = {0}, url[512] = {0};
        CKTab *t = ck_active_tab();
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));
        if (ck_json_find_val(p, "url") && !ck_json_get_string(p, "url", url, sizeof(url)))
            return bezel_ipc_error("URL does not fit in this record");
        if (!url[0] && t) {
            if (strlen(t->url) >= sizeof(url)) return bezel_ipc_error("URL does not fit in this record");
            strcpy(url, t->url);
        }
        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"op\":");
        ck_buf_append_json_str(&b, op[0] ? op : "audit");
        ck_buf_append(&b, ",\"url\":");
        ck_buf_append_json_str(&b, url);
        ck_buf_append(&b, ",\"result\":{\"status\":\"ready\",\"platform\":\"windows\"}}");
        return ck_buf_take_bezel(&b);
    }

    /* 11. native.data */
    if (strcmp(cmd, "native.data") == 0) {
        char op[64] = {0};
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));

        if (strcmp(op, "toggleBookmark") == 0) {
            char url[512] = {0}, title[256] = {0}, folder[96] = {0};
            CKTab *t = ck_active_tab();
            int i, found = -1, added = 0;
            if (ck_json_find_val(p, "url") && !ck_json_get_string(p, "url", url, sizeof(url)))
                return bezel_ipc_error("URL does not fit in this record");
            ck_json_get_string(p, "title", title, sizeof(title));
            ck_json_get_string(p, "folder", folder, sizeof(folder));
            if (!url[0] && t) {
                if (strlen(t->url) >= sizeof(url)) return bezel_ipc_error("URL does not fit in this record");
                strcpy(url, t->url);
            }
            if (!title[0]) snprintf(title, sizeof(title), "%s", (t && t->title[0]) ? t->title : url);

            for (i = 0; i < g.bookmark_count; i++) {
                if (strcmp(g.bookmarks[i].url, url) == 0) { found = i; break; }
            }
            if (found >= 0) {
                if (found + 1 < g.bookmark_count) {
                    memmove(&g.bookmarks[found], &g.bookmarks[found + 1],
                            sizeof(CKBookmark) * (size_t)(g.bookmark_count - found - 1));
                }
                g.bookmark_count--;
            } else if (url[0] && !ck_is_blank_url(url) && g.bookmark_count < CK_MAX_BOOKMARKS) {
                if (g.bookmark_count > 0) {
                    memmove(&g.bookmarks[1], &g.bookmarks[0],
                            sizeof(CKBookmark) * (size_t)g.bookmark_count);
                }
                memset(&g.bookmarks[0], 0, sizeof(CKBookmark));
                snprintf(g.bookmarks[0].title, sizeof(g.bookmarks[0].title), "%s", title);
                snprintf(g.bookmarks[0].url, sizeof(g.bookmarks[0].url), "%s", url);
                snprintf(g.bookmarks[0].folder, sizeof(g.bookmarks[0].folder), "%s", folder);
                g.bookmark_count++;
                added = 1;
                if (folder[0]) {
                    int fexists = 0;
                    for (i = 0; i < g.folder_count; i++) {
                        if (strcmp(g.folders[i], folder) == 0) { fexists = 1; break; }
                    }
                    if (!fexists && g.folder_count < CK_MAX_FOLDERS) {
                        snprintf(g.folders[g.folder_count++], 96, "%s", folder);
                    }
                }
            }
            ck_save_bookmarks();
            ck_buf_init(&b);
            ck_buf_appendf(&b, "{\"ok\":true,\"added\":%s,\"bookmarks\":", added ? "true" : "false");
            ck_append_bookmarks_json(&b);
            ck_buf_append(&b, ",\"bookmarkFolders\":");
            ck_append_folders_json(&b);
            ck_buf_append_char(&b, '}');
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "addBookmarkFolder") == 0) {
            char name[96] = {0};
            int i, exists = 0;
            ck_json_get_string(p, "name", name, sizeof(name));
            if (name[0]) {
                for (i = 0; i < g.folder_count; i++) {
                    if (strcmp(g.folders[i], name) == 0) { exists = 1; break; }
                }
                if (!exists && g.folder_count < CK_MAX_FOLDERS) {
                    snprintf(g.folders[g.folder_count++], 96, "%s", name);
                }
            }
            ck_buf_init(&b);
            ck_buf_append(&b, "{\"ok\":true,\"bookmarkFolders\":");
            ck_append_folders_json(&b);
            ck_buf_append_char(&b, '}');
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "deleteBookmarkFolder") == 0) {
            char name[96] = {0};
            int i;
            ck_json_get_string(p, "name", name, sizeof(name));
            for (i = 0; i < g.folder_count; i++) {
                if (strcmp(g.folders[i], name) == 0) {
                    if (i + 1 < g.folder_count) {
                        memmove(&g.folders[i], &g.folders[i + 1],
                                sizeof(g.folders[0]) * (size_t)(g.folder_count - i - 1));
                    }
                    g.folder_count--;
                    break;
                }
            }
            for (i = 0; i < g.bookmark_count; i++) {
                if (strcmp(g.bookmarks[i].folder, name) == 0) g.bookmarks[i].folder[0] = '\0';
            }
            ck_save_bookmarks();
            ck_buf_init(&b);
            ck_buf_append(&b, "{\"ok\":true,\"bookmarks\":");
            ck_append_bookmarks_json(&b);
            ck_buf_append(&b, ",\"bookmarkFolders\":");
            ck_append_folders_json(&b);
            ck_buf_append_char(&b, '}');
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "moveBookmark") == 0) {
            char url[512] = {0}, folder[96] = {0};
            int i;
            if (ck_json_find_val(p, "url") && !ck_json_get_string(p, "url", url, sizeof(url)))
                return bezel_ipc_error("URL does not fit in this record");
            ck_json_get_string(p, "folder", folder, sizeof(folder));
            for (i = 0; i < g.bookmark_count; i++) {
                if (strcmp(g.bookmarks[i].url, url) == 0) {
                    snprintf(g.bookmarks[i].folder, sizeof(g.bookmarks[i].folder), "%s", folder);
                    break;
                }
            }
            ck_save_bookmarks();
            ck_buf_init(&b);
            ck_buf_append(&b, "{\"ok\":true,\"bookmarks\":");
            ck_append_bookmarks_json(&b);
            ck_buf_append_char(&b, '}');
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "clearHistory") == 0) {
            g.history_count = 0;
            ck_save_history();
            ck_buf_init(&b);
            ck_buf_append(&b, "{\"ok\":true,\"history\":[]}");
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "setHomepage") == 0) {
            char homepage[sizeof(g.homepage)];
            if (!ck_json_get_string(p, "homepage", homepage, sizeof(homepage))) return bezel_ipc_error("Invalid or oversized homepage URL");
            strcpy(g.homepage, homepage);
            ck_save_settings();
            ck_buf_init(&b);
            ck_buf_append(&b, "{\"ok\":true,\"homepage\":");
            ck_buf_append_json_str(&b, g.homepage);
            ck_buf_append_char(&b, '}');
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "setCompact") == 0) {
            g.compact_mode = ck_json_get_bool(p, "compact", g.compact_mode);
            ck_save_settings();
            ck_buf_init(&b);
            ck_buf_appendf(&b, "{\"ok\":true,\"compact\":%s}", g.compact_mode ? "true" : "false");
            return ck_buf_take_bezel(&b);
        }
        if (strcmp(op, "newWindow") == 0 || strcmp(op, "newPrivateWindow") == 0) {
            WCHAR exe[MAX_PATH], cmdline[MAX_PATH * 2];
            STARTUPINFOW si;
            PROCESS_INFORMATION pi;
            if (GetModuleFileNameW(NULL, exe, MAX_PATH)) {
                _snwprintf(cmdline, ARRAYSIZE(cmdline), L"\"%ls\"%ls",
                           exe, strcmp(op, "newPrivateWindow") == 0 ? L" --private" : L"");
                cmdline[ARRAYSIZE(cmdline) - 1] = 0;
                memset(&si, 0, sizeof(si));
                si.cb = sizeof(si);
                memset(&pi, 0, sizeof(pi));
                int clear_priv = (strcmp(op, "newWindow") == 0 && g.private_mode && g.private_data_dir[0]);
                if (clear_priv) SetEnvironmentVariableW(L"WEBVIEW2_USER_DATA_FOLDER", NULL);
                if (CreateProcessW(NULL, cmdline, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) {
                    CloseHandle(pi.hProcess);
                    CloseHandle(pi.hThread);
                }
                if (clear_priv) SetEnvironmentVariableW(L"WEBVIEW2_USER_DATA_FOLDER", g.private_data_dir);
            }
            return ck_ok_json();
        }
        if (strcmp(op, "revealDownload") == 0 || strcmp(op, "openDownload") == 0) {
            char dl_path[512] = {0};
            WCHAR *wp;
            ck_json_get_string(p, "path", dl_path, sizeof(dl_path));
            if (dl_path[0]) {
                wp = ck_utf8_to_wide(dl_path);
                if (wp) {
                    ShellExecuteW(NULL, L"open", wp, NULL, NULL, SW_SHOWNORMAL);
                    free(wp);
                }
            }
            return ck_ok_json();
        }
        if (strcmp(op, "clearDownloads") == 0 || strcmp(op, "removeDownload") == 0 ||
            strcmp(op, "cancelDownload") == 0) {
            ck_buf_init(&b);
            ck_buf_append(&b, "{\"ok\":true,\"downloads\":[]}");
            return ck_buf_take_bezel(&b);
        }
        return ck_build_full_snapshot();
    }

    /* 12. native.update */
    if (strcmp(cmd, "native.update") == 0) {
        char op[64] = {0}, ver[64] = {0};
        CKBuf b;
        ck_json_get_string(p, "op", op, sizeof(op));

        if (strcmp(op, "setAuto") == 0) {
            g.update_auto = ck_json_get_bool(p, "auto", g.update_auto);
            ck_save_settings();
        } else if (strcmp(op, "later") == 0) {
            g.update_available = 0;
        } else if (strcmp(op, "skip") == 0) {
            ck_json_get_string(p, "version", ver, sizeof(ver));
            ck_updater_skip_version(ver[0] ? ver : g.update_latest);
            g.update_available = 0;
        } else if (strcmp(op, "check") == 0) {
            CKUpdateInfo info;
            g.update_checking = 0; /* manual result supersedes the startup request */
            int ok = ck_updater_check_sync(CLACKIUM_DEFAULT_REPO, CLACKIUM_VERSION, 1, &info);
            ck_update_result(&info, ok);
        } else if (strcmp(op, "install") == 0) {
            char err[256] = {0};
            ck_json_get_string(p, "version", ver, sizeof(ver));
            if (!ck_updater_install_sync(CLACKIUM_DEFAULT_REPO,
                                         ver[0] ? ver : g.update_latest,
                                         err, sizeof(err))) {
                snprintf(g.update_status, sizeof(g.update_status), "%s",
                         err[0] ? err : "Update install failed");
            }
        }

        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"update\":");
        ck_append_update_json(&b);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 13. native.capture */
    if (strcmp(cmd, "native.capture") == 0) {
        char path[512] = {0};
        CKBuf b;
        int rc;
        if (!ck_json_get_string(p, "path", path, sizeof(path)) || !path[0]) {
            return bezel_ipc_error("missing capture path");
        }
        rc = bezel_screenshot_png(path);
        ck_buf_init(&b);
        ck_buf_appendf(&b, "{\"ok\":%s,\"path\":", rc == 0 ? "true" : "false");
        ck_buf_append_json_str(&b, path);
        ck_buf_append_char(&b, '}');
        return ck_buf_take_bezel(&b);
    }

    /* 14. native.passwords */
    if (strcmp(cmd, "native.passwords") == 0) {
        CKBuf b;
        ck_buf_init(&b);
        ck_buf_append(&b, "{\"ok\":true,\"passwords\":{\"count\":0,\"passkeys\":0,\"platform\":\"windows\"}}");
        return ck_buf_take_bezel(&b);
    }

    return NULL;
}

void bezel_app_shutdown(void)
{
    int i;
    g.shutting_down = 1;
    if (g.startup_check) { CloseHandle(g.startup_check); g.startup_check = NULL; }
    free(g.initial_url);
    g.initial_url = NULL;
    g.ready_for_events = 0;

    /* Drain favicon worker threads before tearing down cache or windows. */
    ck_favicons_shutdown();

    if (g.host_hwnd && IsWindow(g.host_hwnd)) {
        KillTimer(g.host_hwnd, CK_TIMER_LIFECYCLE);
    }

    for (i = 0; i < g.tab_count; i++) {
        CKTab *t = g.tabs[i];
        if (!t) continue;
        ck_finish_popup(t, NULL);
        free(t->shield_script_id);
        t->shield_script_id = NULL;
        free(t->darkmode_script_id);
        t->darkmode_script_id = NULL;
        if (t->webview) { ICoreWebView2_Release(t->webview); t->webview = NULL; }
        if (t->controller) {
            ICoreWebView2Controller_Close(t->controller);
            ICoreWebView2Controller_Release(t->controller);
            t->controller = NULL;
        }
        free(t->pending_navigation);
        free(t->url);
        free(t);
        g.tabs[i] = NULL;
    }
    g.tab_count = 0;

    for (i = 0; i < g.shield_disabled_count; i++) free(g.shield_disabled[i]);
    g.shield_disabled_count = 0;
    for (i = 0; i < g.dark_disabled_count; i++) free(g.dark_disabled[i]);
    g.dark_disabled_count = 0;

    if (g.hover_hwnd && IsWindow(g.hover_hwnd)) { DestroyWindow(g.hover_hwnd); g.hover_hwnd = NULL; }
    if (g.host_hwnd && IsWindow(g.host_hwnd)) {
        MSG qm;
        while (PeekMessageW(&qm, g.host_hwnd, CK_WM_SB_LOOKUP_DONE, CK_WM_SB_UPDATE_DONE, PM_REMOVE)) {
            if (qm.message == CK_WM_SB_LOOKUP_DONE) {
                CKSbLookupResult *r = (CKSbLookupResult *)qm.lParam;
                if (r) { free(r->json); free(r); }
            } else if (qm.message == CK_WM_SB_UPDATE_DONE) {
                CKSbUpdateResult *r = (CKSbUpdateResult *)qm.lParam;
                if (r) { free(r->state_json); free(r); }
            }
        }
        DestroyWindow(g.host_hwnd);
        g.host_hwnd = NULL;
    }
    if (g.hover_font) { DeleteObject(g.hover_font); g.hover_font = NULL; }
    if (g.dcomp_mod) { FreeLibrary(g.dcomp_mod); g.dcomp_mod = NULL; }

    ck_webapps_shutdown();
    ck_log_lifecycle("bezel_app_shutdown:ok");
}
