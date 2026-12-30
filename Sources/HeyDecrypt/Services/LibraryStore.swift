import Foundation

/// Manages decrypted IPAs inside the app's Documents directory. Because
/// Info.plist enables file sharing, this folder is visible in Files under
/// "On My iPhone → HeyDecrypt → Decrypted".
enum LibraryStore {
    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var decryptedDirectory: URL {
        documentsDirectory.appendingPathComponent("Decrypted", isDirectory: true)
    }

    static func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: decryptedDirectory, withIntermediateDirectories: true)
    }

    static func scan() -> [LibraryItem] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: decryptedDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let items = urls.compactMap { url -> LibraryItem? in
            guard url.pathExtension.lowercased() == "ipa" else { return nil }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile != false else { return nil }
            return LibraryItem(
                url: url,
                filename: url.lastPathComponent,
                bytes: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? Date.distantPast
            )
        }
        return items.sorted { $0.modified > $1.modified }
    }

    /// Moves a downloaded IPA into Documents/Decrypted, replacing an older file
    /// with the same name so re-decrypting an app updates it in place.
    static func saveDownloaded(_ temporaryURL: URL, filename: String) throws -> LibraryItem {
        try ensureDirectory()
        let safeName = sanitize(filename)
        let destination = decryptedDirectory.appendingPathComponent(safeName)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        do {
            try fm.moveItem(at: temporaryURL, to: destination)
        } catch {
            try fm.copyItem(at: temporaryURL, to: destination)
            try? fm.removeItem(at: temporaryURL)
        }
        let values = try? destination.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return LibraryItem(
            url: destination,
            filename: safeName,
            bytes: Int64(values?.fileSize ?? 0),
            modified: values?.contentModificationDate ?? Date()
        )
    }

    static func delete(_ item: LibraryItem) throws {
        try FileManager.default.removeItem(at: item.url)
    }

    static func totalBytes(_ items: [LibraryItem]) -> Int64 {
        items.reduce(0) { $0 + $1.bytes }
    }

    private static func sanitize(_ filename: String) -> String {
        let base = (filename as NSString).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "App-decrypted.ipa"
        }
        return cleaned.lowercased().hasSuffix(".ipa") ? cleaned : cleaned + ".ipa"
    }
}
