import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum StoreSearchError: LocalizedError {
    case badResponse(Int)

    var errorDescription: String? {
        switch self {
        case .badResponse(let status):
            return "App Store returned HTTP \(status)."
        }
    }
}

/// Search the public App Store catalog with the selected region. Supports app names,
/// bundle identifiers, numeric App Store IDs and App Store links.
enum StoreSearch {
    enum Query: Equatable {
        case appID(Int64)
        case bundleID(String)
        case term(String)
    }

    static func parse(_ raw: String) -> Query {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .term(trimmed) }

        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           ["http", "https", "itms-apps", "itms"].contains(scheme) {
            if let id = appID(from: url) { return .appID(id) }
        }

        if trimmed.allSatisfy(\.isNumber), let id = Int64(trimmed), id > 0 {
            return .appID(id)
        }

        if trimmed.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil {
            return .bundleID(trimmed)
        }

        return .term(trimmed)
    }

    static func search(_ raw: String, country: String, limit: Int = 25) async throws -> [StoreApp] {
        let countryCode = country.lowercased()
        switch parse(raw) {
        case .appID(let id):
            return try await request(
                base: "https://itunes.apple.com/lookup",
                queryItems: [
                    URLQueryItem(name: "id", value: String(id)),
                    URLQueryItem(name: "country", value: countryCode),
                    URLQueryItem(name: "entity", value: "software")
                ]
            )
        case .bundleID(let bundleID):
            return try await request(
                base: "https://itunes.apple.com/lookup",
                queryItems: [
                    URLQueryItem(name: "bundleId", value: bundleID),
                    URLQueryItem(name: "country", value: countryCode),
                    URLQueryItem(name: "entity", value: "software"),
                    URLQueryItem(name: "limit", value: "1")
                ]
            )
        case .term(let term):
            return try await request(
                base: "https://itunes.apple.com/search",
                queryItems: [
                    URLQueryItem(name: "term", value: term),
                    URLQueryItem(name: "country", value: countryCode),
                    URLQueryItem(name: "entity", value: "software"),
                    URLQueryItem(name: "limit", value: String(limit))
                ]
            )
        }
    }

    private static func appID(from url: URL) -> Int64? {
        let text = url.path + "?" + (url.query ?? "")
        if let range = text.range(of: #"id([0-9]+)"#, options: [.regularExpression, .caseInsensitive]) {
            let match = text[range]
            let digits = match.drop(while: { !$0.isNumber })
            if let id = Int64(digits) { return id }
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let value = components.queryItems?.first(where: { $0.name.lowercased() == "id" })?.value,
           let id = Int64(value) {
            return id
        }
        return nil
    }

    private static func request(base: String, queryItems: [URLQueryItem]) async throws -> [StoreApp] {
        var components = URLComponents(string: base)
        components?.queryItems = queryItems
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("HeyDecrypt-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StoreSearchError.badResponse(-1) }
        guard http.statusCode == 200 else { throw StoreSearchError.badResponse(http.statusCode) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["results"] as? [[String: Any]] else { return [] }
        return rows.compactMap(parseRow).filter { $0.id > 0 }
    }

    static func parseRow(_ row: [String: Any]) -> StoreApp? {
        guard let id = (row["trackId"] as? NSNumber)?.int64Value else { return nil }
        let bundleID = (row["bundleId"] as? String) ?? ""
        let name = (row["trackName"] as? String) ?? bundleID
        let version = row["version"] as? String
        let price = (row["price"] as? NSNumber)?.doubleValue
        let currency = row["currency"] as? String
        let artwork = (row["artworkUrl512"] as? String)
            ?? (row["artworkUrl100"] as? String)
            ?? (row["artworkUrl60"] as? String)
        let iconURL = artwork.flatMap { URL(string: $0) }
        let sizeBytes = (row["fileSizeBytes"] as? NSNumber)?.int64Value
            ?? Int64((row["fileSizeBytes"] as? String) ?? "")
        return StoreApp(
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
