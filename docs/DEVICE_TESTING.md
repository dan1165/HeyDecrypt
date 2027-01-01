# Device testing

**Tested on iPhone Air running iOS 27.2.1.**

Supported iOS: **16.0 – 27.3 RC** (the hotd0g supported range). Newer iOS versions are not supported.

Use this checklist when testing on another device or iOS version in the supported range, and keep Setup → Diagnostics handy.

## 1. Install

```sh
make ipa
```

Sign `dist/HeyDecrypt-<version>-unsigned.ipa` with xtool, AltStore, SideStore, Feather, or Sideloadly and install it. No App Group entitlement is required for the default build.

## 2. Launch and read Setup

Open **Setup**. Expected on a normal free-signed install:

- **FairPlay staging → Sandbox escape → READY** with a path under `/private/var/mobile/Containers/Shared/AppGroup/.../HeyDecryptWork`.
- Diagnostics lines include `hotd0g granted`, `App Group staging is writable after hotd0g grant`.

If it says **App Group**, you signed with a profile that grants one — also fine, hotd0g was skipped.

If it says **App bundle**, hotd0g failed but the bundle was writable; try a decrypt only as a test, and check diagnostics for the hotd0g reason.

If it says **Unavailable**, copy the diagnostics. Likely messages:

- `hd_photos_grant(...) failed: no carrier` — hotd0g's carrier bookmark for iCloud Drive could not be built. Confirm iCloud Drive is enabled/signed in on the device, or sign with an App Group.
- `hd_photos_grant(...) failed: ...` with an error — OS version patched the bug, or the XPC call was denied.
- `App Group root is not writable directly; trying ... existing containers` then `no writable App Group container found` — scope was read-only; hotd0g could not stage with write access.

## 3. System App Store key

Open the system **App Store → profile icon** (or **Settings → [name] → Media & Purchases**) and confirm the **same Apple ID** you will use in HeyDecrypt is signed in. Open any owned app once. This gives `fairplayd` a key for that account on the device.

## 4. Apple ID sign-in in HeyDecrypt

Home → **Connect your Apple ID**. Use the same Apple ID.

- Normal login should finish and show the account name/email on Home.
- If Apple asks for a 6-digit code, enter it on the second sheet.
- If sign-in fails, the sheet now shows `Local store engine error: <engine reason>` (no longer only a generic message). Tap **Open Setup diagnostics** to copy the full log. Common causes: wrong credentials, a corrupted local engine state (use **Setup → Reset store state**), or an engine initialisation error such as a cookie/keyring problem.
- Common codes: `invalid_credentials`, `invalid_two_factor_code`, `store_engine_failed`.

## 5. First decrypt (recommended: a small free app)

App Store tab → search → **Decrypt** on a small free app (or one already owned).

Watch the job sheet:

1. **Local App Store engine** — first run may spend 10–60+ seconds preparing Apple's runtime; then download begins.
2. **On-device FairPlay** — progress shows `n/m · <path>` for each encrypted Mach-O.
3. **Repacking IPA** → done sheet with Save to Files / Share IPA.

Success criteria:

- Job finishes **done**, shows a `.ipa` filename and SHA-256.
- `Files → On My iPhone → HeyDecrypt → Decrypted` contains the IPA.
- Optional check on a computer: `unzip -l <ipa>` should show no `SC_Info/` entries and no `iTunesMetadata.plist`.

## 6. If decryption fails

Open Setup → Diagnostics and look for the FairPlay line for the main binary. It looks like:

```text
READ/cryptid2 mremap=0(ok) mmap=ok pages=… changed=1 code … entropy … verdict new=…
```

- **`mremap=-1(Operation not permitted)`** on `READ/cryptid2`: iOS refused the license. Most likely the system App Store is not signed into the same Apple ID. Sign in once, then retry.
- **`mremap=0(ok)` but `pages=x/y`**: a page failed to decrypt. Usually a missing/incorrect SINF; confirm the IPA has `SC_Info/<executable>.sinf`.
- **`mremap=-1(Invalid argument)`**: staging path or SINF layout. Confirm Setup says Sandbox escape or App Group, and that `SC_Info/<name>.sinf` is beside the binary.
- **`mremap=-1(Cannot allocate memory)`**: kernel could not allocate context; try closing apps / retry.

## 7. Import path

Home → **Choose IPA from Files** with an encrypted `.ipa` downloaded on this device. It needs an account key the system App Store has seen. If the IPA was decrypted already, HeyDecrypt saves a cleanly stripped copy (diagnostics note this).

## What to report if asking for help

Setup diagnostics + the exact job stage / error message + iOS version + how the app was signed (xtool free, AltStore, paid cert with/without App Group). Never share Apple ID passwords, 2FA codes, cookies, or `.ipatool` files.
