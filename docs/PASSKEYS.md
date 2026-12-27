# macOS iCloud Passwords, 2FA & Passkeys

Clackium integrates with Apple's native credential stack on macOS across two areas:

1. **iCloud Passwords & 2FA Verification Codes (works out of the box, Touch ID):**
   - Focusing any username, email, password, or one-time-code field displays a Liquid Glass **iCloud Passwords…** autofill option (also available via **Edit → AutoFill from iCloud Passwords…** / `⇧⌘\` or right-click **AutoFill → Passwords…**).
   - Opens macOS's native Touch ID iCloud Keychain Passwords & 2FA Verification Codes picker directly at the active field with zero CSV export and zero browser extensions required.
   - Local zero-PIN autofill via macOS Keychain (`com.clackium.passwords`) is also supported for imported Chrome or Apple Passwords CSV entries.
2. **WebAuthn / Passkeys:**
   - **Direct Apple iCloud Keychain + Touch ID + Hybrid QR + USB Security Keys** (`ASAuthorizationWebBrowserPlatformPublicKeyCredentialProvider` & `ASAuthorizationWebBrowserPublicKeyCredentialManager`) — uses the native macOS Passkey & Touch ID sheet for every website when signed with Apple's managed Web Browser Passkey entitlement (`com.apple.developer.web-browser.public-key-credential`).
   - **Local Touch ID + Keychain ES256 fallback** — works without a provisioning profile for passkeys created inside Clackium.

## Why Apple's Provisioning Profile Is Required for Direct iCloud Passkeys

On macOS, Apple restricts cross-domain iCloud Keychain passkey access to apps carrying the Apple-signed managed entitlement `com.apple.developer.web-browser.public-key-credential` in an embedded Developer ID provisioning profile (`Contents/embedded.provisionprofile`). Third-party macOS browsers (Chrome, Arc, Firefox, etc.) all ship with this profile.

## Enabling Direct iCloud Passkeys

1. As the Account Holder of an Organization Apple Developer account, submit Apple's browser passkey entitlement request at:
   `https://developer.apple.com/contact/request/macos-browsers-passkeys/`
   - Bundle ID: `dev.clackium.browser`
   - Entitlement: `com.apple.developer.web-browser.public-key-credential`
   - Clackium already satisfies Apple's browser criteria (`Info.plist` registers `http` and `https`, and the launch Start Page provides a URL/search bar and bookmarks).
2. Once Apple approves the managed capability, create and download a **Developer ID** provisioning profile for `dev.clackium.browser` with **Web Browser Public Key Credential** enabled.
3. Install it and re-sign/notarize Clackium in one command:
   ```sh
   NOTARY_PROFILE=<your-notary-profile> ./scripts/install_passkey_profile.sh ~/Downloads/Clackium.provisionprofile
   ```
   `scripts/bundle_macos_app.sh` automatically picks up `~/.config/clackium/Clackium.provisionprofile` (or `CLACKIUM_PROVISION_PROFILE`) on every subsequent release build.
4. On first passkey sign-in (or via **Settings → General → iCloud Passkeys → Enable iCloud Passkeys**), macOS prompts once to grant Clackium access under **System Settings → Privacy & Security → Passkeys Access for Web Browsers**, and every passkey sign-in pops up the native macOS Touch ID / iCloud Keychain sheet.
