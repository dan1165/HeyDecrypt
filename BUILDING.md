# Building HeyDecrypt

This guide explains how to build the unsigned HeyDecrypt IPA, how the project is laid out, and how versioning, changelogs, releases, and in-app update checks work.

## Project layout

```text
Sources/
  HeyDecrypt/              SwiftUI app, views, stores, services and update checker
  HeyDecrypt/TestFlight/   TestFlight manager, view, and TestFlightKit helpers
  CEngine/                 C header shim for the Go c-archive
  CFairPlay/               FairPlayCore C + module map
  CHotd0g/                 hotd0g ObjC shim
Vendor/
  libheydecrypt_engine.a   Go c-archive: ipatool + HeyDecrypt bridge (iPhoneOS arm64)
  libunicorn.a             Unicorn TCI x86 interpreter (iPhoneOS arm64)
  AppleAuth/               AppleAuth package + iOS xcframework (TestFlight sign-in/session)
Tweaks/
  NoCloudKit/              NoCloudKit.dylib + source for CloudKit-backed sideloaded apps
scripts/
  build_ipa.sh             builds the release unsigned IPA into dist/ and build/
  verify_ipa.py            structural IPA verification
  build-ios-engine.sh      rebuilds both Vendor libraries from pinned commits
  build-tweak.sh           rebuilds NoCloudKit.dylib
  patches/                 ipatool patch
.github/workflows/
  ci.yml                   build + verify + upload IPA artifact
  release.yml              tag-driven build, CHANGELOG.md generation and GitHub release
ThirdParty/                license texts + provenance
Resources/AppIcon.png      app icon (1024x1024 PNG)
altstore.json              AltStore / SideStore source
app-repo.json              Feather source
Info.plist                 bundle version/build, Files sharing, orientation
xtool.yml                  xtool SwiftPM project configuration
Makefile                   convenience targets
BUILDING.md                this file
```

## Requirements

- macOS with Xcode 26, or Linux/macOS with [xtool](https://github.com/xtool-org/xtool) and its Darwin Swift SDK (`xtool sdk install`).
- Python 3.
- The checked-in `Vendor/*.a` archives (no need to rebuild the engine unless you change it).

The workspace used to produce the checked-in build uses xtool 1.24.0, Swift 6.4.2, iPhoneOS 27.2 SDK, target iOS 16.0.

Supported runtime: **iOS 16.0 – 27.3 RC**, the range supported by hotd0g. Newer iOS versions are unsupported. Tested on **iPhone Air running iOS 27.2.1**.

## Build the IPA

```bash
git clone https://github.com/dan1165/HeyDecrypt.git
cd heydecrypt

make ipa
python3 scripts/verify_ipa.py
```

`make ipa` runs `scripts/build_ipa.sh`, which runs `xtool dev build -c release --ipa`, validates the produced app bundle, zips `Payload/` and writes:

- `dist/HeyDecrypt-<version>-unsigned.ipa`
- `dist/HeyDecrypt-<version>-unsigned.ipa.sha256`

Build outputs are ignored by git. GitHub Actions builds the IPA on `macos-26-intel` with xtool. The IPA is **unsigned**; sign it with your own certificate or Apple ID (xtool, AltStore, SideStore, Feather, Sideloadly) before installing on a device.

Other make targets:

- `make app` — build the `.app` bundle only.
- `make verify-ipa` — run `scripts/verify_ipa.py` against the latest versioned IPA in `dist/`.
- `make engine-libs` — rebuild `Vendor/libunicorn.a` and `Vendor/libheydecrypt_engine.a` from the pinned commits. Needs Go 1.25+, clang, cmake, ninja, llvm tools and an iPhoneOS SDK.
- `make tweak` — rebuild `Tweaks/NoCloudKit/NoCloudKit.dylib` and copy it to `build/NoCloudKit.dylib`. Needs clang, `ld64.lld` and an iPhoneOS SDK.
- `make clean` — remove `.build`, `xtool`, `.bsp`, `build/` and `dist/`.

## Verification

```bash
python3 scripts/verify_ipa.py
```

The verifier checks zip integrity, the expected app bundle, Info.plist identity and version fields, a 1024x1024 PNG icon, the main executable size, and that no `SC_Info`, `iTunesMetadata.plist` or `.DS_Store` entries are shipped.

## Versioning

HeyDecrypt uses semantic versioning (`MAJOR.MINOR.PATCH`).

- `CFBundleShortVersionString` in `Info.plist` is the user-visible version (for example `1.0.0`). It is also what the app compares against GitHub releases.
- `CFBundleVersion` in `Info.plist` is the positive integer build number. Increment it for every release.
- Release tags use `vX.Y.Z` and must match `Info.plist` exactly.

The release workflow enforces all three rules and fails if the tag does not match `CFBundleShortVersionString`.

## CI and releases

### CI — `.github/workflows/ci.yml`

Runs on pushes to `main`, pull requests, and manual dispatch:

1. Installs xtool on `macos-26-intel`.
2. Builds the unsigned IPA with `scripts/build_ipa.sh`.
3. Verifies it with `scripts/verify_ipa.py`.
4. Uploads the versioned `dist/*.ipa` and `dist/*.sha256` as the workflow artifact.

### Release — `.github/workflows/release.yml`

Runs on every push to `main`, on `v*` tags, and on manual dispatch.

1. **Check job (`ubuntu-latest`)** reads `Info.plist`.
   - Validates semantic `CFBundleShortVersionString` and positive integer `CFBundleVersion`.
   - On a `main` push: if a GitHub release for `v<version>` already exists, it stops; if not, it marks a release as needed.
   - On a `v*` tag push: verifies the tag matches `Info.plist`, then rebuilds/updates that release.
2. **Release job (`macos-26-intel`)** runs only when needed. It installs xtool, builds the unsigned IPA with `scripts/build_ipa.sh`, and verifies it with `scripts/verify_ipa.py`.
3. Extracts the current version's section from the committed `CHANGELOG.md` into a release-only `dist/CHANGELOG.md`.
4. Creates the GitHub release and tag `v<version>` (or edits/uploads to an existing release) with only the versioned IPA, checksum and current-version `CHANGELOG.md`.

Release notes contain only the current version's changes and fixes. Release titles use the `(Beta)` suffix; beta and device-compatibility details stay in the README and this guide.

To cut a release:

```bash
# 1. Update Info.plist version/build, CHANGELOG.md (reference related issues with (#N)) and altstore.json + app-repo.json
make ipa   # optional local check; note the IPA size for the source files
git add Info.plist altstore.json app-repo.json
git commit -m "Release 1.0.1"

# 2. Push main; the workflow publishes the new version automatically
git push origin main
```

Pushing the same version again does nothing. To rebuild or update an existing release, push its tag explicitly:

```bash
git tag v1.0.1
git push origin v1.0.1
```

After a release, confirm the size in `altstore.json` and `app-repo.json` matches the published IPA; macOS CI builds can differ slightly from local builds.

`CHANGELOG.md` is committed with a section per version. Every entry must reference its related GitHub issue number using `(#N)`. The release workflow extracts only the current version for the release notes and release asset, and rejects a section without an issue reference.

## In-app update check

`Sources/HeyDecrypt/Services/AppUpdateManager.swift` checks GitHub's latest-release endpoint at launch:

```text
https://api.github.com/repos/dan1165/HeyDecrypt/releases/latest
```

- `CFBundleShortVersionString` is compared with the latest release tag using dot-separated numeric version components.
- If the remote version is newer, `UpdateAvailableView` is shown as a sheet with the release notes and an **Open GitHub Release** button.
- **Later** stores the dismissed tag in `UserDefaults` (`heydecrypt.appUpdate.dismissedVersion`), so the popup does not return until a newer release exists.
- **Setup → App Update** shows the installed version and build, provides a manual **Check for App Update** action, displays status, and expands release notes when an update is available.
- Silent launch checks ignore network/API failures; manual checks show a friendly error.
- The update is installed by downloading the new IPA from the release page and re-signing it; iOS apps cannot replace themselves.

If you fork the repository under a different GitHub owner or name, update `AppUpdateManager.repository` (and the links in `README.md`) to match.

## Build details

```text
Package.swift              xtool SwiftPM package (iOS 16.0 deployment target, ZIPFoundation 0.9.19)
xtool.yml                  bundle id com.dan1165.heydecrypt, Info.plist, icon
Info.plist                 version/build, Files sharing, orientation keys
Sources/
  HeyDecrypt/              SwiftUI app
  CEngine/                 C header shim for the Go c-archive
  CFairPlay/               FairPlayCore C + module map
  CHotd0g/                 hotd0g ObjC shim
Vendor/
  libheydecrypt_engine.a   Go c-archive: ipatool + HeyDecrypt bridge (iPhoneOS arm64)
  libunicorn.a             Unicorn TCI x86 interpreter (iPhoneOS arm64)
  AppleAuth/               AppleAuth package + iOS xcframework (TestFlight support)
Tweaks/
  NoCloudKit/              NoCloudKit.dylib + source
scripts/
  build_ipa.sh             builds the release IPA into dist/ and build/
  verify_ipa.py            structural verification for the unsigned IPA
  build-ios-engine.sh      rebuilds both Vendor libraries from pinned commits
  build-tweak.sh           rebuilds Tweaks/NoCloudKit/NoCloudKit.dylib
  patches/ipatool-heydecrypt.patch
.github/workflows/
  ci.yml                   build + verify + upload IPA artifact
  release.yml              tag-driven IPA build, CHANGELOG.md, GitHub release
ThirdParty/                license texts + provenance
Resources/AppIcon.png
BUILDING.md                build, versioning, release and update instructions
```

The Go engine bridge adds `cmd.BridgeRun` and `HeyDecryptRun(argsJSON, output, capacity)` to ipatool. It binds the global logger to an in-memory buffer, runs the Cobra CLI in-process, serializes commands, and returns JSON logs exactly like the CLI. The iOS keyring is a file backend inside the container; a stable synthetic MAC is used only if iOS hides the hardware MAC from `getifaddrs`.

## Tests

There is no separate unit-test target at the moment. Before submitting changes:

```bash
make ipa
python3 scripts/verify_ipa.py
```

Also test any UI, FairPlay, store-engine, or decryption changes on a real iPhone; the Setup tab's diagnostics are the first place to look when something fails on device.
