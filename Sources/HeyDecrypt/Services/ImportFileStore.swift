import Foundation

/// Copies user-selected IPA files into an app-owned staging directory so queued
/// and paused imports survive temp-file cleanup and security-scope expiration.
enum ImportFileStore {
    enum Failure: LocalizedError {
        case invalidFile

        var errorDescription: String? {
            switch self {
            case .invalidFile: return "Pick a regular .ipa file."
            }
        }
    }

    static var importsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("HeyDecryptImports", isDirectory: true)
    }

    static func contains(_ url: URL) -> Bool {
        let base = importsDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path == base || path.hasPrefix(base + "/")
    }

    static func claim(_ source: URL) throws -> URL {
        guard source.isFileURL, source.pathExtension.lowercased() == "ipa" else {
            throw Failure.invalidFile
        }
        let manager = FileManager.default
        try manager.createDirectory(at: importsDirectory, withIntermediateDirectories: true)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        if contains(source) {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
                throw Failure.invalidFile
            }
            return source
        }
        var coordinationError: NSError?
        var result: Result<URL, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { coordinated in
            result = Result {
                let values = try coordinated.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
                    throw Failure.invalidFile
                }
                var target = importsDirectory.appendingPathComponent(coordinated.lastPathComponent)
                if manager.fileExists(atPath: target.path) {
                    let base = coordinated.deletingPathExtension().lastPathComponent
                    target = importsDirectory.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(8)).ipa")
                }
                try manager.copyItem(at: coordinated, to: target)
                return target
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw Failure.invalidFile }
        return try result.get()
    }

    static func removeIfOwned(_ url: URL) {
        guard contains(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
