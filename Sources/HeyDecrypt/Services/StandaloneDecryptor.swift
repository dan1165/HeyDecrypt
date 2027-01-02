import Foundation
import ZIPFoundation
import CFairPlay

// On-device FairPlay decryption.
//
// FairPlayCore mechanism and the unpack / SINF replication / pack pipeline are
// adapted from iPadn's FairPlayCore + FairPlayDecryptor (GPL-2.0-or-later,
// https://github.com/mengangs/ipadn). FairPlayCore uses mremap_encrypted with
// cryptid 2 on a PROT_READ mapping inside an App Group path, so fairplayd
// resolves SC_Info/<name>.sinf beside each Mach-O without needing PROT_EXEC or
// any special entitlement.

struct DecryptProgress: Sendable {
    let phase: String
    let fraction: Double
    let detail: String
}

struct DecryptLogLine: Sendable {
    enum Kind: String, Sendable { case info, phase, ok, warn, fail }
    let kind: Kind
    let text: String
}

struct DecryptOutcome: Sendable {
    let outputURL: URL
    let decrypted: Int
    let plain: Int
    let machOCount: Int
    let elapsed: TimeInterval
}

enum DecryptFailure: LocalizedError {
    case badArchive(String)
    case noPayload
    case notDecryptable(String)
    case packFailed(String)
    case notEnoughSpace(Int64, Int64)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .badArchive(let detail): return "Could not unpack the IPA: \(detail)"
        case .noPayload: return "The IPA has no Payload/*.app bundle."
        case .notDecryptable(let detail): return detail
        case .packFailed(let detail): return "Could not repack the decrypted IPA: \(detail)"
        case .notEnoughSpace(let free, let needed):
            return "Not enough free space in the staging container: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) available, about \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) needed."
        case .cancelled: return "Decryption was canceled."
        }
    }
}

/// Collects the C core's log lines through a per-call context pointer.
private final class LogCallbackBox {
    let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
}

private let coreLogTrampoline: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { ctx, message in
    guard let ctx, let message else { return }
    let box = Unmanaged<LogCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    box.handler(String(cString: message))
}

private final class CancelCallbackBox {
    let isCancelled: () -> Bool
    init(_ isCancelled: @escaping () -> Bool) { self.isCancelled = isCancelled }
}

private let coreCancelTrampoline: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { ctx in
    guard let ctx else { return 0 }
    let box = Unmanaged<CancelCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    return box.isCancelled() ? 1 : 0
}

enum StandaloneDecryptor {
    private static let activeLock = NSLock()
    private static var activeCount = 0

    private static func acquire() -> Bool {
        activeLock.lock()
        defer { activeLock.unlock() }
        guard activeCount == 0 else { return false }
        activeCount += 1
        return true
    }

    private static func release() {
        activeLock.lock()
        activeCount = max(0, activeCount - 1)
        activeLock.unlock()
    }

    /// Removes orphaned work directories left behind by a crash. Only call while
    /// no decryption is running.
    static func cleanupStale(under root: URL) {
        activeLock.lock()
        let busy = activeCount > 0
        activeLock.unlock()
        guard !busy else { return }
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for item in items {
            let name = item.lastPathComponent
            // Keep resumable HeyDecryptJob-* work folders for the persisted queue.
            if name.hasPrefix("HeyDecrypt-fpwork-") || name.hasPrefix("HeyDecrypt-dl-") {
                try? manager.removeItem(at: item)
            }
        }
    }

    /// Decrypts `ipaURL` and writes `<outputBaseName>-decrypted.ipa` into
    /// `outputDirectory`. Blocking: call from a background task.
    ///
    /// `stagingRoot` must be inside an App Group container (fairplayd refuses
    /// app data containers) or the app bundle (last resort).
    static func decrypt(
        ipaURL: URL,
        stagingRoot: URL,
        outputDirectory: URL,
        outputBaseName: String,
        report: @escaping @Sendable (DecryptProgress) -> Void = { _ in },
        log: @escaping @Sendable (DecryptLogLine) -> Void = { _ in },
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> DecryptOutcome {
        guard acquire() else {
            throw DecryptFailure.packFailed("Another decryption is already running.")
        }
        defer { release() }

        let manager = FileManager.default
        let started = Date()
        let work = stagingRoot.appendingPathComponent("HeyDecrypt-fpwork-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: work) }
        try manager.createDirectory(at: work, withIntermediateDirectories: true)

        let sourceSize = (try? manager.attributesOfItem(atPath: ipaURL.path)[.size] as? Int64) ?? 0
        let maxExpanded: Int64 = 16 * 1024 * 1024 * 1024
        var declared: Int64 = 0

        // 0. Preflight archive entry names, symlinks, and expanded size.
        let preflight: Archive
        do {
            preflight = try Archive(url: ipaURL, accessMode: .read)
        } catch {
            throw DecryptFailure.badArchive(error.localizedDescription)
        }
        for entry in preflight {
            guard isSafeArchivePath(entry.path) else {
                throw DecryptFailure.badArchive("the archive contains an unsafe path")
            }
            if entry.type == .symlink {
                var targetData = Data()
                var oversized = false
                _ = try? preflight.extract(entry, bufferSize: 4096, skipCRC32: true) { chunk in
                    if targetData.count + chunk.count > 4096 { oversized = true } else { targetData.append(chunk) }
                }
                guard !oversized,
                      let target = String(data: targetData, encoding: .utf8),
                      isSafeRelativeSymlinkTarget(target, fromEntryPath: entry.path) else {
                    throw DecryptFailure.badArchive("the archive contains an unsafe symlink")
                }
            }
            let bytes = Int64(clamping: entry.uncompressedSize)
            let (sum, overflow) = declared.addingReportingOverflow(bytes)
            if overflow || sum > maxExpanded {
                throw DecryptFailure.badArchive("the expanded archive is larger than 16 GB")
            }
            declared = sum
        }
        if let capacity = try? stagingRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            let headroom: Int64 = 384 * 1024 * 1024
            let needed = max(sourceSize.saturatingMultiply(3), declared.saturatingAdd(sourceSize).saturatingAdd(headroom))
            if capacity < needed {
                throw DecryptFailure.notEnoughSpace(capacity, needed)
            }
        }

        // 1. Unpack in the App Group staging root.
        report(DecryptProgress(phase: "Unpacking IPA", fraction: 0.01, detail: ipaURL.lastPathComponent))
        do {
            try manager.unzipItem(at: ipaURL, to: work)
        } catch {
            throw DecryptFailure.badArchive(error.localizedDescription)
        }
        if isCancelled() { throw DecryptFailure.cancelled }

        let payloadRoot = work.appendingPathComponent("Payload", isDirectory: true)
        let payloadEntries = (try? manager.contentsOfDirectory(atPath: payloadRoot.path)) ?? []
        guard let bundleName = payloadEntries.first(where: { $0.hasSuffix(".app") }) else {
            throw DecryptFailure.noPayload
        }
        let appDir = payloadRoot.appendingPathComponent(bundleName, isDirectory: true)

        // 2. Inventory Mach-O files and place SC_Info/<name>.sinf beside each binary.
        report(DecryptProgress(phase: "Preparing FairPlay", fraction: 0.05, detail: bundleName))
        let inventory = MachOScan.scanTree(appDir)
        let replicated = replicateSinf(appDir: appDir, machos: inventory)
        if replicated > 0 {
            log(DecryptLogLine(kind: .info, text: "Placed SINF beside \(replicated) nested binaries"))
        }
        let encryptedFiles = inventory.filter { $0.slices.contains { $0.cryptid != 0 } }

        // 3. Decrypt each encrypted Mach-O with FairPlayCore.
        if !encryptedFiles.isEmpty {
            report(DecryptProgress(phase: "Decrypting FairPlay", fraction: 0.08, detail: "0/\(encryptedFiles.count) binaries"))
            var decrypted = 0
            var failed = 0
            var firstFailure: String?
            var heuristicRejected = 0
            let total = max(encryptedFiles.count, 1)
            for (index, row) in encryptedFiles.enumerated() {
                if isCancelled() { throw DecryptFailure.cancelled }
                guard let url = safeChildURL(in: appDir, relative: row.path) else {
                    failed += 1
                    log(DecryptLogLine(kind: .fail, text: "Skipped unsafe path \(row.path)"))
                    continue
                }
                report(DecryptProgress(
                    phase: "Decrypting FairPlay",
                    fraction: 0.08 + 0.72 * Double(index) / Double(total),
                    detail: "\(index + 1)/\(encryptedFiles.count) · \(row.path)"
                ))
                let scratch = url.appendingPathExtension("fpdec")
                try? manager.removeItem(at: scratch)
                var attemptLines: [String] = []
                let box = LogCallbackBox { line in
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { attemptLines.append(trimmed) }
                }
                var stats = fp_file_stats_t()
                let cancelBox = CancelCallbackBox(isCancelled)
                let status: Int32 = withExtendedLifetime((box, cancelBox)) {
                    let ctx = Unmanaged.passUnretained(box).toOpaque()
                    let cancelCtx = Unmanaged.passUnretained(cancelBox).toOpaque()
                    return url.path.withCString { input in
                        scratch.path.withCString { output in
                            fp_decrypt_file_ex_cancel(input, output, coreLogTrampoline, ctx, &stats, coreCancelTrampoline, cancelCtx)
                        }
                    }
                }
                heuristicRejected += Int(stats.heuristic_rejected)
                if isCancelled() {
                    try? manager.removeItem(at: scratch)
                    throw DecryptFailure.cancelled
                }
                switch status {
                case 0:
                    var replaced = false
                    do {
                        _ = try manager.replaceItemAt(url, withItemAt: scratch)
                        replaced = true
                    } catch {
                        if (try? manager.removeItem(at: url)) != nil,
                           (try? manager.moveItem(at: scratch, to: url)) != nil {
                            replaced = true
                        }
                    }
                    if replaced {
                        decrypted += 1
                        log(DecryptLogLine(kind: .ok, text: "Decrypted \(row.path)"))
                    } else {
                        try? manager.removeItem(at: scratch)
                        failed += 1
                        if firstFailure == nil { firstFailure = attemptLines.last }
                        log(DecryptLogLine(kind: .fail, text: "Could not replace \(row.path)"))
                    }
                case 1:
                    try? manager.removeItem(at: scratch)
                    decrypted += 1
                default:
                    try? manager.removeItem(at: scratch)
                    failed += 1
                    if firstFailure == nil { firstFailure = attemptLines.last }
                    let detail = attemptLines.last.map { " — \($0)" } ?? ""
                    log(DecryptLogLine(kind: .fail, text: "FairPlay refused \(row.path)\(detail)"))
                }
            }
            if heuristicRejected > 0 {
                log(DecryptLogLine(kind: .warn, text: "Plausibility check rejected \(heuristicRejected) slice(s) after the kernel decrypted them"))
            }
            if failed > 0 || decrypted == 0 {
                throw DecryptFailure.notDecryptable(diagnose(firstFailure: firstFailure, failed: failed, decrypted: decrypted))
            }
        } else {
            log(DecryptLogLine(kind: .info, text: "All \(inventory.count) Mach-O files are already plain; repacking a clean copy"))
        }

        if isCancelled() { throw DecryptFailure.cancelled }

        // 4. Keep executable bits on Mach-O files before repacking.
        for row in inventory {
            if let url = safeChildURL(in: appDir, relative: row.path) {
                try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }

        // 5. Strip license and account data, then verify nothing stays encrypted.
        report(DecryptProgress(phase: "Stripping account data", fraction: 0.84, detail: "SC_Info + iTunesMetadata"))
        let stripped = stripAccountData(work: work, payloadRoot: payloadRoot, logs: log)
        let after = MachOScan.scanTree(appDir)
        let stillEncrypted = after.flatMap(\.slices).filter { $0.cryptid != 0 }.count
        if stillEncrypted > 0 {
            throw DecryptFailure.notDecryptable("\(stillEncrypted) encrypted Mach-O slice(s) remain after decryption. Nothing was saved.")
        }
        if isCancelled() { throw DecryptFailure.cancelled }

        // 6. Repack.
        report(DecryptProgress(phase: "Repacking IPA", fraction: 0.88, detail: "\(outputBaseName)-decrypted.ipa"))
        try? manager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let outputName = sanitizeBase(outputBaseName) + "-decrypted.ipa"
        let output = outputDirectory.appendingPathComponent(outputName)
        let temporary = outputDirectory.appendingPathComponent(".\(outputName).tmp")
        try? manager.removeItem(at: temporary)
        do {
            try pack(directory: work, to: temporary, isCancelled: isCancelled)
        } catch {
            try? manager.removeItem(at: temporary)
            throw DecryptFailure.packFailed(error.localizedDescription)
        }
        if isCancelled() {
            try? manager.removeItem(at: temporary)
            throw DecryptFailure.cancelled
        }
        try? manager.removeItem(at: output)
        do {
            try manager.moveItem(at: temporary, to: output)
        } catch {
            try? manager.removeItem(at: temporary)
            throw DecryptFailure.packFailed(error.localizedDescription)
        }

        report(DecryptProgress(phase: "Done", fraction: 1, detail: outputName))
        log(DecryptLogLine(kind: .ok, text: "Wrote \(outputName) (\(stripped) license/metadata item(s) removed)"))
        return DecryptOutcome(
            outputURL: output,
            decrypted: encryptedFiles.count,
            plain: after.count - encryptedFiles.count,
            machOCount: after.count,
            elapsed: Date().timeIntervalSince(started)
        )
    }

    // MARK: - Diagnostics

    private static func diagnose(firstFailure: String?, failed: Int, decrypted: Int) -> String {
        var text = "FairPlay could not decrypt this IPA (\(failed) binary/binaries failed, \(decrypted) succeeded)."
        guard let raw = firstFailure else { return text }
        let lower = raw.lowercased()
        let mainPath = lower.contains("cid2") && !lower.contains("exec")
        if mainPath && (lower.contains("not permitted") || lower.contains("permission denied")) {
            return "FairPlay refused this binary (Operation not permitted).\n\nSign into the system App Store with the same Apple ID once, then try again. Also check Setup shows an available App Group."
        }
        if lower.contains("invalid argument") {
            text += "\nThe mapping was rejected. Check SC_Info/<binary>.sinf and App Group staging."
        } else if lower.contains("cannot allocate memory") {
            text += "\nNot enough memory for FairPlay (ENOMEM). This does not mean the account or license is wrong."
        }
        text += "\nKernel detail: \(raw.trimmingCharacters(in: .whitespaces))"
        return text
    }

    // MARK: - SINF replication

    @discardableResult
    private static func replicateSinf(appDir: URL, machos: [(path: String, slices: [MachOScan.SliceInfo])]) -> Int {
        let manager = FileManager.default
        guard let manifestURL = safeChildURL(in: appDir, relative: "SC_Info/Manifest.plist"),
              let data = try? Data(contentsOf: manifestURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let manifest = plist as? [String: Any],
              let sources = manifest["SinfPaths"] as? [String],
              let first = sources.first,
              let sourceURL = safeChildURL(in: appDir, relative: first) else { return 0 }
        let sourceValues = try? sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard sourceValues?.isRegularFile == true, sourceValues?.isSymbolicLink != true else { return 0 }

        var copied = 0
        for relative in (manifest["SinfReplicationPaths"] as? [String] ?? []) {
            guard relative.lowercased().hasSuffix(".sinf"),
                  let destination = safeChildURL(in: appDir, relative: relative),
                  !manager.fileExists(atPath: destination.path) else { continue }
            try? manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard safeChildURL(in: appDir, relative: relative) != nil else { continue }
            if (try? manager.copyItem(at: sourceURL, to: destination)) != nil { copied += 1 }
        }

        for macho in machos where macho.slices.contains(where: { $0.cryptid != 0 }) {
            guard let binary = safeChildURL(in: appDir, relative: macho.path) else { continue }
            let name = binary.lastPathComponent
            let parentRelative = (macho.path as NSString).deletingLastPathComponent
            let sinfRelative = parentRelative.isEmpty ? "SC_Info/\(name).sinf" : "\(parentRelative)/SC_Info/\(name).sinf"
            guard let sinf = safeChildURL(in: appDir, relative: sinfRelative),
                  !manager.fileExists(atPath: sinf.path) else { continue }
            try? manager.createDirectory(at: sinf.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard safeChildURL(in: appDir, relative: sinfRelative) != nil else { continue }
            if (try? manager.copyItem(at: sourceURL, to: sinf)) != nil { copied += 1 }
        }
        return copied
    }

    // MARK: - Account data stripping

    private static func stripAccountData(work: URL, payloadRoot: URL, logs: @escaping @Sendable (DecryptLogLine) -> Void) -> Int {
        let manager = FileManager.default
        var removed = 0
        if let walker = manager.enumerator(at: payloadRoot, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
            var directories: [URL] = []
            for case let url as URL in walker {
                if url.lastPathComponent == "SC_Info" {
                    directories.append(url)
                    walker.skipDescendants()
                }
            }
            for directory in directories {
                if (try? manager.removeItem(at: directory)) != nil { removed += 1 }
            }
        }
        for name in ["iTunesMetadata.plist", "iTunesMetadata.plist.tmp", "SC_Info"] {
            let target = work.appendingPathComponent(name)
            if manager.fileExists(atPath: target.path), (try? manager.removeItem(at: target)) != nil {
                removed += 1
            }
        }
        logs(DecryptLogLine(kind: .info, text: "Removed \(removed) SC_Info/account metadata item(s)"))
        return removed
    }

    // MARK: - Path helpers

    static func sanitizeBase(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.lowercased().hasSuffix(".ipa") { base = String(base.dropLast(4)) }
        if base.lowercased().hasSuffix("-decrypted") { base = String(base.dropLast(10)) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-+"))
        var cleaned = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        while cleaned.contains("--") { cleaned = cleaned.replacingOccurrences(of: "--", with: "-") }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        if cleaned.isEmpty { cleaned = "App" }
        if cleaned.count > 96 { cleaned = String(cleaned.prefix(96)) }
        return cleaned
    }

    static func isSafeArchivePath(_ raw: String) -> Bool {
        guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains("\0") else { return false }
        var normalized = raw
        while normalized.contains("//") {
            normalized = normalized.replacingOccurrences(of: "//", with: "/")
        }
        if normalized.hasSuffix("/") { normalized.removeLast() }
        guard !normalized.isEmpty else { return false }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func isSafeRelativeSymlinkTarget(_ target: String, fromEntryPath entryPath: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\\"), !target.contains("\0"),
              isSafeArchivePath(entryPath) else { return false }
        var depth = entryPath.split(separator: "/").dropLast().count
        var collapsed = target
        while collapsed.contains("//") { collapsed = collapsed.replacingOccurrences(of: "//", with: "/") }
        for part in collapsed.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if depth == 0 { return false }
                depth -= 1
            } else {
                depth += 1
            }
        }
        return true
    }

    private static func safeChildURL(in root: URL, relative: String) -> URL? {
        guard isSafeArchivePath(relative) else { return nil }
        let manager = FileManager.default
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        var current = canonicalRoot
        for part in relative.split(separator: "/", omittingEmptySubsequences: false) {
            current = current.appendingPathComponent(String(part))
            if let attrs = try? manager.attributesOfItem(atPath: current.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                return nil
            }
        }
        let resolvedParent = current.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard resolvedParent.path == canonicalRoot.path || resolvedParent.path.hasPrefix(rootPrefix) else { return nil }
        let candidate = resolvedParent.appendingPathComponent(current.lastPathComponent).standardizedFileURL.path
        guard candidate.hasPrefix(rootPrefix) else { return nil }
        return current
    }

    // MARK: - Packing

    private static func pack(directory: URL, to output: URL, isCancelled: () -> Bool) throws {
        let manager = FileManager.default
        try? manager.removeItem(at: output)
        let archive = try Archive(url: output, accessMode: .create)
        guard let walker = manager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw DecryptFailure.packFailed("cannot enumerate work directory")
        }
        let basePath = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let basePrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        for case let url as URL in walker {
            if isCancelled() { throw DecryptFailure.cancelled }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                walker.skipDescendants()
                continue
            }
            guard values?.isDirectory != true else { continue }
            let itemPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard itemPath.hasPrefix(basePrefix) else { continue }
            let relative = String(itemPath.dropFirst(basePrefix.count))
            guard isSafeArchivePath(relative) else { continue }
            try archive.addEntry(with: relative, fileURL: url, compressionMethod: .deflate)
        }
    }
}

private extension Int64 {
    func saturatingAdd(_ other: Int64) -> Int64 {
        let (result, overflow) = addingReportingOverflow(other)
        return overflow ? (other >= 0 ? .max : .min) : result
    }

    func saturatingMultiply(_ other: Int64) -> Int64 {
        let (result, overflow) = multipliedReportingOverflow(by: other)
        return overflow ? ((self >= 0) == (other >= 0) ? .max : .min) : result
    }
}
