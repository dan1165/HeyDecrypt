# Third-party notices

HeyDecrypt is licensed **GPL-3.0-or-later** (`LICENSE`). It builds on the following open-source work. Full license texts are in `ThirdParty/`.

## iPadn — FairPlayCore and the decrypt pipeline

- Upstream: https://github.com/mengangs/ipadn (archived v2.3.5, GPL-2.0-or-later)
- Used files / adaptation:
  - `Sources/CFairPlay/FairPlayCore.c`, `Sources/CFairPlay/include/FairPlayCore.h` — copied from `iPadn-iOS/FairPlayCore/` (pure C FairPlay decryption, `mremap_encrypted(cryptid=2)` on a `PROT_READ` mapping).
  - `Sources/HeyDecrypt/Services/MachOScan.swift` — adapted from `iPadn-iOS/iPadn/Services/FairPlay/FairPlayEnvironment.swift`.
  - `Sources/HeyDecrypt/Services/StandaloneDecryptor.swift` — the unpack / SINF replication / decrypt-loop / pack structure and failure diagnosis are adapted from `iPadn-iOS/iPadn/Services/FairPlay/FairPlayDecryptor.swift`, with account-data stripping added and the UI-specific verifier removed.
- License: GPL-2.0-or-later (`ThirdParty/FairPlayCore/LICENSE`). GPL-2.0-or-later is compatible with this project's GPL-3.0-or-later.

## hotd0g

- Upstream: https://github.com/lostfnm/hotd0g (GPL-3.0)
- Used files: `Sources/CHotd0g/Hotd0gShim.m`, `Sources/CHotd0g/include/Hotd0gShim.h` — copied from the PoC and compiled under ARC as in the upstream Xcode project.
- Purpose: the `hd_photos_grant()` path-traversal escape (siriactionsd bookmark resolution + PhotosFileProvider) obtains a sandbox extension for the shared App Group directory so FairPlay can stage there even when the app was signed without an App Group entitlement.
- License: GPL-3.0 (`ThirdParty/hotd0g/LICENSE`).

## AppleAuth / TestFlightKit

- Upstream / vendored package: `Vendor/AppleAuth` — MIT License, Copyright (c) 2026 yummy1gay.
- Used files: `Vendor/AppleAuth/Sources/AppleAuth/*`, `Vendor/AppleAuth/Artifacts/apple_auth.xcframework`, and the TestFlight client helpers under `Sources/HeyDecrypt/TestFlight/TFKit/` adapted from iPadn's TestFlightKit.
- Purpose: TestFlight Apple ID sign-in (GrandSlam / PET / Store session), TestFlight catalog and build download, transport unwrap and SINF splicing.
- Additional bundled components and license texts are in `Vendor/AppleAuth/THIRD_PARTY_NOTICES.md` and `Vendor/AppleAuth/Licenses/` (Mbed TLS, libcurl, libplist, nlohmann/json, libzip, zlib, LZFSE). The AppleAuth XCFramework is MIT-licensed; see `Vendor/AppleAuth/LICENSE`.

## Unicorn Engine (TCI fork)

- Upstream: https://github.com/Naville/unicorn at `53471ef9cf480fab094bf13db3e5d2f9e2c30dc5`, a no-JIT TCI interpreter fork of Unicorn Engine.
- Used in: `Vendor/libunicorn.a` — statically linked into the app; the Go store engine calls `uc_*` symbols through purego.
- License: GPL-2.0 (`ThirdParty/Unicorn/LICENSE`). Corresponding source is the upstream commit above.

## ipatool

- Upstream: https://github.com/majd/ipatool at `4484b55d366e177ae6c89758c61588712c572fad` (v2.7.0, MIT).
- Used in: `Vendor/libheydecrypt_engine.a` — a Go c-archive built from ipatool plus `scripts/patches/ipatool-heydecrypt.patch` (in-process CLI bridge, file-backed iOS keyring, stable synthetic iOS machine MAC fallback, capture writer).
- Patch copy: `ThirdParty/ipatool/heydecrypt.patch`. License: `ThirdParty/ipatool/LICENSE`.

## ZIPFoundation

- Upstream: https://github.com/weichsel/ZIPFoundation, pinned to 0.9.19 (MIT).
- Used as a SwiftPM dependency for IPA unpack/repack. License: `ThirdParty/ZIPFoundation/LICENSE`.

## TrollDecrypt

- Upstream: https://github.com/donato-fiore/TrollDecrypt — the original inspiration for this project. No code is used; HeyDecrypt replaces its TrollStore injection approach with the on-device pipeline above.

## IPA-Decrypt (Re13orn)

- Upstream: https://github.com/Re13orn/IPA-Decrypt (GPL-3.0)
- Design references:
  - `Sources/HeyDecrypt/Services/LANShareServer.swift` and `Views/WiFiTransferView.swift` adapt the single-file Wi-Fi transfer pattern (random per-session URL, GET/HEAD only, transfer stops when the screen closes).
  - `Sources/HeyDecrypt/Services/ImportFileStore.swift` follows the coordinated, regular-file-only import copy pattern so queued/paused IPA imports survive temporary file cleanup.
- License: GPL-3.0, compatible with this project's GPL-3.0-or-later.

## Apple components

The embedded ipatool engine downloads Apple's StoreAgent/runtime files from Apple's servers on first use and verifies them against ipatool's pinned hashes. No Apple binaries are included in this repository or in the built IPA. hotd0g communicates with system daemons already present on iOS. HeyDecrypt is not affiliated with Apple.
