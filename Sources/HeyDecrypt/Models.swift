import Foundation

// MARK: - Account / App Store

struct StoreAccount: Codable, Equatable {
    let signedIn: Bool
    let email: String?
    let name: String?

    static let signedOut = StoreAccount(signedIn: false, email: nil, name: nil)

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return email ?? "Apple ID"
    }
}

struct AuthResult: Codable, Equatable {
    let state: String
    let account: StoreAccount?
    let message: String?

    var requiresTwoFactor: Bool { state == "twofa_required" }
    var isAuthenticated: Bool { state == "authenticated" }
}

struct StoreApp: Codable, Equatable, Identifiable {
    let id: Int64
    let bundleID: String
    let name: String
    let version: String?
    let price: Double?
    let currency: String?
    let iconURL: URL?
    let sizeBytes: Int64?

    var subtitle: String {
        var parts: [String] = []
        if let version, !version.isEmpty { parts.append("v\(version)") }
        if let price, price > 0 {
            let code = (currency?.isEmpty == false ? currency! : "USD")
            parts.append("\(code) \(String(format: "%.2f", price))")
        } else {
            parts.append("Free")
        }
        if let sizeBytes, sizeBytes > 0 {
            parts.append(sizeBytes.byteCountText)
        }
        return parts.joined(separator: " · ")
    }
}

/// One priced app returned by Apple's Commerce purchase history.
struct PurchasePayment: Codable, Equatable {
    let id: Int64
    let price: Double
    let currency: String?
    let source: String?
}

/// One app seen in Apple's Commerce purchase history, priced or not.
struct CommerceHistoryItem: Codable, Equatable {
    let id: Int64
    let name: String?
    let bundleID: String?
    let price: Double?
    let currency: String?
    let priced: Bool?
}

struct CommerceHistoryResult: Codable {
    let apps: [PurchasePayment]
    let items: [CommerceHistoryItem]?
    let invoices: Int?
    let complete: Bool?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case apps, items, invoices, complete, error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // The Go bridge serializes empty slices as JSON null.
        apps = try container.decodeIfPresent([PurchasePayment].self, forKey: .apps) ?? []
        items = try container.decodeIfPresent([CommerceHistoryItem].self, forKey: .items)
        invoices = try container.decodeIfPresent(Int.self, forKey: .invoices)
        complete = try container.decodeIfPresent(Bool.self, forKey: .complete)
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }
}

/// Wraps an already user-safe error message without exposing raw framework text.
struct DisplayMessageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// An app from the account's App Store purchase history.
struct OwnedApp: Identifiable, Equatable, Codable {
    enum PriceSource: String, Codable {
        case purchaseHistory
        case storeListing
        case unavailable
    }

    let id: Int64
    let bundleID: String
    let name: String
    let version: String?
    let price: Double?
    let currency: String?
    let iconURL: URL?
    let sizeBytes: Int64?
    let source: PriceSource
    let isHistorical: Bool

    var isPaid: Bool { (price ?? 0) > 0 }
    var isFree: Bool { price == 0 }
    var isPriceKnown: Bool { price != nil }

    var priceLabel: String {
        guard let price else { return "Price unavailable" }
        if price <= 0 { return "Free" }
        let formatted = String(format: "%.2f", price)
        let amount: String
        if let currency, !currency.isEmpty {
            amount = "\(currency) \(formatted)"
        } else {
            amount = "$" + formatted
        }
        return source == .purchaseHistory ? "Paid \(amount)" : amount
    }

    var subtitle: String {
        var parts: [String] = []
        if let version, !version.isEmpty { parts.append("v\(version)") }
        parts.append(priceLabel)
        if let sizeBytes, sizeBytes > 0 {
            parts.append(sizeBytes.byteCountText)
        }
        return parts.joined(separator: " · ")
    }

    var asStoreApp: StoreApp {
        StoreApp(
            id: id,
            bundleID: bundleID,
            name: name,
            version: version,
            price: price,
            currency: currency,
            iconURL: iconURL,
            sizeBytes: sizeBytes
        )
    }
}

// MARK: - Jobs

struct APIError: Codable, Equatable {
    let code: String
    let message: String
    let hint: String?

    init(code: String, message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(String.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        hint = try container.decodeIfPresent(String.self, forKey: .hint)
    }
}

struct JobResult: Codable, Equatable {
    let filename: String
    let bytes: Int64
    let sha256: String
    let downloadPath: String
}

struct PendingAppStoreJob {
    let app: StoreApp
    let externalVersionID: String
    let versionLabel: String?
}

struct Job: Codable, Equatable, Identifiable {
    let id: String
    let type: String
    var status: String
    var stage: String
    let title: String
    let bundleID: String?
    let appID: Int64?
    var progress: Double
    var message: String?
    var error: APIError?
    var result: JobResult?
    let createdAt: String
    var updatedAt: String
    var downloadedBytes: Int64? = nil
    var totalBytes: Int64? = nil
    var downloadSpeed: Double? = nil
    var etaSeconds: Double? = nil
    var queueOrder: Int? = nil
    var externalVersionID: String? = nil
    var versionLabel: String? = nil
    var sourcePath: String? = nil
    var storeApp: StoreApp? = nil
    var testFlightApp: TFBetaApp? = nil

    var isTerminal: Bool { status == "done" || status == "failed" || status == "canceled" }
    var isActive: Bool { status == "queued" || status == "running" }
    var isPaused: Bool { status == "paused" }
    var isQueued: Bool { status == "queued" }
    var isDone: Bool { status == "done" }
    var isFailed: Bool { status == "failed" }
    var isCanceled: Bool { status == "canceled" }

    var stageTitle: String {
        switch stage {
        case "queued": return "Queued"
        case "downloading": return "Local App Store engine"
        case "decrypting": return "On-device FairPlay"
        case "saving": return "Packaging IPA"
        case "done": return "Decrypted"
        case "failed": return "Failed"
        case "canceled": return "Canceled"
        default: return stage.capitalized
        }
    }

    static func queued(type: String, title: String, bundleID: String?, appID: Int64?) -> Job {
        let now = ISO8601DateFormatter().string(from: Date())
        return Job(
            id: UUID().uuidString.lowercased(),
            type: type,
            status: "queued",
            stage: "queued",
            title: title,
            bundleID: bundleID,
            appID: appID,
            progress: 0,
            message: "Queued.",
            error: nil,
            result: nil,
            createdAt: now,
            updatedAt: now
        )
    }
}

// MARK: - Library

struct LibraryItem: Identifiable, Equatable, Hashable {
    let url: URL
    let filename: String
    let bytes: Int64
    let modified: Date

    var id: String { url.path }
}

// MARK: - Staging / diagnostics

struct StagingInfo: Equatable {
    enum Mode: String {
        case appGroup
        case sandboxEscape
        case bundle
        case unavailable

        var title: String {
            switch self {
            case .appGroup: return "App Group"
            case .sandboxEscape: return "Sandbox escape"
            case .bundle: return "App bundle"
            case .unavailable: return "Unavailable"
            }
        }

        var isUsable: Bool { self != .unavailable }
    }

    let mode: Mode
    let rootURL: URL?
    let identifier: String
    let detail: String
    let logs: [String]

    var available: Bool { rootURL != nil && mode.isUsable }
    var path: String { rootURL?.path ?? "—" }

    static let unresolved = StagingInfo(
        mode: .unavailable,
        rootURL: nil,
        identifier: "",
        detail: "Staging has not been resolved yet.",
        logs: []
    )
}

// MARK: - Errors

struct APIErrorEnvelope: Error, LocalizedError {
    let code: String
    let message: String
    let hint: String?
    let raw: String?

    init(code: String, message: String, hint: String? = nil, raw: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
        self.raw = raw
    }

    var errorDescription: String? { message }
    var recoverySuggestion: String? { hint }
}

enum HeyError: Error, LocalizedError {
    case message(String)
    case stagingUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .stagingUnavailable(let detail): return detail
        }
    }
}

extension Error {
    /// One-line friendly text for banners and inline errors.
    var heyDisplayMessage: String {
        if let api = self as? APIErrorEnvelope {
            if let hint = api.hint, !hint.isEmpty {
                return "\(api.message) \(hint)"
            }
            return api.message
        }
        if let urlError = self as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut:
                return "Network lost. Check your connection."
            case .cancelled:
                return "Canceled."
            default:
                break
            }
        }
        if (self as? CancellationError) != nil {
            return "Canceled."
        }
        return localizedDescription
    }
}

extension Int64 {
    var byteCountText: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

extension Date {
    var heyRelativeText: String {
        let seconds = max(0, Int(Date().timeIntervalSince(self)))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86400 { return "\(seconds / 3600)h ago" }
        if seconds < 86400 * 7 { return "\(seconds / 86400)d ago" }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter.string(from: self)
    }
}
