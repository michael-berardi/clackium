// SPDX-License-Identifier: Apache-2.0
// Bezel lifecycle hook for Clackium desktop: schedules non-blocking daily uAssets refresh.

#[no_mangle]
pub extern "C" fn bezel_clack_start() -> i64 {
    if !crate::desktop::headless() && !crate::desktop::mirror() {
        crate::clackium_youtube::ck_yt_refresh_rules_bg();
    }
    0
}
