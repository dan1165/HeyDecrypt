import Combine
import Foundation

enum AppUpdatePhase: Equatable {
    case idle
    case checking
    case upToDate(String)
    case updateAvailable(String)
    case failed(String)

    var isWorking: Bool {
        if case .checking = self { return true }
        return false
    }

    var statusText: String {
        switch self {
        case .idle: return ""
        case .checking: return "Checking for updates…"
        case .upToDate(let version): return "HeyDecrypt \(version) is up to date."
        case .updateAvailable(let version): return "HeyDecrypt \(version) is available."
        case .failed(let message): return message
        }
    }
}

enum AppUpdateError: LocalizedError {
    case badResponse(Int)
    case noRelease
    case decoding

    var errorDescription: String? {
        switch self {
        case .badResponse(let status):
            if status == 403 { return "GitHub rate limit. Try again later." }
            return "GitHub returned HTTP \(status)."
        case .noRelease:
            return "No release found on GitHub."
        case .decoding:
            return "Could not read release info."
        }
    }
}

/// Dot-separated semantic version from a GitHub release tag such as `v1.2.3`.
struct AppVersion: Hashable, Comparable, Sendable {
    let raw: String
    let components: [Int]

    init(_ raw: String) {
        self.raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = self.raw
        if text.first == "v" || text.first == "V" {
            text.removeFirst()
        }
        var parts: [Int] = []
        for piece in text.split(separator: ".", omittingEmptySubsequences: false) {
            guard let value = Int(piece), value >= 0 else {
                parts = []
                break
            }
            parts.append(value)
        }
        while parts.count > 1 && parts.last == 0 {
            parts.removeLast()
        }
        self.components = parts
    }

    var isValid: Bool { !components.isEmpty }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}

private struct AppRelease: Decodable {
    let tagName: String
    let htmlUrl: String
    let name: String?
    let publishedAt: String?
    let body: String?
    let assets: [AppReleaseAsset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlUrl = "html_url"
        case name
        case publishedAt = "published_at"
        case body
        case assets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decode(String.self, forKey: .tagName)
        htmlUrl = try container.decodeIfPresent(String.self, forKey: .htmlUrl) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name)
        publishedAt = try container.decodeIfPresent(String.self, forKey: .publishedAt)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        assets = try container.decodeIfPresent([AppReleaseAsset].self, forKey: .assets)
    }
}

private struct AppReleaseAsset: Decodable {
    let name: String
    let browserDownloadURL: String
    let size: Int64?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }
}

/// Checks the latest HeyDecrypt release on GitHub. iOS apps cannot install
/// updates themselves, so the popup opens the GitHub release page instead.
@MainActor
final class AppUpdateManager: ObservableObject {
    @Published var phase: AppUpdatePhase = .idle
    @Published var latestVersion: String = ""
    @Published var releaseNotes: String = ""
    @Published var releasePageURL: URL?
    @Published var lastChecked: Date?
    @Published var showUpdatePopup = false

    static let repository = "dan1165/HeyDecrypt"
    private static let releaseAPIURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/\(repository)/releases/latest")!
    private static let dismissedKey = "heydecrypt.appUpdate.dismissedVersion"

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var currentBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
    }

    var latestDisplayVersion: String {
        if latestVersion.first == "v" || latestVersion.first == "V" {
            return String(latestVersion.dropFirst())
        }
        return latestVersion
    }

    var isWorking: Bool { phase.isWorking }

    func dismissUpdatePopup() {
        showUpdatePopup = false
        if !latestVersion.isEmpty {
            UserDefaults.standard.set(latestVersion, forKey: Self.dismissedKey)
        }
    }

    /// Checks GitHub for a newer app release. Silent checks run at launch and
    /// only surface a popup when a newer version has not been dismissed yet.
    func check(silent: Bool = false) async {
        guard !phase.isWorking else { return }
        phase = .checking
        latestVersion = ""
        releaseNotes = ""
        releasePageURL = nil
        showUpdatePopup = false
        defer { lastChecked = Date() }

        var request = URLRequest(url: Self.releaseAPIURL)
        request.timeoutInterval = 25
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("HeyDecrypt-iOS/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AppUpdateError.badResponse(-1)
            }
            if http.statusCode == 404 { throw AppUpdateError.noRelease }
            guard (200..<300).contains(http.statusCode) else {
                throw AppUpdateError.badResponse(http.statusCode)
            }
            let release: AppRelease
            do {
                release = try JSONDecoder().decode(AppRelease.self, from: data)
            } catch {
                throw AppUpdateError.decoding
            }
            let remote = AppVersion(release.tagName)
            guard remote.isValid else { throw AppUpdateError.decoding }

            latestVersion = release.tagName
            releaseNotes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            releasePageURL = URL(string: release.htmlUrl) ?? Self.releasesPageURL

            let current = AppVersion(currentVersion)
            if current.isValid, remote > current {
                phase = .updateAvailable(release.tagName)
                let dismissed = UserDefaults.standard.string(forKey: Self.dismissedKey)
                showUpdatePopup = dismissed != release.tagName
            } else {
                phase = .upToDate(currentVersion)
            }
        } catch is CancellationError {
            phase = .idle
        } catch {
            phase = silent ? .idle : .failed(friendlyMessage(for: error))
        }
    }

    private func friendlyMessage(for error: Error) -> String {
        if let updateError = error as? AppUpdateError {
            return updateError.errorDescription ?? "Could not check for updates."
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "No internet connection."
            case NSURLErrorTimedOut: return "The update check timed out. Try again."
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return "Could not reach GitHub. Check your connection."
            default: break
            }
        }
        return error.localizedDescription
    }
}
