# NoCloudKit tweak

Compatibility tweak for decrypted apps that crash at launch because they use
Core Data with CloudKit (`NSPersistentCloudKitContainer`) but are re-signed
without the original app's iCloud entitlements.

It makes Core Data skip CloudKit setup and returns `nil` for `CKContainer`
lookups so the app uses its local store. iCloud sync is disabled.

## Why a decrypted app can crash on launch

A decrypted **paid** app can crash right after it is re-signed. That is usually
not a decryption failure. It happens when the app uses Core Data with CloudKit
(`NSPersistentCloudKitContainer`) and is re-signed without the original
developer's iCloud entitlements.

Typical symptoms:

- `Application has malformed entitlements. Found value "*" for entitlement com.apple.developer.icloud-services, expected an array of strings`
- `The application is missing required entitlement com.apple.developer.icloud-services`
- The crash stack contains `CloudKit`, `CoreData`, `CKSyncEngine` / `CKContainer`, and the app's launch path.

Why it happens:

- The original App Store app has valid CloudKit entitlements, for example
  `com.apple.developer.icloud-services = [CloudKit, CloudDocuments]` and
  `com.apple.developer.icloud-container-identifiers = [iCloud.<developer-container>]`.
  HeyDecrypt preserves the original app; it does not rewrite its code signature
  or entitlements.
- The re-signed binary runs with the **signer's** entitlements, not the original
  App Store entitlements. A free certificate or a provisioning profile with
  wildcard iCloud values cannot use the original developer's CloudKit container.
- **Feather** signs with the provisioning profile's entitlements (and, if
  **Merge Entitlements** is enabled, merges the profile's values with the
  binary's). Changing the bundle ID does not grant CloudKit access.
- Free apps that do not call CloudKit launch normally. Whether an app uses
  CloudKit matters, not whether it was paid or free.

## Build

```sh
make tweak
```

The built dylib is copied to `build/NoCloudKit.dylib`.

## Use with Feather

1. Decrypt the app with HeyDecrypt and keep the original bundle ID.
2. Open the decrypted IPA in Feather and go through signing options.
3. Open **Tweaks**, tap **+**, and select `NoCloudKit.dylib`.
4. Leave the default injection path/folder (`@executable_path` / `/Frameworks/`).
5. Leave **Merge Entitlements** off, then sign and install.

The app should launch using local storage. CloudKit sync will not work, and
apps that hard-require CloudKit for more than sync may still fail. If the app
still uses CloudKit elsewhere, it may require a different entitlement setup;
this tweak only disables the Core Data CloudKit stack.

## LiveContainer note

LiveContainer runs apps inside its own signed process. If LiveContainer was
signed with placeholder iCloud entitlements such as:

```xml
<key>com.apple.developer.icloud-container-development-container-identifiers</key>
<array/>
<key>com.apple.developer.icloud-container-identifiers</key>
<array/>
<key>com.apple.developer.icloud-services</key>
<string>*</string>
```

CloudKit rejects the `"*"` value and crashes CloudKit-backed apps. Remove those
keys from LiveContainer's entitlements before re-signing it (see
<https://gist.github.com/Lizynz/a9889f0cbc39d01a3864247c07ee8ea1>). Even with
cleaned entitlements, a sideloaded app cannot use the original developer's
CloudKit container, so apps that require CloudKit may still need this tweak or
a CloudKit stub such as SideloadFix.
