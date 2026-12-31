# Architecture and security

This file keeps the technical background out of the main [README](../README.md).

## The idea (and the three repos that make it possible)

TrollDecrypt needed TrollStore because dumping another app's decrypted memory needs TrollStore-only entitlements. Three newer pieces of research remove that requirement:

1. **On-device FairPlay without PROT_EXEC — [iPadn](https://github.com/mengangs/ipadn) / `FairPlayCore`**  
   `mremap_encrypted()` has no privilege check. Asking it for `cryptid = 2` on a plain `PROT_READ` mapping sends the pages through `fairplayd`, which resolves the license as `SC_Info/<name>.sinf` next to the Mach-O and writes plaintext back. No executable memory, no JIT, no special entitlement. iPadn also showed the catch: **`fairplayd` refuses the app's own data container and accepts paths inside an App Group container.**

2. **App Group staging without an App Group entitlement — [hotd0g](https://github.com/lostfnm/hotd0g)**  
   hotd0g chains a missing access check in `siriactionsd`'s `resolveBookmarkData` with a `PhotosFileProvider` path traversal to obtain a sandbox extension for `/private/var/mobile/Containers` (and Media/Library) from a normal app. HeyDecrypt uses `hd_photos_grant()` to get read/write access to the shared App Group directory, so FairPlay can stage inside `/private/var/mobile/Containers/Shared/AppGroup/...` **even when the app was signed with a free Apple ID and has no App Group capability**.

3. **App Store protocol inside the app — [ipatool](https://github.com/majd/ipatool)**  
   The embedded ipatool engine signs in with Apple, handles 2FA, searches, acquires licenses, and downloads the encrypted IPA. Its x86 store runtime normally needs executable memory, which a sandboxed iOS app does not get. HeyDecrypt runs it through a **no-JIT Unicorn TCI interpreter** statically linked into the app, with the Go engine exposed as an iPhoneOS `c-archive`.

## Architecture

```text
┌──────────────────────────── HeyDecrypt.app (one sandboxed iPhone app) ────────────────────────────┐
│                                                                                                    │
│  SwiftUI UI                                                                                        │
│    Apple ID + 2FA sheet · App Store search · job console · Files tab · Setup diagnostics           │
│                                                                                                    │
│  Store engine (C bridge → Go c-archive, MIT ipatool)                                              │
│    Apple ID login / search / license / download  →  encrypted IPA                                  │
│    x86 store runtime runs in statically-linked Unicorn TCI interpreter (no executable memory)      │
│                                                                                                    │
│  StagingResolver                                                                                   │
│    1. own signed App Group, if present                                                             │
│    2. hotd0g hd_photos_grant() → shared App Group path (no entitlement needed)                     │
│    3. app bundle as cleaned-up fallback                                                            │
│                                                                                                    │
│  StandaloneDecryptor + FairPlayCore (C)                                                            │
│    unzip IPA in App Group work dir → replicate SC_Info beside every encrypted Mach-O               │
│    → PROT_READ mmap + mremap_encrypted(cryptid=2) → entropy-verified plaintext → patch cryptid=0   │
│    → strip SC_Info + iTunesMetadata → repack → Documents/Decrypted                                 │
│                                                                                                    │
│  Files integration                                                                                 │
│    UIFileSharingEnabled · "Save to Files" picker · ShareLink                                       │
└────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

No data leaves the phone except the store requests Apple already requires. There is no developer server, relay, or analytics.

## What is included

| Piece | Source |
| --- | --- |
| SwiftUI app (iOS 16.0–27.3 RC) | `Sources/HeyDecrypt` |
| UIKit Files picker + export | `DocumentPickerPresenter` (`UIDocumentPickerViewController`), `DocumentExporterPresenter` |
| Store engine bridge | `Sources/HeyDecrypt/Services/StoreBridge.swift`, `Sources/CEngine` |
| On-device FairPlay decryptor + Mach-O scanner | `Sources/HeyDecrypt/Services/StandaloneDecryptor.swift`, `MachOScan.swift` |
| FairPlayCore C core | `Sources/CFairPlay` (from iPadn, GPL-2.0-or-later) |
| hotd0g shim | `Sources/CHotd0g` (GPL-3.0) |
| Go engine archive + Unicorn TCI archive | `Vendor/libheydecrypt_engine.a`, `Vendor/libunicorn.a` |
| TestFlight sign-in, catalog and download | `Sources/HeyDecrypt/TestFlight`, `Vendor/AppleAuth` (AppleAuth + TestFlightKit) |
| App Store search, charts, regions, icons and metadata | `Sources/HeyDecrypt/Services/StoreSearch.swift`, `StoreChart.swift`, `StoreRegion.swift`, `PriceLookup.swift` |
| Older App Store versions | `StoreVersions.swift`, `VersionPickerView.swift`, ipatool `list-versions` + `--external-version-id` |
| Historical/removed purchase history | `Sources/HeyDecrypt/Stores/AppModel.swift`, `scripts/patches/ipatool-heydecrypt.patch` (`__commerce_history`) |
| IPA unpack/repack | ZIPFoundation 0.9.19 via SwiftPM (MIT) |
| CloudKit sideload workaround | `Tweaks/NoCloudKit/` (`NoCloudKit.dylib` + source) |
| Reproducible engine build | `scripts/build-ios-engine.sh`, `scripts/patches/ipatool-heydecrypt.patch` |
| Licenses and provenance | `LICENSE`, `THIRD_PARTY_NOTICES.md`, `ThirdParty/` |

## Requirements and limits

- **Supported iOS: 16.0 – 27.3 RC** (deployment target 16.0). This is the range supported by the hotd0g exploit. Newer iOS versions are not supported. Tested on **iPhone Air running iOS 27.2.1**.
- **No Mac needed at runtime.** A Mac/Linux machine with xtool is only needed to build the IPA (or use the prebuilt unsigned IPA). Signing can be done on-device via SideStore/Feather or via xtool with a computer.
- **System App Store sign-in with the same Apple ID is required for FairPlay decryption.** This is enforced by iOS/`fairplayd`, not by HeyDecrypt.
- **FairPlay staging must land in an App Group path.** Without a signed App Group, this depends on hotd0g (siriactionsd + PhotosFileProvider). hotd0g's carrier creation needs iCloud Drive present; if it fails, diagnostics say so. The app bundle fallback is unverified on modern iOS and may be refused by `fairplayd`.
- **Beta software.** HeyDecrypt is still in beta and receives frequent updates; features and behavior may change between releases. The unsigned IPA builds and links with xtool (about 12 MB compressed release build, arm64, iOS 16 deployment target), including the Go engine, Unicorn TCI, FairPlayCore, and hotd0g. It has been tested on **iPhone Air running iOS 27.2.1**; Setup → Diagnostics is the first place to check if something fails.
- **Apple-side changes can break the store engine.** ipatool and its Apple runtime are pinned; if Apple changes the protocol or a future iOS blocks the emulator, the Setup diagnostics will show the failure and the engine can be rebuilt from the pinned patch/script.
- **Paid apps** must be owned by the signed-in Apple ID. Unpurchased paid apps return a license error. Paid apps decrypt the same way as free apps; a paid app that crashes after re-signing with CloudKit/entitlement errors needs the `NoCloudKit.dylib` workaround, not a different decryption.
- **TestFlight** requires an Apple ID that has TestFlight access to the beta app, with the same Apple ID signed into the system App Store on the iPhone for FairPlay. TestFlight downloads use the same decryptor and staging path as App Store downloads.
- **Some IPAs may fail** if they lack usable SINF licenses, contain unsupported 32-bit-only slices, use symlinks in ways the preflight rejects, or if a component refuses FairPlay. Failures save nothing to Files.
- **This is a sideload-only app.** It uses private store APIs, a GPL no-JIT emulator, and optionally a sandbox escape; it is not App Store material. Use it only on devices and accounts you own and only with apps you are authorized to analyze. Laws differ by jurisdiction.

## Security and privacy posture

- **No network service, no helper, no developer backend.** All processing is in one app sandbox; only Apple's own store/CDN endpoints are contacted.
- **Credentials stay local.** The Apple ID password and 2FA code are passed to the embedded Go engine in process memory and then to Apple. They are not logged; diagnostics strip engine output to fixed error lines. The App Store session is stored in an encrypted file inside the app container (ipatool file keyring; the passphrase is compiled in as obfuscation, so this is sandbox-level rather than hardware-vault protection). Keychain was avoided on purpose so free-signed builds do not depend on keychain-access-group entitlements.
- **Diagnostics never include passwords, cookies or tokens.** They contain staging paths, hotd0g grant results, Mach-O names, FairPlay attempt lines, and error codes.
- **TestFlight sessions.** TestFlight sign-in keeps the Apple ID password in memory only; it is not written to the TestFlight session file. The session file contains TestFlight tokens/cookies, is protected with iOS file protection, and is excluded from backups. AppleAuth's own device state lives under Application Support.
- **Output is stripped.** Every `SC_Info` directory (SINF licenses + manifest) and `iTunesMetadata.plist` is removed before repacking. Verify with `unzip -l` after decrypting.
- **Files exposure.** Decrypted IPAs are stored unencrypted in the app's Documents directory, visible to the Files app. Delete them when done.
- **Privilege boundary.** FairPlayCore uses a kernel interface (`mremap_encrypted`) and `fairplayd`; no kernel exploit or jailbreak is involved. hotd0g is a sandbox escape (userland), used only to obtain write access to the staging path.

## Verification status

What was executed in the workspace that produced this project:

- `./scripts/build_ipa.sh` succeeds on Linux (xtool 1.24.0, Swift 6.4.2, iPhoneOS 27.2 SDK, arm64 release build) and produces an unsigned IPA of about 14 MB compressed; `python3 scripts/verify_ipa.py` passes, including the AppleAuth/TestFlight framework link.
- TestFlight support builds, links, signs in, lists beta apps, downloads and decrypts on **iPhone Air running iOS 27.2.1**.
- The final Mach-O exports `_HeyDecryptRun` and all `_uc_*` symbols needed by purego (`llvm-nm -gU` / export trie checked).
- Go bridge (`cmd.BridgeRun`) was compiled and run on Linux against a temporary HOME: output capture and typed JSON error logging work.
- The same ipatool v2.7.0 engine was linked against the Unicorn TCI x86 interpreter on Linux and driven through a bogus-account login: Apple's store client initialized under the interpreter and reached the **2FA challenge** without crashing, confirming the no-JIT store runtime is compatible. (A full account sign-in, search/download, and FairPlay still need a real device.)
- `Vendor/libunicorn.a` and `Vendor/libheydecrypt_engine.a` were built for iPhoneOS arm64 using the checked-in script's exact steps.
- `Tweaks/NoCloudKit/NoCloudKit.dylib` builds for iPhoneOS arm64 with `make tweak` and links only Foundation, libobjc, and libSystem.
- `plutil`/asset checks for Info.plist, icon, Package resolution.
- Tested on **iPhone Air running iOS 27.2.1** (inside the supported iOS 16.0–27.3 RC range).

If anything fails on another device or iOS version in the supported range, start with **Setup → Diagnostics**. The app never hides a failure or writes a fake "decrypted" IPA.

## Related docs

- [Technical notes](TECHNICAL.md)
- [Device testing](DEVICE_TESTING.md)
- [Building, releases and updates](../BUILDING.md)
- [NoCloudKit workaround](../Tweaks/NoCloudKit/README.md)
- [Third-party notices](../THIRD_PARTY_NOTICES.md)
