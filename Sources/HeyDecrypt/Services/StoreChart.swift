import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum StoreChartKind: String, CaseIterable, Identifiable {
    case free
    case paid
    case grossing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: return "Top Free"
        case .paid: return "Top Paid"
        case .grossing: return "Top Grossing"
        }
    }

    var feed: String {
        switch self {
        case .free: return "topfreeapplications"
        case .paid: return "toppaidapplications"
        case .grossing: return "topgrossingapplications"
        }
    }
}

enum StoreChartError: LocalizedError {
    case badResponse(Int)

    var errorDescription: String? {
        switch self {
        case .badResponse(let status):
            return "Top charts returned HTTP \(status)."
        }
    }
}

enum StoreChartService {
    static func fetch(_ kind: StoreChartKind, country: String) async throws -> [StoreApp] {
        let code = country.lowercased()
        guard let url = URL(string: "https://itunes.apple.com/\(code)/rss/\(kind.feed)/limit=100/json") else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("HeyDecrypt-iOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StoreChartError.badResponse(-1) }
        guard http.statusCode == 200 else { throw StoreChartError.badResponse(http.statusCode) }
        let ids = parseIDs(data)
        guard !ids.isEmpty else { return [] }
        let details = await PriceLookup.lookup(ids: ids, country: code)
        return ids.compactMap { id in
            guard let item = details[id] else { return nil }
            let name = item.name ?? "App \(id)"
            return StoreApp(
                id: id,
                bundleID: item.bundleID ?? "",
                name: name,
                version: item.version,
                price: item.amount,
                currency: item.currency,
                iconURL: item.iconURL,
                sizeBytes: item.sizeBytes
            )
        }
    }

    static func parseIDs(_ data: Data) -> [Int64] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let feed = json["feed"] as? [String: Any] else { return [] }
        let entries: [[String: Any]]
        if let list = feed["entry"] as? [[String: Any]] {
            entries = list
        } else if let one = feed["entry"] as? [String: Any] {
            entries = [one]
        } else {
            entries = []
        }
        var seen = Set<Int64>()
        return entries.compactMap { entry in
            let attributes = (entry["id"] as? [String: Any])?["attributes"] as? [String: Any]
            let raw = (attributes?["im:id"] as? String) ?? (attributes?["im:id"] as? NSNumber)?.stringValue ?? ""
            guard let id = Int64(raw), id > 0, seen.insert(id).inserted else { return nil }
            return id
        }
    }
}
