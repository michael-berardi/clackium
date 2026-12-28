/* Clack FFI shims over the platform C API. */
#include "clack_rt.h"
#include "clackium_platform.h"
#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#ifdef _WIN32
#include <direct.h>
#include <io.h>
#include <windows.h>
#else
#include <unistd.h>
#endif

/* Fallbacks: on Unix a build that links a GUI source overrides these weak symbols;
 * on Windows the CLI launches the separate Bezel desktop binary via src/gui.cl. */
#ifdef _WIN32
int ck_gui_run(const char *url, const char *jar, const char *dir) {
    (void)url; (void)jar; (void)dir;
    fputs("clackium: the desktop browser is not part of this build\n", stderr);
    return 1;
}
int ck_gui_mirror_screenshot(const char *url, const char *path, int w, int h) {
    (void)url; (void)path; (void)w; (void)h;
    fputs("clackium: the desktop browser is not part of this build\n", stderr);
    return 1;
}
#else
__attribute__((weak)) int ck_gui_run(const char *url, const char *jar, const char *dir) {
    (void)url; (void)jar; (void)dir;
    fputs("clackium: the desktop browser is not part of this build\n", stderr);
    return 1;
}
__attribute__((weak)) int ck_gui_mirror_screenshot(const char *url, const char *path, int w, int h) {
    (void)url; (void)path; (void)w; (void)h;
    fputs("clackium: the desktop browser is not part of this build\n", stderr);
    return 1;
}
#endif

static const char BAD_INPUT[] = "{\"ok\":false,\"error\":\"input_contains_nul\"}";

static ClackString take(char *out) {
    if (!out) return clack_str_from_cstr("{\"ok\":false,\"error\":\"render_null_response\"}");
    ClackString res = clack_str_from_cstr(out);
    free(out);
    return res;
}

ClackString ck_bridge_render_json(ClackString req) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, req)) return clack_str_from_cstr(BAD_INPUT);
    char *out = ck_render_exec_json(cs.p);
    clack_cstr_free(cs.heap);
    return take(out);
}

int64_t ck_bridge_render_available(void) {
    return ck_render_is_available() ? 1 : 0;
}

ClackString ck_bridge_jsc_eval(ClackString script) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, script)) return clack_str_from_cstr(BAD_INPUT);
    char *out = ck_jsc_eval_json(cs.p);
    clack_cstr_free(cs.heap);
    return take(out);
}

int64_t ck_bridge_session_open(ClackString opts) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, opts)) return -1;
    int64_t sid = ck_session_open(cs.p);
    clack_cstr_free(cs.heap);
    return sid;
}

ClackString ck_bridge_session_cmd(int64_t sid, ClackString cmd) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, cmd)) return clack_str_from_cstr(BAD_INPUT);
    char *out = ck_session_cmd(sid, cs.p);
    clack_cstr_free(cs.heap);
    return take(out);
}

int64_t ck_bridge_session_close(int64_t sid) {
    ck_session_close(sid);
    return 0;
}

#ifdef CLACKIUM_HEADLESS_ONLY
int64_t ck_bridge_gui_run(ClackString initial_url, ClackString cookie_jar_path, ClackString data_dir) {
    (void)initial_url; (void)cookie_jar_path; (void)data_dir;
    fprintf(stderr, "clackium-headless: desktop GUI is not included in the headless build; install Clackium for desktop mode\n");
    return 1;
}
int64_t ck_guiffi_run(ClackString url, ClackString jar, ClackString data_dir) {
    (void)url; (void)jar; (void)data_dir;
    fprintf(stderr, "clackium-headless: desktop GUI is not included in the headless build; install Clackium for desktop mode\n");
    return 1;
}
ClackString ck_guiffi_mirror(ClackString url, ClackString out_png, int64_t width, int64_t height) {
    (void)url; (void)out_png; (void)width; (void)height;
    return clack_str_from_cstr("desktop GUI is not included in the headless build");
}
int64_t ck_bridge_gui_mirror_screenshot(ClackString initial_url, ClackString out_path, int64_t width, int64_t height) {
    (void)initial_url; (void)out_path; (void)width; (void)height;
    fprintf(stderr, "clackium-headless: gui-mirror requires the desktop Clackium build\n");
    return -1;
}
#else
int64_t ck_bridge_gui_run(ClackString initial_url, ClackString cookie_jar_path, ClackString data_dir) {
    ClackCStr url, jar, dir;
    int64_t rc = -1;
    if (!clack_cstr_open(&url, initial_url)) return rc;
    if (clack_cstr_open(&jar, cookie_jar_path)) {
        if (clack_cstr_open(&dir, data_dir)) {
            rc = ck_gui_run(url.p, jar.p, dir.p);
            clack_cstr_free(dir.heap);
        }
        clack_cstr_free(jar.heap);
    }
    clack_cstr_free(url.heap);
    return rc;
}

int64_t ck_bridge_gui_mirror_screenshot(ClackString initial_url, ClackString out_path, int64_t width, int64_t height) {
    ClackCStr url, path;
    int64_t rc = -1;
    if (!clack_cstr_open(&url, initial_url)) return rc;
    if (clack_cstr_open(&path, out_path)) {
        rc = ck_gui_mirror_screenshot(url.p, path.p, (int)width, (int)height);
        clack_cstr_free(path.heap);
    }
    clack_cstr_free(url.heap);
    return rc;
}
#endif

int64_t ck_bridge_isatty(int64_t fd) {
#ifdef _WIN32
    return _isatty((int)fd) ? 1 : 0;
#else
    return isatty((int)fd) ? 1 : 0;
#endif
}

int64_t ck_bridge_chmod(ClackString path, int64_t mode) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, path)) return -1;
#ifdef _WIN32
    (void)mode;
    int rc = 0;
#else
    int rc = chmod(cs.p, (mode_t)mode);
#endif
    clack_cstr_free(cs.heap);
    return rc == 0 ? 0 : -1;
}

/* Create a directory and any missing parents; on POSIX the leaf ends up mode 0700. */
int64_t ck_bridge_mkdir_private(ClackString path) {
    ClackCStr cs;
    if (!clack_cstr_open(&cs, path)) return -1;
    char *p = strdup(cs.p);
    clack_cstr_free(cs.heap);
    if (!p || !*p) { free(p); return -1; }
    size_t n = strlen(p);
#ifdef _WIN32
    while (n > 1 && (p[n - 1] == '/' || p[n - 1] == '\\')) {
        if (n == 3 && isalpha((unsigned char)p[0]) && p[1] == ':') break;
        p[--n] = '\0';
    }
    size_t start = 1;
    if (n >= 3 && isalpha((unsigned char)p[0]) && p[1] == ':' && (p[2] == '/' || p[2] == '\\')) start = 3;
    for (char *s = p + start; *s; s++) {
        if (*s != '/' && *s != '\\') continue;
        char saved = *s;
        *s = '\0';
        if (_mkdir(p) != 0 && errno != EEXIST) { free(p); return -1; }
        *s = saved;
    }
    int64_t rc = 0;
    if (_mkdir(p) != 0 && errno != EEXIST) rc = -1;
    else {
        DWORD attr = GetFileAttributesA(p);
        if (attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_DIRECTORY)) rc = -1;
    }
#else
    while (n > 1 && p[n - 1] == '/') p[--n] = '\0';
    for (char *s = p + 1; *s; s++) {
        if (*s != '/') continue;
        *s = '\0';
        if (mkdir(p, 0700) != 0 && errno != EEXIST) { free(p); return -1; }
        *s = '/';
    }
    int64_t rc = 0;
    struct stat st;
    if (mkdir(p, 0700) != 0 && errno != EEXIST) rc = -1;
    else if (stat(p, &st) != 0 || !S_ISDIR(st.st_mode) || chmod(p, 0700) != 0) rc = -1;
#endif
    free(p);
    return rc;
}
