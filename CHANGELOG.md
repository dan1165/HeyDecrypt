## 1.3.1

- Fixed the version picker hanging on “Loading Versions…” for apps with many releases. (#2)
- Restored version numbers for older versions using batched metadata lookups. (#2)
- Sped up older-version loading with URL-bag caching, concurrent metadata requests, and cached version names. (#2)
- Unresolved older versions now show “Loading Version…” and then “Version Unavailable” instead of “Older Version”. (#2)

## 1.3.0

- Fixed App Store sign-in returning to the login screen after a successful sign-in.
- Added background job completion notifications, sent only while the app is in the background.
- Added Live Activities on iOS 16.1+ with Lock Screen and Dynamic Island progress.
- Added Share Sheet import for IPA files.
- Added persistent jobs and a Paused & Queued Jobs section; interrupted jobs no longer resume automatically.
- Added pause and resume controls for active jobs, with resumable App Store downloads.
- Added Wi-Fi Transfer for decrypted IPAs in Files.
- Improved import safety and persistence for picked and shared IPAs.
- Improved download speed and faster engine start, cancel, and pause handling.
- Added widget and share extension targets to the IPA build.

## 1.2.0

- Added live download size, speed, ETA and progress for App Store and TestFlight jobs.
- Added app sizes in App Store search, Top Free, Top Paid, Top Grossing, Purchased and TestFlight lists.
- Fixed older version names in the version picker.
- Fixed TestFlight unavailable apps and cleaned up download errors.
- Fixed purchase history parsing when Apple returns empty values.
- Added redacted diagnostics, shareable logs and better failure details.
- Added readable Markdown release notes.
- Made release notes show only the current version changes.
- Removed the unversioned IPA from release downloads.

## 1.1.0

- Added TestFlight app download and decryption with separate Apple ID sign-in.
- Added Top Free, Top Paid and Top Grossing charts with all App Store regions.
- Added older version downloads from the version picker.
- Added live download size, speed, ETA and progress for App Store and TestFlight jobs.
- Added app sizes in search results, charts, Purchased and TestFlight lists.
- Added caching and launch prefetch for faster app loading.
- Added diagnostics redaction and shareable logs.
- Added readable Markdown release notes.
- Improved App Store search, purchase history, installed app management and UI.

## 1.0.0

- Initial on-device FairPlay IPA decryption release.
