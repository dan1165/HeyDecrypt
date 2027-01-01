import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Looks up App Store metadata and prices for owned app IDs using Apple's public
/// lookup endpoint. Used for icons, names, versions and the paid/free split.
enum PriceLookup {
    struct Price: Codable, Sendable {
        let amount: Double?
        let currency: String?
        let iconURL: URL?
        let name: String?
        let bundleID: String?
        let version: String?
        let sizeBytes: Int64?
    }

    static func lookup(ids: [Int64], country: String) async -> [Int64: Price] {
        guard !ids.isEmpty else { return [:] }
        let batchSize = 50
        var batches: [[Int64]] = []
        var index = 0
        while index < ids.count {
            batches.append(Array(ids[index..<min(index + batchSize, ids.count)]))
            index += batchSize
        }

        return await withTaskGroup(of: [Int64: Price].self) { group in
            var iterator = batches.makeIterator()
            var results: [Int64: Price] = [:]
            let maxConcurrent = 6
            for _ in 0..<min(maxConcurrent, batches.count) {
                guard let batch = iterator.next() else { break }
                group.addTask { await lookupBatch(batch, country: country) }
            }
            while let part = await group.next() {
                results.merge(part) { current, _ in current }
                if let batch = iterator.next() {
                    group.addTask { await lookupBatch(batch, country: country) }
                }
            }
            return results
        }
    }

    private static func lookupBatch(_ ids: [Int64], country: String) async -> [Int64: Price] {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "id", value: ids.map(String.init).joined(separator: ",")),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: "software")
        ]
        guard let url = components?.url else { return [:] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("HeyDecrypt-iOS/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return [:] }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = object["results"] as? [[String: Any]] else { return [:] }
            var results: [Int64: Price] = [:]
            for row in rows {
                guard let id = (row["trackId"] as? NSNumber)?.int64Value else { continue }
                let artwork = (row["artworkUrl512"] as? String)
                    ?? (row["artworkUrl100"] as? String)
                    ?? (row["artworkUrl60"] as? String)
                results[id] = Price(
                    amount: (row["price"] as? NSNumber)?.doubleValue,
                    currency: row["currency"] as? String,
                    iconURL: artwork.flatMap { URL(string: $0) },
                    name: row["trackName"] as? String,
                    bundleID: row["bundleId"] as? String,
                    version: row["version"] as? String,
                    sizeBytes: (row["fileSizeBytes"] as? NSNumber)?.int64Value
                        ?? Int64((row["fileSizeBytes"] as? String) ?? "")
                )
            }
            return results
        } catch {
            return [:]
        }
    }
}
