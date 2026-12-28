/* SPDX-License-Identifier: Apache-2.0
 *
 * clackium_favicons_win.c - WinHTTP favicon fetcher & per-host cache in %LOCALAPPDATA%\Clackium\favicons.json.
 *
 * Concurrency & teardown guarantees:
 * - In-flight requests are deduplicated per normalized host.
 * - At most CK_FAV_MAX_WORKERS (4) concurrent WinHTTP workers run at once.
 * - Shutdown sets an atomic g_fav_shutting_down flag and drains active workers
 *   before clearing cache so no worker writes cache or emits events during teardown.
 */
#include "clackium_win_internal.h"

#define CK_FAV_MAX 256
#define CK_FAV_MAX_BYTES (128u * 1024u)
#define CK_FAV_MAX_WORKERS 4
#define CK_FAV_MAX_INFLIGHT 32

typedef struct CKFavEntry {
    char host[128];
    char *data_url;
} CKFavEntry;

typedef struct CKFavJob {
    char host[128];
    INTERNET_PORT port;
    DWORD flags;
    CKFaviconReadyFn cb;
    void *ctx;
} CKFavJob;

static CRITICAL_SECTION g_fav_cs;
static int g_fav_cs_ready = 0;
static volatile LONG g_fav_shutting_down = 0;
static volatile LONG g_fav_active_workers = 0;
static int g_fav_private_mode = 0;

static CKFavEntry g_favs[CK_FAV_MAX];
static int g_fav_count = 0;

static char g_fav_inflight[CK_FAV_MAX_INFLIGHT][128];
static int g_fav_inflight_count = 0;

static int ck_fav_is_shutting_down(void)
{
    return InterlockedCompareExchange(&g_fav_shutting_down, 0, 0) != 0;
}

static void ck_fav_cache_path(WCHAR *out, size_t cap)
{
    WCHAR dir[MAX_PATH];
    if (ck_win_data_dir_w(dir, MAX_PATH)) {
        _snwprintf(out, cap, L"%ls\\favicons.json", dir);
    } else {
        _snwprintf(out, cap, L"favicons.json");
    }
    out[cap - 1] = 0;
}

static void ck_fav_save_locked(void)
{
    CKBuf b;
    WCHAR path[MAX_PATH];
    int i;
    if (g_fav_private_mode || ck_fav_is_shutting_down()) return;
    ck_buf_init(&b);
    ck_buf_append_char(&b, '{');
    for (i = 0; i < g_fav_count; i++) {
        if (i > 0) ck_buf_append_char(&b, ',');
        ck_buf_append_json_str(&b, g_favs[i].host);
        ck_buf_append_char(&b, ':');
        ck_buf_append_json_str(&b, g_favs[i].data_url ? g_favs[i].data_url : "");
    }
    ck_buf_append_char(&b, '}');
    ck_fav_cache_path(path, MAX_PATH);
    if (b.data) ck_write_file_atomic_w(path, b.data, b.len);
    ck_buf_free(&b);
}

static void ck_fav_put_locked(const char *host, const char *data_url)
{
    int i;
    if (!host || !*host || !data_url || !*data_url) return;
    for (i = 0; i < g_fav_count; i++) {
        if (strcmp(g_favs[i].host, host) == 0) {
            free(g_favs[i].data_url);
            g_favs[i].data_url = ck_strdup(data_url);
            return;
        }
    }
    if (g_fav_count >= CK_FAV_MAX) {
        free(g_favs[0].data_url);
        memmove(&g_favs[0], &g_favs[1], sizeof(CKFavEntry) * (CK_FAV_MAX - 1));
        g_fav_count = CK_FAV_MAX - 1;
    }
    snprintf(g_favs[g_fav_count].host, sizeof(g_favs[g_fav_count].host), "%s", host);
    g_favs[g_fav_count].data_url = ck_strdup(data_url);
    g_fav_count++;
}

static int ck_fav_inflight_has_locked(const char *host)
{
    int i;
    for (i = 0; i < g_fav_inflight_count; i++) {
        if (strcmp(g_fav_inflight[i], host) == 0) return 1;
    }
    return 0;
}

static void ck_fav_inflight_remove_locked(const char *host)
{
    int i;
    for (i = 0; i < g_fav_inflight_count; i++) {
        if (strcmp(g_fav_inflight[i], host) == 0) {
            if (i + 1 < g_fav_inflight_count) {
                memmove(&g_fav_inflight[i], &g_fav_inflight[i + 1],
                        sizeof(g_fav_inflight[0]) * (size_t)(g_fav_inflight_count - i - 1));
            }
            g_fav_inflight_count--;
            return;
        }
    }
}

static const char *ck_detect_icon_mime(const uint8_t *buf, size_t len)
{
    if (len >= 8 && buf[0] == 0x89 && buf[1] == 'P' && buf[2] == 'N' && buf[3] == 'G')
        return "image/png";
    if (len >= 4 && buf[0] == 0x00 && buf[1] == 0x00 && buf[2] == 0x01 && buf[3] == 0x00)
        return "image/x-icon";
    if (len >= 3 && buf[0] == 0xFF && buf[1] == 0xD8 && buf[2] == 0xFF)
        return "image/jpeg";
    if (len >= 12 && memcmp(buf, "RIFF", 4) == 0 && memcmp(buf + 8, "WEBP", 4) == 0)
        return "image/webp";
    if (len >= 5 && (memcmp(buf, "<svg", 4) == 0 || memcmp(buf, "<?xml", 5) == 0))
        return "image/svg+xml";
    return NULL;
}

static void ck_fav_load_from_disk(void)
{
    WCHAR path[MAX_PATH];
    size_t len = 0;
    char *json;
    const char *p;

    ck_fav_cache_path(path, MAX_PATH);
    json = ck_read_file_utf8_w(path, &len);
    if (!json) return;

    p = json;
    while (*p) {
        char host[128];
        char *val = NULL;
        size_t hi = 0;
        const char *kstart, *vstart, *vend;
        while (*p && *p != '"') p++;
        if (!*p) break;
        kstart = ++p;
        while (*p && *p != '"' && hi + 1 < sizeof(host)) {
            if (*p == '\\' && p[1]) p++;
            host[hi++] = *p++;
        }
        host[hi] = '\0';
        while (*p && *p != '"') p++;
        if (*p == '"') p++;
        while (*p && *p != ':') p++;
        if (*p == ':') p++;
        while (*p && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
        if (*p != '"') continue;
        vstart = ++p;
        while (*p && *p != '"') {
            if (*p == '\\' && p[1]) p += 2;
            else p++;
        }
        vend = p;
        if (*p == '"') p++;
        if (host[0] && vend > vstart && strncmp(vstart, "data:", 5) == 0) {
            size_t vlen = (size_t)(vend - vstart);
            val = (char *)malloc(vlen + 1);
            if (val) {
                memcpy(val, vstart, vlen);
                val[vlen] = '\0';
                ck_fav_put_locked(host, val);
                free(val);
            }
        }
        (void)kstart;
    }
    free(json);
}

void ck_favicons_set_private(int is_private)
{
    g_fav_private_mode = is_private ? 1 : 0;
}

void ck_favicons_init(void)
{
    if (!g_fav_cs_ready) {
        InitializeCriticalSection(&g_fav_cs);
        g_fav_cs_ready = 1;
    }
    InterlockedExchange(&g_fav_shutting_down, 0);
    EnterCriticalSection(&g_fav_cs);
    g_fav_inflight_count = 0;
    if (!g_fav_private_mode) {
        ck_fav_load_from_disk();
    }
    LeaveCriticalSection(&g_fav_cs);
}

void ck_favicons_shutdown(void)
{
    int i;
    ULONGLONG start;
    InterlockedExchange(&g_fav_shutting_down, 1);
    if (!g_fav_cs_ready) return;

    /* Drain active favicon worker threads before freeing cache or returning. */
    start = GetTickCount64();
    while (InterlockedCompareExchange(&g_fav_active_workers, 0, 0) > 0) {
        if (GetTickCount64() - start >= 5000ULL) break;
        Sleep(10);
    }

    EnterCriticalSection(&g_fav_cs);
    for (i = 0; i < g_fav_count; i++) {
        free(g_favs[i].data_url);
        g_favs[i].data_url = NULL;
    }
    g_fav_count = 0;
    g_fav_inflight_count = 0;
    LeaveCriticalSection(&g_fav_cs);
}

/* Keep the actual origin host, including subdomains, for both fetch and cache. */
static void ck_fav_host(const char *host, char *out, size_t cap)
{
    size_t n = strlen(host);
    if (n >= cap) { out[0] = '\0'; return; }
    while (n && host[n - 1] == '.') n--;
    for (size_t i = 0; i < n; i++) out[i] = (char)tolower((unsigned char)host[i]);
    out[n] = '\0';
}

const char *ck_favicons_get_cached(const char *raw_host)
{
    char norm[128];
    const char *res = NULL;
    int i;
    if (!g_fav_cs_ready || ck_fav_is_shutting_down() || !raw_host || !*raw_host) return NULL;
    ck_fav_host(raw_host, norm, sizeof(norm));
    if (!norm[0]) return NULL;
    EnterCriticalSection(&g_fav_cs);
    for (i = 0; i < g_fav_count; i++) {
        if (strcmp(g_favs[i].host, norm) == 0) {
            res = g_favs[i].data_url;
            break;
        }
    }
    LeaveCriticalSection(&g_fav_cs);
    return res;
}

void ck_favicons_append_json(CKBuf *b)
{
    int i;
    ck_buf_append_char(b, '{');
    if (g_fav_cs_ready && !ck_fav_is_shutting_down()) {
        EnterCriticalSection(&g_fav_cs);
        for (i = 0; i < g_fav_count; i++) {
            if (i > 0) ck_buf_append_char(b, ',');
            ck_buf_append_json_str(b, g_favs[i].host);
            ck_buf_append_char(b, ':');
            ck_buf_append_json_str(b, g_favs[i].data_url ? g_favs[i].data_url : "");
        }
        LeaveCriticalSection(&g_fav_cs);
    }
    ck_buf_append_char(b, '}');
}

static DWORD WINAPI ck_fav_thread(LPVOID arg)
{
    CKFavJob *job = (CKFavJob *)arg;
    WCHAR *whost = NULL;
    HINTERNET hSession = NULL, hConnect = NULL, hReq = NULL;
    uint8_t *buf = NULL;
    size_t total = 0;
    DWORD status = 0, status_sz = sizeof(status);
    const char *mime = NULL;

    if (!job) {
        InterlockedDecrement(&g_fav_active_workers);
        return 0;
    }
    if (ck_fav_is_shutting_down()) goto done;

    whost = ck_utf8_to_wide(job->host);
    if (!whost) goto done;

    hSession = WinHttpOpen(L"Clackium/" L"0.6.0",
                           WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                           WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!hSession || ck_fav_is_shutting_down()) goto done;
    WinHttpSetTimeouts(hSession, 3000, 3000, 3000, 4000);

    hConnect = WinHttpConnect(hSession, whost, job->port, 0);
    if (!hConnect || ck_fav_is_shutting_down()) goto done;

    hReq = WinHttpOpenRequest(hConnect, L"GET", L"/favicon.ico", NULL,
                              WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                              job->flags);
    if (!hReq || ck_fav_is_shutting_down()) goto done;

    if (!WinHttpSendRequest(hReq, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
        ck_fav_is_shutting_down() ||
        !WinHttpReceiveResponse(hReq, NULL) ||
        ck_fav_is_shutting_down()) {
        goto done;
    }
    if (!WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                             WINHTTP_HEADER_NAME_BY_INDEX, &status, &status_sz,
                             WINHTTP_NO_HEADER_INDEX) || status != 200) {
        goto done;
    }

    buf = (uint8_t *)malloc(CK_FAV_MAX_BYTES);
    if (!buf) goto done;

    for (;;) {
        DWORD avail = 0, got = 0;
        if (ck_fav_is_shutting_down()) goto done;
        if (!WinHttpQueryDataAvailable(hReq, &avail) || avail == 0) break;
        if (total + avail > CK_FAV_MAX_BYTES) avail = (DWORD)(CK_FAV_MAX_BYTES - total);
        if (avail == 0) break;
        if (!WinHttpReadData(hReq, buf + total, avail, &got) || got == 0) break;
        total += got;
    }

    if (ck_fav_is_shutting_down()) goto done;
    mime = ck_detect_icon_mime(buf, total);
    if (mime && total > 0) {
        char *b64 = ck_base64_encode(buf, total);
        if (b64) {
            CKBuf du;
            ck_buf_init(&du);
            ck_buf_appendf(&du, "data:%s;base64,%s", mime, b64);
            free(b64);
            if (du.data && g_fav_cs_ready && !ck_fav_is_shutting_down()) {
                int should_cb = 0;
                EnterCriticalSection(&g_fav_cs);
                if (!ck_fav_is_shutting_down()) {
                    ck_fav_put_locked(job->host, du.data);
                    if (!g_fav_private_mode) ck_fav_save_locked();
                    should_cb = (job->cb != NULL);
                }
                LeaveCriticalSection(&g_fav_cs);
                if (should_cb && !ck_fav_is_shutting_down()) {
                    job->cb(job->host, du.data, job->ctx);
                }
            }
            ck_buf_free(&du);
        }
    }

done:
    free(buf);
    if (hReq) WinHttpCloseHandle(hReq);
    if (hConnect) WinHttpCloseHandle(hConnect);
    if (hSession) WinHttpCloseHandle(hSession);
    free(whost);
    if (g_fav_cs_ready) {
        EnterCriticalSection(&g_fav_cs);
        ck_fav_inflight_remove_locked(job->host);
        LeaveCriticalSection(&g_fav_cs);
    }
    free(job);
    InterlockedDecrement(&g_fav_active_workers);
    return 0;
}

void ck_favicons_prefetch_async(const char *url, CKFaviconReadyFn cb, void *ctx)
{
    char host[128], norm[128];
    CKFavJob *job;
    HANDLE th;
    int i, already_cached = 0;

    if (!g_fav_cs_ready || ck_fav_is_shutting_down()) return;
    if (!url || (_strnicmp(url, "http://", 7) && _strnicmp(url, "https://", 8))) return;
    URL_COMPONENTS origin = {0};
    origin.dwStructSize = sizeof(origin);
    origin.dwSchemeLength = (DWORD)-1;
    WCHAR *wide = ck_utf8_to_wide(url);
    if (!wide) return;
    BOOL parsed = WinHttpCrackUrl(wide, 0, 0, &origin);
    free(wide);
    if (!parsed || !origin.nPort) return;
    ck_extract_host(url, host, sizeof(host));
    ck_fav_host(host, norm, sizeof(norm));
    if (!norm[0] || strcmp(norm, "localhost") == 0 || strcmp(norm, "127.0.0.1") == 0)
        return;

    EnterCriticalSection(&g_fav_cs);
    if (ck_fav_is_shutting_down()) {
        LeaveCriticalSection(&g_fav_cs);
        return;
    }
    for (i = 0; i < g_fav_count; i++) {
        if (strcmp(g_favs[i].host, norm) == 0) {
            already_cached = 1;
            break;
        }
    }
    if (already_cached ||
        ck_fav_inflight_has_locked(norm) ||
        g_fav_inflight_count >= CK_FAV_MAX_INFLIGHT ||
        InterlockedCompareExchange(&g_fav_active_workers, 0, 0) >= CK_FAV_MAX_WORKERS) {
        LeaveCriticalSection(&g_fav_cs);
        return;
    }
    snprintf(g_fav_inflight[g_fav_inflight_count], sizeof(g_fav_inflight[0]), "%s", norm);
    g_fav_inflight_count++;
    InterlockedIncrement(&g_fav_active_workers);
    LeaveCriticalSection(&g_fav_cs);

    job = (CKFavJob *)calloc(1, sizeof(CKFavJob));
    if (!job) {
        EnterCriticalSection(&g_fav_cs);
        ck_fav_inflight_remove_locked(norm);
        LeaveCriticalSection(&g_fav_cs);
        InterlockedDecrement(&g_fav_active_workers);
        return;
    }
    snprintf(job->host, sizeof(job->host), "%s", norm);
    job->port = origin.nPort;
    job->flags = origin.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : 0;
    job->cb = cb;
    job->ctx = ctx;

    th = CreateThread(NULL, 0, ck_fav_thread, job, 0, NULL);
    if (th) {
        CloseHandle(th);
    } else {
        EnterCriticalSection(&g_fav_cs);
        ck_fav_inflight_remove_locked(norm);
        LeaveCriticalSection(&g_fav_cs);
        InterlockedDecrement(&g_fav_active_workers);
        free(job);
    }
}
