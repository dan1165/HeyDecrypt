import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.1, *)
struct JobLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JobActivityAttributes.self) { context in
            JobLiveActivityView(state: context.state)
                .padding(14)
                .activityBackgroundTint(Color.black.opacity(0.35))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.isFinished ? (context.state.isFailed ? "xmark.circle.fill" : "checkmark.circle.fill") : "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(context.state.isFailed ? .red : .blue)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(context.state.stage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        ProgressView(value: min(1, max(0, context.state.progress)))
                            .tint(context.state.isFailed ? .red : .blue)
                        HStack {
                            Text("\(Int((min(1, max(0, context.state.progress)) * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                            Spacer()
                            if let message = context.state.message, !message.isEmpty, !context.state.isFinished {
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isFinished ? (context.state.isFailed ? "xmark.circle.fill" : "checkmark.circle.fill") : "arrow.down.circle.fill")
                    .foregroundStyle(context.state.isFailed ? .red : .blue)
            } compactTrailing: {
                Text(context.state.isFinished ? (context.state.isFailed ? "!" : "✓") : "\(Int((min(1, max(0, context.state.progress)) * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(context.state.isFailed ? .red : .blue)
            } minimal: {
                Image(systemName: context.state.isFinished ? (context.state.isFailed ? "xmark.circle" : "checkmark.circle") : "arrow.down.circle")
                    .foregroundStyle(context.state.isFailed ? .red : .blue)
            }
        }
    }
}

@available(iOS 16.1, *)
private struct JobLiveActivityView: View {
    let state: JobActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: state.isFinished ? (state.isFailed ? "xmark.circle.fill" : "checkmark.circle.fill") : "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(state.isFailed ? .red : .blue)
                Text(state.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !state.isFinished {
                    Text("\(Int((min(1, max(0, state.progress)) * 100).rounded()))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: min(1, max(0, state.progress)))
                .tint(state.isFailed ? .red : .blue)
            HStack {
                Text(state.stage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !state.isFinished, let message = state.message, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if !state.isFinished, let bytes = state.downloadedBytes, let total = state.totalBytes, total > 0 {
                HStack {
                    Text("\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    Spacer(minLength: 8)
                    if let speed = state.speed, speed > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
                    }
                    if let eta = state.etaSeconds, eta.isFinite {
                        Text("· \(Self.etaText(eta))")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private static func etaText(_ seconds: Double) -> String {
        if seconds <= 0 { return "0s" }
        let total = Int(seconds.rounded(.up))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \((total % 3600) / 60)m"
    }
}

@main
struct HeyDecryptWidgets: WidgetBundle {
    var body: some Widget {
        if #available(iOS 16.1, *) {
            JobLiveActivity()
        }
    }
}
