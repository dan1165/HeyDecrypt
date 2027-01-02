import SwiftUI

struct VersionPickerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let app: StoreApp
    let onSelect: (StoreApp, String, String?) -> Void

    @State private var versions: [StoreVersion] = []
    @State private var isLoading = true
    @State private var isResolvingNames = false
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
                                onSelect(app, version.externalVersionID, version.displayVersion)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(rowTitle(version))
                                            .foregroundStyle(.primary)
                                        if version.displayVersion == nil {
                                            Text("Build \(version.externalVersionID)")
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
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
                        Text(isResolvingNames
                             ? "Loading older version numbers…"
                             : "Older versions only download if Apple still serves them for this Apple ID.")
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

    private func rowTitle(_ version: StoreVersion) -> String {
        if let display = version.displayVersion, !display.isEmpty {
            return version.isLatest ? "Version \(display) (Latest)" : "Version \(display)"
        }
        if isResolvingNames {
            return version.isLatest ? "Latest Version" : "Loading Version…"
        }
        return version.isLatest ? "Latest Version" : "Version Unavailable"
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
        await resolveMissingNames()
    }

    private func resolveMissingNames() async {
        var unresolved = versions.filter { $0.displayVersion == nil }.map(\.externalVersionID)
        guard !unresolved.isEmpty else { return }
        isResolvingNames = true
        defer { isResolvingNames = false }
        while !unresolved.isEmpty, !Task.isCancelled {
            let chunk = Array(unresolved.prefix(16))
            unresolved.removeFirst(min(16, unresolved.count))
            let names = await model.resolveVersionDisplayNames(for: app, externalVersionIDs: chunk)
            guard !names.isEmpty else { break }
            versions = versions.map { version in
                guard let display = names[version.externalVersionID], !display.isEmpty else { return version }
                return StoreVersion(
                    externalVersionID: version.externalVersionID,
                    displayVersion: display,
                    isLatest: version.isLatest
                )
            }
        }
    }
}
