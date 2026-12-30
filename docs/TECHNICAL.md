# Technical notes

## On-device pipeline

```text
Apple ID + password + 2FA
        │  StoreBridge.login → HeyDecryptRun(["auth","login",...])
        ▼
ipatool (Go, linked in-process)
        │  Store runtime: Unicorn TCI x86 interpreter, bundled Apple-compatible profile
        │  keyring backend: encrypted file in $HOME/.ipatool (app sandbox)
        ▼
search / purchase / download → <staging>/HeyDecrypt-dl-<job>/encrypted.ipa
        │
        ▼
StandaloneDecryptor (Swift + FairPlayCore C + ZIPFoundation)
  1. preflight ZIP (safe paths, safe relative symlinks, ≤16 GB expanded, free-space check)
  2. unzip into <staging>/HeyDecrypt-fpwork-<uuid>
  3. scan every Mach-O under Payload/*.app (LC_ENCRYPTION_INFO[_64])
  4. copy SC_Info/<main>.sinf to every encrypted binary's adjacent SC_Info/<name>.sinf
     using Manifest.plist SinfPaths + SinfReplicationPaths, then verify the real tree
  5. for each encrypted Mach-O:
       FairPlayCore.fp_decrypt_file_ex()
         → mmap(range, PROT_READ, MAP_PRIVATE)
         → mremap_encrypted(addr+cryptoff, cryptsize, cryptid=2, cputype, cpusubtype)
         → vm_read_overwrite every page (failures become zero pages, not SIGBUS)
         → entropy drop / ARM64 landmarks check
         → write plaintext to a scratch copy, patch cryptid to 0
  6. rescan: refuse to save if any encrypted slice remains
  7. set Mach-O files +x, delete every SC_Info directory and iTunesMetadata.plist
  8. rezip to Documents/Decrypted/<name>-decrypted.ipa via ZIPFoundation
  9. delete the work folder; AppModel records size + SHA-256 for the UI
```

## Why staging must be in an App Group path

`fairplayd` resolves the license by the binary's path and only accepts files inside the shared App Group root (or the app bundle). Paths in `Documents`, `Library`, or `tmp` fail with `EPERM`/`EINVAL`. See iPadn's `FairPlayEnvironment.swift` comments and `FairPlayDecryptor` staging notes.

`StagingResolver` tries:

1. **Own App Group.** Reads `HEYDecryptAppGroup` from Info.plist, then `application-groups` from the embedded provisioning profile (`embedded.mobileprovision`), then `group.com.dan1165.heydecrypt`. For each, `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` must succeed and `HeyDecryptWork/` inside must be writable.
2. **hotd0g.** Calls `hd_photos_grant("/private/var/mobile/Containers/Shared/AppGroup")`. If OK, tries to create/write `HeyDecryptWork` under the root. If the root is read-only, lists existing App Group containers and tries up to 16 of them, granting each and probing `HeyDecryptWork`. This works without any App Group entitlement.
3. **App bundle.** If writable, used directly; work folders are removed after each job but an interrupted app may leave them until next cleanup (`cleanupStale` removes `HeyDecrypt-fpwork-*` at staging resolution).

`hotd0g` returns an `FPSandboxingURLWrapper`; its scope token is consumed inside the shim, which is why ordinary `FileManager` calls work after `hd_photos_grant`. The shim keeps the XPC connection alive for the life of the process; repeated calls reuse it.

## hotd0g's prerequisites

- `FPCarrier()` starts by calling `hd_grant("/private/var/mobile/Library/Mobile Documents")`, making a bookmark for `com~apple~CloudDocs`, and reusing its FileProvider blob/domain. Without iCloud Drive present/working, the carrier cannot be built and `hd_photos_grant` returns `no carrier`.
- The carrier/grant path is exactly the upstream PoC; our code does not modify the exploit.
- Supported range: iOS 16.0 – 27.3 RC (hotd0g's published range, with HeyDecrypt's iOS 16.0 deployment target). Newer iOS versions are not supported. Tested on iPhone Air running iOS 27.2.1.

## Store engine bridge

- `scripts/build-ios-engine.sh` clones Unicorn TCI at `53471ef…` and ipatool at `4484b55…` (v2.7.0), applies `scripts/patches/ipatool-heydecrypt.patch`, and builds both for `arm64-apple-ios16.0`.
- The patch adds:
  - `tools/heydecryptbridge/main.go` — `//export HeyDecryptRun(char* argsJSON, char* output, int32_t cap)`. Returns the CLI exit code; output is JSON log lines.
  - `cmd/heydecrypt_bridge.go` — `BridgeRun(args, out)`: serializes calls, swaps the logger's output writer, runs `rootCmd().Execute()`, logs errors, catches panics, never calls `os.Exit`.
  - `cmd/common.go` + `pkg/log/writer.go` — injectable output writer so JSON/text output is captured instead of going to stdout.
  - `cmd/keyring_ios.go` — uses ipatool's file keyring backend inside the app sandbox, encrypted with `--keychain-passphrase`.
  - `pkg/util/machine/machine.go` + `mac_address_ios_fallback.go` — if iOS hides the hardware MAC (`02:00:00:00:00:00`), uses a persistent locally administered MAC in `$HOME/.ipatool/device-mac`; keeps the store machine GUID stable.
- `StoreBridge` always passes `--non-interactive --format json --keychain-passphrase=…` and decodes log lines into typed `EngineLog` entries.
- Login: `auth login --email=… --password=… [--auth-code=…]`. A 2FA challenge appears as a JSON log message (`2FA code is required`) without an account; the UI then asks for the code and resubmits.
- Download: `download --platform=iphone --purchase --output=<job>/encrypted.ipa --bundle-identifier=… --app-id=…`.
- Search: `search --limit=20 --platform=iphone -- <term>`.

### Why Unicorn TCI?

ipatool's store runtime executes downloaded Apple x86 code through Unicorn. Normal release builds need executable memory (JIT/RWX), which a sandboxed iOS app cannot allocate. Unicorn TCI (`UNICORN_INTERPRETER=ON`, `UNICORN_ARCH=x86`) is a pure interpreter; ipatool v2.7.0 only creates the x86-64 emulator, so no second architecture is linked; `Vendor/libunicorn.a` is statically force-loaded and its `uc_*` symbols exported (`-Wl,-export_dynamic`) so purego can `dlsym` them. The final app's export trie contains `_HeyDecryptRun` and the `_uc_*` functions.

### First-run store engine latency

ipatool may download and hash-verify Apple runtime components from Apple's servers the first time the SAP runtime is needed. This is network-bound, happens inside the app sandbox cache, and does not involve any third-party server. The job UI stays in the "local App Store engine" stage during this time.

## Security notes

- **Apple ID password** exists in Swift UI state, then in the Go args slice and ipatool's in-process login call. No subprocess is spawned (unlike the helper version), so the password does not appear in a process argument list. It is not logged by `BridgeRun`; error summaries use only the engine's error fields.
- **Session storage**: `$HOME/.ipatool` contains cookies and the encrypted keyring file. `$HOME` is the app sandbox container. The keyring passphrase is a constant in `StoreBridge` (obfuscation, not secrecy against a sandbox escape).
- **Diagnostics** are held in memory and show staging decisions, FairPlay attempt lines, job transitions, and engine errors. Raw engine output is truncated to the error summary (max 800 chars) and shown only in diagnostics.
- **Output**: all `SC_Info` directories and `iTunesMetadata.plist` are removed before repacking. A store IPA's `META-INF` folder is kept (if present); it holds zip metadata, not account data. Verify with `unzip -l`.

## Failure modes and diagnostics

| Failure | Where it shows | First thing to check |
| --- | --- | --- |
| `No writable App Group staging directory` | Setup staging card + log | hotd0g carrier (iCloud Drive), OS version, or sign with an App Group |
| FairPlay `Operation not permitted` | Job error + diagnostics | Sign into the **system App Store** with the same Apple ID once |
| FairPlay `Invalid argument` | Job error + diagnostics | SC_Info replication, staging path actually inside App Group |
| Store login `invalid_credentials` / 2FA errors | Apple ID sheet | Correct Apple ID/password; 2FA code prompt |
| Store engine generic failure | Job/Apple ID error | Network, first-run Apple runtime download, unsupported iOS change |
| `not enough free space` | Job error | Free space inside the staging volume (App Group and Documents may share the data volume) |
| No output in Files | Library | Check job sheet completed; Files → On My iPhone → HeyDecrypt → Decrypted |

## License/attribution constraints

HeyDecrypt is GPL-3.0-or-later because it links GPL-2.0-or-later FairPlayCore (iPadn) and bundles GPL-3.0 hotd0g. Unicorn's license is GPL-2.0 (see `ThirdParty/Unicorn/LICENSE`); if you redistribute builds, include the corresponding sources/notices for all components. ipatool and ZIPFoundation are MIT.
