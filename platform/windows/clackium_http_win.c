/* SPDX-License-Identifier: Apache-2.0
 * Windows HTTP(S) client over WinHTTP, plus an atomic private-file writer.
 * Certificate and hostname verification are always enforced; TLS 1.2+ and HTTP/2
 * are requested with graceful fallback; gzip/deflate decompression is enabled. */
#include "clack_rt.h"
#include <windows.h>
#include <winhttp.h>
#include <ctype.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2
#define WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 0x00000800
#endif
#ifndef WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3
#define WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3 0x00002000
#endif
#ifndef WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL
#define WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL 133
#endif
#ifndef WINHTTP_PROTOCOL_FLAG_HTTP2
#define WINHTTP_PROTOCOL_FLAG_HTTP2 0x1
#endif
#ifndef WINHTTP_OPTION_DECOMPRESSION
#define WINHTTP_OPTION_DECOMPRESSION 118
#endif
#ifndef WINHTTP_DECOMPRESSION_FLAG_GZIP
#define WINHTTP_DECOMPRESSION_FLAG_GZIP 0x00000001
#endif
#ifndef WINHTTP_DECOMPRESSION_FLAG_DEFLATE
#define WINHTTP_DECOMPRESSION_FLAG_DEFLATE 0x00000002
#endif
#ifndef WINHTTP_DECOMPRESSION_FLAG_ALL
#define WINHTTP_DECOMPRESSION_FLAG_ALL (WINHTTP_DECOMPRESSION_FLAG_GZIP | WINHTTP_DECOMPRESSION_FLAG_DEFLATE)
#endif

/* ---- growable buffer ---------------------------------------------------- */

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

static size_t utf8_len(const unsigned char *s, size_t n) {
    unsigned char c = s[0];
    size_t len;
    unsigned cp, min;
    if (c < 0x80) return 1;
    if ((c & 0xE0) == 0xC0) { len = 2; cp = c & 0x1F; min = 0x80; }
    else if ((c & 0xF0) == 0xE0) { len = 3; cp = c & 0x0F; min = 0x800; }
    else if ((c & 0xF8) == 0xF0) { len = 4; cp = c & 0x07; min = 0x10000; }
    else return 0;
    if (len > n) return 0;
    for (size_t i = 1; i < len; i++) {
        if ((s[i] & 0xC0) != 0x80) return 0;
        cp = (cp << 6) | (s[i] & 0x3F);
    }
    if (cp < min || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) return 0;
    return len;
}

static void buf_json(Buf *b, const char *s, size_t n) {
    buf_str(b, "\"");
    size_t i = 0;
    while (i < n) {
        unsigned char c = (unsigned char)s[i];
        if (c == '"') { buf_str(b, "\\\""); i++; }
        else if (c == '\\') { buf_str(b, "\\\\"); i++; }
        else if (c < 0x20) {
            char t[8];
            snprintf(t, sizeof t, "\\u%04x", c);
            buf_str(b, t);
            i++;
        } else {
            size_t len = utf8_len((const unsigned char *)s + i, n - i);
            if (!len) { buf_str(b, "\xEF\xBF\xBD"); i++; }
            else { buf_add(b, s + i, len); i += len; }
        }
    }
    buf_str(b, "\"");
}

/* ---- legacy charsets ---------------------------------------------------- */

static int declared_latin1(const char *s, size_t n) {
    static const char *names[] = {"iso-8859-1", "iso8859-1", "latin1", "windows-1252", "cp1252", "us-ascii"};
    for (size_t i = 0; i + 8 <= n; i++) {
        if (_strnicmp(s + i, "charset=", 8)) continue;
        size_t a = i + 8, b;
        while (a < n && (s[a] == '"' || s[a] == '\'' || s[a] == ' ')) a++;
        for (b = a; b < n && !strchr("\"'; />\t\r\n", s[b]); b++) {}
        for (size_t k = 0; k < sizeof names / sizeof *names; k++)
            if (strlen(names[k]) == b - a && !_strnicmp(s + a, names[k], b - a)) return 1;
        return 0;
    }
    return -1;
}

static int valid_utf8(const char *s, size_t n) {
    for (size_t i = 0; i < n;) {
        size_t len = utf8_len((const unsigned char *)s + i, n - i);
        if (!len) return 0;
        i += len;
    }
    return 1;
}

static void decode_body(Buf *body, const char *ctype) {
    static const unsigned short high[32] = {
        0x20AC, 0x81, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0x8D, 0x17D, 0x8F,
        0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0x9D, 0x17E, 0x178};
    if (!body->n) return;
    int latin = ctype ? declared_latin1(ctype, strlen(ctype)) : -1;
    if (latin < 0 && ctype && strstr(ctype, "html")) {
        size_t head = body->n < 4096 ? body->n : 4096;
        for (size_t i = 0; latin < 0 && i + 5 < head; i++) {
            if (_strnicmp(body->p + i, "<meta", 5)) continue;
            const char *end = (const char *)memchr(body->p + i, '>', head - i);
            if (end) latin = declared_latin1(body->p + i, (size_t)(end - body->p) - i);
        }
    }
    if (latin != 1 || valid_utf8(body->p, body->n)) return;
    Buf out = {0};
    for (size_t i = 0; i < body->n; i++) {
        unsigned char c = (unsigned char)body->p[i];
        if (c < 0x80) buf_add(&out, body->p + i, 1);
        else {
            unsigned cp = c < 0xA0 ? high[c - 0x80] : c;
            char u[3];
            size_t len = cp < 0x800 ? 2 : 3;
            if (len == 2) { u[0] = (char)(0xC0 | (cp >> 6)); u[1] = (char)(0x80 | (cp & 0x3F)); }
            else { u[0] = (char)(0xE0 | (cp >> 12)); u[1] = (char)(0x80 | ((cp >> 6) & 0x3F)); u[2] = (char)(0x80 | (cp & 0x3F)); }
            buf_add(&out, u, len);
        }
    }
    if (out.failed) { free(out.p); return; }
    free(body->p);
    *body = out;
}

/* ---- minimal JSON reader ------------------------------------------------ */

typedef struct { const char *p; int bad, depth; } Json;

static void js_ws(Json *j) { while (*j->p && strchr(" \t\r\n", *j->p)) j->p++; }

static int js_eat(Json *j, char c) {
    js_ws(j);
    if (*j->p != c) return 0;
    j->p++;
    return 1;
}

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

static char *js_string(Json *j, size_t *len) {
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
    if (len) *len = b.n;
    return b.p;
}

static void js_skip(Json *j) {
    js_ws(j);
    if (*j->p == '"') { free(js_string(j, NULL)); return; }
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

static long js_long(Json *j, long fallback) {
    js_ws(j);
    char *end;
    long v = strtol(j->p, &end, 10);
    if (end == j->p) { js_skip(j); return fallback; }
    j->p = end;
    while (*j->p && !strchr(",}] \t\r\n", *j->p)) j->p++;
    return v;
}

static int js_bool(Json *j, int fallback) {
    js_ws(j);
    if (!strncmp(j->p, "true", 4)) { j->p += 4; return 1; }
    if (!strncmp(j->p, "false", 5)) { j->p += 5; return 0; }
    js_skip(j);
    return fallback;
}

/* ---- UTF-8 / UTF-16 conversion ------------------------------------------ */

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

static char *wide_to_utf8(const wchar_t *w, size_t wlen, size_t *out_len) {
    if (!w) return NULL;
    int need = WideCharToMultiByte(CP_UTF8, 0, w, (int)wlen, NULL, 0, NULL, NULL);
    if (need < 0) return NULL;
    char *s = (char *)malloc((size_t)need + 1);
    if (!s) return NULL;
    if (need > 0) WideCharToMultiByte(CP_UTF8, 0, w, (int)wlen, s, need, NULL, NULL);
    s[need] = 0;
    if (out_len) *out_len = (size_t)need;
    return s;
}

/* ---- request struct ----------------------------------------------------- */

typedef struct HeaderNode {
    char *name;
    char *value;
    struct HeaderNode *next;
} HeaderNode;

typedef struct {
    char *url, *method, *body, *ua;
    size_t body_len;
    long timeout_ms, max_redirects, max_body;
    int follow;
    HeaderNode *headers;
    HeaderNode *headers_tail;
    const char *error;
} Request;

static void add_header(Request *r, const char *name, const char *value) {
    if (!*name || strpbrk(name, "\r\n:") || strpbrk(value, "\r\n")) {
        r->error = "invalid_header";
        return;
    }
    HeaderNode *node = (HeaderNode *)calloc(1, sizeof(*node));
    if (!node) { r->error = "out_of_memory"; return; }
    node->name = _strdup(name);
    node->value = _strdup(value);
    if (!node->name || !node->value) {
        free(node->name);
        free(node->value);
        free(node);
        r->error = "out_of_memory";
        return;
    }
    if (r->headers_tail) r->headers_tail->next = node;
    else r->headers = node;
    r->headers_tail = node;
}

static void free_headers(HeaderNode *h) {
    while (h) {
        HeaderNode *next = h->next;
        free(h->name);
        free(h->value);
        free(h);
        h = next;
    }
}

static void parse_headers(Json *j, Request *r) {
    if (!js_eat(j, '[')) { j->bad = 1; return; }
    while (!j->bad && !js_eat(j, ']')) {
        if (!js_eat(j, '[')) { j->bad = 1; return; }
        char *k = js_string(j, NULL);
        js_eat(j, ',');
        char *v = js_string(j, NULL);
        if (k && v) add_header(r, k, v);
        free(k);
        free(v);
        if (!js_eat(j, ']')) { j->bad = 1; return; }
        js_eat(j, ',');
    }
}

static int parse_request(const char *text, Request *r) {
    Json j = { text, 0, 0 };
    if (!js_eat(&j, '{')) return 0;
    while (!j.bad && !js_eat(&j, '}')) {
        char *key = js_string(&j, NULL);
        if (!key || !js_eat(&j, ':')) { free(key); return 0; }
        if (!strcmp(key, "url")) { free(r->url); r->url = js_string(&j, NULL); }
        else if (!strcmp(key, "method")) { free(r->method); r->method = js_string(&j, NULL); }
        else if (!strcmp(key, "body")) { free(r->body); r->body = js_string(&j, &r->body_len); }
        else if (!strcmp(key, "user_agent")) { free(r->ua); r->ua = js_string(&j, NULL); }
        else if (!strcmp(key, "timeout_ms")) r->timeout_ms = js_long(&j, r->timeout_ms);
        else if (!strcmp(key, "max_redirects")) r->max_redirects = js_long(&j, r->max_redirects);
        else if (!strcmp(key, "max_body_bytes")) r->max_body = js_long(&j, r->max_body);
        else if (!strcmp(key, "follow_redirects")) r->follow = js_bool(&j, r->follow);
        else if (!strcmp(key, "headers")) parse_headers(&j, r);
        else js_skip(&j);
        free(key);
        js_eat(&j, ',');
    }
    return !j.bad;
}

/* ---- shared WinHTTP session & connection pool --------------------------- */

#define CONN_CACHE_SIZE 8

typedef struct {
    wchar_t host[256];
    INTERNET_PORT port;
    HINTERNET hConn;
    ULONGLONG last_used;
} ConnSlot;

static INIT_ONCE g_http_once = INIT_ONCE_STATIC_INIT;
static HINTERNET g_session = NULL;
static CRITICAL_SECTION g_pool_cs;
static ConnSlot g_pool[CONN_CACHE_SIZE];

static BOOL CALLBACK winhttp_init_once(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    (void)once; (void)param; (void)ctx;
    InitializeCriticalSection(&g_pool_cs);
    memset(g_pool, 0, sizeof(g_pool));
    g_session = WinHttpOpen(L"Clackium/0.5.1",
                            WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                            WINHTTP_NO_PROXY_NAME,
                            WINHTTP_NO_PROXY_BYPASS, 0);
    if (!g_session) {
        g_session = WinHttpOpen(L"Clackium/0.5.1",
                                WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                                WINHTTP_NO_PROXY_NAME,
                                WINHTTP_NO_PROXY_BYPASS, 0);
    }
    if (g_session) {
        DWORD protos = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3;
        if (!WinHttpSetOption(g_session, WINHTTP_OPTION_SECURE_PROTOCOLS, &protos, sizeof(protos))) {
            protos = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;
            WinHttpSetOption(g_session, WINHTTP_OPTION_SECURE_PROTOCOLS, &protos, sizeof(protos));
        }
        DWORD h2 = WINHTTP_PROTOCOL_FLAG_HTTP2;
        WinHttpSetOption(g_session, WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL, &h2, sizeof(h2));
        DWORD decomp = WINHTTP_DECOMPRESSION_FLAG_ALL;
        WinHttpSetOption(g_session, WINHTTP_OPTION_DECOMPRESSION, &decomp, sizeof(decomp));
    }
    return TRUE;
}

static HINTERNET acquire_connection(const wchar_t *host, INTERNET_PORT port, int *from_pool) {
    *from_pool = 0;
    if (!g_session) return NULL;
    EnterCriticalSection(&g_pool_cs);
    for (int i = 0; i < CONN_CACHE_SIZE; i++) {
        if (g_pool[i].hConn && g_pool[i].port == port && _wcsicmp(g_pool[i].host, host) == 0) {
            HINTERNET h = g_pool[i].hConn;
            g_pool[i].hConn = NULL;
            LeaveCriticalSection(&g_pool_cs);
            *from_pool = 1;
            return h;
        }
    }
    LeaveCriticalSection(&g_pool_cs);
    return WinHttpConnect(g_session, host, port, 0);
}

static void release_connection(const wchar_t *host, INTERNET_PORT port, HINTERNET hConn, int healthy) {
    if (!hConn) return;
    if (!healthy || wcslen(host) >= 255) {
        WinHttpCloseHandle(hConn);
        return;
    }
    EnterCriticalSection(&g_pool_cs);
    int slot = -1;
    ULONGLONG oldest = (ULONGLONG)-1;
    for (int i = 0; i < CONN_CACHE_SIZE; i++) {
        if (!g_pool[i].hConn) { slot = i; break; }
        if (g_pool[i].last_used < oldest) { oldest = g_pool[i].last_used; slot = i; }
    }
    if (slot >= 0) {
        if (g_pool[slot].hConn) WinHttpCloseHandle(g_pool[slot].hConn);
        wcsncpy(g_pool[slot].host, host, 255);
        g_pool[slot].host[255] = 0;
        g_pool[slot].port = port;
        g_pool[slot].hConn = hConn;
        g_pool[slot].last_used = GetTickCount64();
    } else {
        WinHttpCloseHandle(hConn);
    }
    LeaveCriticalSection(&g_pool_cs);
}

/* ---- URL & redirect resolution ------------------------------------------ */

static int parse_url_parts(const char *url, int *is_https, wchar_t *host, size_t host_cap,
                           INTERNET_PORT *port, wchar_t **path_out) {
    wchar_t *wurl = utf8_to_wide(url, strlen(url));
    if (!wurl) return 0;
    URL_COMPONENTSW uc;
    memset(&uc, 0, sizeof(uc));
    uc.dwStructSize = sizeof(uc);
    wchar_t scheme[16] = {0};
    uc.lpszScheme = scheme;
    uc.dwSchemeLength = 16;
    uc.lpszHostName = host;
    uc.dwHostNameLength = (DWORD)host_cap;
    size_t ulen = wcslen(wurl);
    wchar_t *path_buf = (wchar_t *)calloc(ulen + 4, sizeof(wchar_t));
    wchar_t *extra_buf = (wchar_t *)calloc(ulen + 4, sizeof(wchar_t));
    if (!path_buf || !extra_buf) {
        free(wurl); free(path_buf); free(extra_buf);
        return 0;
    }
    uc.lpszUrlPath = path_buf;
    uc.dwUrlPathLength = (DWORD)(ulen + 3);
    uc.lpszExtraInfo = extra_buf;
    uc.dwExtraInfoLength = (DWORD)(ulen + 3);

    BOOL ok = WinHttpCrackUrl(wurl, 0, 0, &uc);
    free(wurl);
    if (!ok || !host[0]) {
        free(path_buf); free(extra_buf);
        return 0;
    }
    if (uc.nScheme != INTERNET_SCHEME_HTTP && uc.nScheme != INTERNET_SCHEME_HTTPS) {
        free(path_buf); free(extra_buf);
        return 0;
    }
    *is_https = (uc.nScheme == INTERNET_SCHEME_HTTPS) ? 1 : 0;
    *port = uc.nPort ? uc.nPort : (*is_https ? INTERNET_DEFAULT_HTTPS_PORT : INTERNET_DEFAULT_HTTP_PORT);

    size_t plen = wcslen(path_buf), elen = wcslen(extra_buf);
    wchar_t *full = (wchar_t *)malloc((plen + elen + 4) * sizeof(wchar_t));
    if (!full) { free(path_buf); free(extra_buf); return 0; }
    if (plen == 0) {
        full[0] = L'/';
        memcpy(full + 1, extra_buf, (elen + 1) * sizeof(wchar_t));
    } else {
        memcpy(full, path_buf, plen * sizeof(wchar_t));
        memcpy(full + plen, extra_buf, (elen + 1) * sizeof(wchar_t));
    }
    free(path_buf);
    free(extra_buf);
    *path_out = full;
    return 1;
}

static char *resolve_redirect(const char *base_url, const char *location) {
    if (!location || !*location) return NULL;
    if (_strnicmp(location, "http://", 7) == 0 || _strnicmp(location, "https://", 8) == 0) {
        return _strdup(location);
    }
    if (strncmp(location, "//", 2) == 0) {
        const char *scheme = (_strnicmp(base_url, "https://", 8) == 0) ? "https:" : "http:";
        size_t n = strlen(scheme) + strlen(location) + 1;
        char *out = (char *)malloc(n);
        if (out) snprintf(out, n, "%s%s", scheme, location);
        return out;
    }
    /* Reject non-HTTP(S) absolute schemes like file:, javascript:, etc. */
    const char *colon = strchr(location, ':');
    const char *slash = strchr(location, '/');
    if (colon && (!slash || colon < slash)) return NULL;

    const char *scheme_end = strstr(base_url, "://");
    if (!scheme_end) return NULL;
    const char *auth_start = scheme_end + 3;
    const char *path_start = strchr(auth_start, '/');
    size_t origin_len = path_start ? (size_t)(path_start - base_url) : strlen(base_url);

    if (location[0] == '/') {
        size_t n = origin_len + strlen(location) + 1;
        char *out = (char *)malloc(n);
        if (out) {
            memcpy(out, base_url, origin_len);
            strcpy(out + origin_len, location);
        }
        return out;
    }
    /* Relative to current directory of base_url */
    const char *q = path_start ? strpbrk(path_start, "?#") : NULL;
    size_t base_end = q ? (size_t)(q - base_url) : strlen(base_url);
    const char *last_slash = NULL;
    if (path_start) {
        for (const char *p = path_start; p < base_url + base_end; p++) {
            if (*p == '/') last_slash = p;
        }
    }
    size_t prefix_len = last_slash ? (size_t)(last_slash - base_url + 1) : origin_len;
    size_t n = prefix_len + 1 + strlen(location) + 1;
    char *out = (char *)malloc(n);
    if (out) {
        memcpy(out, base_url, prefix_len);
        if (!last_slash) out[prefix_len++] = '/';
        strcpy(out + prefix_len, location);
    }
    return out;
}

static ClackString fail_json(const char *error) {
    Buf b = {0};
    buf_str(&b, "{\"ok\":false,\"status\":0,\"error\":");
    buf_json(&b, error, strlen(error));
    buf_str(&b, "}");
    ClackString out = clack_str_from_cstr(b.p ? b.p : "{\"ok\":false,\"error\":\"out_of_memory\"}");
    free(b.p);
    return out;
}

static const char *winhttp_err_name(DWORD err, char *buf, size_t cap) {
    switch (err) {
        case ERROR_WINHTTP_TIMEOUT: return "request timed out";
        case ERROR_WINHTTP_NAME_NOT_RESOLVED: return "could not resolve host";
        case ERROR_WINHTTP_CANNOT_CONNECT: return "could not connect to server";
        case ERROR_WINHTTP_CONNECTION_ERROR: return "connection error";
        case ERROR_WINHTTP_SECURE_FAILURE: return "TLS certificate verification failed";
        case ERROR_WINHTTP_INVALID_URL: return "invalid URL";
        case ERROR_WINHTTP_UNRECOGNIZED_SCHEME: return "unsupported URL scheme";
        default:
            snprintf(buf, cap, "winhttp error %lu", (unsigned long)err);
            return buf;
    }
}

static ClackString perform(Request *r) {
    InitOnceExecuteOnce(&g_http_once, winhttp_init_once, NULL, NULL);
    if (!g_session) return fail_json("winhttp_init_failed");

    ULONGLONG t0 = GetTickCount64();
    char *cur_url = _strdup(r->url);
    if (!cur_url) return fail_json("out_of_memory");
    char *cur_method = _strdup(r->method && *r->method ? r->method : "GET");
    if (!cur_method) { free(cur_url); return fail_json("out_of_memory"); }

    const char *send_body = r->body;
    size_t send_body_len = r->body_len;

    Buf headers_json = {0};
    Buf cookies_json = {0};
    Buf body_buf = {0};
    char *content_type = NULL;
    char *redirect_url = NULL;
    char err_msg[128] = {0};
    long status = 0;
    int ok = 0;
    int too_large = 0;

    long hops = 0;
    long max_hops = r->follow ? (r->max_redirects >= 0 ? r->max_redirects : 10) : 0;

    for (;;) {
        int is_https = 0;
        wchar_t host[256] = {0};
        INTERNET_PORT port = 0;
        wchar_t *wpath = NULL;
        if (!parse_url_parts(cur_url, &is_https, host, 256, &port, &wpath)) {
            snprintf(err_msg, sizeof err_msg, "unsupported or invalid URL");
            break;
        }

        int from_pool = 0;
        HINTERNET hConn = acquire_connection(host, port, &from_pool);
        if (!hConn) {
            free(wpath);
            winhttp_err_name(GetLastError(), err_msg, sizeof err_msg);
            break;
        }

        wchar_t *wmethod = utf8_to_wide(cur_method, strlen(cur_method));
        DWORD req_flags = is_https ? WINHTTP_FLAG_SECURE : 0;
        HINTERNET hReq = wmethod ? WinHttpOpenRequest(hConn, wmethod, wpath, NULL,
                                                      WINHTTP_NO_REFERER,
                                                      WINHTTP_DEFAULT_ACCEPT_TYPES,
                                                      req_flags) : NULL;
        free(wmethod);
        free(wpath);
        if (!hReq) {
            DWORD e = GetLastError();
            release_connection(host, port, hConn, 0);
            winhttp_err_name(e, err_msg, sizeof err_msg);
            break;
        }

        int timeout = (r->timeout_ms > 0 && r->timeout_ms < 600000) ? (int)r->timeout_ms : 30000;
        WinHttpSetTimeouts(hReq, timeout, timeout, timeout, timeout);

        /* Manual redirect handling for exact parity with libcurl redirect tracking. */
        DWORD redir_policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
        WinHttpSetOption(hReq, WINHTTP_OPTION_REDIRECT_POLICY, &redir_policy, sizeof(redir_policy));

        DWORD decomp = WINHTTP_DECOMPRESSION_FLAG_ALL;
        WinHttpSetOption(hReq, WINHTTP_OPTION_DECOMPRESSION, &decomp, sizeof(decomp));

        /* Apply User-Agent and custom request headers. */
        int has_ua = 0;
        for (HeaderNode *h = r->headers; h; h = h->next) {
            if (_stricmp(h->name, "User-Agent") == 0) has_ua = 1;
            Buf line = {0};
            buf_str(&line, h->name);
            buf_str(&line, ": ");
            buf_str(&line, h->value);
            buf_str(&line, "\r\n");
            if (!line.failed && line.p) {
                wchar_t *wh = utf8_to_wide(line.p, line.n);
                if (wh) {
                    WinHttpAddRequestHeaders(hReq, wh, (DWORD)-1,
                                             WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
                    free(wh);
                }
            }
            free(line.p);
        }
        if (!has_ua && r->ua && *r->ua) {
            Buf ua_line = {0};
            buf_str(&ua_line, "User-Agent: ");
            buf_str(&ua_line, r->ua);
            buf_str(&ua_line, "\r\n");
            if (!ua_line.failed && ua_line.p) {
                wchar_t *wua = utf8_to_wide(ua_line.p, ua_line.n);
                if (wua) {
                    WinHttpAddRequestHeaders(hReq, wua, (DWORD)-1,
                                             WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
                    free(wua);
                }
            }
            free(ua_line.p);
        }

        BOOL sent = WinHttpSendRequest(hReq,
                                       WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                                       (send_body && send_body_len > 0) ? (LPVOID)send_body : WINHTTP_NO_REQUEST_DATA,
                                       (DWORD)send_body_len,
                                       (DWORD)send_body_len, 0);
        if (!sent || !WinHttpReceiveResponse(hReq, NULL)) {
            DWORD e = GetLastError();
            WinHttpCloseHandle(hReq);
            release_connection(host, port, hConn, 0);
            if (from_pool && hops == 0) {
                /* Retry once on a fresh connection if pooled handle went stale. */
                continue;
            }
            winhttp_err_name(e, err_msg, sizeof err_msg);
            break;
        }

        DWORD dwStatus = 0, dwSize = sizeof(dwStatus);
        if (WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                WINHTTP_HEADER_NAME_BY_INDEX, &dwStatus, &dwSize, WINHTTP_NO_HEADER_INDEX)) {
            status = (long)dwStatus;
        }

        /* Reset per-hop headers & content_type; preserve cookies across redirect hops. */
        headers_json.n = 0;
        free(content_type);
        content_type = NULL;
        free(redirect_url);
        redirect_url = NULL;
        char *location = NULL;

        DWORD raw_bytes = 0;
        WinHttpQueryHeaders(hReq, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                            WINHTTP_HEADER_NAME_BY_INDEX, NULL, &raw_bytes, WINHTTP_NO_HEADER_INDEX);
        if (raw_bytes > 0) {
            wchar_t *wraw = (wchar_t *)malloc(raw_bytes + sizeof(wchar_t));
            if (wraw) {
                if (WinHttpQueryHeaders(hReq, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                                        WINHTTP_HEADER_NAME_BY_INDEX, wraw, &raw_bytes, WINHTTP_NO_HEADER_INDEX)) {
                    size_t wchars = raw_bytes / sizeof(wchar_t);
                    size_t ulen = 0;
                    char *raw = wide_to_utf8(wraw, wchars, &ulen);
                    if (raw) {
                        char *p = raw;
                        while (*p) {
                            char *eol = strstr(p, "\r\n");
                            size_t linelen = eol ? (size_t)(eol - p) : strlen(p);
                            if (linelen > 0 && strncmp(p, "HTTP/", 5) != 0) {
                                char *colon = (char *)memchr(p, ':', linelen);
                                if (colon) {
                                    size_t nlen = (size_t)(colon - p);
                                    const char *v = colon + 1;
                                    size_t vlen = linelen - nlen - 1;
                                    while (vlen && (*v == ' ' || *v == '\t')) { v++; vlen--; }
                                    if (headers_json.n) buf_str(&headers_json, ",");
                                    buf_str(&headers_json, "[");
                                    buf_json(&headers_json, p, nlen);
                                    buf_str(&headers_json, ",");
                                    buf_json(&headers_json, v, vlen);
                                    buf_str(&headers_json, "]");
                                    if (nlen == 10 && _strnicmp(p, "set-cookie", 10) == 0) {
                                        if (cookies_json.n) buf_str(&cookies_json, ",");
                                        buf_json(&cookies_json, v, vlen);
                                    } else if (nlen == 12 && _strnicmp(p, "content-type", 12) == 0) {
                                        free(content_type);
                                        content_type = (char *)malloc(vlen + 1);
                                        if (content_type) { memcpy(content_type, v, vlen); content_type[vlen] = 0; }
                                    } else if (nlen == 8 && _strnicmp(p, "location", 8) == 0) {
                                        free(location);
                                        location = (char *)malloc(vlen + 1);
                                        if (location) { memcpy(location, v, vlen); location[vlen] = 0; }
                                    }
                                }
                            }
                            if (!eol) break;
                            p = eol + 2;
                        }
                        free(raw);
                    }
                }
                free(wraw);
            }
        }

        int is_redir = (status == 301 || status == 302 || status == 303 || status == 307 || status == 308);
        if (is_redir && location && *location) {
            char *next = resolve_redirect(cur_url, location);
            free(location);
            location = NULL;
            if (!next) {
                WinHttpCloseHandle(hReq);
                release_connection(host, port, hConn, 0);
                snprintf(err_msg, sizeof err_msg, "redirect to unsupported URL scheme");
                break;
            }
            if (r->follow) {
                WinHttpCloseHandle(hReq);
                release_connection(host, port, hConn, 1);
                if (hops >= max_hops) {
                    free(next);
                    snprintf(err_msg, sizeof err_msg, "too many redirects");
                    break;
                }
                free(cur_url);
                cur_url = next;
                hops++;
                if (status == 303 || ((status == 301 || status == 302) && _stricmp(cur_method, "POST") == 0)) {
                    free(cur_method);
                    cur_method = _strdup("GET");
                    send_body = NULL;
                    send_body_len = 0;
                }
                continue;
            } else {
                redirect_url = next;
            }
        } else {
            free(location);
        }

        /* Read response body unless HEAD. */
        int read_err = 0;
        if (_stricmp(cur_method, "HEAD") != 0) {
            for (;;) {
                DWORD avail = 0;
                if (!WinHttpQueryDataAvailable(hReq, &avail)) {
                    winhttp_err_name(GetLastError(), err_msg, sizeof err_msg);
                    read_err = 1;
                    break;
                }
                if (avail == 0) break;
                if (r->max_body > 0 && body_buf.n + avail > (size_t)r->max_body) {
                    too_large = 1;
                    read_err = 1;
                    break;
                }
                char *chunk = (char *)malloc(avail);
                if (!chunk) { read_err = 1; snprintf(err_msg, sizeof err_msg, "out_of_memory"); break; }
                DWORD got = 0;
                BOOL rok = WinHttpReadData(hReq, chunk, avail, &got);
                if (!rok) {
                    free(chunk);
                    winhttp_err_name(GetLastError(), err_msg, sizeof err_msg);
                    read_err = 1;
                    break;
                }
                if (got > 0) buf_add(&body_buf, chunk, got);
                free(chunk);
                if (body_buf.failed) { read_err = 1; snprintf(err_msg, sizeof err_msg, "out_of_memory"); break; }
                if (got == 0) break;
            }
        }

        WinHttpCloseHandle(hReq);
        release_connection(host, port, hConn, !read_err);
        if (!read_err) ok = 1;
        break;
    }

    ULONGLONG elapsed_ms = GetTickCount64() - t0;
    if (ok) decode_body(&body_buf, content_type);

    const char *error = "";
    if (too_large) error = "response_body_too_large";
    else if (!ok) error = err_msg[0] ? err_msg : "http_request_failed";

    Buf out = {0};
    char num[96];
    buf_str(&out, ok ? "{\"ok\":true" : "{\"ok\":false");
    snprintf(num, sizeof num, ",\"status\":%ld,\"elapsed_ms\":%llu", status, (unsigned long long)elapsed_ms);
    buf_str(&out, num);
    buf_str(&out, ",\"final_url\":");
    buf_json(&out, cur_url, strlen(cur_url));
    buf_str(&out, ",\"redirect_url\":");
    buf_json(&out, redirect_url ? redirect_url : "", redirect_url ? strlen(redirect_url) : 0);
    buf_str(&out, ",\"content_type\":");
    buf_json(&out, content_type ? content_type : "", content_type ? strlen(content_type) : 0);
    buf_str(&out, ",\"headers\":[");
    if (headers_json.n) buf_add(&out, headers_json.p, headers_json.n);
    buf_str(&out, "],\"set_cookies\":[");
    if (cookies_json.n) buf_add(&out, cookies_json.p, cookies_json.n);
    buf_str(&out, "],\"body\":");
    buf_json(&out, body_buf.p ? body_buf.p : "", body_buf.n);
    buf_str(&out, ",\"error\":");
    buf_json(&out, error, strlen(error));
    buf_str(&out, "}");

    ClackString result = out.failed ? fail_json("out_of_memory") : clack_str_from_len(out.p, out.n);
    free(out.p);
    free(body_buf.p);
    free(headers_json.p);
    free(cookies_json.p);
    free(content_type);
    free(redirect_url);
    free(cur_url);
    free(cur_method);
    return result;
}

ClackString ck_http_request_json(ClackString req_json) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, req_json)) return fail_json("invalid_request_text");
    Request r = {0};
    r.follow = 1;
    r.max_redirects = 10;
    r.timeout_ms = 30000;
    r.max_body = 32L * 1024 * 1024;
    int parsed = parse_request(cs.p, &r);
    clack_cstr_free(cs.heap);

    ClackString out;
    if (!parsed) out = fail_json("invalid_request_json");
    else if (!r.url || !*r.url) out = fail_json("missing_url");
    else if (r.error) out = fail_json(r.error);
    else if (r.method && strpbrk(r.method, " \r\n")) out = fail_json("invalid_method");
    else out = perform(&r);

    free(r.url);
    free(r.method);
    free(r.body);
    free(r.ua);
    free_headers(r.headers);
    return out;
}

/* ---- private atomic file writer ----------------------------------------- */

static void normalize_slashes_w(wchar_t *p) {
    for (; p && *p; p++) if (*p == L'/') *p = L'\\';
}

int64_t ck_http_write_private(ClackString path, ClackString content) {
    ClackCStr p, d;
    if (!clack_cstr_open(&p, path)) return EINVAL;
    if (!clack_cstr_open(&d, content)) { clack_cstr_free(p.heap); return EINVAL; }

    wchar_t *wpath = utf8_to_wide(p.p, strlen(p.p));
    clack_cstr_free(p.heap);
    if (!wpath) { clack_cstr_free(d.heap); return ENOMEM; }
    normalize_slashes_w(wpath);

    /* Create missing parent directories. */
    size_t wlen = wcslen(wpath);
    wchar_t *dir = (wchar_t *)malloc((wlen + 1) * sizeof(wchar_t));
    if (!dir) { free(wpath); clack_cstr_free(d.heap); return ENOMEM; }
    memcpy(dir, wpath, (wlen + 1) * sizeof(wchar_t));
    size_t start = (wlen >= 3 && iswalpha(dir[0]) && dir[1] == L':' && dir[2] == L'\\') ? 3 : 0;
    for (size_t i = start; dir[i]; i++) {
        if (dir[i] != L'\\') continue;
        dir[i] = 0;
        if (dir[0]) CreateDirectoryW(dir, NULL);
        dir[i] = L'\\';
    }
    free(dir);

    wchar_t *wtmp = (wchar_t *)malloc((wlen + 48) * sizeof(wchar_t));
    if (!wtmp) { free(wpath); clack_cstr_free(d.heap); return ENOMEM; }
    swprintf(wtmp, wlen + 48, L"%ls.tmp.%lu.%llu",
             wpath, (unsigned long)GetCurrentProcessId(), (unsigned long long)GetTickCount64());

    int64_t rc = 0;
    HANDLE h = CreateFileW(wtmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) {
        rc = (int64_t)GetLastError();
        if (rc == 0) rc = EIO;
    } else {
        size_t total = strlen(d.p);
        size_t done = 0;
        while (done < total) {
            DWORD chunk = (total - done > 0x100000) ? 0x100000 : (DWORD)(total - done);
            DWORD wrote = 0;
            if (!WriteFile(h, d.p + done, chunk, &wrote, NULL) || wrote == 0) {
                rc = (int64_t)GetLastError();
                if (rc == 0) rc = EIO;
                break;
            }
            done += wrote;
        }
        if (!rc && !FlushFileBuffers(h)) rc = EIO;
        if (!CloseHandle(h) && !rc) rc = EIO;
        if (!rc && !MoveFileExW(wtmp, wpath, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
            rc = (int64_t)GetLastError();
            if (rc == 0) rc = EIO;
        }
        if (rc) DeleteFileW(wtmp);
    }

    free(wtmp);
    free(wpath);
    clack_cstr_free(d.heap);
    return rc;
}
