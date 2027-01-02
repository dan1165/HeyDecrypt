import Foundation

/// Shared App Group inbox used by the Share Extension and the app.
enum SharedInbox {
    static let folderName = "HeyDecryptShareInbox"

    private static func embeddedProfileGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: [], in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound),
                format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return groups
    }

    static func groupBaseURLs() -> [URL] {
        var groups = embeddedProfileGroups()
        for fallback in ["group.com.dan1165.heydecrypt"] where !groups.contains(fallback) {
            groups.append(fallback)
        }
        var result: [URL] = []
        var seen = Set<String>()
        for group in groups where seen.insert(group).inserted {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                result.append(url)
            }
        }
        return result
    }

    static func writableInboxURL() -> URL? {
        let manager = FileManager.default
        for base in groupBaseURLs() {
            let inbox = base.appendingPathComponent(folderName, isDirectory: true)
            if (try? manager.createDirectory(at: inbox, withIntermediateDirectories: true)) != nil {
                let probe = inbox.appendingPathComponent(".probe-\(UUID().uuidString)")
                if (try? Data("ok".utf8).write(to: probe)) != nil {
                    try? manager.removeItem(at: probe)
                    return inbox
                }
            }
        }
        return nil
    }

    static func inboxURL() -> URL? {
        for base in groupBaseURLs() {
            let inbox = base.appendingPathComponent(folderName, isDirectory: true)
            if FileManager.default.fileExists(atPath: inbox.path) { return inbox }
        }
        return writableInboxURL()
    }
}
