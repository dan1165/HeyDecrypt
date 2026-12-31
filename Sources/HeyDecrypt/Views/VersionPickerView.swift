import SwiftUI

struct VersionPickerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let app: StoreApp

    @State private var versions: [StoreVersion] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        AppIconView(url: app.iconURL, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                                .lineLimit(2)
                            if !app.bundleID.isEmpty {
                                Text(app.bundleID)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }

                if isLoading {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView("Loading Versions…")
                            Spacer()
                        }
                        .padding(.vertical, 24)
                    }
                } else if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button {
                            Task { await load() }
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                    }
                } else if versions.isEmpty {
                    Section {
                        EmptyStateView(
                            icon: "clock.arrow.circlepath",
                            title: "No Versions",
                            message: "This app did not return any downloadable versions."
                        )
                    }
                } else {
                    Section {
                        ForEach(versions) { version in
                            Button {
                                let target = app
                                let label = version.displayVersion
                                let externalID = version.externalVersionID
                                dismiss()
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 300_000_000)
                                    await model.beginAppStoreJob(target, externalVersionID: externalID, versionLabel: label)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(version.isLatest ? "Version \(version.displayVersion) (Latest)" : "Version \(version.displayVersion)")
                                            .foregroundStyle(.primary)
                                        Text(version.externalVersionID)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "arrow.down.circle")
                                        .foregroundStyle(.tint)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(model.isProcessingJob)
                        }
                    } header: {
                        Text("\(versions.count) \(versions.count == 1 ? "Version" : "Versions")")
                    } footer: {
                        Text("Older versions only download if Apple still serves them for this Apple ID.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            versions = try await model.loadVersions(for: app)
        } catch {
            versions = []
            errorMessage = error.heyDisplayMessage
        }
        isLoading = false
    }
}
