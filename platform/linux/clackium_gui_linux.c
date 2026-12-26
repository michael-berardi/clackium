// Clackium desktop browser for Linux: GTK 3 + WebKitGTK 4.1.
// Build: cc $(pkg-config --cflags --libs webkit2gtk-4.1) ...
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>
#include "clack_rt.h"
#include "clackium_platform.h"

#define HISTORY_MAX 5000

static const char *HOME_HTML =
    "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>New Tab</title>"
    "<style>:root{color-scheme:light dark}body{font:44px sans-serif;display:flex;justify-content:center;margin-top:35vh;opacity:.55}</style>"
    "<main>Clackium</main>";

static const char *CONSOLE_JS =
    "(function(){window.__ckConsole=[];function s(l,a){if(__ckConsole.length<200)__ckConsole.push(l+': '+Array.prototype.map.call(a,String).join(' ').slice(0,500))}"
    "['error','warn'].forEach(function(k){var o=console[k];console[k]=function(){s(k,arguments);return o.apply(console,arguments)}});"
    "addEventListener('error',function(e){s('error',[e.message||'resource failed to load'])},true);"
    "addEventListener('unhandledrejection',function(e){s('error',[e.reason])})})();";

static const char *AUDIT_JS =
    "(function(){var out=[],score=100;function q(s){return Array.from(document.querySelectorAll(s))}function add(w,m,n){if(n>0){score-=w;out.push('- '+m+' ('+n+')')}}"
    "add(10,'html element has no lang',document.documentElement.lang?0:1);add(10,'document has no title',document.title?0:1);"
    "add(5,'no main landmark',q('main,[role=main]').length?0:1);add(15,'images without alt',q('img:not([alt])').length);"
    "add(15,'links or buttons without a name',q('a[href],button').filter(e=>!(e.textContent.trim()||e.getAttribute('aria-label')||e.title||e.querySelector('img[alt]'))).length);"
    "add(15,'form fields without a label',q('input:not([type=hidden]):not([type=submit]):not([type=button]),select,textarea').filter(e=>!(e.labels&&e.labels.length)&&!e.getAttribute('aria-label')&&!e.title).length);"
    "return 'Accessibility score: '+Math.max(0,score)+'\\n'+out.join('\\n')+'\\n\\nConsole:\\n'+(window.__ckConsole||[]).join('\\n')})()";

typedef struct {
    gboolean mirror;
    char *jar_path, *data_dir;
    WebKitWebContext *context;
    WebKitUserContentManager *content;
    GtkWidget *window, *tabs, *back, *forward, *reload, *address, *star, *bookmarks_bar;
    GtkWidget *find_bar, *find_entry, *status, *drawer, *drawer_text, *viewport_box;
    GtkListStore *completions;
    JSCContext *js;
    JSCValue *bookmarks, *history; /* arrays of {url,title} */
    GPtrArray *downloads;          /* "status\tpath" lines */
    int viewport;
    gboolean load_done;
} Browser;

static Browser B;

static void open_tab(const char *uri, WebKitWebView *related, gboolean select, WebKitWebView **out);

/* ---- JSON persistence (JavaScriptCore is already a dependency) ---- */

static JSCValue *read_json(const char *path) {
    char *text = NULL;
    if (!path || !g_file_get_contents(path, &text, NULL, NULL)) return NULL;
    JSCValue *v = jsc_value_new_from_json(B.js, text);
    g_free(text);
    if (jsc_context_get_exception(B.js)) {
        g_warning("clackium: cannot parse %s: %s", path, jsc_exception_get_message(jsc_context_get_exception(B.js)));
        jsc_context_clear_exception(B.js);
        g_clear_object(&v);
    }
    return v;
}

/* Atomic replace, 0600 from creation. */
static void write_json(JSCValue *v, const char *path) {
    char *dir = g_path_get_dirname(path);
    g_mkdir_with_parents(dir, 0700);
    g_free(dir);
    char *text = jsc_value_to_json(v, 2);
    char *tmp = g_strdup_printf("%s.tmp.%d", path, (int)getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    gboolean ok = fd >= 0 && text && write(fd, text, strlen(text)) == (ssize_t)strlen(text);
    if (fd >= 0) ok = close(fd) == 0 && ok;
    if (!ok || rename(tmp, path) != 0) {
        g_warning("clackium: cannot write %s: %s", path, g_strerror(errno));
        unlink(tmp);
    }
    g_free(tmp);
    g_free(text);
}

static int array_len(JSCValue *a) {
    if (!a || !jsc_value_is_array(a)) return 0;
    JSCValue *n = jsc_value_object_get_property(a, "length");
    int len = jsc_value_to_int32(n);
    g_object_unref(n);
    return len;
}

static char *item_string(JSCValue *array, int i, const char *key) {
    JSCValue *item = jsc_value_object_get_property_at_index(array, i);
    char *s = NULL;
    if (jsc_value_is_object(item)) {
        JSCValue *v = jsc_value_object_get_property(item, key);
        if (jsc_value_is_string(v)) s = jsc_value_to_string(v);
        g_object_unref(v);
    }
    g_object_unref(item);
    return s ? s : g_strdup("");
}

static void array_push(JSCValue *array, const char *url, const char *title) {
    JSCValue *o = jsc_value_new_object(B.js, NULL, NULL);
    JSCValue *u = jsc_value_new_string(B.js, url), *t = jsc_value_new_string(B.js, title ? title : "");
    jsc_value_object_set_property(o, "url", u);
    jsc_value_object_set_property(o, "title", t);
    jsc_value_object_set_property_at_index(array, array_len(array), o);
    g_object_unref(u); g_object_unref(t); g_object_unref(o);
}

static void array_remove(JSCValue *array, int i, int count) {
    JSCValue *r = jsc_value_object_invoke_method(array, "splice", G_TYPE_INT, i, G_TYPE_INT, count, G_TYPE_NONE);
    g_clear_object(&r);
}

static char *data_file(const char *name) { return g_build_filename(B.data_dir, name, NULL); }

static void save_list(JSCValue *list, const char *name) {
    if (B.mirror) return;
    char *p = data_file(name);
    write_json(list, p);
    g_free(p);
}

static JSCValue *load_list(const char *name) {
    char *p = *B.data_dir ? data_file(name) : NULL;
    JSCValue *v = read_json(p);
    g_free(p);
    if (v && jsc_value_is_array(v)) return v;
    g_clear_object(&v);
    return jsc_value_new_array(B.js, G_TYPE_NONE);
}

/* ---- tabs and chrome ---- */

static WebKitWebView *current_view(void) {
    int i = gtk_notebook_get_current_page(GTK_NOTEBOOK(B.tabs));
    return i < 0 ? NULL : WEBKIT_WEB_VIEW(gtk_notebook_get_nth_page(GTK_NOTEBOOK(B.tabs), i));
}

static int bookmark_index(const char *url) {
    for (int i = 0; url && i < array_len(B.bookmarks); i++) {
        char *u = item_string(B.bookmarks, i, "url");
        gboolean same = strcmp(u, url) == 0;
        g_free(u);
        if (same) return i;
    }
    return -1;
}

static void refresh_chrome(void) {
    WebKitWebView *v = current_view();
    if (!v) return;
    const char *uri = webkit_web_view_get_uri(v);
    gboolean blank = !uri || g_str_has_prefix(uri, "about:");
    if (!gtk_widget_has_focus(B.address)) gtk_entry_set_text(GTK_ENTRY(B.address), blank ? "" : uri);
    const char *icon = !blank && g_str_has_prefix(uri, "https:") ? "channel-secure-symbolic"
                     : !blank && g_str_has_prefix(uri, "http:") ? "channel-insecure-symbolic" : "system-search-symbolic";
    gtk_entry_set_icon_from_icon_name(GTK_ENTRY(B.address), GTK_ENTRY_ICON_PRIMARY, icon);
    gboolean loading = webkit_web_view_is_loading(v);
    gtk_entry_set_progress_fraction(GTK_ENTRY(B.address), loading ? webkit_web_view_get_estimated_load_progress(v) : 0);
    gtk_widget_set_sensitive(B.back, webkit_web_view_can_go_back(v));
    gtk_widget_set_sensitive(B.forward, webkit_web_view_can_go_forward(v));
    gtk_button_set_image(GTK_BUTTON(B.reload), gtk_image_new_from_icon_name(loading ? "process-stop-symbolic" : "view-refresh-symbolic", GTK_ICON_SIZE_BUTTON));
    gtk_button_set_image(GTK_BUTTON(B.star), gtk_image_new_from_icon_name(bookmark_index(uri) >= 0 ? "starred-symbolic" : "non-starred-symbolic", GTK_ICON_SIZE_BUTTON));
    const char *title = webkit_web_view_get_title(v);
    gtk_window_set_title(GTK_WINDOW(B.window), title && *title ? title : "Clackium");
}

/* Smart omnibar: URL or web search. */
static char *smart_url(const char *input) {
    char *s = g_strstrip(g_strdup(input ? input : ""));
    char *out = NULL;
    if (!*s) {
    } else if (strstr(s, "://") || g_str_has_prefix(s, "about:") || g_str_has_prefix(s, "data:")) {
        out = g_strdup(s);
    } else if (s[0] == '/' && g_file_test(s, G_FILE_TEST_EXISTS)) {
        out = g_filename_to_uri(s, NULL, NULL);
    } else {
        gboolean local = g_str_has_prefix(s, "localhost") || g_str_has_prefix(s, "127.");
        size_t host_len = strcspn(s, "/:");
        if (!strpbrk(s, " \t") && (local || (memchr(s, '.', host_len) && s[host_len - 1] != '.')))
            out = g_strconcat(local ? "http://" : "https://", s, NULL);
        else {
            char *q = g_uri_escape_string(s, NULL, FALSE);
            out = g_strconcat("https://duckduckgo.com/?q=", q, NULL);
            g_free(q);
        }
    }
    g_free(s);
    return out;
}

static void go(const char *input) {
    char *u = smart_url(input);
    WebKitWebView *v = current_view();
    if (u && v) {
        webkit_web_view_load_uri(v, u);
        gtk_widget_grab_focus(GTK_WIDGET(v));
    }
    g_free(u);
}

static void fill_completions(void) {
    gtk_list_store_clear(B.completions);
    JSCValue *lists[] = {B.bookmarks, B.history};
    GHashTable *seen = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    for (int l = 0; l < 2; l++)
        for (int i = array_len(lists[l]) - 1; i >= 0 && g_hash_table_size(seen) < 500; i--) {
            char *u = item_string(lists[l], i, "url");
            if (g_hash_table_contains(seen, u)) { g_free(u); continue; }
            gtk_list_store_insert_with_values(B.completions, NULL, -1, 0, u, -1);
            g_hash_table_add(seen, u);
        }
    g_hash_table_destroy(seen);
}

static void set_status(const char *s) { gtk_label_set_text(GTK_LABEL(B.status), s ? s : ""); }

static void audit_done(GObject *o, GAsyncResult *r, gpointer d) {
    (void)d;
    GError *e = NULL;
    JSCValue *v = webkit_web_view_evaluate_javascript_finish(WEBKIT_WEB_VIEW(o), r, &e);
    char *text = v ? jsc_value_to_string(v) : g_strdup_printf("Audit failed: %s", e ? e->message : "no result");
    gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(B.drawer_text)), text, -1);
    g_free(text);
    g_clear_object(&v);
    g_clear_error(&e);
}

static void run_audit(void) {
    WebKitWebView *v = current_view();
    if (v && gtk_widget_get_visible(B.drawer))
        webkit_web_view_evaluate_javascript(v, AUDIT_JS, -1, NULL, NULL, NULL, audit_done, NULL);
}

static void apply_viewport(void) {
    WebKitWebView *v = current_view();
    if (!v) return;
    /* A fixed preset narrows the view, or scales it down when wider than the window. */
    int avail = gtk_widget_get_allocated_width(B.tabs);
    GtkWidget *w = GTK_WIDGET(v);
    int width = B.viewport && B.viewport < avail ? B.viewport : -1;
    gtk_widget_set_halign(w, width > 0 ? GTK_ALIGN_CENTER : GTK_ALIGN_FILL);
    gtk_widget_set_size_request(w, width, -1);
    webkit_web_view_set_zoom_level(v, B.viewport > avail && avail > 0 ? (double)avail / B.viewport : 1.0);
}

/* ---- web view signals ---- */

static void on_notify(WebKitWebView *v, GParamSpec *p, GtkLabel *label) {
    (void)p;
    const char *t = webkit_web_view_get_title(v);
    gtk_label_set_text(label, t && *t ? t : "New Tab");
    if (v == current_view()) refresh_chrome();
}

static void on_load_changed(WebKitWebView *v, WebKitLoadEvent ev, gpointer d) {
    (void)d;
    if (ev != WEBKIT_LOAD_FINISHED) return;
    B.load_done = TRUE;
    const char *u = webkit_web_view_get_uri(v);
    if (!B.mirror && u && (g_str_has_prefix(u, "http:") || g_str_has_prefix(u, "https:"))) {
        array_push(B.history, u, webkit_web_view_get_title(v));
        if (array_len(B.history) > HISTORY_MAX) array_remove(B.history, 0, array_len(B.history) - HISTORY_MAX);
        save_list(B.history, "history.json");
        fill_completions();
    }
    if (v == current_view()) run_audit();
}

static gboolean on_load_failed(WebKitWebView *v, WebKitLoadEvent ev, char *uri, GError *e, gpointer d) {
    (void)v; (void)ev; (void)uri; (void)d;
    B.load_done = TRUE;
    set_status(e->message);
    return FALSE; /* default error page */
}

static GtkWidget *on_create(WebKitWebView *v, WebKitNavigationAction *a, gpointer d) {
    (void)a; (void)d;
    WebKitWebView *child = NULL;
    open_tab(NULL, v, TRUE, &child);
    return GTK_WIDGET(child);
}

static void on_close_view(WebKitWebView *v, gpointer d) {
    (void)d;
    gtk_widget_destroy(GTK_WIDGET(v));
}

static gboolean on_policy(WebKitWebView *v, WebKitPolicyDecision *d, WebKitPolicyDecisionType type, gpointer data) {
    (void)v; (void)data;
    if (type != WEBKIT_POLICY_DECISION_TYPE_RESPONSE) return FALSE;
    if (webkit_response_policy_decision_is_mime_type_supported(WEBKIT_RESPONSE_POLICY_DECISION(d))) return FALSE;
    webkit_policy_decision_download(d);
    return TRUE;
}

static void close_current(void) {
    WebKitWebView *v = current_view();
    if (!v) return;
    if (gtk_notebook_get_n_pages(GTK_NOTEBOOK(B.tabs)) == 1) gtk_window_close(GTK_WINDOW(B.window));
    else gtk_widget_destroy(GTK_WIDGET(v));
}

static void on_tab_close(GtkButton *b, GtkWidget *view) {
    (void)b;
    if (gtk_notebook_get_n_pages(GTK_NOTEBOOK(B.tabs)) == 1) gtk_window_close(GTK_WINDOW(B.window));
    else gtk_widget_destroy(view);
}

static void open_tab(const char *uri, WebKitWebView *related, gboolean select, WebKitWebView **out) {
    GtkWidget *w = related
        ? webkit_web_view_new_with_related_view(related)
        : GTK_WIDGET(g_object_new(WEBKIT_TYPE_WEB_VIEW, "web-context", B.context, "user-content-manager", B.content, NULL));
    WebKitWebView *v = WEBKIT_WEB_VIEW(w);
    WebKitSettings *s = webkit_web_view_get_settings(v);
    webkit_settings_set_enable_developer_extras(s, TRUE);
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
    GtkWidget *label = gtk_label_new("New Tab");
    gtk_label_set_ellipsize(GTK_LABEL(label), PANGO_ELLIPSIZE_END);
    gtk_label_set_width_chars(GTK_LABEL(label), 16);
    gtk_label_set_max_width_chars(GTK_LABEL(label), 22);
    GtkWidget *x = gtk_button_new_from_icon_name("window-close-symbolic", GTK_ICON_SIZE_MENU);
    gtk_button_set_relief(GTK_BUTTON(x), GTK_RELIEF_NONE);
    atk_object_set_name(gtk_widget_get_accessible(x), "Close Tab");
    g_signal_connect(x, "clicked", G_CALLBACK(on_tab_close), w);
    gtk_box_pack_start(GTK_BOX(box), label, TRUE, TRUE, 0);
    gtk_box_pack_start(GTK_BOX(box), x, FALSE, FALSE, 0);
    gtk_widget_show_all(box);
    g_signal_connect(v, "notify::title", G_CALLBACK(on_notify), label);
    g_signal_connect(v, "notify::uri", G_CALLBACK(on_notify), label);
    g_signal_connect(v, "notify::estimated-load-progress", G_CALLBACK(on_notify), label);
    g_signal_connect(v, "notify::is-loading", G_CALLBACK(on_notify), label);
    g_signal_connect(v, "load-changed", G_CALLBACK(on_load_changed), NULL);
    g_signal_connect(v, "load-failed", G_CALLBACK(on_load_failed), NULL);
    g_signal_connect(v, "create", G_CALLBACK(on_create), NULL);
    g_signal_connect(v, "close", G_CALLBACK(on_close_view), NULL);
    g_signal_connect(v, "decide-policy", G_CALLBACK(on_policy), NULL);
    gtk_widget_show(w);
    int i = gtk_notebook_append_page(GTK_NOTEBOOK(B.tabs), w, box);
    gtk_notebook_set_tab_reorderable(GTK_NOTEBOOK(B.tabs), w, TRUE);
    if (select) gtk_notebook_set_current_page(GTK_NOTEBOOK(B.tabs), i);
    if (uri) webkit_web_view_load_uri(v, uri);
    else if (!related) webkit_web_view_load_html(v, HOME_HTML, NULL);
    if (out) *out = v;
}

/* ---- bookmarks, history, downloads ---- */

static void on_bookmark_clicked(GtkButton *b, gpointer d) {
    (void)d;
    go(gtk_widget_get_tooltip_text(GTK_WIDGET(b)));
}

static void render_bookmarks(void) {
    GList *kids = gtk_container_get_children(GTK_CONTAINER(B.bookmarks_bar));
    g_list_free_full(kids, (GDestroyNotify)gtk_widget_destroy);
    for (int i = 0; i < array_len(B.bookmarks) && i < 20; i++) {
        char *u = item_string(B.bookmarks, i, "url"), *t = item_string(B.bookmarks, i, "title");
        GtkWidget *b = gtk_button_new_with_label(*t ? t : u);
        gtk_button_set_relief(GTK_BUTTON(b), GTK_RELIEF_NONE);
        gtk_widget_set_tooltip_text(b, u);
        GtkWidget *l = gtk_bin_get_child(GTK_BIN(b));
        gtk_label_set_ellipsize(GTK_LABEL(l), PANGO_ELLIPSIZE_END);
        gtk_label_set_max_width_chars(GTK_LABEL(l), 20);
        g_signal_connect(b, "clicked", G_CALLBACK(on_bookmark_clicked), NULL);
        gtk_box_pack_start(GTK_BOX(B.bookmarks_bar), b, FALSE, FALSE, 0);
        gtk_widget_show_all(b);
        g_free(u); g_free(t);
    }
}

static void toggle_bookmark(void) {
    WebKitWebView *v = current_view();
    const char *u = v ? webkit_web_view_get_uri(v) : NULL;
    if (!u || g_str_has_prefix(u, "about:")) return;
    int i = bookmark_index(u);
    if (i >= 0) array_remove(B.bookmarks, i, 1);
    else array_push(B.bookmarks, u, webkit_web_view_get_title(v));
    save_list(B.bookmarks, "bookmarks.json");
    render_bookmarks();
    fill_completions();
    refresh_chrome();
}

static void on_row_activated(GtkTreeView *t, GtkTreePath *path, GtkTreeViewColumn *c, gpointer is_download) {
    (void)c;
    GtkTreeModel *m = gtk_tree_view_get_model(t);
    GtkTreeIter it;
    if (!gtk_tree_model_get_iter(m, &it, path)) return;
    char *value = NULL;
    gtk_tree_model_get(m, &it, 1, &value, -1);
    if (is_download) {
        char *dir = g_path_get_dirname(value), *uri = g_filename_to_uri(dir, NULL, NULL);
        GError *e = NULL;
        if (uri && !gtk_show_uri_on_window(GTK_WINDOW(B.window), uri, GDK_CURRENT_TIME, &e)) set_status(e->message);
        g_clear_error(&e);
        g_free(dir); g_free(uri);
    } else {
        go(value);
    }
    g_free(value);
    gtk_dialog_response(GTK_DIALOG(gtk_widget_get_toplevel(GTK_WIDGET(t))), GTK_RESPONSE_CLOSE);
}

static void show_list(const char *title, GtkListStore *store, gboolean is_download) {
    GtkWidget *d = gtk_dialog_new_with_buttons(title, GTK_WINDOW(B.window), GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT, "_Close", GTK_RESPONSE_CLOSE, NULL);
    gtk_window_set_default_size(GTK_WINDOW(d), 720, 440);
    GtkWidget *tree = gtk_tree_view_new_with_model(GTK_TREE_MODEL(store));
    for (int i = 0; i < 2; i++)
        gtk_tree_view_insert_column_with_attributes(GTK_TREE_VIEW(tree), -1, i ? "Location" : (is_download ? "Status" : "Title"),
                                                    gtk_cell_renderer_text_new(), "text", i, NULL);
    g_signal_connect(tree, "row-activated", G_CALLBACK(on_row_activated), GINT_TO_POINTER(is_download));
    GtkWidget *sw = gtk_scrolled_window_new(NULL, NULL);
    gtk_container_add(GTK_CONTAINER(sw), tree);
    gtk_box_pack_start(GTK_BOX(gtk_dialog_get_content_area(GTK_DIALOG(d))), sw, TRUE, TRUE, 0);
    g_signal_connect(d, "response", G_CALLBACK(gtk_widget_destroy), NULL);
    gtk_widget_show_all(d);
    g_object_unref(store);
}

static void show_history(void) {
    GtkListStore *s = gtk_list_store_new(2, G_TYPE_STRING, G_TYPE_STRING);
    for (int i = array_len(B.history) - 1; i >= 0; i--) {
        char *u = item_string(B.history, i, "url"), *t = item_string(B.history, i, "title");
        gtk_list_store_insert_with_values(s, NULL, -1, 0, t, 1, u, -1);
        g_free(u); g_free(t);
    }
    show_list("History", s, FALSE);
}

static void show_downloads(void) {
    GtkListStore *s = gtk_list_store_new(2, G_TYPE_STRING, G_TYPE_STRING);
    for (guint i = 0; i < B.downloads->len; i++) {
        char **f = g_strsplit(g_ptr_array_index(B.downloads, i), "\t", 2);
        gtk_list_store_insert_with_values(s, NULL, -1, 0, f[0], 1, f[1], -1);
        g_strfreev(f);
    }
    show_list("Downloads", s, TRUE);
}

static gboolean on_destination(WebKitDownload *d, char *suggested, gpointer data) {
    (void)data;
    const char *dir = g_get_user_special_dir(G_USER_DIRECTORY_DOWNLOAD);
    if (!dir) dir = g_get_home_dir();
    char *name = g_path_get_basename(suggested && *suggested ? suggested : "download");
    const char *safe = name;
    while (*safe == '.') safe++;
    if (!*safe || *safe == '/') safe = "download";
    char *path = g_build_filename(dir, safe, NULL);
    for (int i = 2; g_file_test(path, G_FILE_TEST_EXISTS); i++) {
        char *n = g_strdup_printf("%d-%s", i, safe);
        g_free(path);
        path = g_build_filename(dir, n, NULL);
        g_free(n);
    }
    char *uri = g_filename_to_uri(path, NULL, NULL);
    webkit_download_set_destination(d, uri);
    set_status(path);
    g_free(uri); g_free(path); g_free(name);
    return TRUE;
}

static void record_download(WebKitDownload *d, const char *state) {
    const char *uri = webkit_download_get_destination(d);
    char *path = uri ? g_filename_from_uri(uri, NULL, NULL) : NULL;
    char *line = g_strdup_printf("%s\t%s", state, path ? path : "");
    g_ptr_array_insert(B.downloads, 0, line);
    set_status(line);
    g_free(path);
}
static void on_download_failed(WebKitDownload *d, GError *e, gpointer data) {
    (void)data;
    record_download(d, e->message);
    g_object_set_data(G_OBJECT(d), "ck-failed", GINT_TO_POINTER(1));
}
static void on_download_finished(WebKitDownload *d, gpointer data) {
    (void)data;
    if (!g_object_get_data(G_OBJECT(d), "ck-failed")) record_download(d, "Done");
}
static void on_download_started(WebKitWebContext *c, WebKitDownload *d, gpointer data) {
    (void)c; (void)data;
    g_signal_connect(d, "decide-destination", G_CALLBACK(on_destination), NULL);
    g_signal_connect(d, "failed", G_CALLBACK(on_download_failed), NULL);
    g_signal_connect(d, "finished", G_CALLBACK(on_download_finished), NULL);
}

/* ---- cookie jar ---- */

static char *prop_string(JSCValue *o, const char *key) {
    JSCValue *v = jsc_value_object_get_property(o, key);
    char *s = jsc_value_is_string(v) ? jsc_value_to_string(v) : g_strdup("");
    g_object_unref(v);
    return s;
}
static double prop_number(JSCValue *o, const char *key) {
    JSCValue *v = jsc_value_object_get_property(o, key);
    double n = jsc_value_is_number(v) || jsc_value_is_boolean(v) ? jsc_value_to_double(v) : 0;
    g_object_unref(v);
    return n;
}

/* The jar is a bare array or {"cookies": [...]}. */
/* Keys of the jar cookies this run handed to the store. */
static GHashTable *jar_imported;

static char *cookie_key(const char *name, const char *domain, const char *path) {
    return g_strdup_printf("%s\n%s\n%s", name, domain, path && *path ? path : "/");
}

static void import_cookies(void) {
    JSCValue *root = read_json(B.jar_path);
    if (!root) return;
    JSCValue *list = jsc_value_is_array(root) ? g_object_ref(root) : jsc_value_object_get_property(root, "cookies");
    WebKitCookieManager *cm = webkit_web_context_get_cookie_manager(B.context);
    for (int i = 0; i < array_len(list); i++) {
        JSCValue *o = jsc_value_object_get_property_at_index(list, i);
        if (jsc_value_is_object(o)) {
            char *name = prop_string(o, "name"), *value = prop_string(o, "value");
            char *domain = prop_string(o, "domain"), *path = prop_string(o, "path");
            double expires = prop_number(o, "expires");
            double now = (double)(g_get_real_time() / G_USEC_PER_SEC);
            if (*name && *domain && (expires <= 0 || expires > now)) {
                SoupCookie *c = soup_cookie_new(name, value, domain, *path ? path : "/", -1);
                if (expires > 0) {
                    GDateTime *t = g_date_time_new_from_unix_utc((gint64)expires);
                    soup_cookie_set_expires(c, t);
                    g_date_time_unref(t);
                }
                int is_sec = prop_number(o, "secure") != 0 ? 1 : 0;
                int is_ho = prop_number(o, "http_only") != 0 ? 1 : 0;
                soup_cookie_set_secure(c, is_sec);
                soup_cookie_set_http_only(c, is_ho);
                char *ss = prop_string(o, "same_site");
                const char *ss_norm = g_ascii_strcasecmp(ss, "strict") == 0 ? "strict"
                    : g_ascii_strcasecmp(ss, "lax") == 0 ? "lax" : "";
                soup_cookie_set_same_site_policy(c, g_ascii_strcasecmp(ss, "strict") == 0 ? SOUP_SAME_SITE_POLICY_STRICT
                    : g_ascii_strcasecmp(ss, "lax") == 0 ? SOUP_SAME_SITE_POLICY_LAX : SOUP_SAME_SITE_POLICY_NONE);
                if (!jar_imported) jar_imported = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
                char *fp = g_strdup_printf("%s\n%lld\n%d\n%d\n%s", value, (long long)expires, is_sec, is_ho, ss_norm);
                g_hash_table_replace(jar_imported, cookie_key(name, domain, path), fp);
                g_free(ss);
                webkit_cookie_manager_add_cookie(cm, c, NULL, NULL, NULL);
                soup_cookie_free(c);
            }
            g_free(name); g_free(value); g_free(domain); g_free(path);
        }
        g_object_unref(o);
    }
    g_object_unref(list);
    g_object_unref(root);
}

static void sync_done(GObject *o, GAsyncResult *r, gpointer d) {
    (void)d;
    GError *e = NULL;
    char *out = NULL, *err = NULL;
    GSubprocess *p = G_SUBPROCESS(o);
    if (!g_subprocess_communicate_utf8_finish(p, r, &out, &err, &e) || !g_subprocess_get_successful(p)) {
        char *msg = g_strdup_printf("Sync failed: %s", e ? e->message : (err && *err ? err : (out ? out : "unknown error")));
        set_status(msg);
        g_free(msg);
    } else {
        import_cookies();
        set_status("Chrome cookies synced");
        WebKitWebView *v = current_view();
        if (v) webkit_web_view_reload(v);
    }
    g_clear_error(&e);
    g_free(out); g_free(err);
    g_object_unref(p);
}

static void sync_chrome(void) {
    if (!*B.jar_path) { set_status("Sync failed: no cookie jar path"); return; }
    GError *e = NULL;
    GSubprocess *p = g_subprocess_new(G_SUBPROCESS_FLAGS_STDOUT_PIPE | G_SUBPROCESS_FLAGS_STDERR_PIPE, &e,
                                      "/proc/self/exe", "bridge", "sync", "--jar", B.jar_path, NULL);
    if (!p) { set_status(e->message); g_clear_error(&e); return; }
    set_status("Syncing with Chrome...");
    g_subprocess_communicate_utf8_async(p, NULL, NULL, sync_done, NULL);
}

/* ---- actions and shortcuts ---- */

static void show_find(void) {
    gtk_widget_show(B.find_bar);
    gtk_widget_grab_focus(B.find_entry);
}
static void close_find(void) {
    WebKitWebView *v = current_view();
    if (v) webkit_find_controller_search_finish(webkit_web_view_get_find_controller(v));
    gtk_widget_hide(B.find_bar);
    if (v) gtk_widget_grab_focus(GTK_WIDGET(v));
}
static void on_find_changed(GtkEditable *e, gpointer d) {
    (void)d;
    WebKitWebView *v = current_view();
    if (v) webkit_find_controller_search(webkit_web_view_get_find_controller(v), gtk_entry_get_text(GTK_ENTRY(e)),
                                         WEBKIT_FIND_OPTIONS_CASE_INSENSITIVE | WEBKIT_FIND_OPTIONS_WRAP_AROUND, 1000);
}
static void on_find_next(GtkEntry *e, gpointer d) {
    (void)e; (void)d;
    WebKitWebView *v = current_view();
    if (v) webkit_find_controller_search_next(webkit_web_view_get_find_controller(v));
}
static void toggle_drawer(void) {
    gboolean show = !gtk_widget_get_visible(B.drawer);
    gtk_widget_set_visible(B.drawer, show);
    if (!show) { B.viewport = 0; gtk_combo_box_set_active(GTK_COMBO_BOX(B.viewport_box), 0); apply_viewport(); }
    run_audit();
}
static void on_viewport(GtkComboBox *c, gpointer d) {
    (void)d;
    static const int widths[] = {0, 375, 1280, 1920};
    int i = gtk_combo_box_get_active(c);
    B.viewport = i >= 0 && i < 4 ? widths[i] : 0;
    apply_viewport();
    run_audit();
}
static void print_page(void) {
    WebKitWebView *v = current_view();
    if (!v) return;
    WebKitPrintOperation *op = webkit_print_operation_new(v);
    webkit_print_operation_run_dialog(op, GTK_WINDOW(B.window));
    g_object_unref(op);
}

static void zoom_by(WebKitWebView *v, double factor) {
    double z = factor ? webkit_web_view_get_zoom_level(v) * factor : 1.0;
    webkit_web_view_set_zoom_level(v, CLAMP(z, 0.3, 3.0));
}

static gboolean on_key(GtkWidget *w, GdkEventKey *e, gpointer d) {
    (void)w; (void)d;
    WebKitWebView *v = current_view();
    gboolean ctrl = (e->state & GDK_CONTROL_MASK) != 0, shift = (e->state & GDK_SHIFT_MASK) != 0, alt = (e->state & GDK_MOD1_MASK) != 0;
    if (e->keyval == GDK_KEY_Escape && gtk_widget_get_visible(B.find_bar)) { close_find(); return TRUE; }
    if (!ctrl || !v) return FALSE;
    guint k = gdk_keyval_to_lower(e->keyval);
    if (k >= GDK_KEY_1 && k <= GDK_KEY_9) {
        gtk_notebook_set_current_page(GTK_NOTEBOOK(B.tabs), k == GDK_KEY_9 ? -1 : (int)(k - GDK_KEY_1));
        return TRUE;
    }
    if (alt) {
        if (k == GDK_KEY_i) webkit_web_inspector_show(webkit_web_view_get_inspector(v));
        else if (k == GDK_KEY_l) show_downloads();
        else return FALSE;
        return TRUE;
    }
    switch (k) {
    case GDK_KEY_t: open_tab(NULL, NULL, TRUE, NULL); gtk_widget_grab_focus(B.address); return TRUE;
    case GDK_KEY_w: close_current(); return TRUE;
    case GDK_KEY_l: gtk_widget_grab_focus(B.address); return TRUE;
    case GDK_KEY_r: webkit_web_view_reload(v); return TRUE;
    case GDK_KEY_bracketleft: webkit_web_view_go_back(v); return TRUE;
    case GDK_KEY_bracketright: webkit_web_view_go_forward(v); return TRUE;
    case GDK_KEY_f: show_find(); return TRUE;
    case GDK_KEY_d: toggle_bookmark(); return TRUE;
    case GDK_KEY_b: if (!shift) return FALSE; gtk_widget_set_visible(B.bookmarks_bar, !gtk_widget_get_visible(B.bookmarks_bar)); return TRUE;
    case GDK_KEY_y: case GDK_KEY_h: show_history(); return TRUE;
    case GDK_KEY_plus: case GDK_KEY_equal: zoom_by(v, 1.1); return TRUE;
    case GDK_KEY_minus: zoom_by(v, 1 / 1.1); return TRUE;
    case GDK_KEY_0: zoom_by(v, 0); return TRUE;
    case GDK_KEY_p: print_page(); return TRUE;
    case GDK_KEY_q: gtk_window_close(GTK_WINDOW(B.window)); return TRUE;
    default: return FALSE;
    }
}

static void on_back(void) { WebKitWebView *v = current_view(); if (v) webkit_web_view_go_back(v); }
static void on_forward(void) { WebKitWebView *v = current_view(); if (v) webkit_web_view_go_forward(v); }
static void on_reload(void) {
    WebKitWebView *v = current_view();
    if (!v) return;
    if (webkit_web_view_is_loading(v)) webkit_web_view_stop_loading(v); else webkit_web_view_reload(v);
}
static void on_new_tab(void) { open_tab(NULL, NULL, TRUE, NULL); gtk_widget_grab_focus(B.address); }
static void on_address(GtkEntry *e, gpointer d) { (void)d; go(gtk_entry_get_text(e)); }
static void on_switch(GtkNotebook *n, GtkWidget *page, guint i, gpointer d) {
    (void)n; (void)page; (void)i; (void)d;
    refresh_chrome();
    run_audit();
}

static GtkWidget *tool(GtkWidget *box, const char *icon, const char *label, void (*cb)(void)) {
    GtkWidget *b = gtk_button_new_from_icon_name(icon, GTK_ICON_SIZE_BUTTON);
    gtk_button_set_relief(GTK_BUTTON(b), GTK_RELIEF_NONE);
    gtk_widget_set_tooltip_text(b, label);
    atk_object_set_name(gtk_widget_get_accessible(b), label);
    g_signal_connect_swapped(b, "clicked", G_CALLBACK(cb), NULL);
    gtk_box_pack_start(GTK_BOX(box), b, FALSE, FALSE, 0);
    return b;
}

static void build_window(GtkWidget *window, int width, int height) {
    B.window = window;
    gtk_window_set_default_size(GTK_WINDOW(window), width, height);
    GtkWidget *root = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_set_size_request(root, width < 640 || !B.mirror ? -1 : width, B.mirror ? height : -1);
    gtk_container_add(GTK_CONTAINER(window), root);

    GtkWidget *bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4);
    gtk_container_set_border_width(GTK_CONTAINER(bar), 5);
    B.back = tool(bar, "go-previous-symbolic", "Back", on_back);
    B.forward = tool(bar, "go-next-symbolic", "Forward", on_forward);
    B.reload = tool(bar, "view-refresh-symbolic", "Reload", on_reload);
    tool(bar, "tab-new-symbolic", "New Tab", on_new_tab);
    B.address = gtk_entry_new();
    gtk_entry_set_placeholder_text(GTK_ENTRY(B.address), "Search or enter address");
    atk_object_set_name(gtk_widget_get_accessible(B.address), "Address");
    g_signal_connect(B.address, "activate", G_CALLBACK(on_address), NULL);
    B.completions = gtk_list_store_new(1, G_TYPE_STRING);
    GtkEntryCompletion *comp = gtk_entry_completion_new();
    gtk_entry_completion_set_model(comp, GTK_TREE_MODEL(B.completions));
    gtk_entry_completion_set_text_column(comp, 0);
    gtk_entry_set_completion(GTK_ENTRY(B.address), comp);
    g_object_unref(comp);
    gtk_box_pack_start(GTK_BOX(bar), B.address, TRUE, TRUE, 4);
    B.star = tool(bar, "non-starred-symbolic", "Bookmark This Page", toggle_bookmark);
    tool(bar, "emblem-synchronizing-symbolic", "Sync Chrome", sync_chrome);
    tool(bar, "emblem-ok-symbolic", "QA Inspector", toggle_drawer);
    tool(bar, "folder-download-symbolic", "Downloads", show_downloads);
    tool(bar, "document-open-recent-symbolic", "History", show_history);
    gtk_box_pack_start(GTK_BOX(root), bar, FALSE, FALSE, 0);

    B.bookmarks_bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 2);
    gtk_box_pack_start(GTK_BOX(root), B.bookmarks_bar, FALSE, FALSE, 0);

    B.find_bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4);
    B.find_entry = gtk_search_entry_new();
    g_signal_connect(B.find_entry, "changed", G_CALLBACK(on_find_changed), NULL);
    g_signal_connect(B.find_entry, "activate", G_CALLBACK(on_find_next), NULL);
    gtk_box_pack_start(GTK_BOX(B.find_bar), B.find_entry, FALSE, FALSE, 5);
    tool(B.find_bar, "window-close-symbolic", "Close Find Bar", close_find);
    gtk_box_pack_start(GTK_BOX(root), B.find_bar, FALSE, FALSE, 0);

    GtkWidget *mid = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    B.tabs = gtk_notebook_new();
    gtk_notebook_set_scrollable(GTK_NOTEBOOK(B.tabs), TRUE);
    g_signal_connect_after(B.tabs, "switch-page", G_CALLBACK(on_switch), NULL);
    gtk_box_pack_start(GTK_BOX(mid), B.tabs, TRUE, TRUE, 0);
    B.drawer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4);
    gtk_widget_set_size_request(B.drawer, 320, -1);
    B.viewport_box = gtk_combo_box_text_new();
    const char *names[] = {"Fit", "375px", "1280px", "1920px"};
    for (int i = 0; i < 4; i++) gtk_combo_box_text_append_text(GTK_COMBO_BOX_TEXT(B.viewport_box), names[i]);
    gtk_combo_box_set_active(GTK_COMBO_BOX(B.viewport_box), 0);
    atk_object_set_name(gtk_widget_get_accessible(B.viewport_box), "Viewport width");
    g_signal_connect(B.viewport_box, "changed", G_CALLBACK(on_viewport), NULL);
    gtk_box_pack_start(GTK_BOX(B.drawer), B.viewport_box, FALSE, FALSE, 4);
    B.drawer_text = gtk_text_view_new();
    gtk_text_view_set_editable(GTK_TEXT_VIEW(B.drawer_text), FALSE);
    gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(B.drawer_text), GTK_WRAP_WORD_CHAR);
    GtkWidget *sw = gtk_scrolled_window_new(NULL, NULL);
    gtk_container_add(GTK_CONTAINER(sw), B.drawer_text);
    gtk_box_pack_start(GTK_BOX(B.drawer), sw, TRUE, TRUE, 0);
    gtk_box_pack_start(GTK_BOX(mid), B.drawer, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(root), mid, TRUE, TRUE, 0);

    B.status = gtk_label_new("");
    gtk_label_set_xalign(GTK_LABEL(B.status), 0);
    gtk_label_set_ellipsize(GTK_LABEL(B.status), PANGO_ELLIPSIZE_MIDDLE);
    gtk_box_pack_start(GTK_BOX(root), B.status, FALSE, FALSE, 2);

    gtk_widget_show_all(window);
    gtk_widget_hide(B.find_bar);
    gtk_widget_hide(B.drawer);
    render_bookmarks();
    fill_completions();
}

static void init_state(const char *jar, const char *data_dir, gboolean mirror) {
    memset(&B, 0, sizeof B);
    B.mirror = mirror;
    B.jar_path = g_strdup(jar ? jar : "");
    B.data_dir = g_strdup(data_dir ? data_dir : "");
    B.js = jsc_context_new();
    B.downloads = g_ptr_array_new_with_free_func(g_free);
    B.bookmarks = load_list("bookmarks.json");
    B.history = load_list("history.json");
    if (mirror) {
        B.context = webkit_web_context_new_ephemeral();
    } else {
        char *data = g_build_filename(B.data_dir, "webdata", NULL), *cache = g_build_filename(B.data_dir, "cache", NULL);
        WebKitWebsiteDataManager *dm = webkit_website_data_manager_new("base-data-directory", data, "base-cache-directory", cache, NULL);
        B.context = webkit_web_context_new_with_website_data_manager(dm);
        char *cookies = data_file("cookies.sqlite");
        webkit_cookie_manager_set_persistent_storage(webkit_web_context_get_cookie_manager(B.context), cookies, WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE);
        g_free(cookies); g_free(data); g_free(cache);
        g_object_unref(dm);
    }
    B.content = webkit_user_content_manager_new();
    WebKitUserScript *script = webkit_user_script_new(CONSOLE_JS, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
                                                      WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, NULL, NULL);
    webkit_user_content_manager_add_script(B.content, script);
    webkit_user_script_unref(script);
    g_signal_connect(B.context, "download-started", G_CALLBACK(on_download_started), NULL);
}

static char *lock_jar_linux(const char *jar_path) {
    if (!jar_path || !*jar_path) return NULL;
    char *lock = g_strdup_printf("%s.lock", jar_path);
    for (int i = 0; i < 400; i++) {
        int fd = open(lock, O_WRONLY | O_CREAT | O_EXCL, 0600);
        if (fd >= 0) { close(fd); return lock; }
        struct stat st;
        if (stat(lock, &st) == 0 && (time(NULL) - st.st_mtime) > 10) unlink(lock);
        g_usleep(5000);
    }
    g_free(lock);
    return NULL;
}

static void export_done(GObject *o, GAsyncResult *r, gpointer loop) {
    GError *e = NULL;
    GList *all = webkit_cookie_manager_get_all_cookies_finish(WEBKIT_COOKIE_MANAGER(o), r, &e);
    if (e) {
        g_warning("clackium: cannot read cookies: %s", e->message);
        g_clear_error(&e);
    } else {
        /* Lock the jar, reload on-disk entries, and only overwrite entries that actually
         * changed in WebKit since import; never clobber newer values written by another process. */
        char *lock = lock_jar_linux(B.jar_path);
        if (!lock) {
            g_list_free_full(all, (GDestroyNotify)soup_cookie_free);
            g_main_loop_quit(loop);
            return;
        }
        JSCValue *old = read_json(B.jar_path);
        gboolean is_object = !old || !jsc_value_is_array(old);
        JSCValue *prior = !old ? NULL : jsc_value_is_array(old) ? g_object_ref(old) : jsc_value_object_get_property(old, "cookies");
        GHashTable *disk_map = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_object_unref);
        for (int i = 0; i < array_len(prior); i++) {
            JSCValue *entry = jsc_value_object_get_property_at_index(prior, i);
            if (jsc_value_is_object(entry)) {
                char *name = prop_string(entry, "name"), *domain = prop_string(entry, "domain"), *path = prop_string(entry, "path");
                g_hash_table_replace(disk_map, cookie_key(name, domain, path), g_object_ref(entry));
                g_free(name); g_free(domain); g_free(path);
            }
            g_object_unref(entry);
        }
        JSCValue *list = jsc_value_new_array(B.js, G_TYPE_NONE);
        int n = 0;
        GHashTable *stored = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
        for (GList *l = all; l; l = l->next) {
            SoupCookie *c = l->data;
            GDateTime *exp = soup_cookie_get_expires(c);
            long long exp_s = exp ? (long long)g_date_time_to_unix(exp) : 0;
            int is_sec = soup_cookie_get_secure(c) ? 1 : 0;
            int is_ho = soup_cookie_get_http_only(c) ? 1 : 0;
            SoupSameSitePolicy ss = soup_cookie_get_same_site_policy(c);
            const char *ss_norm = ss == SOUP_SAME_SITE_POLICY_STRICT ? "strict" : ss == SOUP_SAME_SITE_POLICY_LAX ? "lax" : "";
            char *key = cookie_key(soup_cookie_get_name(c), soup_cookie_get_domain(c), soup_cookie_get_path(c));
            char *fp = g_strdup_printf("%s\n%lld\n%d\n%d\n%s", soup_cookie_get_value(c), exp_s, is_sec, is_ho, ss_norm);
            const char *base_fp = jar_imported ? g_hash_table_lookup(jar_imported, key) : NULL;
            JSCValue *disk_entry = g_hash_table_lookup(disk_map, key);
            g_hash_table_add(stored, key);
            if (base_fp && disk_entry && g_strcmp0(base_fp, fp) == 0) {
                /* Unchanged in WebKit since import — preserve whatever is on disk now. */
                jsc_value_object_set_property_at_index(list, n++, disk_entry);
            } else {
                JSCValue *x = jsc_value_new_object(B.js, NULL, NULL);
#define SET(k, val) do { JSCValue *v_ = (val); jsc_value_object_set_property(x, k, v_); g_object_unref(v_); } while (0)
                SET("name", jsc_value_new_string(B.js, soup_cookie_get_name(c)));
                SET("value", jsc_value_new_string(B.js, soup_cookie_get_value(c)));
                SET("domain", jsc_value_new_string(B.js, soup_cookie_get_domain(c)));
                SET("path", jsc_value_new_string(B.js, soup_cookie_get_path(c)));
                SET("expires", jsc_value_new_number(B.js, (double)exp_s));
                SET("secure", jsc_value_new_boolean(B.js, is_sec != 0));
                SET("http_only", jsc_value_new_boolean(B.js, is_ho != 0));
                SET("same_site", jsc_value_new_string(B.js, ss == SOUP_SAME_SITE_POLICY_LAX ? "Lax" : ss == SOUP_SAME_SITE_POLICY_STRICT ? "Strict" : ""));
#undef SET
                jsc_value_object_set_property_at_index(list, n++, x);
                g_object_unref(x);
            }
            g_free(fp);
        }
        double now = (double)(g_get_real_time() / G_USEC_PER_SEC);
        for (int i = 0; i < array_len(prior); i++) {
            JSCValue *entry = jsc_value_object_get_property_at_index(prior, i);
            if (jsc_value_is_object(entry)) {
                char *name = prop_string(entry, "name"), *domain = prop_string(entry, "domain"), *path = prop_string(entry, "path");
                char *key = cookie_key(name, domain, path);
                double expires = prop_number(entry, "expires");
                if (!g_hash_table_contains(stored, key) && !(jar_imported && g_hash_table_contains(jar_imported, key)) &&
                    (expires <= 0 || expires > now))
                    jsc_value_object_set_property_at_index(list, n++, entry);
                g_free(key); g_free(name); g_free(domain); g_free(path);
            }
            g_object_unref(entry);
        }
        g_clear_object(&prior);
        g_hash_table_destroy(disk_map);
        g_hash_table_destroy(stored);
        if (is_object) {
            JSCValue *wrap = jsc_value_new_object(B.js, NULL, NULL);
            jsc_value_object_set_property(wrap, "cookies", list);
            write_json(wrap, B.jar_path);
            g_object_unref(wrap);
        } else {
            write_json(list, B.jar_path);
        }
        unlink(lock);
        g_free(lock);
        g_object_unref(list);
        g_clear_object(&old);
        g_list_free_full(all, (GDestroyNotify)soup_cookie_free);
    }
    g_main_loop_quit(loop);
}

static gboolean on_delete(GtkWidget *w, GdkEvent *e, gpointer d) {
    (void)w; (void)e; (void)d;
    if (*B.jar_path) {
        GMainLoop *loop = g_main_loop_new(NULL, FALSE);
        webkit_cookie_manager_get_all_cookies(webkit_web_context_get_cookie_manager(B.context), NULL, export_done, loop);
        g_main_loop_run(loop);
        g_main_loop_unref(loop);
    }
    gtk_main_quit();
    return FALSE;
}

int ck_gui_run(const char *initial_url, const char *cookie_jar_path, const char *data_dir) {
    if (!gtk_init_check(NULL, NULL)) {
        fprintf(stderr, "clackium: no display available for the desktop browser\n");
        return 1;
    }
    char *dir = data_dir && *data_dir ? g_strdup(data_dir) : g_build_filename(g_get_user_data_dir(), "clackium", NULL);
    g_mkdir_with_parents(dir, 0700);
    init_state(cookie_jar_path, dir, FALSE);
    g_free(dir);
    import_cookies();
    GtkWidget *win = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    build_window(win, 1440, 920);
    g_signal_connect(win, "key-press-event", G_CALLBACK(on_key), NULL);
    g_signal_connect(win, "delete-event", G_CALLBACK(on_delete), NULL);
    char *u = smart_url(initial_url);
    open_tab(u, NULL, TRUE, NULL);
    if (!u) gtk_widget_grab_focus(B.address);
    g_free(u);
    gtk_main();
    return 0;
}

/* ---- offscreen capture ---- */

static void pump(double seconds, const gboolean *done) {
    gint64 end = g_get_monotonic_time() + (gint64)(seconds * G_USEC_PER_SEC);
    while (g_get_monotonic_time() < end && !(done && *done)) {
        while (gtk_events_pending()) gtk_main_iteration();
        g_usleep(10000);
    }
}

/* Heap state shared with the callback: whoever finishes last frees it. */
typedef struct { cairo_surface_t *surface; gboolean done, abandoned; } Snap;

static void snapshot_done(GObject *o, GAsyncResult *r, gpointer data) {
    Snap *s = data;
    GError *e = NULL;
    s->surface = webkit_web_view_get_snapshot_finish(WEBKIT_WEB_VIEW(o), r, &e);
    if (e) g_warning("clackium: page snapshot failed: %s", e->message);
    g_clear_error(&e);
    if (s->abandoned) {
        if (s->surface) cairo_surface_destroy(s->surface);
        g_free(s);
        return;
    }
    s->done = TRUE;
}

/* Renders into an offscreen window, so nothing appears on the display. Returns NULL on success. */
static char *mirror(const char *url, const char *out_png, int width, int height) {
    if (!out_png || !*out_png) return g_strdup("output path is empty");
    if (width < 640 || height < 420 || width > 4096 || height > 4096) return g_strdup("size must be between 640x420 and 4096x4096");
    if (!gtk_init_check(NULL, NULL)) return g_strdup("no display available (use a virtual X or Wayland server)");
    const char *dir = g_getenv("CLACKIUM_DATA_DIR");
    init_state("", dir ? dir : "", TRUE);
    GtkWidget *win = gtk_offscreen_window_new();
    build_window(win, width, height);
    char *u = smart_url(url);
    WebKitWebView *v = NULL;
    open_tab(u, NULL, TRUE, &v);
    g_free(u);
    pump(20, &B.load_done);
    gboolean loaded = B.load_done;
    pump(0.8, NULL);
    Snap *snap = g_new0(Snap, 1);
    webkit_web_view_get_snapshot(v, WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE, NULL, snapshot_done, snap);
    pump(10, &snap->done);
    cairo_surface_t *page = NULL;
    if (snap->done) { page = snap->surface; g_free(snap); }
    else snap->abandoned = TRUE;

    int scale = 2;
    cairo_surface_t *out = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width * scale, height * scale);
    cairo_t *cr = cairo_create(out);
    cairo_scale(cr, scale, scale);
    gtk_widget_draw(gtk_bin_get_child(GTK_BIN(win)), cr);
    int x = 0, y = 0;
    if (page && gtk_widget_translate_coordinates(GTK_WIDGET(v), win, 0, 0, &x, &y)) {
        cairo_set_source_surface(cr, page, x, y);
        cairo_paint(cr);
    }
    cairo_status_t st = cairo_surface_write_to_png(out, out_png);
    cairo_destroy(cr);
    cairo_surface_destroy(out);
    char *failure = NULL;
    if (st != CAIRO_STATUS_SUCCESS) failure = g_strdup(cairo_status_to_string(st));
    else if (!page) failure = g_strdup("page snapshot failed");
    else if (!loaded) failure = g_strdup("page load timed out after 20s (partial capture written)");
    if (page) cairo_surface_destroy(page);
    gtk_widget_destroy(win);
    return failure;
}

int ck_gui_mirror_screenshot(const char *url, const char *out_png, int width, int height) {
    char *err = mirror(url, out_png, width, height);
    if (!err) return 0;
    fprintf(stderr, "clackium: mirror screenshot: %s\n", err);
    g_free(err);
    return 1;
}

/* ---- Clack FFI ---- */

int64_t ck_guiffi_run(ClackString url, ClackString jar, ClackString data_dir) {
    ClackCStr u, j, d;
    if (!clack_cstr_open(&u, url)) return 2;
    if (!clack_cstr_open(&j, jar)) { clack_cstr_free(u.heap); return 2; }
    if (!clack_cstr_open(&d, data_dir)) { clack_cstr_free(u.heap); clack_cstr_free(j.heap); return 2; }
    int rc = ck_gui_run(u.p, j.p, d.p);
    clack_cstr_free(u.heap); clack_cstr_free(j.heap); clack_cstr_free(d.heap);
    return rc;
}

ClackString ck_guiffi_mirror(ClackString url, ClackString out_png, int64_t width, int64_t height) {
    ClackCStr u, o;
    if (!clack_cstr_open(&u, url)) return clack_str_from_cstr("url contains a NUL byte");
    if (!clack_cstr_open(&o, out_png)) { clack_cstr_free(u.heap); return clack_str_from_cstr("path contains a NUL byte"); }
    char *err = mirror(u.p, o.p, (int)width, (int)height);
    clack_cstr_free(u.heap); clack_cstr_free(o.heap);
    ClackString res = clack_str_from_cstr(err ? err : "");
    g_free(err);
    return res;
}
