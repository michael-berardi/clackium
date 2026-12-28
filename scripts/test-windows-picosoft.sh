#!/usr/bin/env bash
# End-to-end Windows PE32+ & Bezel Desktop verification on macOS/Linux via PicoSoft.
set -euo pipefail

export PICOSOFT_NO_UPDATE_CHECK=1
export CLACKIUM_NO_UPDATE_CHECK=1

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BEZEL_SHARE="${BEZEL_HOME:-$HOME/.local/share/bezel}"
DESKTOP_EXE="${1:-${CLACKIUM_WIN_DESKTOP_EXE:-$ROOT_DIR/dist/Clackium-win-x64.exe}}"
CLI_EXE="${2:-${CLACKIUM_WIN_CLI_EXE:-$ROOT_DIR/dist/clackium-x64.exe}}"
BOTTLE="clackium-win-qa-$$"

if [[ ! -f "$DESKTOP_EXE" ]]; then
  echo "FAIL: Windows desktop binary not found at $DESKTOP_EXE (pass as \$1 or build dist/Clackium-win-x64.exe)" >&2
  exit 1
fi
if [[ ! -f "$CLI_EXE" ]]; then
  echo "FAIL: Windows CLI binary not found at $CLI_EXE (pass as \$2 or build dist/clackium-x64.exe)" >&2
  exit 1
fi

for tool in picosoft clack x86_64-w64-mingw32-gcc; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "FAIL: required tool missing: $tool" >&2
    exit 1
  fi
done

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clackium-win-qa.XXXXXX")"
cleanup() {
  picosoft bottle delete "$BOTTLE" >/dev/null 2>&1 || true
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "==> [1/5] PE32+ Import Hygiene Gate (picosoft inspect --json)"
check_pe_imports() {
  local exe="$1"
  local label="$2"
  echo "    Inspecting $label: $exe"
  clack -e "
let out = std::process::run(\"picosoft\", [\"inspect\", \"--json\", \"$exe\"], \".\");
if !out.ok {
    eprintln!(\"FAIL: picosoft inspect failed: {}\", out.stderr_str);
    std::process::exit(1);
}
let v: serde_json::Value = serde_json::from_str(out.stdout_str).unwrap();
let fmt = v[\"format\"].as_str().unwrap_or(\"\");
let mach = v[\"machine\"].as_str().unwrap_or(\"\");
if fmt != \"PE32+\" || mach != \"x86_64\" {
    eprintln!(\"FAIL: unexpected format/machine: {} {}\", fmt, mach);
    std::process::exit(1);
}
if let Some(mi) = v[\"missing_imports\"].as_array() {
    if mi.len() > 0 {
        eprintln!(\"FAIL: missing_imports non-empty: {:?}\", mi);
        std::process::exit(1);
    }
}
let mut dlls: Vec<String> = Vec::new();
let banned_dlls = [\"libwinpthread\", \"libgcc\", \"libstdc++\", \"libcurl\", \"sqlite3\", \"dcomp\", \"crypt32\"];
let banned_fns = [\"SetProcessInformation\", \"SetThreadInformation\", \"CryptUnprotectData\", \"DCompositionCreateDevice\"];
let imps = v[\"imports\"].as_array().unwrap();
for imp in imps {
    let d = imp[\"dll\"].as_str().unwrap_or(\"\");
    let dl = d.to_lowercase();
    dlls.push(d.to_string());
    for bd in banned_dlls {
        if dl.contains(bd) {
            eprintln!(\"FAIL: banned DLL statically imported: {}\", d);
            std::process::exit(1);
        }
    }
    if let Some(fns) = imp[\"functions\"].as_array() {
        for f in fns {
            let fn_name = f.as_str().unwrap_or(\"\");
            for bf in banned_fns {
                if fn_name == bf {
                    eprintln!(\"FAIL: banned Win32 API statically imported: {}!{}\", d, fn_name);
                    std::process::exit(1);
                }
            }
        }
    }
}
println!(\"    PASS {}: format={} machine={} dlls={} missing_imports=[] banned=0\", \"$label\", fmt, mach, dlls.len());
"
}

check_pe_imports "$DESKTOP_EXE" "Clackium-win-x64.exe"
check_pe_imports "$CLI_EXE" "clackium-x64.exe"

echo "==> [2/5] Verify Clackium-win-x64.exe --manifest under PicoSoft"
picosoft bottle delete "$BOTTLE" >/dev/null 2>&1 || true
picosoft bottle create "$BOTTLE" >/dev/null

MANIFEST_OUT="$(picosoft run --headless --backend native --bottle "$BOTTLE" --timeout 30000 "$DESKTOP_EXE" --manifest)"
MANIFEST_OUT="$MANIFEST_OUT" clack -e "
let raw = std::env::var(\"MANIFEST_OUT\").unwrap_or(\"\");
let v: serde_json::Value = serde_json::from_str(raw).unwrap();
let app = &v[\"app\"];
assert_eq!(app[\"name\"].as_str().unwrap_or(\"\"), \"Clackium\");
assert_eq!(app[\"os\"].as_str().unwrap_or(\"\"), \"windows\");
assert_eq!(app[\"arch\"].as_str().unwrap_or(\"\"), \"x86_64\");
let caps = v[\"capabilities\"].as_array().unwrap();
let required = [\"native:init\", \"native:layout\", \"native:overlay\", \"native:tab\", \"native:nav\", \"native:shield\", \"native:darkmode\", \"native:bridge\", \"native:webapp\", \"native:qa\", \"native:data\", \"native:update\", \"native:capture\", \"native:passwords\"];
for req in required {
    let mut found = false;
    for c in caps {
        if c.as_str().unwrap_or(\"\") == req { found = true; break; }
    }
    if !found {
        eprintln!(\"FAIL: missing capability {}\", req);
        std::process::exit(1);
    }
}
println!(\"    PASS --manifest: name={} os={} arch={} native_caps={}\", app[\"name\"], app[\"os\"], app[\"arch\"], required.len());
"

echo "==> [3/5] Build mock EmbeddedBrowserWebView.dll & register in PicoSoft bottle ($BOTTLE)"
cat <<'MOCKEOF' > "$WORK_DIR/mock_wv2.c"
#define COBJMACROS
#define CINTERFACE
#define WIN32_LEAN_AND_MEAN
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#include <windows.h>
#include <objbase.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "webview2_shim.h"

static const GUID M_IID_IUnknown = {0x00000000,0x0000,0x0000,{0xC0,0x00,0x00,0x00,0x00,0x00,0x00,0x46}};
static const GUID M_IID_EnvOpts  = {0x2fde08a8,0x1e9a,0x4766,{0x8c,0x05,0x95,0xa9,0xce,0xb9,0xd1,0xc5}};
static const GUID M_IID_EnvOpts4 = {0xac52d13f,0x0d38,0x475a,{0x9d,0xca,0x87,0x65,0x80,0xd6,0x79,0x3e}};
static const GUID M_IID_WV2_3    = {0xA0D6DF20,0x3B92,0x416D,{0xAA,0x0C,0x43,0x7A,0x9C,0x72,0x78,0x57}};
static const GUID M_IID_WV2_8    = {0xE9632730,0x6E1E,0x43AB,{0xB7,0xB8,0x7B,0x2C,0x9E,0x62,0xE0,0x94}};
static const GUID M_IID_WV2_19   = {0x6921f954,0x79b0,0x437f,{0xa9,0x97,0xc8,0x58,0x11,0x89,0x7c,0x68}};

static void m_log(const char *msg) {
    WCHAR path[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"CLACKIUM_MOCK_WV2_LOG", path, MAX_PATH);
    HANDLE fh;
    DWORD wr = 0;
    if (n == 0 || n >= MAX_PATH) return;
    fh = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                     NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fh == INVALID_HANDLE_VALUE) return;
    WriteFile(fh, msg, (DWORD)strlen(msg), &wr, NULL);
    WriteFile(fh, "\n", 1, &wr, NULL);
    CloseHandle(fh);
}

static void m_log_life(const char *msg) {
    WCHAR path[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"CLACKIUM_WIN_LIFECYCLE_LOG", path, MAX_PATH);
    HANDLE fh;
    DWORD wr = 0;
    if (n == 0 || n >= MAX_PATH) return;
    fh = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                     NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fh == INVALID_HANDLE_VALUE) return;
    WriteFile(fh, msg, (DWORD)strlen(msg), &wr, NULL);
    WriteFile(fh, "\n", 1, &wr, NULL);
    CloseHandle(fh);
}

static void m_log_w(const char *prefix, LPCWSTR w) {
    char buf[2048];
    int n = snprintf(buf, sizeof(buf), "%s", prefix);
    if (w && n > 0 && (size_t)n < sizeof(buf) - 1) {
        WideCharToMultiByte(CP_UTF8, 0, w, -1, buf + n, (int)(sizeof(buf) - (size_t)n), NULL, NULL);
    }
    m_log(buf);
}

static LPWSTR m_co_dup(LPCWSTR s) {
    size_t n = (wcslen(s) + 1) * sizeof(WCHAR);
    LPWSTR p = (LPWSTR)CoTaskMemAlloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

/* ---- Mock WebMessageReceivedEventArgs ---- */
typedef struct MockMsgArgs {
    ICoreWebView2WebMessageReceivedEventArgs iface;
    LPCWSTR text;
} MockMsgArgs;

static HRESULT STDMETHODCALLTYPE ma_qi(ICoreWebView2WebMessageReceivedEventArgs *s, REFIID r, void **o) {
    (void)r; *o = s; return S_OK;
}
static ULONG STDMETHODCALLTYPE ma_ref(ICoreWebView2WebMessageReceivedEventArgs *s) { (void)s; return 1; }
static HRESULT STDMETHODCALLTYPE ma_src(ICoreWebView2WebMessageReceivedEventArgs *s, LPWSTR *v) {
    (void)s; *v = m_co_dup(L"bezel://app/index.html"); return S_OK;
}
static HRESULT STDMETHODCALLTYPE ma_json(ICoreWebView2WebMessageReceivedEventArgs *s, LPWSTR *v) {
    MockMsgArgs *m = (MockMsgArgs *)s; *v = m_co_dup(m->text); return S_OK;
}
static HRESULT STDMETHODCALLTYPE ma_str(ICoreWebView2WebMessageReceivedEventArgs *s, LPWSTR *v) {
    MockMsgArgs *m = (MockMsgArgs *)s; *v = m_co_dup(m->text); return S_OK;
}
static ICoreWebView2WebMessageReceivedEventArgsVtbl g_ma_vtbl = {
    ma_qi, ma_ref, ma_ref, ma_src, ma_json, ma_str
};

/* ---- Mock NavigationCompletedEventArgs ---- */
static HRESULT STDMETHODCALLTYPE nc_qi(ICoreWebView2NavigationCompletedEventArgs *s, REFIID r, void **o) {
    (void)r; *o = s; return S_OK;
}
static ULONG STDMETHODCALLTYPE nc_ref(ICoreWebView2NavigationCompletedEventArgs *s) { (void)s; return 1; }
static HRESULT STDMETHODCALLTYPE nc_ok(ICoreWebView2NavigationCompletedEventArgs *s, BOOL *v) { (void)s; *v = TRUE; return S_OK; }
static HRESULT STDMETHODCALLTYPE nc_err(ICoreWebView2NavigationCompletedEventArgs *s, COREWEBVIEW2_WEB_ERROR_STATUS *v) { (void)s; *v = 0; return S_OK; }
static HRESULT STDMETHODCALLTYPE nc_id(ICoreWebView2NavigationCompletedEventArgs *s, UINT64 *v) { (void)s; *v = 1; return S_OK; }
static ICoreWebView2NavigationCompletedEventArgsVtbl g_nc_vtbl = {
    nc_qi, nc_ref, nc_ref, nc_ok, nc_err, nc_id
};
static ICoreWebView2NavigationCompletedEventArgs g_nc_args = { &g_nc_vtbl };

/* ---- Mock Settings ---- */
static HRESULT STDMETHODCALLTYPE st_qi(ICoreWebView2Settings *s, REFIID r, void **o) {
    if (IsEqualGUID(r, &M_IID_IUnknown)) { *o = s; return S_OK; }
    *o = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE st_ref(ICoreWebView2Settings *s) { (void)s; return 1; }
static HRESULT STDMETHODCALLTYPE st_get_b(ICoreWebView2Settings *s, BOOL *v) { (void)s; if (v) *v = TRUE; return S_OK; }
static HRESULT STDMETHODCALLTYPE st_put_b(ICoreWebView2Settings *s, BOOL v) { (void)s; (void)v; return S_OK; }
static ICoreWebView2SettingsVtbl g_st_vtbl = {
    st_qi, st_ref, st_ref,
    st_get_b, st_put_b, st_get_b, st_put_b, st_get_b, st_put_b,
    st_get_b, st_put_b, st_get_b, st_put_b, st_get_b, st_put_b,
    st_get_b, st_put_b, st_get_b, st_put_b, st_get_b, st_put_b
};
static ICoreWebView2Settings g_mock_settings = { &g_st_vtbl };

/* ---- Mock ICoreWebView2 ---- */
static ICoreWebView2NavigationCompletedEventHandler *g_nav_done_cb = NULL;
static ICoreWebView2WebMessageReceivedEventHandler *g_web_msg_cb = NULL;
static int g_sent_ipc_probes = 0;

static ICoreWebView2 g_mock_wv;

static HRESULT STDMETHODCALLTYPE wv_qi(ICoreWebView2 *s, REFIID r, void **o) {
    if (IsEqualGUID(r, &M_IID_IUnknown)) { *o = s; return S_OK; }
    if (IsEqualGUID(r, &M_IID_WV2_3) || IsEqualGUID(r, &M_IID_WV2_8) || IsEqualGUID(r, &M_IID_WV2_19)) {
        *o = NULL; return E_NOINTERFACE;
    }
    *o = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE wv_ref(ICoreWebView2 *s) { (void)s; return 1; }
static HRESULT STDMETHODCALLTYPE wv_get_settings(ICoreWebView2 *s, ICoreWebView2Settings **v) { (void)s; *v = &g_mock_settings; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_get_source(ICoreWebView2 *s, LPWSTR *v) { (void)s; *v = m_co_dup(L"bezel://app/index.html"); return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_navigate(ICoreWebView2 *s, LPCWSTR uri) {
    m_log_w("Navigate:", uri ? uri : L"");
    if (g_nav_done_cb) {
        g_nav_done_cb->lpVtbl->Invoke(g_nav_done_cb, s, &g_nc_args);
    }
    if (!g_sent_ipc_probes && g_web_msg_cb && uri && wcsstr(uri, L"bezel://")) {
        g_sent_ipc_probes = 1;
        MockMsgArgs m1 = { { &g_ma_vtbl }, L"{\"id\":1,\"cmd\":\"native.init\",\"payload\":{}}" };
        MockMsgArgs m2 = { { &g_ma_vtbl }, L"{\"id\":2,\"cmd\":\"native.shield\",\"payload\":{\"op\":\"toggleGlobal\"}}" };
        MockMsgArgs m3 = { { &g_ma_vtbl }, L"{\"id\":3,\"cmd\":\"native.darkmode\",\"payload\":{\"op\":\"setMode\",\"mode\":\"on\"}}" };
        g_web_msg_cb->lpVtbl->Invoke(g_web_msg_cb, s, &m1.iface);
        g_web_msg_cb->lpVtbl->Invoke(g_web_msg_cb, s, &m2.iface);
        g_web_msg_cb->lpVtbl->Invoke(g_web_msg_cb, s, &m3.iface);
    }
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE wv_noop_str(ICoreWebView2 *s, LPCWSTR a) { (void)s; (void)a; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_add_any(ICoreWebView2 *s, void *h, EventRegistrationToken *t) { (void)s; (void)h; if (t) t->value = 1; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_rem_any(ICoreWebView2 *s, EventRegistrationToken t) { (void)s; (void)t; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_add_nav_done(ICoreWebView2 *s, ICoreWebView2NavigationCompletedEventHandler *h, EventRegistrationToken *t) {
    (void)s;
    if (h) { h->lpVtbl->AddRef(h); g_nav_done_cb = h; }
    if (t) t->value = 2;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE wv_add_web_msg(ICoreWebView2 *s, ICoreWebView2WebMessageReceivedEventHandler *h, EventRegistrationToken *t) {
    (void)s;
    if (h) { h->lpVtbl->AddRef(h); g_web_msg_cb = h; }
    if (t) t->value = 3;
    return S_OK;
}
static LONG g_script_seq = 0;
static HRESULT STDMETHODCALLTYPE wv_add_script(ICoreWebView2 *s, LPCWSTR js, ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *h) {
    WCHAR idbuf[32];
    LONG id = InterlockedIncrement(&g_script_seq);
    (void)s; (void)js;
    _snwprintf(idbuf, 32, L"script-%ld", id);
    idbuf[31] = 0;
    m_log("AddScriptToExecuteOnDocumentCreated:ok");
    if (h) h->lpVtbl->Invoke(h, S_OK, idbuf);
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE wv_rem_script(ICoreWebView2 *s, LPCWSTR id) {
    (void)s;
    m_log_w("RemoveScriptToExecuteOnDocumentCreated:", id ? id : L"");
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE wv_exec_script(ICoreWebView2 *s, LPCWSTR js, ICoreWebView2ExecuteScriptCompletedHandler *h) {
    (void)s; (void)js;
    if (h) h->lpVtbl->Invoke(h, S_OK, L"null");
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE wv_noop(ICoreWebView2 *s) { (void)s; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_get_bool(ICoreWebView2 *s, BOOL *v) { (void)s; if (v) *v = FALSE; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_get_u32(ICoreWebView2 *s, UINT32 *v) { (void)s; if (v) *v = 4242; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_get_title(ICoreWebView2 *s, LPWSTR *v) { (void)s; *v = m_co_dup(L"Clackium"); return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_add_filter(ICoreWebView2 *s, LPCWSTR u, COREWEBVIEW2_WEB_RESOURCE_CONTEXT c) { (void)s; (void)u; (void)c; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_stub3(void *a, void *b, void *c) { (void)a; (void)b; (void)c; return S_OK; }
static HRESULT STDMETHODCALLTYPE wv_stub4(void *a, void *b, void *c, void *d) { (void)a; (void)b; (void)c; (void)d; return S_OK; }

static ICoreWebView2Vtbl g_wv_vtbl = {
    .QueryInterface = wv_qi,
    .AddRef = wv_ref,
    .Release = wv_ref,
    .get_Settings = wv_get_settings,
    .get_Source = wv_get_source,
    .Navigate = wv_navigate,
    .NavigateToString = wv_noop_str,
    .add_NavigationStarting = (void *)wv_add_any,
    .remove_NavigationStarting = wv_rem_any,
    .add_ContentLoading = (void *)wv_add_any,
    .remove_ContentLoading = wv_rem_any,
    .add_SourceChanged = (void *)wv_add_any,
    .remove_SourceChanged = wv_rem_any,
    .add_HistoryChanged = (void *)wv_add_any,
    .remove_HistoryChanged = wv_rem_any,
    .add_NavigationCompleted = wv_add_nav_done,
    .remove_NavigationCompleted = wv_rem_any,
    .add_FrameNavigationStarting = (void *)wv_add_any,
    .remove_FrameNavigationStarting = wv_rem_any,
    .add_FrameNavigationCompleted = (void *)wv_add_any,
    .remove_FrameNavigationCompleted = wv_rem_any,
    .add_ScriptDialogOpening = (void *)wv_add_any,
    .remove_ScriptDialogOpening = wv_rem_any,
    .add_PermissionRequested = (void *)wv_add_any,
    .remove_PermissionRequested = wv_rem_any,
    .add_ProcessFailed = (void *)wv_add_any,
    .remove_ProcessFailed = wv_rem_any,
    .AddScriptToExecuteOnDocumentCreated = wv_add_script,
    .RemoveScriptToExecuteOnDocumentCreated = wv_rem_script,
    .ExecuteScript = wv_exec_script,
    .CapturePreview = (void *)wv_stub4,
    .Reload = wv_noop,
    .PostWebMessageAsJson = wv_noop_str,
    .PostWebMessageAsString = wv_noop_str,
    .add_WebMessageReceived = wv_add_web_msg,
    .remove_WebMessageReceived = wv_rem_any,
    .CallDevToolsProtocolMethod = (void *)wv_stub4,
    .get_BrowserProcessId = wv_get_u32,
    .get_CanGoBack = wv_get_bool,
    .get_CanGoForward = wv_get_bool,
    .GoBack = wv_noop,
    .GoForward = wv_noop,
    .GetDevToolsProtocolEventReceiver = (void *)wv_stub3,
    .Stop = wv_noop,
    .add_NewWindowRequested = (void *)wv_add_any,
    .remove_NewWindowRequested = wv_rem_any,
    .add_DocumentTitleChanged = (void *)wv_add_any,
    .remove_DocumentTitleChanged = wv_rem_any,
    .get_DocumentTitle = wv_get_title,
    .AddHostObjectToScript = (void *)wv_stub3,
    .RemoveHostObjectFromScript = wv_noop_str,
    .OpenDevToolsWindow = wv_noop,
    .add_ContainsFullScreenElementChanged = (void *)wv_add_any,
    .remove_ContainsFullScreenElementChanged = wv_rem_any,
    .get_ContainsFullScreenElement = wv_get_bool,
    .add_WebResourceRequested = (void *)wv_add_any,
    .remove_WebResourceRequested = wv_rem_any,
    .AddWebResourceRequestedFilter = wv_add_filter,
    .RemoveWebResourceRequestedFilter = wv_add_filter,
    .add_WindowCloseRequested = (void *)wv_add_any,
    .remove_WindowCloseRequested = wv_rem_any
};
static ICoreWebView2 g_mock_wv = { &g_wv_vtbl };

/* ---- Mock Controller ---- */
static HRESULT STDMETHODCALLTYPE ct_qi(ICoreWebView2Controller *s, REFIID r, void **o) {
    if (IsEqualGUID(r, &M_IID_IUnknown)) { *o = s; return S_OK; }
    *o = NULL; return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE ct_ref(ICoreWebView2Controller *s) { (void)s; return 1; }
static HRESULT STDMETHODCALLTYPE ct_get_vis(ICoreWebView2Controller *s, BOOL *v) { (void)s; *v = TRUE; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_put_vis(ICoreWebView2Controller *s, BOOL v) { (void)s; (void)v; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_get_b(ICoreWebView2Controller *s, RECT *v) { (void)s; memset(v, 0, sizeof(*v)); return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_put_b(ICoreWebView2Controller *s, RECT v) { (void)s; (void)v; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_get_z(ICoreWebView2Controller *s, double *v) { (void)s; *v = 1.0; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_put_z(ICoreWebView2Controller *s, double v) { (void)s; (void)v; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_add(ICoreWebView2Controller *s, void *h, EventRegistrationToken *t) { (void)s; (void)h; if (t) t->value = 1; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_rem(ICoreWebView2Controller *s, EventRegistrationToken t) { (void)s; (void)t; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_set_bz(ICoreWebView2Controller *s, RECT b, double z) { (void)s; (void)b; (void)z; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_focus(ICoreWebView2Controller *s, COREWEBVIEW2_MOVE_FOCUS_REASON r) { (void)s; (void)r; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_get_hwnd(ICoreWebView2Controller *s, HWND *h) { (void)s; *h = NULL; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_put_hwnd(ICoreWebView2Controller *s, HWND h) { (void)s; (void)h; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_noop(ICoreWebView2Controller *s) { (void)s; return S_OK; }
static HRESULT STDMETHODCALLTYPE ct_get_wv(ICoreWebView2Controller *s, ICoreWebView2 **v) { (void)s; *v = &g_mock_wv; return S_OK; }
static ICoreWebView2ControllerVtbl g_ct_vtbl = {
    ct_qi, ct_ref, ct_ref,
    ct_get_vis, ct_put_vis, ct_get_b, ct_put_b, ct_get_z, ct_put_z,
    (void *)ct_add, ct_rem, ct_set_bz, ct_focus,
    (void *)ct_add, ct_rem, (void *)ct_add, ct_rem, (void *)ct_add, ct_rem,
    (void *)ct_add, ct_rem, ct_get_hwnd, ct_put_hwnd, ct_noop, ct_noop, ct_get_wv
};
static ICoreWebView2Controller g_mock_ctrl = { &g_ct_vtbl };

/* ---- Mock Environment ---- */
static HRESULT STDMETHODCALLTYPE en_qi(ICoreWebView2Environment *s, REFIID r, void **o) {
    if (IsEqualGUID(r, &M_IID_IUnknown)) { *o = s; return S_OK; }
    *o = NULL; return E_NOINTERFACE;
}
static LONG g_env_ref = 0;
static ULONG STDMETHODCALLTYPE en_addref(ICoreWebView2Environment *s) { (void)s; return (ULONG)InterlockedIncrement(&g_env_ref); }
static ULONG STDMETHODCALLTYPE en_release(ICoreWebView2Environment *s) {
    LONG r = InterlockedDecrement(&g_env_ref);
    (void)s;
    if (r <= 0) {
        g_env_ref = 0;
        m_log("env:released");
        m_log_life("env:released");
    }
    return (ULONG)(r > 0 ? r : 0);
}
static HRESULT STDMETHODCALLTYPE en_create_ctrl(
    ICoreWebView2Environment *s, HWND parent,
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *handler) {
    (void)s; (void)parent;
    m_log("CreateCoreWebView2Controller:ok");
    if (handler) handler->lpVtbl->Invoke(handler, S_OK, &g_mock_ctrl);
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE en_create_resp(
    ICoreWebView2Environment *s, IStream *content, int status, LPCWSTR reason,
    LPCWSTR headers, ICoreWebView2WebResourceResponse **out) {
    (void)s; (void)content; (void)status; (void)reason; (void)headers;
    if (out) *out = NULL;
    return E_NOTIMPL;
}
static HRESULT STDMETHODCALLTYPE en_ver(ICoreWebView2Environment *s, LPWSTR *v) { (void)s; *v = m_co_dup(L"130.0.0.1"); return S_OK; }
static HRESULT STDMETHODCALLTYPE en_add(ICoreWebView2Environment *s, void *h, EventRegistrationToken *t) { (void)s; (void)h; if (t) t->value = 1; return S_OK; }
static HRESULT STDMETHODCALLTYPE en_rem(ICoreWebView2Environment *s, EventRegistrationToken t) { (void)s; (void)t; return S_OK; }
static ICoreWebView2EnvironmentVtbl g_en_vtbl = {
    en_qi, en_addref, en_release, en_create_ctrl, en_create_resp, en_ver, (void *)en_add, en_rem
};
static ICoreWebView2Environment g_mock_env = { &g_en_vtbl };

__declspec(dllexport) HRESULT STDAPICALLTYPE CreateWebViewEnvironmentWithOptionsInternal(
    BOOL check_edge, int runtime_type, PCWSTR user_data_dir, IUnknown *options,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *handler)
{
    (void)check_edge; (void)runtime_type;
    m_log("CreateWebViewEnvironmentWithOptionsInternal:called");
    if (user_data_dir) m_log_w("UserDataDir:", user_data_dir);
    if (options) {
        ICoreWebView2EnvironmentOptions *opts = NULL;
        ICoreWebView2EnvironmentOptions4 *opts4 = NULL;
        if (SUCCEEDED(options->lpVtbl->QueryInterface(options, &M_IID_EnvOpts, (void **)&opts)) && opts) {
            LPWSTR args = NULL;
            if (SUCCEEDED(opts->lpVtbl->get_AdditionalBrowserArguments(opts, &args)) && args) {
                m_log_w("AdditionalBrowserArguments:", args);
                CoTaskMemFree(args);
            }
            opts->lpVtbl->Release(opts);
        }
        if (SUCCEEDED(options->lpVtbl->QueryInterface(options, &M_IID_EnvOpts4, (void **)&opts4)) && opts4) {
            UINT32 cnt = 0;
            ICoreWebView2CustomSchemeRegistration **regs = NULL;
            if (SUCCEEDED(opts4->lpVtbl->GetCustomSchemeRegistrations(opts4, &cnt, &regs)) && regs) {
                for (UINT32 i = 0; i < cnt; i++) {
                    LPWSTR name = NULL;
                    if (regs[i] && SUCCEEDED(regs[i]->lpVtbl->get_SchemeName(regs[i], &name)) && name) {
                        m_log_w("CustomScheme:", name);
                        CoTaskMemFree(name);
                    }
                    if (regs[i]) regs[i]->lpVtbl->Release(regs[i]);
                }
                CoTaskMemFree(regs);
            }
            opts4->lpVtbl->Release(opts4);
        }
    }
    if (handler) {
        handler->lpVtbl->Invoke(handler, S_OK, &g_mock_env);
    }
    return S_OK;
}
MOCKEOF

MOCK_HOST_DIR="$(picosoft path --bottle "$BOTTLE" 'C:\MockWV2\130.0.0.1')"
mkdir -p "$MOCK_HOST_DIR"
x86_64-w64-mingw32-gcc -std=c11 -O2 -shared \
  -I"$BEZEL_SHARE/platform/windows" \
  "$WORK_DIR/mock_wv2.c" \
  -o "$MOCK_HOST_DIR/EmbeddedBrowserWebView.dll" \
  -static-libgcc -lole32 -luuid

picosoft reg --bottle "$BOTTLE" set \
  'HKCU\Software\Microsoft\EdgeUpdate\ClientState\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}' \
  EBWebView REG_SZ 'C:\MockWV2\130.0.0.1' >/dev/null

echo "==> [4/5] Run Clackium-win-x64.exe --headless --auto-exit-ms 2500 with mock WebView2"
WIN_MOCK_LOG='C:\MockWV2\mock_wv2.log'
WIN_LIFE_LOG='C:\MockWV2\lifecycle.log'
HOST_MOCK_LOG="$(picosoft path --bottle "$BOTTLE" "$WIN_MOCK_LOG")"
HOST_LIFE_LOG="$(picosoft path --bottle "$BOTTLE" "$WIN_LIFE_LOG")"
rm -f "$HOST_MOCK_LOG" "$HOST_LIFE_LOG"

picosoft run --headless --backend native --bottle "$BOTTLE" --timeout 30000 \
  -e "CLACKIUM_MOCK_WV2_LOG=$WIN_MOCK_LOG" \
  -e "CLACKIUM_WIN_LIFECYCLE_LOG=$WIN_LIFE_LOG" \
  "$DESKTOP_EXE" --headless --auto-exit-ms 2500

echo "    --- Mock WebView2 COM Log ---"
sed 's/^/    /' "$HOST_MOCK_LOG"
echo "    --- Lifecycle Log ---"
sed 's/^/    /' "$HOST_LIFE_LOG"

grep -q 'bezel_app_start:ok' "$HOST_LIFE_LOG"
grep -q 'bezel_app_shutdown:ok' "$HOST_LIFE_LOG"
grep -q 'ipc:native.init' "$HOST_LIFE_LOG"
grep -q 'ipc:native.shield' "$HOST_LIFE_LOG"
grep -q 'ipc:native.darkmode' "$HOST_LIFE_LOG"
grep -q 'UseEcoQoSForBackgroundProcess' "$HOST_MOCK_LOG"
grep -q 'CalculateNativeWinOcclusion' "$HOST_MOCK_LOG"
grep -q 'MediaFoundationD3D11VideoCapture' "$HOST_MOCK_LOG"
grep -q 'PlatformHEVCDecoderSupport' "$HOST_MOCK_LOG"
grep -q 'CustomScheme:bezel' "$HOST_MOCK_LOG"

SHUT_COUNT="$(grep -c '^bezel_app_shutdown:ok$' "$HOST_LIFE_LOG")"
if [[ "$SHUT_COUNT" -ne 1 ]]; then
  echo "FAIL: expected bezel_app_shutdown:ok exactly once, got $SHUT_COUNT" >&2
  exit 1
fi
SHUT_LINE="$(grep -n '^bezel_app_shutdown:ok$' "$HOST_LIFE_LOG" | head -n 1 | cut -d: -f1)"
ENV_REL_LINE="$(grep -n '^env:released$' "$HOST_LIFE_LOG" | head -n 1 | cut -d: -f1)"
if [[ -z "$ENV_REL_LINE" || "$SHUT_LINE" -ge "$ENV_REL_LINE" ]]; then
  echo "FAIL: bezel_app_shutdown (line $SHUT_LINE) must run BEFORE env:released (line ${ENV_REL_LINE:-missing})" >&2
  exit 1
fi
echo "    PASS mock WebView2 lifecycle + efficiency flags + IPC + shutdown order (shutdown@$SHUT_LINE < env_release@$ENV_REL_LINE)"

echo "==> [4b/5] Verify --private ephemeral profile isolation under PicoSoft"
rm -f "$HOST_MOCK_LOG" "$HOST_LIFE_LOG"
picosoft run --headless --backend native --bottle "$BOTTLE" --timeout 30000 \
  -e "CLACKIUM_MOCK_WV2_LOG=$WIN_MOCK_LOG" \
  -e "CLACKIUM_WIN_LIFECYCLE_LOG=$WIN_LIFE_LOG" \
  "$DESKTOP_EXE" --headless --private --auto-exit-ms 1500
grep -q '^private_mode:1$' "$HOST_LIFE_LOG"
grep -q 'UserDataDir:.*clackium-private-' "$HOST_MOCK_LOG"
P_SHUT_LINE="$(grep -n '^bezel_app_shutdown:ok$' "$HOST_LIFE_LOG" | head -n 1 | cut -d: -f1)"
P_ENV_LINE="$(grep -n '^env:released$' "$HOST_LIFE_LOG" | head -n 1 | cut -d: -f1)"
if [[ -z "$P_SHUT_LINE" || -z "$P_ENV_LINE" || "$P_SHUT_LINE" -ge "$P_ENV_LINE" ]]; then
  echo "FAIL: private-mode shutdown ordering failed (shutdown=${P_SHUT_LINE:-missing}, env=${P_ENV_LINE:-missing})" >&2
  exit 1
fi
echo "    PASS --private ephemeral profile isolation + clean shutdown order"

echo "==> [5/5] Verify graceful exit when WebView2 runtime is absent"
picosoft reg --bottle "$BOTTLE" delete \
  'HKCU\Software\Microsoft\EdgeUpdate\ClientState\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}' \
  EBWebView >/dev/null 2>&1 || true

set +e
MISSING_OUT="$(picosoft run --headless --backend native --bottle "$BOTTLE" --timeout 15000 "$DESKTOP_EXE" --headless 2>&1)"
MISSING_RC=$?
set -e

echo "    exit=$MISSING_RC output=$MISSING_OUT"
if [[ "$MISSING_RC" -ne 1 ]]; then
  echo "FAIL: expected exit code 1 when WebView2 runtime absent, got $MISSING_RC" >&2
  exit 1
fi
if ! echo "$MISSING_OUT" | grep -q 'microsoft-edge/webview2'; then
  echo "FAIL: expected WebView2 download URL message when runtime absent" >&2
  exit 1
fi
echo "    PASS graceful exit when WebView2 runtime absent"

echo "ALL PICOSOFT WINDOWS DESKTOP VERIFICATION GATES PASSED"
