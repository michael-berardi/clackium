/* SPDX-License-Identifier: Apache-2.0
 *
 * clackium_webapps_win.c - Standalone Web App registry & .lnk shortcut creator in %LOCALAPPDATA%\Clackium\WebApps\.
 *
 * Schema compatibility with src/webapp.cl:
 * Accepts and emits BOTH appPath/path and iconUrl/iconDataUrl, preserving
 * scope, host, clackiumVersion, and engine without losing fields on rewrite.
 */
#include "clackium_win_internal.h"

typedef struct CKWebApp {
    char id[96];
    char name[128];
    char url[512];
    char scope[512];
    char host[256];
    char icon_url[512];
    char icon_data_url[2048];
    char theme_color[32];
    char clackium_version[32];
    char engine[32];
    char app_path[512];
    char lnk_path[512];
} CKWebApp;

static CKWebApp g_apps[CK_MAX_WEBAPPS];
static int g_app_count = 0;

static void ck_webapps_dir_w(WCHAR *out, size_t cap)
{
    WCHAR dir[MAX_PATH];
    if (ck_win_data_dir_w(dir, MAX_PATH)) {
        _snwprintf(out, cap, L"%ls\\WebApps", dir);
    } else {
        _snwprintf(out, cap, L"WebApps");
    }
    out[cap - 1] = 0;
    ck_win_ensure_dir_w(out);
}

static void ck_webapps_registry_path_w(WCHAR *out, size_t cap)
{
    WCHAR dir[MAX_PATH];
    if (ck_win_data_dir_w(dir, MAX_PATH)) {
        _snwprintf(out, cap, L"%ls\\webapps.json", dir);
    } else {
        _snwprintf(out, cap, L"webapps.json");
    }
    out[cap - 1] = 0;
}

static uint32_t ck_fnv1a(const char *s)
{
    uint32_t h = 2166136261u;
    for (; s && *s; s++) {
        h ^= (uint8_t)*s;
        h *= 16777619u;
    }
    return h;
}

static void ck_make_slug(const char *name, const char *url, char *out, size_t cap)
{
    size_t i = 0, j = 0;
    int last_dash = 0;
    char tmp[64];
    for (i = 0; name && name[i] && j + 1 < sizeof(tmp) - 10; i++) {
        unsigned char c = (unsigned char)name[i];
        if (isalnum(c)) {
            tmp[j++] = (char)tolower(c);
            last_dash = 0;
        } else if (!last_dash && j > 0) {
            tmp[j++] = '-';
            last_dash = 1;
        }
    }
    while (j > 0 && tmp[j - 1] == '-') j--;
    tmp[j] = '\0';
    if (!tmp[0]) snprintf(tmp, sizeof(tmp), "webapp");
    snprintf(out, cap, "%s-%08x", tmp, ck_fnv1a(url ? url : name));
}

static void ck_extract_origin(const char *url, char *out, size_t cap)
{
    const char *p, *slash;
    size_t n;
    if (!out || cap == 0) return;
    out[0] = '\0';
    if (!url || !*url) return;
    p = strstr(url, "://");
    if (!p) {
        snprintf(out, cap, "%s", url);
        return;
    }
    slash = strchr(p + 3, '/');
    if (!slash) {
        snprintf(out, cap, "%s/", url);
        return;
    }
    n = (size_t)(slash - url) + 1;
    if (n >= cap) n = cap - 1;
    memcpy(out, url, n);
    out[n] = '\0';
}

static const char *ck_find_obj_end(const char *start)
{
    const char *p = start;
    int depth = 0;
    int in_str = 0;
    if (!p || *p != '{') return NULL;
    for (; *p; p++) {
        if (in_str) {
            if (*p == '\\' && p[1]) { p++; continue; }
            if (*p == '"') in_str = 0;
            continue;
        }
        if (*p == '"') { in_str = 1; continue; }
        if (*p == '{') depth++;
        else if (*p == '}') {
            depth--;
            if (depth == 0) return p;
        }
    }
    return NULL;
}

static void ck_webapps_save(void)
{
    CKBuf b;
    WCHAR path[MAX_PATH];
    ck_buf_init(&b);
    ck_webapps_append_json(&b);
    ck_webapps_registry_path_w(path, MAX_PATH);
    if (b.data) ck_write_file_atomic_w(path, b.data, b.len);
    ck_buf_free(&b);
}

void ck_webapps_init(void)
{
    WCHAR path[MAX_PATH];
    char *json;
    const char *p;

    g_app_count = 0;
    ck_webapps_registry_path_w(path, MAX_PATH);
    json = ck_read_file_utf8_w(path, NULL);
    if (!json) return;

    p = json;
    while ((p = strchr(p, '{')) != NULL && g_app_count < CK_MAX_WEBAPPS) {
        const char *end = ck_find_obj_end(p);
        char *obj;
        CKWebApp a;
        if (!end) break;
        obj = (char *)malloc((size_t)(end - p) + 2);
        if (!obj) break;
        memcpy(obj, p, (size_t)(end - p) + 1);
        obj[(size_t)(end - p) + 1] = '\0';
        memset(&a, 0, sizeof(a));
        ck_json_get_string(obj, "id", a.id, sizeof(a.id));
        ck_json_get_string(obj, "name", a.name, sizeof(a.name));
        ck_json_get_string(obj, "url", a.url, sizeof(a.url));
        ck_json_get_string(obj, "scope", a.scope, sizeof(a.scope));
        ck_json_get_string(obj, "host", a.host, sizeof(a.host));
        ck_json_get_string(obj, "iconUrl", a.icon_url, sizeof(a.icon_url));
        ck_json_get_string(obj, "iconDataUrl", a.icon_data_url, sizeof(a.icon_data_url));
        ck_json_get_string(obj, "themeColor", a.theme_color, sizeof(a.theme_color));
        ck_json_get_string(obj, "clackiumVersion", a.clackium_version, sizeof(a.clackium_version));
        ck_json_get_string(obj, "engine", a.engine, sizeof(a.engine));
        ck_json_get_string(obj, "appPath", a.app_path, sizeof(a.app_path));
        ck_json_get_string(obj, "path", a.lnk_path, sizeof(a.lnk_path));
        free(obj);

        /* Cross-populate aliases so CLI and Desktop consumers both work seamlessly. */
        if (!a.app_path[0] && a.lnk_path[0])
            snprintf(a.app_path, sizeof(a.app_path), "%s", a.lnk_path);
        if (!a.lnk_path[0] && a.app_path[0])
            snprintf(a.lnk_path, sizeof(a.lnk_path), "%s", a.app_path);
        if (!a.icon_url[0] && a.icon_data_url[0])
            snprintf(a.icon_url, sizeof(a.icon_url), "%s", a.icon_data_url);
        if (!a.icon_data_url[0] && a.icon_url[0])
            snprintf(a.icon_data_url, sizeof(a.icon_data_url), "%s", a.icon_url);
        if (!a.host[0] && a.url[0])
            ck_extract_host(a.url, a.host, sizeof(a.host));
        if (!a.scope[0] && a.url[0])
            ck_extract_origin(a.url, a.scope, sizeof(a.scope));

        if (a.id[0] && a.url[0]) {
            g_apps[g_app_count++] = a;
        }
        p = end + 1;
    }
    free(json);
}

void ck_webapps_shutdown(void)
{
    g_app_count = 0;
}

void ck_webapps_append_json(CKBuf *b)
{
    int i;
    ck_buf_append_char(b, '[');
    for (i = 0; i < g_app_count; i++) {
        const char *icon_url = g_apps[i].icon_url[0] ? g_apps[i].icon_url : g_apps[i].icon_data_url;
        const char *icon_data = g_apps[i].icon_data_url[0] ? g_apps[i].icon_data_url : g_apps[i].icon_url;
        const char *app_path = g_apps[i].app_path[0] ? g_apps[i].app_path : g_apps[i].lnk_path;
        const char *lnk_path = g_apps[i].lnk_path[0] ? g_apps[i].lnk_path : g_apps[i].app_path;
        if (i > 0) ck_buf_append_char(b, ',');
        ck_buf_append(b, "{\"id\":");
        ck_buf_append_json_str(b, g_apps[i].id);
        ck_buf_append(b, ",\"name\":");
        ck_buf_append_json_str(b, g_apps[i].name);
        ck_buf_append(b, ",\"url\":");
        ck_buf_append_json_str(b, g_apps[i].url);
        ck_buf_append(b, ",\"scope\":");
        ck_buf_append_json_str(b, g_apps[i].scope);
        ck_buf_append(b, ",\"host\":");
        ck_buf_append_json_str(b, g_apps[i].host);
        ck_buf_append(b, ",\"iconUrl\":");
        ck_buf_append_json_str(b, icon_url);
        ck_buf_append(b, ",\"iconDataUrl\":");
        ck_buf_append_json_str(b, icon_data);
        ck_buf_append(b, ",\"themeColor\":");
        ck_buf_append_json_str(b, g_apps[i].theme_color);
        ck_buf_append(b, ",\"clackiumVersion\":");
        ck_buf_append_json_str(b, g_apps[i].clackium_version[0] ? g_apps[i].clackium_version : CLACKIUM_VERSION);
        ck_buf_append(b, ",\"engine\":");
        ck_buf_append_json_str(b, g_apps[i].engine[0] ? g_apps[i].engine : "bezel");
        ck_buf_append(b, ",\"appPath\":");
        ck_buf_append_json_str(b, app_path);
        ck_buf_append(b, ",\"path\":");
        ck_buf_append_json_str(b, lnk_path);
        ck_buf_append_char(b, '}');
    }
    ck_buf_append_char(b, ']');
}

static int ck_create_lnk_w(const WCHAR *lnk_path, const WCHAR *target_exe,
                           const WCHAR *args, const WCHAR *desc)
{
    IShellLinkW *psl = NULL;
    IPersistFile *ppf = NULL;
    HRESULT hr;
    int ok = 0;

    hr = CoCreateInstance(&CK_CLSID_ShellLink, NULL, CLSCTX_INPROC_SERVER,
                          &CK_IID_IShellLinkW, (void **)&psl);
    if (FAILED(hr) || !psl) return 0;

    psl->lpVtbl->SetPath(psl, target_exe);
    psl->lpVtbl->SetArguments(psl, args);
    psl->lpVtbl->SetDescription(psl, desc);
    psl->lpVtbl->SetIconLocation(psl, target_exe, 0);

    hr = psl->lpVtbl->QueryInterface(psl, &CK_IID_IPersistFile, (void **)&ppf);
    if (SUCCEEDED(hr) && ppf) {
        if (SUCCEEDED(ppf->lpVtbl->Save(ppf, lnk_path, TRUE))) ok = 1;
        ppf->lpVtbl->Release(ppf);
    }
    psl->lpVtbl->Release(psl);
    return ok;
}

int ck_webapps_install(const char *name, const char *url, const char *icon_url,
                       const char *theme_color, int open_after,
                       char *out_id, size_t id_cap,
                       char *err_out, size_t err_cap)
{
    CKWebApp a;
    WCHAR dir[MAX_PATH], lnk_w[MAX_PATH], exe_w[MAX_PATH], args_w[256];
    WCHAR *wname = NULL, *wid = NULL;
    char *lnk_u8 = NULL;
    int i, idx = -1;

    if (err_out && err_cap) err_out[0] = '\0';
    if (!url || !*url) {
        if (err_out) snprintf(err_out, err_cap, "URL is required");
        return 0;
    }

    if (strlen(url) >= sizeof(a.url)) {
        if (err_out) snprintf(err_out, err_cap, "Web app URL exceeds %zu bytes", sizeof(a.url) - 1);
        return 0;
    }

    memset(&a, 0, sizeof(a));
    snprintf(a.name, sizeof(a.name), "%s", (name && *name) ? name : url);
    strcpy(a.url, url);
    ck_extract_host(a.url, a.host, sizeof(a.host));
    ck_extract_origin(a.url, a.scope, sizeof(a.scope));
    if (icon_url && *icon_url) {
        snprintf(a.icon_url, sizeof(a.icon_url), "%s", icon_url);
        snprintf(a.icon_data_url, sizeof(a.icon_data_url), "%s", icon_url);
    }
    if (theme_color && *theme_color) snprintf(a.theme_color, sizeof(a.theme_color), "%s", theme_color);
    snprintf(a.clackium_version, sizeof(a.clackium_version), "%s", CLACKIUM_VERSION);
    snprintf(a.engine, sizeof(a.engine), "bezel");
    ck_make_slug(a.name, a.url, a.id, sizeof(a.id));

    ck_webapps_dir_w(dir, MAX_PATH);
    wid = ck_utf8_to_wide(a.id);
    wname = ck_utf8_to_wide(a.name);
    if (wid && wname && GetModuleFileNameW(NULL, exe_w, MAX_PATH)) {
        _snwprintf(lnk_w, MAX_PATH, L"%ls\\%ls.lnk", dir, wid);
        lnk_w[MAX_PATH - 1] = 0;
        _snwprintf(args_w, 256, L"--webapp %ls", wid);
        args_w[255] = 0;
        ck_create_lnk_w(lnk_w, exe_w, args_w, wname);
        lnk_u8 = ck_wide_to_utf8(lnk_w);
        if (lnk_u8) {
            snprintf(a.lnk_path, sizeof(a.lnk_path), "%s", lnk_u8);
            snprintf(a.app_path, sizeof(a.app_path), "%s", lnk_u8);
            free(lnk_u8);
        }
    }
    free(wid);
    free(wname);

    for (i = 0; i < g_app_count; i++) {
        if (strcmp(g_apps[i].id, a.id) == 0) {
            idx = i;
            break;
        }
    }
    if (idx >= 0) {
        if (!a.icon_url[0] && g_apps[idx].icon_url[0])
            snprintf(a.icon_url, sizeof(a.icon_url), "%s", g_apps[idx].icon_url);
        if (!a.icon_data_url[0] && g_apps[idx].icon_data_url[0])
            snprintf(a.icon_data_url, sizeof(a.icon_data_url), "%s", g_apps[idx].icon_data_url);
        if (!a.theme_color[0] && g_apps[idx].theme_color[0])
            snprintf(a.theme_color, sizeof(a.theme_color), "%s", g_apps[idx].theme_color);
        g_apps[idx] = a;
    } else if (g_app_count < CK_MAX_WEBAPPS) {
        g_apps[g_app_count++] = a;
    } else {
        if (err_out) snprintf(err_out, err_cap, "Maximum Web Apps limit reached");
        return 0;
    }
    ck_webapps_save();

    if (out_id && id_cap) snprintf(out_id, id_cap, "%s", a.id);
    if (open_after) ck_webapps_open(a.id);
    return 1;
}

static int ck_webapps_index_of(const char *id_or_name)
{
    int i;
    if (!id_or_name || !*id_or_name) return -1;
    for (i = 0; i < g_app_count; i++) {
        if (strcmp(g_apps[i].id, id_or_name) == 0 ||
            _stricmp(g_apps[i].name, id_or_name) == 0) {
            return i;
        }
    }
    return -1;
}

int ck_webapps_open(const char *id_or_name)
{
    int idx = ck_webapps_index_of(id_or_name);
    WCHAR exe_w[MAX_PATH], cmd[MAX_PATH * 2];
    WCHAR *wid;
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;

    if (idx < 0) return 0;
    if (!GetModuleFileNameW(NULL, exe_w, MAX_PATH)) return 0;
    wid = ck_utf8_to_wide(g_apps[idx].id);
    if (!wid) return 0;

    _snwprintf(cmd, ARRAYSIZE(cmd), L"\"%ls\" --webapp %ls", exe_w, wid);
    cmd[ARRAYSIZE(cmd) - 1] = 0;
    free(wid);

    memset(&si, 0, sizeof(si));
    si.cb = sizeof(si);
    memset(&pi, 0, sizeof(pi));
    if (CreateProcessW(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) {
        CloseHandle(pi.hProcess);
        CloseHandle(pi.hThread);
        return 1;
    }
    return 0;
}

int ck_webapps_reveal(const char *id_or_name)
{
    WCHAR dir[MAX_PATH];
    (void)id_or_name;
    ck_webapps_dir_w(dir, MAX_PATH);
    return (INT_PTR)ShellExecuteW(NULL, L"open", dir, NULL, NULL, SW_SHOWNORMAL) > 32 ? 1 : 0;
}

int ck_webapps_remove(const char *id_or_name)
{
    int idx = ck_webapps_index_of(id_or_name);
    if (idx < 0) return 0;
    if (g_apps[idx].lnk_path[0]) {
        WCHAR *wpath = ck_utf8_to_wide(g_apps[idx].lnk_path);
        if (wpath) {
            DeleteFileW(wpath);
            free(wpath);
        }
    }
    if (idx + 1 < g_app_count) {
        memmove(&g_apps[idx], &g_apps[idx + 1],
                sizeof(CKWebApp) * (size_t)(g_app_count - idx - 1));
    }
    g_app_count--;
    ck_webapps_save();
    return 1;
}

int ck_webapps_find_by_id(const char *id, char *out_name, size_t name_cap,
                          char *out_url, size_t url_cap)
{
    int idx = ck_webapps_index_of(id);
    if (idx < 0) return 0;
    if (out_url && strlen(g_apps[idx].url) >= url_cap) return 0;
    if (out_name && name_cap) snprintf(out_name, name_cap, "%s", g_apps[idx].name);
    if (out_url && url_cap) snprintf(out_url, url_cap, "%s", g_apps[idx].url);
    return 1;
}
