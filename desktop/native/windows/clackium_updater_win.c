/* SPDX-License-Identifier: Apache-2.0
 *
 * clackium_updater_win.c - Update Contract v1 over WinHTTP + BCrypt SHA-256 + running-exe rename swap.
 */
#include "clackium_win_internal.h"

#define CK_UPDATE_MAX_BODY (4u * 1024u * 1024u)

static void ck_updater_cache_path(WCHAR *out, size_t cap)
{
    WCHAR dir[MAX_PATH];
    if (ck_win_data_dir_w(dir, MAX_PATH)) {
        _snwprintf(out, cap, L"%ls\\update.json", dir);
    } else {
        _snwprintf(out, cap, L"update.json");
    }
    out[cap - 1] = 0;
}

int ck_updater_checks_disabled(void)
{
    WCHAR buf[64];
    DWORD n;
    n = GetEnvironmentVariableW(L"CLACKIUM_NO_UPDATE_CHECK", buf, 64);
    if (n > 0 && wcscmp(buf, L"1") == 0) return 1;
    n = GetEnvironmentVariableW(L"CI", buf, 64);
    if (n > 0 && buf[0] != 0) return 1;
    return 0;
}

static int ck_parse_semver(const char *raw, int out[3])
{
    int i;
    const char *p = raw;
    if (!p) return 0;
    while (*p == ' ' || *p == '\t') p++;
    if (*p == 'v' || *p == 'V') p++;
    for (i = 0; i < 3; i++) {
        char *end = NULL;
        long v;
        if (!isdigit((unsigned char)*p)) return 0;
        v = strtol(p, &end, 10);
        if (end == p || v < 0 || v > 999999) return 0;
        out[i] = (int)v;
        p = end;
        if (i < 2) {
            if (*p != '.') return 0;
            p++;
        }
    }
    return 1;
}

int ck_updater_is_newer(const char *candidate, const char *current)
{
    int a[3], b[3], i;
    if (!ck_parse_semver(candidate, a) || !ck_parse_semver(current, b)) return 0;
    for (i = 0; i < 3; i++) {
        if (a[i] != b[i]) return a[i] > b[i];
    }
    return 0;
}

void ck_updater_skip_version(const char *version)
{
    WCHAR path[MAX_PATH];
    CKBuf b;
    if (!version || !*version) return;
    ck_updater_cache_path(path, MAX_PATH);
    ck_buf_init(&b);
    ck_buf_append(&b, "{\"skipped\":");
    ck_buf_append_json_str(&b, version);
    ck_buf_append(&b, "}");
    if (b.data) ck_write_file_atomic_w(path, b.data, b.len);
    ck_buf_free(&b);
}

int ck_updater_sha256_file_w(const WCHAR *path, char hex_out[65])
{
    BCRYPT_ALG_HANDLE hAlg = NULL;
    BCRYPT_HASH_HANDLE hHash = NULL;
    DWORD obj_len = 0, res_len = 0, hash_len = 0;
    uint8_t *hash_obj = NULL;
    uint8_t digest[32];
    uint8_t buf[32768];
    HANDLE fh = INVALID_HANDLE_VALUE;
    int ok = 0;
    static const char hex[] = "0123456789abcdef";

    hex_out[0] = '\0';
    if (BCryptOpenAlgorithmProvider(&hAlg, BCRYPT_SHA256_ALGORITHM, NULL, 0) != 0)
        goto done;
    if (BCryptGetProperty(hAlg, BCRYPT_OBJECT_LENGTH, (PUCHAR)&obj_len, sizeof(obj_len), &res_len, 0) != 0)
        goto done;
    if (BCryptGetProperty(hAlg, BCRYPT_HASH_LENGTH, (PUCHAR)&hash_len, sizeof(hash_len), &res_len, 0) != 0 || hash_len != 32)
        goto done;
    hash_obj = (uint8_t *)malloc(obj_len);
    if (!hash_obj) goto done;
    if (BCryptCreateHash(hAlg, &hHash, hash_obj, obj_len, NULL, 0, 0) != 0)
        goto done;

    fh = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fh == INVALID_HANDLE_VALUE) goto done;

    for (;;) {
        DWORD got = 0;
        if (!ReadFile(fh, buf, (DWORD)sizeof(buf), &got, NULL)) goto done;
        if (got == 0) break;
        if (BCryptHashData(hHash, buf, got, 0) != 0) goto done;
    }

    if (BCryptFinishHash(hHash, digest, sizeof(digest), 0) != 0) goto done;
    for (int i = 0; i < 32; i++) {
        hex_out[i * 2] = hex[(digest[i] >> 4) & 0xF];
        hex_out[i * 2 + 1] = hex[digest[i] & 0xF];
    }
    hex_out[64] = '\0';
    ok = 1;

done:
    if (fh != INVALID_HANDLE_VALUE) CloseHandle(fh);
    if (hHash) BCryptDestroyHash(hHash);
    if (hAlg) BCryptCloseAlgorithmProvider(hAlg, 0);
    free(hash_obj);
    return ok;
}

static char *ck_winhttp_get_text(const char *url, DWORD *out_status)
{
    WCHAR *wurl = NULL;
    URL_COMPONENTS uc;
    WCHAR host[256], path[1024];
    HINTERNET hSession = NULL, hConnect = NULL, hReq = NULL;
    CKBuf out;
    DWORD status = 0, sz = sizeof(status);
    DWORD flags = 0;

    if (out_status) *out_status = 0;
    ck_buf_init(&out);
    wurl = ck_utf8_to_wide(url);
    if (!wurl) return NULL;

    memset(&uc, 0, sizeof(uc));
    uc.dwStructSize = sizeof(uc);
    uc.lpszHostName = host;
    uc.dwHostNameLength = 256;
    uc.lpszUrlPath = path;
    uc.dwUrlPathLength = 1024;
    if (!WinHttpCrackUrl(wurl, 0, 0, &uc)) goto fail;

    hSession = WinHttpOpen(L"Clackium/0.5.1 (Windows)",
                           WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                           WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!hSession) goto fail;
    WinHttpSetTimeouts(hSession, 8000, 8000, 10000, 15000);

    hConnect = WinHttpConnect(hSession, host, uc.nPort, 0);
    if (!hConnect) goto fail;

    if (uc.nScheme == INTERNET_SCHEME_HTTPS) flags |= WINHTTP_FLAG_SECURE;
    hReq = WinHttpOpenRequest(hConnect, L"GET", path[0] ? path : L"/", NULL,
                              WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
    if (!hReq) goto fail;

    WinHttpAddRequestHeaders(hReq, L"Accept: application/vnd.github+json\r\n",
                             (DWORD)-1L, WINHTTP_ADDREQ_FLAG_ADD);
    if (!WinHttpSendRequest(hReq, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
        !WinHttpReceiveResponse(hReq, NULL)) {
        goto fail;
    }

    WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                        WINHTTP_HEADER_NAME_BY_INDEX, &status, &sz, WINHTTP_NO_HEADER_INDEX);
    if (out_status) *out_status = status;
    if (status < 200 || status >= 300) goto fail;

    for (;;) {
        DWORD avail = 0, got = 0;
        char chunk[8192];
        if (!WinHttpQueryDataAvailable(hReq, &avail) || avail == 0) break;
        if (avail > sizeof(chunk)) avail = sizeof(chunk);
        if (!WinHttpReadData(hReq, chunk, avail, &got) || got == 0) break;
        if (out.len + got > CK_UPDATE_MAX_BODY) goto fail;
        ck_buf_append_n(&out, chunk, got);
    }

    WinHttpCloseHandle(hReq);
    WinHttpCloseHandle(hConnect);
    WinHttpCloseHandle(hSession);
    free(wurl);
    return out.data ? out.data : ck_strdup("");

fail:
    if (hReq) WinHttpCloseHandle(hReq);
    if (hConnect) WinHttpCloseHandle(hConnect);
    if (hSession) WinHttpCloseHandle(hSession);
    free(wurl);
    ck_buf_free(&out);
    return NULL;
}

static int ck_winhttp_download_file_w(const char *url, const WCHAR *dst_path)
{
    WCHAR *wurl = NULL;
    URL_COMPONENTS uc;
    WCHAR host[256], path[1024];
    HINTERNET hSession = NULL, hConnect = NULL, hReq = NULL;
    HANDLE fh = INVALID_HANDLE_VALUE;
    DWORD status = 0, sz = sizeof(status), flags = 0;
    int ok = 0;

    wurl = ck_utf8_to_wide(url);
    if (!wurl) return 0;

    memset(&uc, 0, sizeof(uc));
    uc.dwStructSize = sizeof(uc);
    uc.lpszHostName = host;
    uc.dwHostNameLength = 256;
    uc.lpszUrlPath = path;
    uc.dwUrlPathLength = 1024;
    if (!WinHttpCrackUrl(wurl, 0, 0, &uc)) goto done;

    hSession = WinHttpOpen(L"Clackium/0.5.1 (Windows)",
                           WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                           WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!hSession) goto done;
    WinHttpSetTimeouts(hSession, 10000, 15000, 15000, 60000);

    hConnect = WinHttpConnect(hSession, host, uc.nPort, 0);
    if (!hConnect) goto done;
    if (uc.nScheme == INTERNET_SCHEME_HTTPS) flags |= WINHTTP_FLAG_SECURE;

    hReq = WinHttpOpenRequest(hConnect, L"GET", path[0] ? path : L"/", NULL,
                              WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
    if (!hReq) goto done;

    if (!WinHttpSendRequest(hReq, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
        !WinHttpReceiveResponse(hReq, NULL)) {
        goto done;
    }

    WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                        WINHTTP_HEADER_NAME_BY_INDEX, &status, &sz, WINHTTP_NO_HEADER_INDEX);
    if (status < 200 || status >= 300) goto done;

    fh = CreateFileW(dst_path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fh == INVALID_HANDLE_VALUE) goto done;

    for (;;) {
        DWORD avail = 0, got = 0, written = 0;
        uint8_t chunk[32768];
        if (!WinHttpQueryDataAvailable(hReq, &avail) || avail == 0) break;
        if (avail > sizeof(chunk)) avail = sizeof(chunk);
        if (!WinHttpReadData(hReq, chunk, avail, &got) || got == 0) break;
        if (!WriteFile(fh, chunk, got, &written, NULL) || written != got) goto done;
    }
    ok = 1;

done:
    if (fh != INVALID_HANDLE_VALUE) CloseHandle(fh);
    if (hReq) WinHttpCloseHandle(hReq);
    if (hConnect) WinHttpCloseHandle(hConnect);
    if (hSession) WinHttpCloseHandle(hSession);
    free(wurl);
    return ok;
}

int ck_updater_check_sync(const char *repo, const char *current_version,
                          int force, CKUpdateInfo *out)
{
    char url[512];
    char *body = NULL;
    DWORD status = 0;
    WCHAR cache_path[MAX_PATH];
    char *cache_json = NULL;
    char skipped[64] = {0};

    memset(out, 0, sizeof(*out));
    if (!force && ck_updater_checks_disabled()) {
        out->disabled = 1;
        return 1;
    }

    ck_updater_cache_path(cache_path, MAX_PATH);
    cache_json = ck_read_file_utf8_w(cache_path, NULL);
    if (cache_json) {
        ck_json_get_string(cache_json, "skipped", skipped, sizeof(skipped));
        free(cache_json);
    }

    snprintf(url, sizeof(url), "https://api.github.com/repos/%s/releases/latest",
             (repo && *repo) ? repo : CLACKIUM_DEFAULT_REPO);
    body = ck_winhttp_get_text(url, &status);
    if (!body) {
        snprintf(out->error, sizeof(out->error), "Update check failed (HTTP %lu)", (unsigned long)status);
        return 0;
    }

    if (ck_json_get_string(body, "tag_name", out->latest, sizeof(out->latest))) {
        const char *ver = (out->latest[0] == 'v' || out->latest[0] == 'V') ? out->latest + 1 : out->latest;
        if (ver != out->latest) memmove(out->latest, ver, strlen(ver) + 1);
    }
    ck_json_get_string(body, "body", out->notes, sizeof(out->notes));

    if (out->latest[0] && ck_updater_is_newer(out->latest, current_version)) {
        if (!force && skipped[0] && strcmp(skipped, out->latest) == 0) {
            out->skipped = 1;
            out->available = 0;
        } else {
            out->available = 1;
        }
    }
    free(body);
    return 1;
}

int ck_updater_install_sync(const char *repo, const char *version,
                            char *err_out, size_t err_cap)
{
    const char *r = (repo && *repo) ? repo : CLACKIUM_DEFAULT_REPO;
    char bin_url[512], sum_url[512];
    char *sums = NULL;
    DWORD status = 0;
    WCHAR dir[MAX_PATH], stage_dir[MAX_PATH], stage_exe[MAX_PATH];
    WCHAR cur_exe[MAX_PATH], prev_exe[MAX_PATH];
    char got_hex[65];
    char expected_hex[65] = {0};
    const char *p;

    if (err_out && err_cap) err_out[0] = '\0';
    if (!version || !*version) {
        if (err_out) snprintf(err_out, err_cap, "No target version specified");
        return 0;
    }

    snprintf(bin_url, sizeof(bin_url),
             "https://github.com/%s/releases/download/v%s/Clackium-win-x64.exe", r, version);
    snprintf(sum_url, sizeof(sum_url),
             "https://github.com/%s/releases/download/v%s/SHA256SUMS", r, version);

    sums = ck_winhttp_get_text(sum_url, &status);
    if (!sums) {
        if (err_out) snprintf(err_out, err_cap, "Could not fetch SHA256SUMS (HTTP %lu)", (unsigned long)status);
        return 0;
    }

    p = strstr(sums, "Clackium-win-x64.exe");
    if (p) {
        const char *line = p;
        while (line > sums && line[-1] != '\n') line--;
        if (strlen(line) >= 64) {
            memcpy(expected_hex, line, 64);
            expected_hex[64] = '\0';
        }
    }
    free(sums);
    if (!expected_hex[0]) {
        if (err_out) snprintf(err_out, err_cap, "Release SHA256SUMS missing Windows binary entry");
        return 0;
    }

    if (!ck_win_data_dir_w(dir, MAX_PATH)) {
        if (err_out) snprintf(err_out, err_cap, "Cannot resolve local data directory");
        return 0;
    }
    _snwprintf(stage_dir, MAX_PATH, L"%ls\\staging", dir);
    stage_dir[MAX_PATH - 1] = 0;
    ck_win_ensure_dir_w(stage_dir);
    _snwprintf(stage_exe, MAX_PATH, L"%ls\\Clackium-new.exe", stage_dir);
    stage_exe[MAX_PATH - 1] = 0;

    if (!ck_winhttp_download_file_w(bin_url, stage_exe)) {
        if (err_out) snprintf(err_out, err_cap, "Failed downloading release binary");
        DeleteFileW(stage_exe);
        return 0;
    }

    if (!ck_updater_sha256_file_w(stage_exe, got_hex) || _stricmp(got_hex, expected_hex) != 0) {
        if (err_out) snprintf(err_out, err_cap, "SHA-256 verification failed");
        DeleteFileW(stage_exe);
        return 0;
    }

    if (!GetModuleFileNameW(NULL, cur_exe, MAX_PATH)) {
        if (err_out) snprintf(err_out, err_cap, "Cannot locate running executable");
        DeleteFileW(stage_exe);
        return 0;
    }
    _snwprintf(prev_exe, MAX_PATH, L"%ls.previous", cur_exe);
    prev_exe[MAX_PATH - 1] = 0;

    /* Windows allows renaming a running .exe; keep .previous for rollback. */
    DeleteFileW(prev_exe);
    if (!MoveFileExW(cur_exe, prev_exe, MOVEFILE_REPLACE_EXISTING)) {
        if (err_out) snprintf(err_out, err_cap, "Cannot rotate running executable");
        DeleteFileW(stage_exe);
        return 0;
    }
    if (!MoveFileExW(stage_exe, cur_exe, MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED)) {
        MoveFileExW(prev_exe, cur_exe, MOVEFILE_REPLACE_EXISTING);
        if (err_out) snprintf(err_out, err_cap, "Cannot move verified update into place");
        return 0;
    }

    bezel_restart();
    return 1;
}
