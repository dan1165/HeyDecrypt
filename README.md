# HeyDecrypt

**Decrypt iPhone apps you own, right on your iPhone.**  
No Mac, no helper, no TrollStore, no jailbreak.

[![Download latest IPA](https://img.shields.io/badge/Download_Latest_IPA-0A84FF?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/dan1165/HeyDecrypt/releases/latest/download/HeyDecrypt-unsigned.ipa)
[![Latest release](https://img.shields.io/github/v/release/dan1165/HeyDecrypt?style=for-the-badge&label=Release)](https://github.com/dan1165/HeyDecrypt/releases/latest)
[![License: GPLv3](https://img.shields.io/badge/License-GPLv3-blue?style=for-the-badge)](LICENSE)

> **Beta:** HeyDecrypt is still in beta and will receive frequent updates. Features and behavior may change between releases.

HeyDecrypt downloads or opens an encrypted app file (IPA), removes FairPlay and App Store account data, and saves a clean IPA to the Files app.

## Download

**[Download latest IPA](https://github.com/dan1165/HeyDecrypt/releases/latest/download/HeyDecrypt-unsigned.ipa)** · [All releases](https://github.com/dan1165/HeyDecrypt/releases)

Each release includes:

- `HeyDecrypt-<version>-unsigned.ipa`
- `HeyDecrypt-unsigned.ipa`
- A matching `.sha256` checksum
- `CHANGELOG.md`

The IPA is **unsigned**. Sign it with Feather, AltStore, SideStore, Sideloadly, or xtool before installing.

**Supported iOS:** 16.0 – 27.3 RC — the version range supported by the hotd0g exploit. Newer iOS versions are not supported.  
**Tested on:** iPhone Air running iOS 27.2.1.

## How to use

1. Sign in to the **App Store** on your iPhone with the Apple ID that owns the apps you want to decrypt.
2. Open HeyDecrypt and sign in with the **same Apple ID** from Home or the App Store tab.  
   To decrypt an IPA you already have, skip this step and use **Home → Choose IPA from Files**.
3. Search for an owned app in the **App Store** tab and tap **Decrypt**, or pick an encrypted IPA from Files.
4. When it finishes, tap **Save to Files** or **Share IPA**. Files are also stored in **Files → On My iPhone → HeyDecrypt → Decrypted**.

The **Purchased** tab lists apps from your account, split into **Paid** and **Free**.

## Updates

HeyDecrypt checks GitHub at launch and shows an **Update Available** popup when a newer release exists. You can also check manually in **Setup → App Update**. Updates are installed by downloading the new IPA and signing it again.

## If a decrypted app crashes on launch

Some paid apps that use iCloud/CloudKit crash after re-signing. That is not a decryption failure. See the [NoCloudKit workaround](Tweaks/NoCloudKit/README.md) for the fix in Feather or LiveContainer.

## Notes

- Only decrypt apps you own or are authorized to analyze.
- Paid apps must already be owned by the Apple ID you sign in with.
- Some IPAs may fail if they have no usable license or unsupported files.
- HeyDecrypt is a sideloading tool, not an App Store app.
- Your Apple ID password and session stay on the phone. Passwords and tokens are never logged.

## More info

- [Building, releases and versioning](BUILDING.md)
- [Technical notes](docs/TECHNICAL.md)
- [Architecture, security and limits](docs/ARCHITECTURE.md)
- [Device testing](docs/DEVICE_TESTING.md)
- [CloudKit workaround](Tweaks/NoCloudKit/README.md)
- [Credits and third-party notices](THIRD_PARTY_NOTICES.md)
- [License](LICENSE)

## Credits

- **FairPlayCore / iPadn** — on-device FairPlay decryption
- **hotd0g** — App Group staging without entitlements
- **ipatool** — App Store login, search, license and download
- **Unicorn TCI** — no-JIT x86 interpreter
- **ZIPFoundation** — IPA unpack and repack
- **TrollDecrypt** — original inspiration

HeyDecrypt is licensed under **GPL-3.0-or-later**.
