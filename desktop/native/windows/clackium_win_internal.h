/* SPDX-License-Identifier: Apache-2.0
 *
 * clackium_win_internal.h - Shared internal declarations for Clackium Windows Desktop.
 *
 * CRITICAL PICOSOFT / PORTABILITY RULE:
 *   Never statically reference SetProcessInformation, SetThreadInformation,
 *   CryptUnprotectData, or DCompositionCreateDevice. Always resolve them
 *   dynamically via LoadLibraryW + GetProcAddress.
 */
#ifndef CLACKIUM_WIN_INTERNAL_H
#define CLACKIUM_WIN_INTERNAL_H

#ifndef COBJMACROS
#define COBJMACROS
#endif
#ifndef CINTERFACE
#define CINTERFACE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef _CRT_SECURE_NO_WARNINGS
#define _CRT_SECURE_NO_WARNINGS
#endif

#include <ctype.h>
#include <math.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <windows.h>
#include <bcrypt.h>
#include <dwmapi.h>
#include <objbase.h>
#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <shobjidl.h>
#include <winhttp.h>

#if defined(__has_include)
#if __has_include("windows/webview2_shim.h")
#include "windows/webview2_shim.h"
#elif __has_include("webview2_shim.h")
#include "webview2_shim.h"
#endif
#else
#include "windows/webview2_shim.h"
#endif

#include "bezel_platform.h"

#define CLACKIUM_VERSION "0.7.10"
#define CLACKIUM_DEFAULT_REPO "michael-berardi/clackium"
#define CK_MAX_TABS 64
#define CK_MAX_HOSTS 128
#define CK_MAX_BOOKMARKS 512
#define CK_MAX_FOLDERS 64
#define CK_MAX_HISTORY 120
#define CK_MAX_DOWNLOADS 64
#define CK_MAX_WEBAPPS 64

/* Local static GUID definitions (avoids MSVC __declspec(selectany) duplicate symbol issues on MinGW). */
static const GUID CK_IID_IUnknown = {
    0x00000000, 0x0000, 0x0000,
    { 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 }
};
static const GUID CK_IID_ICoreWebView2Environment3 = {
    0x80a22ae3, 0xbe7c, 0x4ce2,
    { 0xaf, 0xe1, 0x5a, 0x50, 0x05, 0x6c, 0xde, 0xeb }
};
static const GUID CK_IID_ICoreWebView2Environment10 = {
    0xee0eb9df, 0x6f12, 0x46ce,
    { 0xb5, 0x3f, 0x3f, 0x47, 0xb9, 0xc9, 0x28, 0xe0 }
};
static const GUID CK_IID_ICoreWebView2Controller2 = {
    0xc979903e, 0xd4ca, 0x4228,
    { 0x92, 0xeb, 0x47, 0xee, 0x3f, 0xa9, 0x6e, 0xab }
};
static const GUID CK_IID_ICoreWebView2_3 = {
    0xA0D6DF20, 0x3B92, 0x416D,
    { 0xAA, 0x0C, 0x43, 0x7A, 0x9C, 0x72, 0x78, 0x57 }
};
static const GUID CK_IID_ICoreWebView2_13 = {
    0xf75f09a8, 0x667e, 0x4983,
    { 0x88, 0xd6, 0xc8, 0x77, 0x3f, 0x31, 0x5e, 0x84 }
};
static const GUID CK_IID_ICoreWebView2_8 = {
    0xE9632730, 0x6E1E, 0x43AB,
    { 0xB7, 0xB8, 0x7B, 0x2C, 0x9E, 0x62, 0xE0, 0x94 }
};
static const GUID CK_IID_ICoreWebView2_19 = {
    0x6921f954, 0x79b0, 0x437f,
    { 0xa9, 0x97, 0xc8, 0x58, 0x11, 0x89, 0x7c, 0x68 }
};
static const GUID CK_IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler = {
    0x6c4819f3, 0xc9b7, 0x4260,
    { 0x81, 0x27, 0xc9, 0xf5, 0xbd, 0xe7, 0xf6, 0x8c }
};
static const GUID CK_IID_ICoreWebView2NavigationStartingEventHandler = {
    0x9adbe429, 0xf36d, 0x432b,
    { 0x9d, 0xdc, 0xf8, 0x88, 0x1f, 0xbd, 0x76, 0xe3 }
};
static const GUID CK_IID_ICoreWebView2NavigationCompletedEventHandler = {
    0xd33a35bf, 0x1c49, 0x4f98,
    { 0x93, 0xab, 0x00, 0x6e, 0x05, 0x33, 0xfe, 0x1c }
};
static const GUID CK_IID_ICoreWebView2SourceChangedEventHandler = {
    0x3c067f9f, 0x5388, 0x4772,
    { 0x8b, 0x48, 0x79, 0xf7, 0xef, 0x1a, 0xb3, 0x7c }
};
static const GUID CK_IID_ICoreWebView2HistoryChangedEventHandler = {
    0xc79a420c, 0xefd9, 0x4058,
    { 0x92, 0x95, 0x3e, 0x8b, 0x4b, 0xca, 0xb6, 0x45 }
};
static const GUID CK_IID_ICoreWebView2DocumentTitleChangedEventHandler = {
    0xf5f2b923, 0x953e, 0x4042,
    { 0x9f, 0x95, 0xf3, 0xa1, 0x18, 0xe1, 0xaf, 0xd4 }
};
static const GUID CK_IID_ICoreWebView2NewWindowRequestedEventHandler = {
    0xd4c185fe, 0xc81c, 0x4989,
    { 0x97, 0xaf, 0x2d, 0x3f, 0xa7, 0xab, 0x56, 0x51 }
};
static const GUID CK_IID_ICoreWebView2WebMessageReceivedEventHandler = {
    0x57213f19, 0x00e6, 0x49fa,
    { 0x8e, 0x07, 0x89, 0x8e, 0xa0, 0x1e, 0xcb, 0xd2 }
};
static const GUID CK_IID_ICoreWebView2WebResourceRequestedEventHandler = {
    0xab00b74c, 0x15f1, 0x4646,
    { 0x80, 0xe8, 0xe7, 0x63, 0x41, 0xd2, 0x5d, 0x71 }
};
static const GUID CK_IID_ICoreWebView2TrySuspendCompletedHandler = {
    0x00f206a7, 0x9d17, 0x4605,
    { 0x91, 0xf6, 0x4e, 0x8e, 0x4d, 0xe1, 0x92, 0xe3 }
};
static const GUID CK_IID_ICoreWebView2ExecuteScriptCompletedHandler = {
    0x49511172, 0xcc67, 0x4bca,
    { 0x99, 0x23, 0x13, 0x71, 0x12, 0xf4, 0xc4, 0xcc }
};
static const GUID CK_IID_ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler = {
    0xb99369f3, 0x9b11, 0x47b5,
    { 0xbc, 0x6f, 0x8e, 0x78, 0x95, 0xfc, 0xea, 0x17 }
};
static const GUID CK_CLSID_ShellLink = {
    0x00021401, 0x0000, 0x0000,
    { 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 }
};
static const GUID CK_IID_IShellLinkW = {
    0x000214F9, 0x0000, 0x0000,
    { 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 }
};
static const GUID CK_IID_IPersistFile = {
    0x0000010b, 0x0000, 0x0000,
    { 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 }
};

/* ---- Dynamic string buffer & JSON builder ---- */

typedef struct CKBuf {
    char *data;
    size_t len;
    size_t cap;
} CKBuf;

void ck_buf_init(CKBuf *b);
void ck_buf_free(CKBuf *b);
int ck_buf_reserve(CKBuf *b, size_t extra);
int ck_buf_append_n(CKBuf *b, const char *s, size_t n);
int ck_buf_append(CKBuf *b, const char *s);
int ck_buf_append_char(CKBuf *b, char c);
int ck_buf_appendf(CKBuf *b, const char *fmt, ...);
int ck_buf_append_json_str(CKBuf *b, const char *s);
char *ck_buf_take_bezel(CKBuf *b);

/* ---- UTF-8 / UTF-16 & filesystem helpers ---- */

WCHAR *ck_utf8_to_wide(const char *s);
char *ck_wide_to_utf8(const WCHAR *w);
char *ck_strdup(const char *s);
LPWSTR ck_wcsdup(const WCHAR *s);
int ck_win_data_dir_w(WCHAR *out, size_t cap);
int ck_win_ensure_dir_w(const WCHAR *path);
char *ck_read_file_utf8_w(const WCHAR *path, size_t *out_len);
int ck_write_file_atomic_w(const WCHAR *path, const void *bytes, size_t len);
void ck_extract_host(const char *url, char *out, size_t cap);
void ck_normalize_host(const char *raw, char *out, size_t cap);
char *ck_base64_encode(const uint8_t *data, size_t len);

/* ---- Lightweight JSON payload readers ---- */

int ck_json_get_string(const char *json, const char *key, char *out, size_t cap);
int ck_json_get_bool(const char *json, const char *key, int fallback);
double ck_json_get_double(const char *json, const char *key, double fallback);
int ck_json_get_int(const char *json, const char *key, int fallback);

/* ---- Shield module (clackium_shield_win.c) ---- */

int ck_shield_rule_count(void);
int ck_shield_host_in_list(const char *host, char **list, int count);
int ck_shield_is_blocked_url(const char *req_url, const char *page_host,
                             char **disabled_hosts, int disabled_count);
int ck_shield_strip_url(const char *url, char *out, size_t cap);
WCHAR *ck_shield_build_user_script_w(char **disabled_hosts, int disabled_count);

/* ---- Smart Dark Mode module (clackium_darkmode_win.c) ---- */

WCHAR *ck_darkmode_build_user_script_w(int global_enabled,
                                       char **disabled_hosts, int disabled_count);
WCHAR *ck_darkmode_toggle_script_w(int enabled);

/* ---- Favicons module (clackium_favicons_win.c) ---- */

typedef void (*CKFaviconReadyFn)(const char *host, const char *data_url, void *ctx);

void ck_favicons_set_private(int is_private);
void ck_favicons_init(void);
void ck_favicons_shutdown(void);
const char *ck_favicons_get_cached(const char *raw_host);
void ck_favicons_append_json(CKBuf *b);
void ck_favicons_prefetch_async(const char *url, CKFaviconReadyFn cb, void *ctx);

/* ---- Updater module (clackium_updater_win.c) ---- */

typedef struct CKUpdateInfo {
    int available;
    int skipped;
    int disabled;
    char latest[64];
    char download_url[512];
    char checksums_url[512];
    char notes[2048];
    char error[256];
} CKUpdateInfo;

int ck_updater_checks_disabled(void);
int ck_updater_is_newer(const char *candidate, const char *current);
void ck_updater_skip_version(const char *version);
int ck_updater_sha256_file_w(const WCHAR *path, char hex_out[65]);
int ck_updater_check_sync(const char *repo, const char *current_version,
                          int force, CKUpdateInfo *out);
int ck_updater_install_sync(const char *repo, const char *version,
                            char *err_out, size_t err_cap);

/* ---- Standalone Web Apps module (clackium_webapps_win.c) ---- */

void ck_webapps_init(void);
void ck_webapps_shutdown(void);
void ck_webapps_append_json(CKBuf *b);
int ck_webapps_install(const char *name, const char *url, const char *icon_url,
                       const char *theme_color, int open_after,
                       char *out_id, size_t id_cap,
                       char *err_out, size_t err_cap);
int ck_webapps_open(const char *id_or_name);
int ck_webapps_reveal(const char *id_or_name);
int ck_webapps_remove(const char *id_or_name);
int ck_webapps_find_by_id(const char *id, char *out_name, size_t name_cap,
                          char *out_url, size_t url_cap);

#endif /* CLACKIUM_WIN_INTERNAL_H */
