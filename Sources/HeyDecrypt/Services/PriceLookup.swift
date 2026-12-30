import Foundation

/// Looks up current App Store prices for owned app IDs using Apple's public
/// lookup endpoint. Used only to split purchase history into free and paid.
enum PriceLookup {
    struct Price: Sendable {
        let amount: Double
        let currency: String?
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
            for batch in batches {
                group.addTask {
                    await lookupBatch(batch, country: country)
                }
            }
            var results: [Int64: Price] = [:]
            for await part in group {
                results.merge(part) { current, _ in current }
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

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return [:] }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = object["results"] as? [[String: Any]] else { return [:] }
            var results: [Int64: Price] = [:]
            for row in rows {
                guard let id = (row["trackId"] as? NSNumber)?.int64Value,
                      let price = (row["price"] as? NSNumber)?.doubleValue else { continue }
                results[id] = Price(amount: price, currency: row["currency"] as? String)
            }
            return results
        } catch {
            return [:]
        }
    }
}
