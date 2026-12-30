import Foundation
import CHotd0g

/// Finds a directory under a real App Group path where FairPlay decryption is
/// allowed to run.
///
/// fairplayd refuses Mach-O files that live in the app's own data container
/// (Documents / Library / tmp). It accepts paths inside
/// `/private/var/mobile/Containers/Shared/AppGroup`, so the decryptor must be
/// staged there.
///
/// Resolution order:
///  1. The app's own App Group container, when the signing profile grants one.
///  2. hotd0g's siriactionsd + PhotosFileProvider path-traversal sandbox escape
///     (iOS 15.0–27.3 RC), which grants this process an extension for the shared
///     App Group directory even when the app was signed with a free account.
///  3. The app bundle itself as a last resort (fairplayd accepts the bundle,
///     though writing there is cleaned up carefully).
enum StagingResolver {
    private static let sharedGroupRoot = "/private/var/mobile/Containers/Shared/AppGroup"
    private static let fallbackGroupIDs = ["group.com.dan1165.heydecrypt"]

    static func resolve() -> StagingInfo {
        var logs: [String] = []
        let manager = FileManager.default

        // 1. Own App Group, when signed with one.
        let groups = groupIdentifiers(logs: &logs)
        for group in groups {
            if let url = manager.containerURL(forSecurityApplicationGroupIdentifier: group) {
                logs.append("App Group \(group) → \(url.path)")
                if let root = preparedRoot(in: url, logs: &logs) {
                    logs.append("✓ own App Group staging directory is \(root.path)")
                    return StagingInfo(
                        mode: .appGroup,
                        rootURL: root,
                        identifier: group,
                        detail: "Using the signed App Group container.",
                        logs: logs
                    )
                }
                logs.append("✗ own App Group container is not writable")
            } else {
                logs.append("App Group \(group) is not granted by the current signature")
            }
        }

        // 2. hotd0g: grant the shared App Group directory without an entitlement.
        if let escaped = resolveWithHotd0g(logs: &logs) {
            return escaped
        }

        // 3. Last resort: the app bundle (fairplayd accepts it; we remove work dirs).
        let bundleRoot = Bundle.main.bundleURL
        if isWritable(bundleRoot) {
            logs.append("✓ app bundle is writable — using it as last-resort staging")
            return StagingInfo(
                mode: .bundle,
                rootURL: bundleRoot,
                identifier: Bundle.main.bundleIdentifier ?? "app",
                detail: "No App Group available. Using the app bundle; work files are removed after each job.",
                logs: logs
            )
        }
        logs.append("✗ app bundle is not writable")

        return StagingInfo(
            mode: .unavailable,
            rootURL: nil,
            identifier: "",
            detail: "No writable App Group. hotd0g failed and the app bundle is read-only.",
            logs: logs
        )
    }

    // MARK: - App Group discovery

    private static func groupIdentifiers(logs: inout [String]) -> [String] {
        var result: [String] = []
        if let configured = Bundle.main.object(forInfoDictionaryKey: "HEYDecryptAppGroup") as? String, !configured.isEmpty {
            result.append(configured)
        }
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url),
           let plistData = embeddedPlist(in: data),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
           let entitlements = plist["Entitlements"] as? [String: Any],
           let groups = entitlements["com.apple.security.application-groups"] as? [String] {
            logs.append("Provisioning profile authorizes \(groups.count) App Group(s)")
            result.append(contentsOf: groups)
        }
        result.append(contentsOf: fallbackGroupIDs)
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    private static func embeddedPlist(in data: Data) -> Data? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: [], in: start.lowerBound..<data.endIndex) else {
            return nil
        }
        return data.subdata(in: start.lowerBound..<end.upperBound)
    }

    // MARK: - hotd0g

    private static func resolveWithHotd0g(logs: inout [String]) -> StagingInfo? {
        let manager = FileManager.default
        let rootURL = URL(fileURLWithPath: sharedGroupRoot, isDirectory: true)

        logs.append("Trying hotd0g sandbox escape for \(sharedGroupRoot)…")
        let rootResult = grant(path: sharedGroupRoot, logs: &logs)
        guard rootResult else {
            logs.append("✗ hotd0g could not grant the App Group root")
            return nil
        }
        logs.append("✓ hotd0g granted \(sharedGroupRoot)")

        if let root = preparedRoot(in: rootURL, logs: &logs) {
            logs.append("✓ App Group staging is writable after hotd0g grant: \(root.path)")
            return StagingInfo(
                mode: .sandboxEscape,
                rootURL: root,
                identifier: "hotd0g",
                detail: "Using shared App Group via hotd0g.",
                logs: logs
            )
        }

        // Root may be readable but not writable. Enumerate existing App Group
        // containers, grant each one, and use the first writable container.
        do {
            let children = try manager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            logs.append("App Group root is not writable directly; trying \(min(children.count, 16)) existing containers")
            for child in children.prefix(16) {
                guard grant(path: child.path, logs: &logs) else { continue }
                if let root = preparedRoot(in: child, logs: &logs) {
                    logs.append("✓ \(child.lastPathComponent) is writable after hotd0g grant")
                    return StagingInfo(
                        mode: .sandboxEscape,
                        rootURL: root,
                        identifier: "hotd0g:\(child.lastPathComponent)",
                        detail: "Using existing App Group via hotd0g.",
                        logs: logs
                    )
                }
            }
            logs.append("✗ no writable App Group container found via hotd0g")
        } catch {
            logs.append("✗ could not enumerate App Group root after grant: \(error.localizedDescription)")
        }
        return nil
    }

    private static func grant(path: String, logs: inout [String]) -> Bool {
        guard let raw = hd_photos_grant(path) else {
            logs.append("hd_photos_grant returned nil for \(path)")
            return false
        }
        let result = dictionary(raw)
        let ok = result["ok"] as? Bool ?? false
        if !ok {
            let reason = result["error"] as? String ?? "no detail"
            logs.append("hd_photos_grant(\(path)) failed: \(reason)")
        }
        return ok
    }

    private static func dictionary(_ value: Any) -> [String: Any] {
        if let dict = value as? [String: Any] { return dict }
        if let dict = value as? [AnyHashable: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict {
                if let key = key as? String { out[key] = item }
            }
            return out
        }
        return [:]
    }

    // MARK: - Probing

    /// Creates (or reuses) `HeyDecryptWork` inside a writable App Group
    /// directory. Falls back to the directory itself when the subdirectory
    /// cannot be created. Every work folder inside is removed after each job.
    private static func preparedRoot(in base: URL, logs: inout [String]) -> URL? {
        let manager = FileManager.default
        let sub = base.appendingPathComponent("HeyDecryptWork", isDirectory: true)
        do {
            try manager.createDirectory(at: sub, withIntermediateDirectories: true)
            if isWritable(sub) { return sub }
            logs.append("Created \(sub.lastPathComponent) but it is not writable; trying the base directory")
        } catch {
            logs.append("Could not create HeyDecryptWork in \(base.lastPathComponent): \(error.localizedDescription)")
        }
        return isWritable(base) ? base : nil
    }

    private static func isWritable(_ directory: URL) -> Bool {
        let probe = directory.appendingPathComponent(".heyd-probe-\(UUID().uuidString)")
        do {
            try Data("ok".utf8).write(to: probe, options: .atomic)
            try? FileManager.default.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }
}
