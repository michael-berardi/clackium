/* HTTP(S) client on the libcurl easy interface, plus a private-file writer.
 * Certificate and host name verification are always on; no option turns them off. */
#include "clack_rt.h"
#include <curl/curl.h>
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#else
#include <iconv.h>
#endif
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

/* ---- growable buffer ---------------------------------------------------- */

typedef struct { char *p; size_t n, cap; int failed; } Buf;

static void buf_add(Buf *b, const char *s, size_t n) {
    if (b->failed) return;
    if (b->n + n + 1 > b->cap) {
        size_t cap = b->cap ? b->cap : 256;
        while (cap < b->n + n + 1) cap *= 2;
        char *p = realloc(b->p, cap);
        if (!p) { b->failed = 1; return; }
        b->p = p;
        b->cap = cap;
    }
    memcpy(b->p + b->n, s, n);
    b->n += n;
    b->p[b->n] = 0;
}

static void buf_str(Buf *b, const char *s) { buf_add(b, s, strlen(s)); }

/* Length of the valid UTF-8 sequence at s, or 0. */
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

/* Append a JSON string literal; bytes that are not UTF-8 become U+FFFD. */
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

/* Extract a bounded encoding label, not arbitrary conversion options. */
static int declared_charset(const char *s, size_t n, char *label, size_t cap) {
    for (size_t i = 0; i + 8 <= n; i++) {
        if (i && !isspace((unsigned char)s[i-1]) && !strchr(";\"'", s[i-1])) continue;
        if (strncasecmp(s + i, "charset", 7)) continue;
        size_t a = i + 7;
        while (a < n && isspace((unsigned char)s[a])) a++;
        if (a >= n || s[a++] != '=') continue;
        while (a < n && (s[a] == '"' || s[a] == '\'' || isspace((unsigned char)s[a]))) a++;
        size_t b = a;
        while (b < n && !isspace((unsigned char)s[b]) && !strchr("\"'; />", s[b])) {
            if (!isalnum((unsigned char)s[b]) && !strchr("-_.:", s[b])) return -1;
            b++;
        }
        if (b == a || b - a >= cap) return -1;
        memcpy(label, s + a, b - a);
        label[b - a] = 0;
        return 1;
    }
    return 0;
}

static int valid_utf8(const char *s, size_t n) {
    for (size_t i = 0; i < n;) {
        size_t len = utf8_len((const unsigned char *)s + i, n - i);
        if (!len) return 0;
        i += len;
    }
    return 1;
}

static const char *transcode(Buf *body, const char *label, Buf *out) {
#ifdef __APPLE__
    CFStringRef name = CFStringCreateWithCString(NULL, label, kCFStringEncodingASCII);
    if (!name) return "unsupported_charset";
    CFStringEncoding encoding = CFStringConvertIANACharSetNameToEncoding(name);
    CFRelease(name);
    if (encoding == kCFStringEncodingInvalidId) return "unsupported_charset";
    CFStringRef text = CFStringCreateWithBytes(NULL, (const UInt8 *)body->p, body->n, encoding, true);
    if (!text) return "invalid_charset_data";
    CFIndex length = CFStringGetLength(text), bytes = 0;
    CFRange range = CFRangeMake(0, length);
    CFIndex converted = CFStringGetBytes(text, range, kCFStringEncodingUTF8, 0, false, NULL, 0, &bytes);
    if (converted != length) { CFRelease(text); return "invalid_charset_data"; }
    out->cap = (size_t)bytes + 1;
    out->p = malloc(out->cap);
    if (!out->p) { CFRelease(text); return "out_of_memory"; }
    converted = CFStringGetBytes(text, range, kCFStringEncodingUTF8, 0, false, (UInt8 *)out->p, bytes, &bytes);
    CFRelease(text);
    if (converted != length) return "invalid_charset_data";
    out->p[bytes] = 0;
    out->n = (size_t)bytes;
#else
    iconv_t cd = iconv_open("UTF-8", label);
    if (cd == (iconv_t)-1) return "unsupported_charset";
    char *src = body->p;
    size_t left = body->n;
    while (left) {
        char buffer[16384], *dest = buffer;
        size_t space = sizeof buffer;
        size_t rc = iconv(cd, &src, &left, &dest, &space);
        if (rc == (size_t)-1 && errno != E2BIG) { iconv_close(cd); return "invalid_charset_data"; }
        buf_add(out, buffer, sizeof buffer - space);
        if (out->failed) { iconv_close(cd); return "out_of_memory"; }
    }
    iconv_close(cd);
#endif
    return NULL;
}

/* Only inspect real meta attributes. Skip comments and quoted attribute
 * values, including embedded markup on unrelated tags. */
static int html_charset(const char *s, size_t n, char *label, size_t cap) {
    static const char *const raw_tags[] = {
        "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", NULL
    };
    const char *raw = NULL;
    size_t raw_len = 0;
    for (size_t i = 0; i < n;) {
        if (s[i++] != '<') continue;
        if (raw) {
            if (i + 1 + raw_len >= n || s[i] != '/' || strncasecmp(s + i + 1, raw, raw_len)) continue;
            unsigned char end = s[i + 1 + raw_len];
            if (end != '>' && end != '/' && !isspace(end)) continue;
            raw = NULL;
        }
        if (i + 3 <= n && !memcmp(s + i, "!--", 3)) {
            i += 3;
            while (i + 3 <= n && memcmp(s + i, "-->", 3)) i++;
            i += 3;
            continue;
        }
        if (i >= n || (!isalpha((unsigned char)s[i]) && !strchr("!/?", s[i]))) continue;
        size_t tag = i;
        while (i < n && !isspace((unsigned char)s[i]) && s[i] != '>' && s[i] != '/') i++;
        for (size_t k = 0; raw_tags[k]; k++) {
            if (i - tag == strlen(raw_tags[k]) && !strncasecmp(s + tag, raw_tags[k], i - tag)) {
                raw = raw_tags[k];
                raw_len = i - tag;
                break;
            }
        }
        int meta = i - tag == 4 && !strncasecmp(s + tag, "meta", 4);
        int pragma = 0, content = 0;
        while (i < n && s[i] != '>') {
            if (isspace((unsigned char)s[i]) || s[i] == '/') { i++; continue; }
            size_t key = i;
            while (i < n && !isspace((unsigned char)s[i]) && s[i] != '=' && s[i] != '>' && s[i] != '/') i++;
            size_t len = i - key;
            while (i < n && isspace((unsigned char)s[i])) i++;
            if (i >= n || s[i] != '=') continue;
            i++;
            while (i < n && isspace((unsigned char)s[i])) i++;
            char quote = i < n && (s[i] == '\'' || s[i] == '"') ? s[i++] : 0;
            size_t val = i;
            while (i < n && (quote ? s[i] != quote : !isspace((unsigned char)s[i]) && s[i] != '>')) i++;
            size_t size = i - val;
            if (quote && i < n) i++;
            if (!meta) continue;
            if (len == 7 && !strncasecmp(s + key, "charset", 7)) return declared_charset(s + key, i - key, label, cap);
            if (len == 10 && !strncasecmp(s + key, "http-equiv", 10)) pragma = size == 12 && !strncasecmp(s + val, "content-type", 12);
            if (len == 7 && !strncasecmp(s + key, "content", 7)) content = declared_charset(s + val, size, label, cap);
        }
        if (pragma && content) return content;
    }
    return 0;
}

/* HTTP charset outranks the early HTML meta declaration. Never serialize a
 * failed conversion through buf_json's replacement-character fallback. */
static const char *decode_body(Buf *body, const char *ctype) {
    if (!body->n) return NULL;
    char label[80];
    int found = ctype ? declared_charset(ctype, strlen(ctype), label, sizeof label) : 0;
    if (!found && (!ctype || !strncasecmp(ctype, "text/html", 9) || !strncasecmp(ctype, "application/xhtml+xml", 21))) {
        size_t head = body->n < 4096 ? body->n : 4096;
        found = html_charset(body->p, head, label, sizeof label);
    }
    if (!found) return NULL;
    if (found < 0) return "unsupported_charset";
    if (!strcasecmp(label, "utf-8") || !strcasecmp(label, "utf8"))
        return valid_utf8(body->p, body->n) ? NULL : "invalid_charset_data";
    static const char *western[] = {"iso-8859-1", "iso8859-1", "latin1", "windows-1252", "cp1252", "us-ascii"};
    for (size_t i = 0; i < sizeof western / sizeof *western; i++) {
        if (strcasecmp(label, western[i])) continue;
        /* Keep the existing tolerance for UTF-8 served with a Western default. */
        if (valid_utf8(body->p, body->n)) return NULL;
        strcpy(label, "windows-1252");
        break;
    }
    Buf out = {0};
    const char *error = transcode(body, label, &out);
    if (error) { free(out.p); return error; }
    free(body->p);
    *body = out;
    return NULL;
}

/* ---- minimal JSON reader for the request object ------------------------- */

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

/* Returns a malloc'd string and its length, or NULL. */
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
    while (*j->p && !strchr(",}] \t\r\n", *j->p)) j->p++; /* fraction or exponent */
    return v;
}

static int js_bool(Json *j, int fallback) {
    js_ws(j);
    if (!strncmp(j->p, "true", 4)) { j->p += 4; return 1; }
    if (!strncmp(j->p, "false", 5)) { j->p += 5; return 0; }
    js_skip(j);
    return fallback;
}

/* ---- request ------------------------------------------------------------ */

typedef struct {
    char *url, *method, *body, *ua;
    size_t body_len;
    long timeout_ms, max_redirects, max_body;
    int follow;
    struct curl_slist *headers;
    const char *error;
} Request;

static void add_header(Request *r, const char *name, const char *value) {
    if (!*name || strpbrk(name, "\r\n:") || strpbrk(value, "\r\n")) {
        r->error = "invalid_header";
        return;
    }
    Buf line = {0};
    buf_str(&line, name);
    /* "Name;" is how libcurl sends a header with an empty value. */
    if (*value) { buf_str(&line, ": "); buf_str(&line, value); }
    else buf_str(&line, ";");
    struct curl_slist *next = line.failed ? NULL : curl_slist_append(r->headers, line.p);
    if (next) r->headers = next; else r->error = "out_of_memory";
    free(line.p);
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

/* ---- response ----------------------------------------------------------- */

typedef struct {
    Buf body, headers, cookies;
    long max_body;
    int too_large;
} Response;

static size_t on_body(char *data, size_t size, size_t n, void *user) {
    Response *r = user;
    size_t len = size * n;
    if (r->max_body > 0 && r->body.n + len > (size_t)r->max_body) { r->too_large = 1; return 0; }
    buf_add(&r->body, data, len);
    return r->body.failed ? 0 : len;
}

static size_t on_header(char *data, size_t size, size_t n, void *user) {
    Response *r = user;
    size_t len = size * n, end = len;
    while (end && (data[end - 1] == '\r' || data[end - 1] == '\n')) end--;
    if (end >= 5 && !strncmp(data, "HTTP/", 5)) {
        /* A new response (redirect or 1xx): keep only the last header block. */
        r->headers.n = 0;
        return len;
    }
    const char *colon = memchr(data, ':', end);
    if (!colon) return len;
    size_t name = (size_t)(colon - data);
    const char *v = colon + 1;
    size_t vlen = end - name - 1;
    while (vlen && (*v == ' ' || *v == '\t')) { v++; vlen--; }
    if (r->headers.n) buf_str(&r->headers, ",");
    buf_str(&r->headers, "[");
    buf_json(&r->headers, data, name);
    buf_str(&r->headers, ",");
    buf_json(&r->headers, v, vlen);
    buf_str(&r->headers, "]");
    if (name == 10 && !strncasecmp(data, "set-cookie", 10)) {
        if (r->cookies.n) buf_str(&r->cookies, ",");
        buf_json(&r->cookies, v, vlen);
    }
    return r->headers.failed || r->cookies.failed ? 0 : len;
}

static pthread_once_t curl_once = PTHREAD_ONCE_INIT;
static CURLSH *curl_share = NULL;
static pthread_mutex_t curl_share_locks[CURL_LOCK_DATA_LAST];
static pthread_key_t curl_easy_key;
static int curl_easy_key_ok = 0;

static void curl_share_lock(CURL *handle, curl_lock_data data, curl_lock_access access, void *userptr) {
    (void)handle; (void)access; (void)userptr;
    if ((int)data >= 0 && data < CURL_LOCK_DATA_LAST) pthread_mutex_lock(&curl_share_locks[data]);
}

static void curl_share_unlock(CURL *handle, curl_lock_data data, void *userptr) {
    (void)handle; (void)userptr;
    if ((int)data >= 0 && data < CURL_LOCK_DATA_LAST) pthread_mutex_unlock(&curl_share_locks[data]);
}

static void curl_easy_dtor(void *ptr) {
    if (ptr) curl_easy_cleanup((CURL *)ptr);
}

static void curl_init_once(void) {
    curl_global_init(CURL_GLOBAL_DEFAULT);
    for (int i = 0; i < CURL_LOCK_DATA_LAST; i++) {
        pthread_mutex_init(&curl_share_locks[i], NULL);
    }
    curl_share = curl_share_init();
    if (curl_share) {
        curl_share_setopt(curl_share, CURLSHOPT_LOCKFUNC, curl_share_lock);
        curl_share_setopt(curl_share, CURLSHOPT_UNLOCKFUNC, curl_share_unlock);
        curl_share_setopt(curl_share, CURLSHOPT_SHARE, CURL_LOCK_DATA_DNS);
        curl_share_setopt(curl_share, CURLSHOPT_SHARE, CURL_LOCK_DATA_SSL_SESSION);
    }
    if (pthread_key_create(&curl_easy_key, curl_easy_dtor) == 0) {
        curl_easy_key_ok = 1;
    }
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

static ClackString perform(Request *r) {
    pthread_once(&curl_once, curl_init_once);
    CURL *c = curl_easy_key_ok ? (CURL *)pthread_getspecific(curl_easy_key) : NULL;
    int reused = (c != NULL);
    if (!c) {
        c = curl_easy_init();
        if (!c) return fail_json("curl_init_failed");
        if (curl_easy_key_ok && pthread_setspecific(curl_easy_key, c) == 0) reused = 1;
    }
    curl_easy_reset(c);
    if (curl_share) curl_easy_setopt(c, CURLOPT_SHARE, curl_share);
    curl_easy_setopt(c, CURLOPT_DNS_CACHE_TIMEOUT, 300L);
    curl_easy_setopt(c, CURLOPT_MAXCONNECTS, 16L);
    Response res = {0};
    res.max_body = r->max_body;
    char errbuf[CURL_ERROR_SIZE] = {0};

    curl_easy_setopt(c, CURLOPT_URL, r->url);
#if LIBCURL_VERSION_NUM >= 0x075500
    curl_easy_setopt(c, CURLOPT_PROTOCOLS_STR, "http,https");
    curl_easy_setopt(c, CURLOPT_REDIR_PROTOCOLS_STR, "http,https");
#else
    curl_easy_setopt(c, CURLOPT_PROTOCOLS, (long)(CURLPROTO_HTTP | CURLPROTO_HTTPS));
    curl_easy_setopt(c, CURLOPT_REDIR_PROTOCOLS, (long)(CURLPROTO_HTTP | CURLPROTO_HTTPS));
#endif
    curl_easy_setopt(c, CURLOPT_SSL_VERIFYPEER, 1L);
    curl_easy_setopt(c, CURLOPT_SSL_VERIFYHOST, 2L);
    curl_easy_setopt(c, CURLOPT_SSLVERSION, (long)CURL_SSLVERSION_TLSv1_2);
    curl_easy_setopt(c, CURLOPT_HTTP_VERSION, (long)CURL_HTTP_VERSION_2TLS);
    curl_easy_setopt(c, CURLOPT_ACCEPT_ENCODING, "");
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(c, CURLOPT_ERRORBUFFER, errbuf);
    curl_easy_setopt(c, CURLOPT_TIMEOUT_MS, r->timeout_ms > 0 ? r->timeout_ms : 30000L);
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, r->follow ? 1L : 0L);
    curl_easy_setopt(c, CURLOPT_MAXREDIRS, r->max_redirects);
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, on_body);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &res);
    curl_easy_setopt(c, CURLOPT_HEADERFUNCTION, on_header);
    curl_easy_setopt(c, CURLOPT_HEADERDATA, &res);
    if (r->ua && *r->ua) curl_easy_setopt(c, CURLOPT_USERAGENT, r->ua);
    if (r->headers) curl_easy_setopt(c, CURLOPT_HTTPHEADER, r->headers);

    const char *method = r->method && *r->method ? r->method : "GET";
    if (!strcasecmp(method, "HEAD")) {
        curl_easy_setopt(c, CURLOPT_NOBODY, 1L);
    } else if (r->body_len || !strcasecmp(method, "POST") || !strcasecmp(method, "PUT") ||
               !strcasecmp(method, "PATCH")) {
        curl_easy_setopt(c, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)r->body_len);
        curl_easy_setopt(c, CURLOPT_POSTFIELDS, r->body ? r->body : "");
        if (strcasecmp(method, "POST")) curl_easy_setopt(c, CURLOPT_CUSTOMREQUEST, method);
    } else if (strcasecmp(method, "GET")) {
        curl_easy_setopt(c, CURLOPT_CUSTOMREQUEST, method);
    }

    CURLcode code = curl_easy_perform(c);

    long status = 0;
    char *final_url = NULL, *ctype = NULL, *next_url = NULL;
    double seconds = 0;
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &status);
    curl_easy_getinfo(c, CURLINFO_EFFECTIVE_URL, &final_url);
    curl_easy_getinfo(c, CURLINFO_CONTENT_TYPE, &ctype);
    curl_easy_getinfo(c, CURLINFO_REDIRECT_URL, &next_url);
    curl_easy_getinfo(c, CURLINFO_TOTAL_TIME, &seconds);

    const char *error = "";
    if (res.too_large) error = "response_body_too_large";
    else if (code != CURLE_OK) error = *errbuf ? errbuf : curl_easy_strerror(code);
    else {
        const char *decode_error = decode_body(&res.body, ctype);
        if (decode_error) { error = decode_error; res.body.n = 0; }
    }

    Buf out = {0};
    char num[96];
    buf_str(&out, !*error ? "{\"ok\":true" : "{\"ok\":false");
    snprintf(num, sizeof num, ",\"status\":%ld,\"elapsed_ms\":%ld", status, (long)(seconds * 1000.0));
    buf_str(&out, num);
    buf_str(&out, ",\"final_url\":");
    buf_json(&out, final_url ? final_url : r->url, strlen(final_url ? final_url : r->url));
    buf_str(&out, ",\"redirect_url\":");
    buf_json(&out, next_url ? next_url : "", next_url ? strlen(next_url) : 0);
    buf_str(&out, ",\"content_type\":");
    buf_json(&out, ctype ? ctype : "", ctype ? strlen(ctype) : 0);
    buf_str(&out, ",\"headers\":[");
    if (res.headers.n) buf_add(&out, res.headers.p, res.headers.n);
    buf_str(&out, "],\"set_cookies\":[");
    if (res.cookies.n) buf_add(&out, res.cookies.p, res.cookies.n);
    buf_str(&out, "],\"body\":");
    buf_json(&out, res.body.p ? res.body.p : "", res.body.n);
    buf_str(&out, ",\"error\":");
    buf_json(&out, error, strlen(error));
    buf_str(&out, "}");

    ClackString result = out.failed ? fail_json("out_of_memory") : clack_str_from_len(out.p, out.n);
    free(out.p);
    free(res.body.p);
    free(res.headers.p);
    free(res.cookies.p);
    if (reused) curl_easy_reset(c);
    else curl_easy_cleanup(c);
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
    curl_slist_free_all(r.headers);
    return out;
}

/* ---- private files ------------------------------------------------------ */

/* Atomically replace `path` with `content`, readable by the owner only.
 * Missing parent directories are created with mode 0700.
 * Returns 0, or the errno value of the step that failed. */
int64_t ck_http_write_private(ClackString path, ClackString content) {
    ClackCStr p, d;
    if (!clack_cstr_open(&p, path)) return EINVAL;
    if (!clack_cstr_open(&d, content)) { clack_cstr_free(p.heap); return EINVAL; }
    int rc = 0;
    size_t plen = strlen(p.p);
    char *tmp = malloc(plen + 16);
    if (!tmp) rc = ENOMEM;
    if (!rc) {
        memcpy(tmp, p.p, plen + 1);
        for (char *s = tmp + 1; *s; s++) {
            if (*s != '/') continue;
            *s = 0;
            if (mkdir(tmp, 0700) != 0 && errno != EEXIST) rc = errno;
            *s = '/';
            if (rc) break;
        }
    }
    if (!rc) {
        memcpy(tmp + plen, ".XXXXXX", 8);
        int fd = mkstemp(tmp); /* mode 0600 */
        if (fd < 0) rc = errno;
        else {
            const char *s = d.p;
            size_t left = strlen(d.p);
            while (left && !rc) {
                ssize_t w = write(fd, s, left);
                if (w < 0) { if (errno != EINTR) rc = errno; }
                else { s += w; left -= (size_t)w; }
            }
            if (!rc && fchmod(fd, 0600) != 0) rc = errno;
            if (!rc && fsync(fd) != 0) rc = errno;
            if (close(fd) != 0 && !rc) rc = errno;
            if (!rc && rename(tmp, p.p) != 0) rc = errno;
            if (rc) unlink(tmp);
        }
    }
    free(tmp);
    clack_cstr_free(p.heap);
    clack_cstr_free(d.heap);
    return rc;
}
