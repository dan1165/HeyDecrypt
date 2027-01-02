import ActivityKit
import Foundation

/// Shared state between the app and the Live Activity widget.
struct JobActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var stage: String
        var message: String?
        var progress: Double
        var downloadedBytes: Int64?
        var totalBytes: Int64?
        var speed: Double?
        var etaSeconds: Double?
        var isFinished: Bool
        var isFailed: Bool
    }

    var jobID: String
}
