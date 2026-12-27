/* Headless WebKitGTK 4.1 engine (WebKitGTK 2.40 or newer). The view lives in a
 * GtkOffscreenWindow and is never mapped on screen. GTK still needs a display
 * server; on a machine without one, run under a virtual display.
 * TLS errors keep WebKit's default policy: the load fails.
 * Build flags: pkg-config webkit2gtk-4.1 */
#include <gtk/gtk.h>
#include <glib/gstdio.h>
#include <webkit2/webkit2.h>
#include <jsc/jsc.h>
#include <stdlib.h>
#include <string.h>
#define CK_WANT_PAGE_SCRIPTS
#include "clackium_platform.h"

#define CK_WORLD "ck"
#define CK_MAX_LOG 2000
#define CK_MAX_PIXELS 30000

typedef struct {
    WebKitWebContext *ctx;
    WebKitUserContentManager *ucm;
    WebKitWebView *web;
    GtkWidget *window;
    GPtrArray *console, *network; /* JSON objects as text */
    gboolean load_done;
    char *load_error;
    int status;
    double width, height, dpr, timeout_ms;
} CkSession;

static GHashTable *ck_sessions;
static int64_t ck_next_id = 1;

/* ---- JSON ---- */

static void put_string(GString *g, const char *s) {
    g_string_append_c(g, '"');
    for (const unsigned char *p = (const unsigned char *)(s ? s : ""); *p; p++) {
        if (*p == '"' || *p == '\\') g_string_append_printf(g, "\\%c", *p);
        else if (*p < 0x20) g_string_append_printf(g, "\\u%04x", *p);
        else g_string_append_c(g, (char)*p);
    }
    g_string_append_c(g, '"');
}
static void put_key(GString *g, const char *key) {
    if (g->len && g->str[g->len - 1] != '{') g_string_append_c(g, ',');
    put_string(g, key);
    g_string_append_c(g, ':');
}
static void put_field(GString *g, const char *key, const char *value) {
    put_key(g, key);
    put_string(g, value);
}
static void put_raw(GString *g, const char *key, const char *json) {
    put_key(g, key);
    g_string_append(g, json ? json : "null");
}
static char *error_json(const char *msg) {
    GString *g = g_string_new("{");
    put_raw(g, "ok", "false");
    put_field(g, "error", msg);
    g_string_append_c(g, '}');
    char *out = strdup(g->str);
    g_string_free(g, TRUE);
    return out;
}

/* A request object, or NULL. The value keeps its JSC context alive. */
static JSCValue *parse_object(const char *json) {
    JSCContext *c = jsc_context_new();
    JSCValue *v = json ? jsc_value_new_from_json(c, json) : NULL;
    if (v && (!jsc_value_is_object(v) || jsc_value_is_array(v))) g_clear_object(&v);
    g_object_unref(c);
    return v;
}
static char *get_str(JSCValue *o, const char *k) {
    JSCValue *v = jsc_value_object_get_property(o, k);
    char *s = (jsc_value_is_string(v) || jsc_value_is_number(v)) ? jsc_value_to_string(v) : g_strdup("");
    g_object_unref(v);
    return s;
}
static double get_num(JSCValue *o, const char *k, double dflt) {
    JSCValue *v = jsc_value_object_get_property(o, k);
    double d = (jsc_value_is_number(v) || jsc_value_is_boolean(v)) ? jsc_value_to_double(v) : dflt;
    g_object_unref(v);
    return d;
}
static gboolean get_flag(JSCValue *o, const char *k, gboolean dflt) { return get_num(o, k, dflt) != 0; }
static gboolean has_string(JSCValue *o, const char *k) {
    JSCValue *v = jsc_value_object_get_property(o, k);
    gboolean r = jsc_value_is_string(v);
    g_object_unref(v);
    return r;
}

/* ---- main loop ---- */

static gint64 after_ms(double ms) { return g_get_monotonic_time() + (gint64)(ms * 1000); }
static void spin(void) {
    while (g_main_context_iteration(NULL, FALSE)) {}
    g_usleep(2000);
}
static void sleep_ms(double ms) {
    gint64 end = after_ms(ms);
    while (g_get_monotonic_time() < end) spin();
}

/* One pending async result. A waiter that gives up leaves it for the callback to free. */
typedef struct {
    gboolean done, abandoned;
    GAsyncResult *result;
} Wait;

static void on_ready(GObject *source, GAsyncResult *result, gpointer data) {
    (void)source;
    Wait *w = data;
    if (w->abandoned) { g_free(w); return; }
    w->result = g_object_ref(result);
    w->done = TRUE;
}
/* Returns the result (caller unrefs and frees w) or NULL after a timeout. */
static GAsyncResult *await(Wait *w, gint64 deadline) {
    while (!w->done && g_get_monotonic_time() < deadline) spin();
    if (!w->done) { w->abandoned = TRUE; return NULL; }
    GAsyncResult *r = w->result;
    g_free(w);
    return r;
}

/* ---- session ---- */

static void on_load_changed(WebKitWebView *web, WebKitLoadEvent ev, gpointer data) {
    CkSession *s = data;
    if (ev != WEBKIT_LOAD_FINISHED) return;
    WebKitWebResource *res = webkit_web_view_get_main_resource(web);
    WebKitURIResponse *r = res ? webkit_web_resource_get_response(res) : NULL;
    if (r && webkit_uri_response_get_status_code(r)) s->status = (int)webkit_uri_response_get_status_code(r);
    s->load_done = TRUE;
}
static void set_load_error(CkSession *s, const char *msg) {
    g_free(s->load_error);
    s->load_error = g_strdup(msg);
}
static gboolean on_load_failed(WebKitWebView *web, WebKitLoadEvent ev, char *uri, GError *error, gpointer data) {
    (void)web; (void)ev; (void)uri;
    if (!g_error_matches(error, WEBKIT_NETWORK_ERROR, WEBKIT_NETWORK_ERROR_CANCELLED)) set_load_error(data, error->message);
    return FALSE;
}
static gboolean on_tls_failed(WebKitWebView *web, char *uri, GTlsCertificate *cert, GTlsCertificateFlags flags, gpointer data) {
    (void)web; (void)uri; (void)cert; (void)flags;
    set_load_error(data, "the server certificate is invalid");
    return FALSE;
}
static void on_crashed(WebKitWebView *web, WebKitWebProcessTerminationReason why, gpointer data) {
    (void)web; (void)why;
    set_load_error(data, "web content process terminated");
    ((CkSession *)data)->load_done = TRUE;
}
static GtkWidget *on_create(WebKitWebView *web, WebKitNavigationAction *action, gpointer data) {
    (void)data;
    webkit_web_view_load_request(web, webkit_navigation_action_get_request(action));
    return NULL;
}
static gboolean on_dialog(WebKitWebView *web, WebKitScriptDialog *dialog, gpointer data) {
    (void)web; (void)dialog; (void)data;
    return TRUE; /* dismiss: nobody is there to answer */
}
static void on_message(WebKitUserContentManager *ucm, WebKitJavascriptResult *res, gpointer data) {
    (void)ucm;
    CkSession *s = data;
    char *json = jsc_value_to_string(webkit_javascript_result_get_js_value(res));
    JSCValue *o = parse_object(json);
    if (o) {
        char *kind = get_str(o, "k");
        GPtrArray *log = strcmp(kind, "console") == 0 ? s->console : s->network;
        if (log->len < CK_MAX_LOG) g_ptr_array_add(log, g_strdup(json));
        g_free(kind);
        g_object_unref(o);
    }
    g_free(json);
}

static void resize(CkSession *s, double w, double h) {
    int pw = (int)(w * s->dpr + 0.5), ph = (int)(h * s->dpr + 0.5);
    gtk_widget_set_size_request(GTK_WIDGET(s->web), pw, ph);
    gtk_window_resize(GTK_WINDOW(s->window), pw, ph);
}

static void apply_viewport(CkSession *s, JSCValue *req) {
    s->width = CLAMP(get_num(req, "width", s->width), 1, 8192);
    s->height = CLAMP(get_num(req, "height", s->height), 1, 8192);
    s->dpr = CLAMP(get_num(req, "dpr", s->dpr), 0.5, 4);
    s->timeout_ms = MAX(get_num(req, "timeout_ms", s->timeout_ms), 1);
    /* Zoom by dpr in a view dpr times larger: same CSS viewport, sharper pixels. */
    webkit_web_view_set_zoom_level(s->web, s->dpr);
    resize(s, s->width, s->height);
    char *ua = get_str(req, "user_agent");
    if (*ua) webkit_settings_set_user_agent(webkit_web_view_get_settings(s->web), ua);
    g_free(ua);
}

static CkSession *session_new(void) {
    if (!gtk_init_check(NULL, NULL)) return NULL;
    CkSession *s = g_new0(CkSession, 1);
    s->width = 1280; s->height = 720; s->dpr = 1; s->timeout_ms = 15000;
    s->console = g_ptr_array_new_with_free_func(g_free);
    s->network = g_ptr_array_new_with_free_func(g_free);
    s->ctx = webkit_web_context_new_ephemeral();
    s->ucm = webkit_user_content_manager_new();
    g_signal_connect(s->ucm, "script-message-received::ck", G_CALLBACK(on_message), s);
    webkit_user_content_manager_register_script_message_handler(s->ucm, "ck");
    WebKitUserScript *hooks = webkit_user_script_new(CK_JS_HOOKS, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
        WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, NULL, NULL);
    webkit_user_content_manager_add_script(s->ucm, hooks);
    webkit_user_script_unref(hooks);
    s->web = WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "web-context", s->ctx, "user-content-manager", s->ucm, NULL));
    if (!ck_sound_wanted()) webkit_web_view_set_is_muted(s->web, TRUE);
    g_signal_connect(s->web, "load-changed", G_CALLBACK(on_load_changed), s);
    g_signal_connect(s->web, "load-failed", G_CALLBACK(on_load_failed), s);
    g_signal_connect(s->web, "load-failed-with-tls-errors", G_CALLBACK(on_tls_failed), s);
    g_signal_connect(s->web, "web-process-terminated", G_CALLBACK(on_crashed), s);
    g_signal_connect(s->web, "create", G_CALLBACK(on_create), s);
    g_signal_connect(s->web, "script-dialog", G_CALLBACK(on_dialog), s);
    s->window = gtk_offscreen_window_new();
    gtk_container_add(GTK_CONTAINER(s->window), GTK_WIDGET(s->web));
    resize(s, s->width, s->height);
    gtk_widget_show_all(s->window);
    return s;
}

static void session_free(gpointer p) {
    CkSession *s = p;
    g_signal_handlers_disconnect_by_data(s->web, s);
    g_signal_handlers_disconnect_by_data(s->ucm, s);
    gtk_widget_destroy(s->window);
    g_object_unref(s->ucm);
    g_object_unref(s->ctx);
    g_ptr_array_free(s->console, TRUE);
    g_ptr_array_free(s->network, TRUE);
    g_free(s->load_error);
    g_free(s);
}

/* ---- JavaScript ---- */

/* Run an async body that resolves to a JSON string or null. Returns that JSON
 * (g_free it) or NULL; *err gets a g_malloc'd reason on failure. */
static char *call_js(CkSession *s, const char *body, GVariant *args, const char *world, gint64 deadline, char **err) {
    Wait *w = g_new0(Wait, 1);
    webkit_web_view_call_async_javascript_function(s->web, body, -1, args, world, NULL, NULL, on_ready, w);
    GAsyncResult *r = await(w, deadline);
    if (!r) { if (err) *err = g_strdup("timeout"); return NULL; }
    GError *error = NULL;
    JSCValue *v = webkit_web_view_call_async_javascript_function_finish(s->web, r, &error);
    g_object_unref(r);
    char *out = NULL;
    if (v && jsc_value_is_string(v)) out = jsc_value_to_string(v);
    if (error) { if (err) *err = g_strdup(error->message); g_error_free(error); }
    if (v) g_object_unref(v);
    return out;
}
static char *helper(CkSession *s, const char *expr, GVariant *args, gint64 deadline, char **err) {
    char *body = g_strdup_printf("%s\nreturn JSON.stringify(window.__ckh.%s);", CK_JS_HELPERS, expr);
    char *out = call_js(s, body, args, CK_WORLD, deadline, err);
    g_free(body);
    return out;
}
static GVariant *one_arg(const char *name, const char *value) {
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&b, "{sv}", name, g_variant_new_string(value));
    return g_variant_builder_end(&b);
}
static gboolean wait_selector(CkSession *s, const char *target, gint64 deadline) {
    for (;;) {
        char *r = helper(s, "exists(t)", one_arg("t", target), deadline, NULL);
        gboolean found = r && strcmp(r, "true") == 0;
        g_free(r);
        if (found) return TRUE;
        if (g_get_monotonic_time() >= deadline) return FALSE;
        sleep_ms(25);
    }
}
static int js_syntax_ok(const char *script) {
    static JSCContext *ctx;
    if (!ctx) ctx = jsc_context_new();
    JSCException *ex = NULL;
    JSCCheckSyntaxResult r = jsc_context_check_syntax(ctx, script, -1, JSC_CHECK_SYNTAX_MODE_SCRIPT, "eval", 1, &ex);
    if (ex) g_object_unref(ex);
    jsc_context_clear_exception(ctx);
    return r == JSC_CHECK_SYNTAX_RESULT_SUCCESS;
}

/* Page source is compiled as a function body, never passed to eval, so a content
 * security policy without 'unsafe-eval' cannot block it. Syntax is checked first
 * (nothing runs), so the source executes exactly once. */
static int body_parses(const char *head, size_t n, const char *mid, const char *tail, const char *end) {
    size_t cap = n + strlen(mid) + strlen(tail) + strlen(end) + 32;
    char *t = malloc(cap);
    if (!t) return 0;
    snprintf(t, cap, "(async () => {\n%.*s%s%s%s\n})", (int)n, head, mid, tail, end);
    int ok = js_syntax_ok(t);
    free(t);
    return ok;
}

/* A malloc'd body returning the value of an expression, or of the last statement
 * when one can be split off; otherwise the source itself (explicit `return`). */
static char *eval_body(const char *src) {
    static const char open[] = "return await (\n", close[] = "\n);";
    size_t n = strlen(src);
    while (n && strchr(" \t\r\n;", src[n - 1])) n--;
    char *s = strndup(src, n), *out = NULL;
    if (!s) return NULL;
    size_t cap = strlen(src) + sizeof open + sizeof close + 2;
    if (body_parses("", 0, open, s, close)) {
        if ((out = malloc(cap))) snprintf(out, cap, "%s%s%s", open, s, close);
    }
    for (size_t i = n, tries = 0; !out && i-- > 1 && tries < 256;) {
        if (s[i] != ';' && s[i] != '\n') continue;
        const char *tail = s + i + 1;
        while (*tail && strchr(" \t\r\n", *tail)) tail++;
        /* A newline before these continues the statement instead of ending it. */
        if (!*tail || (s[i] == '\n' && strchr("([`+-/.*,?:&|=<>", *tail))) continue;
        tries++;
        if (body_parses(s, i + 1, "@", "", "")) continue; /* split inside a comment */
        if (!body_parses(s, i + 1, "\nreturn await (\n", tail, close)) continue;
        if ((out = malloc(cap))) snprintf(out, cap, "%.*s\n%s%s%s", (int)(i + 1), s, open, tail, close);
    }
    free(s);
    return out ? out : strdup(src);
}

static char *eval_page(CkSession *s, const char *src, gint64 deadline, char **err) {
    char *body = eval_body(src);
    if (!body) { if (err) *err = g_strdup("out of memory"); return NULL; }
    char *js = g_strdup_printf("const v = await (async () => {\n%s\n})(); const j = JSON.stringify(v); return j === undefined ? null : j;", body);
    free(body);
    char *out = call_js(s, js, NULL, NULL, deadline, err);
    g_free(js);
    return out;
}

/* ---- cookies ---- */

static void set_cookies(CkSession *s, JSCValue *req, gint64 deadline) {
    JSCValue *list = jsc_value_object_get_property(req, "cookies");
    if (jsc_value_is_array(list)) {
        WebKitCookieManager *mgr = webkit_web_context_get_cookie_manager(s->ctx);
        int n = (int)get_num(list, "length", 0);
        for (int i = 0; i < n; i++) {
            JSCValue *c = jsc_value_object_get_property_at_index(list, (guint)i);
            if (jsc_value_is_object(c)) {
                char *name = get_str(c, "name"), *value = get_str(c, "value"), *domain = get_str(c, "domain");
                char *path = get_str(c, "path"), *ss = get_str(c, "same_site");
                if (*name && *domain) {
                    SoupCookie *k = soup_cookie_new(name, value, domain, *path ? path : "/", -1);
                    gint64 expires = (gint64)get_num(c, "expires", 0);
                    if (expires > 0) {
                        GDateTime *t = g_date_time_new_from_unix_utc(expires);
                        if (t) { soup_cookie_set_expires(k, t); g_date_time_unref(t); }
                    }
                    soup_cookie_set_secure(k, get_flag(c, "secure", FALSE));
                    soup_cookie_set_http_only(k, get_flag(c, "http_only", FALSE));
                    if (g_ascii_strcasecmp(ss, "lax") == 0) soup_cookie_set_same_site_policy(k, SOUP_SAME_SITE_POLICY_LAX);
                    if (g_ascii_strcasecmp(ss, "strict") == 0) soup_cookie_set_same_site_policy(k, SOUP_SAME_SITE_POLICY_STRICT);
                    Wait *w = g_new0(Wait, 1);
                    webkit_cookie_manager_add_cookie(mgr, k, NULL, on_ready, w);
                    GAsyncResult *r = await(w, deadline);
                    if (r) g_object_unref(r);
                    soup_cookie_free(k);
                }
                g_free(name); g_free(value); g_free(domain); g_free(path); g_free(ss);
            }
            g_object_unref(c);
        }
    }
    g_object_unref(list);
}

/* All cookies (WebKitGTK 2.42+), else those of the current page. */
static char *cookies_json(CkSession *s, gint64 deadline) {
    WebKitCookieManager *mgr = webkit_web_context_get_cookie_manager(s->ctx);
    Wait *w = g_new0(Wait, 1);
#if WEBKIT_CHECK_VERSION(2, 42, 0)
    webkit_cookie_manager_get_all_cookies(mgr, NULL, on_ready, w);
#else
    const char *uri = webkit_web_view_get_uri(s->web);
    webkit_cookie_manager_get_cookies(mgr, uri ? uri : "about:blank", NULL, on_ready, w);
#endif
    GAsyncResult *r = await(w, deadline);
    GList *list = NULL;
    if (r) {
#if WEBKIT_CHECK_VERSION(2, 42, 0)
        list = webkit_cookie_manager_get_all_cookies_finish(mgr, r, NULL);
#else
        list = webkit_cookie_manager_get_cookies_finish(mgr, r, NULL);
#endif
        g_object_unref(r);
    }
    GString *g = g_string_new("[");
    for (GList *l = list; l; l = l->next) {
        SoupCookie *c = l->data;
        GDateTime *exp = soup_cookie_get_expires(c);
        SoupSameSitePolicy ss = soup_cookie_get_same_site_policy(c);
        if (l != list) g_string_append_c(g, ',');
        g_string_append_c(g, '{');
        put_field(g, "name", soup_cookie_get_name(c));
        put_field(g, "value", soup_cookie_get_value(c));
        put_field(g, "domain", soup_cookie_get_domain(c));
        put_field(g, "path", soup_cookie_get_path(c));
        put_key(g, "expires");
        g_string_append_printf(g, "%" G_GINT64_FORMAT, exp ? g_date_time_to_unix(exp) : (gint64)0);
        put_raw(g, "secure", soup_cookie_get_secure(c) ? "true" : "false");
        put_raw(g, "http_only", soup_cookie_get_http_only(c) ? "true" : "false");
        put_field(g, "same_site", ss == SOUP_SAME_SITE_POLICY_LAX ? "Lax" : ss == SOUP_SAME_SITE_POLICY_STRICT ? "Strict" : "");
        g_string_append_c(g, '}');
    }
    g_list_free_full(list, (GDestroyNotify)soup_cookie_free);
    g_string_append_c(g, ']');
    return g_string_free(g, FALSE);
}

/* ---- navigation and actions ---- */

static char *navigate(CkSession *s, JSCValue *req, gint64 deadline) {
    char *url = get_str(req, "url");
    gboolean has_html = has_string(req, "html");
    char *error = NULL;
    if (!*url && !has_html) { g_free(url); return NULL; }
    if (*url) {
        char *scheme = g_uri_parse_scheme(url);
        if (!scheme) error = g_strdup_printf("invalid url: %s", url);
        g_free(scheme);
    }
    if (!error) {
        g_ptr_array_set_size(s->console, 0);
        g_ptr_array_set_size(s->network, 0);
        s->load_done = FALSE;
        set_load_error(s, NULL);
        s->status = 0;
        if (has_html) {
            char *html = get_str(req, "html");
            s->status = 200;
            webkit_web_view_load_html(s->web, html, *url ? url : "about:blank");
            g_free(html);
        } else {
            WebKitURIRequest *r = webkit_uri_request_new(url);
            SoupMessageHeaders *h = webkit_uri_request_get_http_headers(r);
            JSCValue *headers = jsc_value_object_get_property(req, "headers");
            if (h && jsc_value_is_object(headers)) {
                char **keys = jsc_value_object_enumerate_properties(headers);
                for (char **k = keys; k && *k; k++) {
                    char *v = get_str(headers, *k);
                    soup_message_headers_replace(h, *k, v);
                    g_free(v);
                }
                g_strfreev(keys);
            }
            g_object_unref(headers);
            webkit_web_view_load_request(s->web, r);
            g_object_unref(r);
        }
        while (!s->load_done && g_get_monotonic_time() < deadline) spin();
        if (!s->load_done) {
            webkit_web_view_stop_loading(s->web);
            error = g_strdup("timeout: navigation");
        } else if (s->load_error) {
            error = g_strdup_printf("navigation: %s", s->load_error);
        }
    }
    g_free(url);
    return error;
}

static gboolean wait_idle(CkSession *s, gint64 deadline) {
    gint64 quiet = g_get_monotonic_time();
    char *last = NULL;
    while (g_get_monotonic_time() < deadline) {
        char *count = helper(s, "state().resources", NULL, deadline, NULL);
        char *busy = call_js(s, "return JSON.stringify(window.__ckNet ? window.__ckNet.inflight : 0);", NULL, NULL, deadline, NULL);
        if (g_strcmp0(count, last) != 0 || g_strcmp0(busy, "0") != 0 || webkit_web_view_is_loading(s->web))
            quiet = g_get_monotonic_time();
        g_free(last);
        g_free(busy);
        last = count;
        if (g_get_monotonic_time() - quiet >= 500000) { g_free(last); return TRUE; }
        sleep_ms(50);
    }
    g_free(last);
    return FALSE;
}

static char *run_actions(CkSession *s, JSCValue *actions, gint64 deadline, GString *results) {
    int n = (int)get_num(actions, "length", 0);
    char *failure = NULL;
    for (int i = 0; i < n && !failure; i++) {
        JSCValue *a = jsc_value_object_get_property_at_index(actions, (guint)i);
        if (!jsc_value_is_object(a)) { g_object_unref(a); return g_strdup("action is not an object"); }
        char *op = get_str(a, "op"), *target = get_str(a, "target"), *value = get_str(a, "value");
        char *error = NULL;
        gint64 limit = MIN(deadline, after_ms(5000));
        if (strcmp(op, "wait") == 0) {
            if (*target) { if (!wait_selector(s, target, deadline)) error = g_strdup("timeout"); }
            else sleep_ms(MIN(g_ascii_strtod(value, NULL), MAX(0, (deadline - g_get_monotonic_time()) / 1000.0)));
        } else {
            for (;;) {
                GVariantBuilder b;
                g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
                g_variant_builder_add(&b, "{sv}", "o", g_variant_new_string(op));
                g_variant_builder_add(&b, "{sv}", "t", g_variant_new_string(target));
                g_variant_builder_add(&b, "{sv}", "v", g_variant_new_string(value));
                char *js_error = NULL;
                char *r = helper(s, "act(o, t, v)", g_variant_builder_end(&b), deadline, &js_error);
                JSCValue *o = r ? parse_object(r) : NULL;
                g_free(error);
                if (js_error) error = js_error;
                else if (o && get_flag(o, "ok", FALSE)) error = NULL;
                else error = o ? get_str(o, "error") : g_strdup("no result");
                if (o) g_object_unref(o);
                g_free(r);
                if (g_strcmp0(error, "not_found") != 0 || g_get_monotonic_time() >= limit) break;
                sleep_ms(25);
            }
            if (!error) {
                sleep_ms(30);
                while (webkit_web_view_is_loading(s->web) && g_get_monotonic_time() < deadline) spin();
            }
        }
        if (results->len > 1) g_string_append_c(results, ',');
        g_string_append_c(results, '{');
        put_field(results, "op", op);
        put_field(results, "target", target);
        put_raw(results, "ok", error ? "false" : "true");
        put_field(results, "error", error);
        g_string_append_c(results, '}');
        if (error) failure = g_strdup_printf("action %s %s: %s", op, target, error);
        g_free(error); g_free(op); g_free(target); g_free(value);
        g_object_unref(a);
    }
    return failure;
}

/* ---- capture ---- */

static char *deliver(const char *data, gsize len, const char *path, gboolean base64, const char *kind, GString *resp) {
    if (*path) {
        GError *e = NULL;
        if (!g_file_set_contents(path, data, (gssize)len, &e)) {
            char *msg = g_strdup_printf("%s write: %s", kind, e->message);
            g_error_free(e);
            return msg;
        }
        char *key = g_strconcat(kind, "_path", NULL);
        put_field(resp, key, path);
        g_free(key);
    }
    if (base64 || !*path) {
        char *key = g_strconcat(kind, "_base64", NULL);
        char *b64 = g_base64_encode((const guchar *)data, len);
        put_field(resp, key, b64);
        g_free(b64);
        g_free(key);
    }
    return NULL;
}

static char *screenshot(CkSession *s, JSCValue *req, gint64 deadline, GString *resp) {
    char *path = get_str(req, "screenshot"), *element = get_str(req, "screenshot_selector");
    char *format = get_str(req, "screenshot_format");
    gboolean full = get_flag(req, "full_page", FALSE), b64 = get_flag(req, "screenshot_base64", FALSE);
    char *error = NULL;
    if (*path || b64 || *element || full) {
        double rx = 0, ry = 0, rw = 0, rh = 0;
        if (*element) {
            char *r = helper(s, "rect(t)", one_arg("t", element), deadline, NULL);
            JSCValue *o = r ? parse_object(r) : NULL;
            if (o) {
                rx = get_num(o, "x", 0) * s->dpr; ry = get_num(o, "y", 0) * s->dpr;
                rw = get_num(o, "width", 0) * s->dpr; rh = get_num(o, "height", 0) * s->dpr;
                g_object_unref(o);
            } else error = g_strdup_printf("screenshot: element not found: %s", element);
            g_free(r);
        }
        cairo_surface_t *surface = NULL;
        if (!error) {
            Wait *w = g_new0(Wait, 1);
            webkit_web_view_get_snapshot(s->web, (full || *element) ? WEBKIT_SNAPSHOT_REGION_FULL_DOCUMENT : WEBKIT_SNAPSHOT_REGION_VISIBLE,
                WEBKIT_SNAPSHOT_OPTIONS_NONE, NULL, on_ready, w);
            GAsyncResult *r = await(w, deadline);
            if (r) {
                surface = webkit_web_view_get_snapshot_finish(s->web, r, NULL);
                g_object_unref(r);
            }
            if (!surface) error = g_strdup("screenshot: no image");
        }
        if (!error) {
            int sw = cairo_image_surface_get_width(surface), sh = cairo_image_surface_get_height(surface);
            int x = 0, y = 0, width = sw, height = MIN(sh, CK_MAX_PIXELS);
            if (*element) {
                x = CLAMP((int)rx, 0, sw); y = CLAMP((int)ry, 0, sh);
                width = MIN((int)(rw + 0.5), sw - x); height = MIN((int)(rh + 0.5), sh - y);
            }
            GdkPixbuf *pix = (width > 0 && height > 0) ? gdk_pixbuf_get_from_surface(surface, x, y, width, height) : NULL;
            gchar *data = NULL;
            gsize len = 0;
            gboolean saved = FALSE;
            if (pix && g_ascii_strcasecmp(format, "jpeg") == 0) {
                char quality[8];
                g_snprintf(quality, sizeof quality, "%d", (int)CLAMP(get_num(req, "screenshot_quality", 85), 1, 100));
                saved = gdk_pixbuf_save_to_buffer(pix, &data, &len, "jpeg", NULL, "quality", quality, NULL);
            } else if (pix) {
                saved = gdk_pixbuf_save_to_buffer(pix, &data, &len, "png", NULL, NULL);
            }
            error = saved ? deliver(data, len, path, b64, "screenshot", resp) : g_strdup("screenshot: element has no visible area or encoding failed");
            g_free(data);
            if (pix) g_object_unref(pix);
        }
        if (surface) cairo_surface_destroy(surface);
    }
    g_free(path); g_free(element); g_free(format);
    return error;
}

typedef struct { gboolean done; char *error; } Print;
static void on_print_done(WebKitPrintOperation *op, gpointer data) { (void)op; ((Print *)data)->done = TRUE; }
static void on_print_failed(WebKitPrintOperation *op, GError *e, gpointer data) {
    (void)op;
    g_free(((Print *)data)->error);
    ((Print *)data)->error = g_strdup(e->message);
}

static char *pdf(CkSession *s, JSCValue *req, gint64 deadline, GString *resp) {
    char *path = get_str(req, "pdf");
    gboolean b64 = get_flag(req, "pdf_base64", FALSE);
    if (!*path && !b64) { g_free(path); return NULL; }
    char *tmp = NULL, *error = NULL;
    int fd = g_file_open_tmp("clackium-XXXXXX.pdf", &tmp, NULL);
    if (fd < 0) { g_free(path); return g_strdup("pdf: cannot create a temporary file"); }
    g_close(fd, NULL);
    char *uri = g_filename_to_uri(tmp, NULL, NULL);
    GtkPrintSettings *settings = gtk_print_settings_new();
    gtk_print_settings_set_printer(settings, "Print to File");
    gtk_print_settings_set(settings, GTK_PRINT_SETTINGS_OUTPUT_URI, uri);
    gtk_print_settings_set(settings, GTK_PRINT_SETTINGS_OUTPUT_FILE_FORMAT, "pdf");
    WebKitPrintOperation *op = webkit_print_operation_new(s->web);
    webkit_print_operation_set_print_settings(op, settings);
    Print *p = g_new0(Print, 1);
    g_signal_connect(op, "finished", G_CALLBACK(on_print_done), p);
    g_signal_connect(op, "failed", G_CALLBACK(on_print_failed), p);
    webkit_print_operation_print(op);
    while (!p->done && g_get_monotonic_time() < deadline) spin();
    g_signal_handlers_disconnect_by_data(op, p);
    gchar *data = NULL;
    gsize len = 0;
    if (!p->done) error = g_strdup("pdf: timeout");
    else if (p->error) error = g_strdup_printf("pdf: %s", p->error);
    else if (!g_file_get_contents(tmp, &data, &len, NULL) || !len) error = g_strdup("pdf: no data");
    else error = deliver(data, len, path, b64, "pdf", resp);
    g_free(data);
    g_free(p->error);
    g_free(p);
    g_object_unref(op);
    g_object_unref(settings);
    g_remove(tmp);
    g_free(uri); g_free(tmp); g_free(path);
    return error;
}

/* ---- request ---- */

static void put_log(GString *g, const char *key, GPtrArray *log, const char *first) {
    put_key(g, key);
    g_string_append_c(g, '[');
    gboolean any = FALSE;
    if (first && strlen(first) > 2) { g_string_append_len(g, first + 1, (gssize)strlen(first) - 2); any = TRUE; }
    for (guint i = 0; i < log->len; i++) {
        if (any) g_string_append_c(g, ',');
        g_string_append(g, g_ptr_array_index(log, i));
        any = TRUE;
    }
    g_string_append_c(g, ']');
}

/* The helper's audit plus captured console errors and the pass flag. */
static void put_audit(GString *resp, const char *audit, GPtrArray *console) {
    JSCValue *a = parse_object(audit);
    if (!a) return;
    JSCValue *violations = jsc_value_object_get_property(a, "violations");
    int n = (int)get_num(violations, "length", 0);
    for (guint i = 0; i < console->len; i++) {
        JSCValue *c = parse_object(g_ptr_array_index(console, i));
        if (!c) continue;
        char *level = get_str(c, "level"), *text = get_str(c, "text");
        if (strcmp(level, "error") == 0) {
            GString *v = g_string_new("{");
            put_field(v, "rule", "console-error");
            put_field(v, "severity", "serious");
            put_field(v, "message", text);
            put_field(v, "selector", "");
            g_string_append_c(v, '}');
            JSCValue *item = jsc_value_new_from_json(jsc_value_get_context(a), v->str);
            jsc_value_object_set_property_at_index(violations, (guint)n++, item);
            g_object_unref(item);
            g_string_free(v, TRUE);
        }
        g_free(level); g_free(text);
        g_object_unref(c);
    }
    JSCValue *passed = jsc_value_new_boolean(jsc_value_get_context(a), n == 0);
    jsc_value_object_set_property(a, "passed", passed);
    char *json = jsc_value_to_json(a, 0);
    put_raw(resp, "audit", json);
    g_free(json);
    g_object_unref(passed);
    g_object_unref(violations);
    g_object_unref(a);
}

static void keep_first(char **error, char *next) {
    if (!*error) *error = next;
    else g_free(next);
}

static char *run(CkSession *s, JSCValue *req) {
    gint64 start = g_get_monotonic_time();
    apply_viewport(s, req);
    gint64 deadline = after_ms(s->timeout_ms);
    GString *resp = g_string_new("{");
    GString *results = g_string_new("[");

    set_cookies(s, req, deadline);
    char *error = navigate(s, req, deadline);
    if (!error) {
        char *until = get_str(req, "wait_until"), *want = get_str(req, "wait_selector");
        if (strcmp(until, "networkidle") == 0 && !wait_idle(s, deadline)) error = g_strdup("timeout: networkidle");
        if (!error && *want && !wait_selector(s, want, deadline)) error = g_strdup_printf("timeout: wait_selector %s", want);
        double pause = MIN(get_num(req, "wait_ms", 0), 600000);
        if (!error && pause > 0) { sleep_ms(pause); deadline += (gint64)(pause * 1000); }
        g_free(until); g_free(want);
    }
    JSCValue *actions = jsc_value_object_get_property(req, "actions");
    if (!error && jsc_value_is_array(actions)) error = run_actions(s, actions, deadline, results);
    g_object_unref(actions);

    /* Outputs are still collected after a failure, to show what the page looked like. */
    gint64 out = MAX(deadline, after_ms(5000));
    char *script = get_str(req, "eval");
    if (!error && *script) {
        char *js_error = NULL;
        char *v = eval_page(s, script, deadline, &js_error);
        if (js_error) error = g_strdup_printf("eval: %s", js_error);
        put_raw(resp, "eval_result", v);
        g_free(v); g_free(js_error);
    }
    g_free(script);
    if (get_flag(req, "want_html", TRUE)) {
        char *h = helper(s, "html()", NULL, out, NULL);
        put_raw(resp, "html", h ? h : "\"\"");
        g_free(h);
    }
    if (get_flag(req, "want_snapshot", FALSE)) {
        char *snap = helper(s, "snapshot()", NULL, out, NULL);
        put_raw(resp, "snapshot", snap);
        g_free(snap);
    }
    char *audit = get_flag(req, "want_audit", FALSE) ? helper(s, "audit()", NULL, out, NULL) : NULL;
    keep_first(&error, screenshot(s, req, out, resp));
    keep_first(&error, pdf(s, req, out, resp));
    if (audit) put_audit(resp, audit, s->console);
    g_free(audit);
    if (get_flag(req, "want_console", FALSE)) put_log(resp, "console", s->console, NULL);
    if (get_flag(req, "want_network", FALSE)) {
        char *res = helper(s, "resources()", NULL, out, NULL);
        GString *first = g_string_new("[");
        g_string_append_c(first, '{');
        put_field(first, "url", webkit_web_view_get_uri(s->web));
        put_field(first, "type", "document");
        put_field(first, "method", "GET");
        put_key(first, "status");
        g_string_append_printf(first, "%d,\"duration_ms\":0,\"size\":0}", s->status);
        if (res && strlen(res) > 2) { g_string_append_c(first, ','); g_string_append_len(first, res + 1, (gssize)strlen(res) - 2); }
        g_string_append_c(first, ']');
        put_log(resp, "network", s->network, first->str);
        g_string_free(first, TRUE);
        g_free(res);
    }
    if (get_flag(req, "want_cookies", TRUE)) {
        char *c = cookies_json(s, out);
        put_raw(resp, "cookies", c);
        g_free(c);
    }
    char *title = helper(s, "state().title", NULL, out, NULL);
    put_raw(resp, "title", title ? title : "\"\"");
    g_free(title);
    put_field(resp, "url", webkit_web_view_get_uri(s->web));
    put_key(resp, "status");
    g_string_append_printf(resp, "%d", s->status);
    g_string_append_c(results, ']');
    put_raw(resp, "action_results", results->str);
    put_key(resp, "elapsed_ms");
    g_string_append_printf(resp, "%" G_GINT64_FORMAT, (g_get_monotonic_time() - start) / 1000);
    put_raw(resp, "ok", error ? "false" : "true");
    put_field(resp, "error", error);
    g_string_append_c(resp, '}');
    char *json = strdup(resp->str);
    g_string_free(resp, TRUE);
    g_string_free(results, TRUE);
    g_free(error);
    return json;
}

/* ---- C API ---- */

int ck_render_is_available(void) { return gtk_init_check(NULL, NULL) ? 1 : 0; }

char *ck_render_exec_json(const char *req_json) {
    JSCValue *req = parse_object(req_json);
    if (!req) return error_json("invalid_request_json");
    CkSession *s = session_new();
    char *out = s ? run(s, req) : error_json("no display: run under a virtual display");
    if (s) session_free(s);
    g_object_unref(req);
    return out;
}

int64_t ck_session_open(const char *opts_json) {
    JSCValue *opts = parse_object(opts_json && *opts_json ? opts_json : "{}");
    if (!opts) return -1;
    CkSession *s = session_new();
    if (!s) { g_object_unref(opts); return -1; }
    char *url = get_str(opts, "url");
    const char *extra[] = {"want_html", "want_cookies"};
    for (int i = 0; i < 2; i++) {
        JSCValue *no = jsc_value_new_boolean(jsc_value_get_context(opts), FALSE);
        jsc_value_object_set_property(opts, extra[i], no);
        g_object_unref(no);
    }
    if (!*url && !has_string(opts, "html")) {
        JSCValue *blank = jsc_value_new_string(jsc_value_get_context(opts), "");
        jsc_value_object_set_property(opts, "html", blank);
        g_object_unref(blank);
    }
    g_free(url);
    /* A failed first load leaves a usable session; the next command reports the page. */
    free(run(s, opts));
    g_object_unref(opts);
    if (!ck_sessions) ck_sessions = g_hash_table_new_full(g_int64_hash, g_int64_equal, g_free, session_free);
    int64_t *key = g_new(int64_t, 1);
    *key = ck_next_id++;
    g_hash_table_insert(ck_sessions, key, s);
    return *key;
}

char *ck_session_cmd(int64_t sid, const char *cmd_json) {
    CkSession *s = ck_sessions ? g_hash_table_lookup(ck_sessions, &sid) : NULL;
    if (!s) return error_json("unknown_session");
    JSCValue *req = parse_object(cmd_json);
    if (!req) return error_json("invalid_request_json");
    if (has_string(req, "op") && !jsc_value_object_has_property(req, "actions")) {
        char *one = jsc_value_to_json(req, 0);
        char *wrapped = g_strdup_printf("[%s]", one);
        JSCValue *list = jsc_value_new_from_json(jsc_value_get_context(req), wrapped);
        jsc_value_object_set_property(req, "actions", list);
        g_object_unref(list);
        g_free(wrapped);
        g_free(one);
    }
    char *out = run(s, req);
    g_object_unref(req);
    return out;
}

void ck_session_close(int64_t sid) {
    if (ck_sessions) g_hash_table_remove(ck_sessions, &sid);
}

/* ---- bare JavaScript ---- */

char *ck_jsc_eval_json(const char *script) {
    if (!script) return error_json("no_script");
    JSCContext *c = jsc_context_new();
    JSCValue *v = jsc_context_evaluate(c, script, -1);
    char *json = (v && !jsc_context_get_exception(c)) ? jsc_value_to_json(v, 0) : NULL;
    JSCException *thrown = jsc_context_get_exception(c);
    char *out;
    if (thrown) {
        char *msg = jsc_exception_report(thrown);
        out = error_json(msg);
        g_free(msg);
    } else {
        GString *g = g_string_new("{");
        put_raw(g, "ok", "true");
        put_field(g, "error", "");
        put_raw(g, "result", json);
        g_string_append_c(g, '}');
        out = strdup(g->str);
        g_string_free(g, TRUE);
    }
    g_free(json);
    if (v) g_object_unref(v);
    g_object_unref(c);
    return out;
}
