/* SPDX-License-Identifier: Apache-2.0
 * Windows performance & power efficiency helpers (EcoQoS + working-set trim).
 * Dynamically resolves SetProcessInformation, SetThreadInformation, and
 * EmptyWorkingSet via GetProcAddress so binaries have zero missing imports on
 * Windows 10/11 and PicoSoft. */
#include <windows.h>
#include <stdint.h>

#ifndef ProcessPowerThrottling
#define ProcessPowerThrottling 4
#endif
#ifndef ThreadPowerThrottling
#define ThreadPowerThrottling 4
#endif
#ifndef PROCESS_POWER_THROTTLING_CURRENT_VERSION
#define PROCESS_POWER_THROTTLING_CURRENT_VERSION 1
#endif
#ifndef PROCESS_POWER_THROTTLING_EXECUTION_SPEED
#define PROCESS_POWER_THROTTLING_EXECUTION_SPEED 0x1
#endif

typedef struct {
    ULONG Version;
    ULONG ControlMask;
    ULONG StateMask;
} CK_POWER_THROTTLING_STATE;

typedef BOOL (WINAPI *PFN_SetProcessInformation)(HANDLE, INT, LPVOID, DWORD);
typedef BOOL (WINAPI *PFN_SetThreadInformation)(HANDLE, INT, LPVOID, DWORD);
typedef BOOL (WINAPI *PFN_EmptyWorkingSet)(HANDLE);
typedef BOOL (WINAPI *PFN_SetProcessWorkingSetSize)(HANDLE, SIZE_T, SIZE_T);

int ck_perf_apply_eco_qos(int enable) {
    HMODULE k32 = GetModuleHandleW(L"kernel32.dll");
    if (!k32) return 0;
    PFN_SetProcessInformation pSetProcInfo =
        (PFN_SetProcessInformation)(void *)GetProcAddress(k32, "SetProcessInformation");
    if (!pSetProcInfo) return 0;
    CK_POWER_THROTTLING_STATE state;
    state.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
    state.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
    state.StateMask = enable ? PROCESS_POWER_THROTTLING_EXECUTION_SPEED : 0;
    return pSetProcInfo(GetCurrentProcess(), ProcessPowerThrottling, &state, (DWORD)sizeof(state)) ? 1 : 0;
}

int ck_perf_apply_thread_eco_qos(int enable) {
    HMODULE k32 = GetModuleHandleW(L"kernel32.dll");
    if (!k32) return 0;
    PFN_SetThreadInformation pSetThreadInfo =
        (PFN_SetThreadInformation)(void *)GetProcAddress(k32, "SetThreadInformation");
    if (!pSetThreadInfo) return 0;
    CK_POWER_THROTTLING_STATE state;
    state.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
    state.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
    state.StateMask = enable ? PROCESS_POWER_THROTTLING_EXECUTION_SPEED : 0;
    return pSetThreadInfo(GetCurrentThread(), ThreadPowerThrottling, &state, (DWORD)sizeof(state)) ? 1 : 0;
}

int ck_perf_trim_memory(void) {
    HANDLE proc = GetCurrentProcess();
    HMODULE k32 = GetModuleHandleW(L"kernel32.dll");
    if (k32) {
        PFN_EmptyWorkingSet pK32Empty =
            (PFN_EmptyWorkingSet)(void *)GetProcAddress(k32, "K32EmptyWorkingSet");
        if (pK32Empty) return pK32Empty(proc) ? 1 : 0;
    }
    HMODULE psapi = LoadLibraryW(L"psapi.dll");
    if (psapi) {
        PFN_EmptyWorkingSet pEmpty =
            (PFN_EmptyWorkingSet)(void *)GetProcAddress(psapi, "EmptyWorkingSet");
        int ok = pEmpty ? (pEmpty(proc) ? 1 : 0) : 0;
        FreeLibrary(psapi);
        if (ok) return 1;
    }
    if (k32) {
        PFN_SetProcessWorkingSetSize pSetWs =
            (PFN_SetProcessWorkingSetSize)(void *)GetProcAddress(k32, "SetProcessWorkingSetSize");
        if (pSetWs) return pSetWs(proc, (SIZE_T)-1, (SIZE_T)-1) ? 1 : 0;
    }
    return 0;
}
