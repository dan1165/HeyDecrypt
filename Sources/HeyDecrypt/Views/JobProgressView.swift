import SwiftUI

struct JobProgressView: View {
    @EnvironmentObject private var model: AppModel

    private var jobIsBusy: Bool {
        guard let job = model.activeJob else { return true }
        if job.isActive { return true }
        if job.isDone && model.completedItemForActiveJob == nil { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Group {
                if let job = model.activeJob {
                    content(job)
                } else {
                    ProgressView("Preparing Job…")
                }
            }
            .navigationTitle("Decrypt IPA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let job = model.activeJob, job.isTerminal {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            model.dismissActiveJob()
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(jobIsBusy)
    }

    @ViewBuilder
    private func content(_ job: Job) -> some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: icon(job))
                        .font(.system(size: 40))
                        .foregroundStyle(tint(job))
                    Text(headerTitle(job))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if job.isActive, let message = job.message, !message.isEmpty {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }

            if job.isActive {
                activeSections(job)
            } else if job.isDone {
                completedSections(job)
            } else if job.isFailed {
                failedSections(job)
            } else {
                canceledSections
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Active

    @ViewBuilder
    private func activeSections(_ job: Job) -> some View {
        Section {
            ProgressView(value: job.progress)
            LabeledContent("Progress") {
                Text("\(Int(job.progress * 100))%")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if job.stage == "downloading" {
                LabeledContent("File Size") {
                    Text(fileSizeText(job))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                LabeledContent("Speed") {
                    Text(speedText(job))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                LabeledContent("ETA") {
                    Text(etaText(job))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } header: {
            Text(activeHeadline(job))
        } footer: {
            Text(activeDetail(job))
        }

        Section {
            Button {
                model.pauseActiveJob()
            } label: {
                Label("Pause Job", systemImage: "pause.circle")
                    .frame(maxWidth: .infinity)
            }
            Button(role: .destructive) {
                model.cancelActiveJob()
            } label: {
                Label("Cancel Job", systemImage: "xmark.circle")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func fileSizeText(_ job: Job) -> String {
        let downloaded = job.downloadedBytes ?? 0
        if let total = job.totalBytes, total > 0 {
            return "\(downloaded.byteCountText) of \(total.byteCountText)"
        }
        return downloaded.byteCountText
    }

    private func speedText(_ job: Job) -> String {
        guard let speed = job.downloadSpeed, speed > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
    }

    private func etaText(_ job: Job) -> String {
        guard let seconds = job.etaSeconds, seconds.isFinite else { return "—" }
        if seconds <= 0 { return "0 sec" }
        let total = Int(seconds.rounded(.up))
        if total < 60 { return "\(total) sec" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \((total % 3600) / 60)m"
    }

    private func activeHeadline(_ job: Job) -> String {
        switch job.stage {
        case "downloading": return "Downloading"
        case "decrypting": return "Removing FairPlay"
        case "saving": return "Repacking IPA"
        default: return "Starting"
        }
    }

    private func activeDetail(_ job: Job) -> String {
        if job.type == "testflight" {
            switch job.stage {
            case "downloading": return "Downloading the TestFlight build."
            case "decrypting": return "Removing FairPlay and account data."
            case "saving": return "Repacking the decrypted IPA."
            default: return "Preparing the TestFlight download."
            }
        }
        switch job.stage {
        case "downloading":
            return "Downloading the encrypted IPA from the App Store."
        case "decrypting":
            return "Removing FairPlay and account data."
        case "saving":
            return "Repacking the decrypted IPA."
        default:
            return "Preparing the work folder."
        }
    }

    // MARK: - Completed

    @ViewBuilder
    private func completedSections(_ job: Job) -> some View {
        if let item = model.completedItemForActiveJob {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "doc.zipper")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cleanDisplayName(item.filename))
                            .lineLimit(2)
                        Text(item.bytes.byteCountText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let sha = job.result?.sha256 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SHA-256")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(sha)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("Completed")
            } footer: {
                Text("Saved to Files → On My iPhone → HeyDecrypt → Decrypted.")
            }

            Section {
                Button {
                    model.requestExport(item)
                } label: {
                    Label("Save to Files", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                ShareLink(item: item.url) {
                    Label("Share IPA", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            Section {
                HStack {
                    Spacer()
                    ProgressView("Saving…")
                    Spacer()
                }
                .padding(.vertical, 20)
            }
        }
    }

    // MARK: - Failed

    @ViewBuilder
    private func failedSections(_ job: Job) -> some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.error?.message ?? job.message ?? "The job failed.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                    if let hint = job.error?.hint, !hint.isEmpty {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            Text("Nothing saved. See Setup → Diagnostics for details.")
        }

        Section {
            Button {
                model.dismissActiveJob()
                model.selectedTab = .setup
            } label: {
                Label("Open Setup & Diagnostics", systemImage: "wrench.and.screwdriver")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Canceled

    @ViewBuilder
    private var canceledSections: some View {
        Section {
            Text("Canceled. Nothing was saved.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Presentation helpers

    private func headerTitle(_ job: Job) -> String {
        if job.isDone { return "IPA Decrypted" }
        if job.isFailed { return "Decryption Failed" }
        if job.isCanceled { return "Job Canceled" }
        return cleanDisplayName(job.title)
    }

    /// Hides UUID import prefixes and suffixes that are meaningless in the UI.
    private func cleanDisplayName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".ipa") {
            name = String(name.dropLast(4))
        }
        if name.lowercased().hasSuffix("-decrypted") {
            name = String(name.dropLast(10))
        }
        let uuidPrefix = "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}-"
        if let range = name.range(of: uuidPrefix, options: .regularExpression) {
            name.removeSubrange(range)
        }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? raw : cleaned
    }

    private func tint(_ job: Job) -> Color {
        if job.isDone { return .green }
        if job.isFailed { return .red }
        if job.isCanceled { return .secondary }
        return .accentColor
    }

    private func icon(_ job: Job) -> String {
        if job.isDone { return "checkmark.circle.fill" }
        if job.isFailed { return "exclamationmark.triangle.fill" }
        if job.isCanceled { return "xmark.circle.fill" }
        switch job.stage {
        case "downloading": return "arrow.down.circle"
        case "decrypting": return "lock.open"
        case "saving": return "shippingbox"
        default: return "hourglass"
        }
    }
}
