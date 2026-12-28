/* SPDX-License-Identifier: Apache-2.0
 * Includes the vendored Microsoft WebView2 C COM header as a system header so
 * GCC/MinGW does not emit warnings for MSVC's selectany IIDs. */
#ifndef CLACKIUM_WEBVIEW2_SHIM_H
#define CLACKIUM_WEBVIEW2_SHIM_H
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC system_header
#endif
#include "WebView2.h"
#endif
