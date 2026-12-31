import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct StoreVersion: Identifiable, Equatable {
    let externalVersionID: String
    let displayVersion: String
    let isLatest: Bool

    var id: String { externalVersionID }
}

enum StoreVersionService {
    private static let browserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Builds the selectable version list, newest first. External version IDs are
    /// returned oldest-to-newest by the store; the public product page supplies
    /// version numbers when its history matches the ID count.
    static func versions(for app: StoreApp, externalIDs: [String], country: String) async -> [StoreVersion] {
        let newestFirst = Array(externalIDs.reversed())
        guard !newestFirst.isEmpty else { return [] }
        let labels = await versionLabels(appID: app.id, country: country)
        let exactMatch = labels.count == newestFirst.count
        return newestFirst.enumerated().map { index, externalID in
            let display: String
            if exactMatch {
                display = labels[index]
            } else if index == 0, let version = app.version, !version.isEmpty {
                display = version
            } else {
                display = externalID
            }
            return StoreVersion(externalVersionID: externalID, displayVersion: display, isLatest: index == 0)
        }
    }

    private static func versionLabels(appID: Int64, country: String) async -> [String] {
        guard let url = URL(string: "https://apps.apple.com/\(country.lowercased())/app/id\(appID)?l=en-US") else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(browserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.5", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return [] }
        let html = String(decoding: data, as: UTF8.self)
        return await Task.detached(priority: .utility) { parseVersions(html) }.value
    }

    static func parseVersions(_ html: String) -> [String] {
        guard let marker = html.range(of: "id=\"serialized-server-data\""),
              let open = html[marker.upperBound...].firstIndex(of: ">"),
              let close = html.range(of: "</script>", range: html.index(after: open)..<html.endIndex) else {
            return []
        }
        let jsonText = html[html.index(after: open)..<close.lowerBound]
        guard let json = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8)) else { return [] }

        var versions: [String] = []
        var seen = Set<String>()
        func visit(_ value: Any, depth: Int) {
            guard depth < 40 else { return }
            if let dict = value as? [String: Any] {
                if dict["$kind"] as? String == "TitledParagraph",
                   let subtitle = dict["primarySubtitle"] as? String,
                   let version = version(in: subtitle),
                   seen.insert(version).inserted {
                    versions.append(version)
                }
                for child in dict.values { visit(child, depth: depth + 1) }
            } else if let array = value as? [Any] {
                for child in array { visit(child, depth: depth + 1) }
            }
        }
        visit(json, depth: 0)
        return versions
    }

    static func version(in subtitle: String) -> String? {
        let token = subtitle.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? subtitle
        let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.").inverted)
        return trimmed.first?.isNumber == true ? trimmed : nil
    }
}
