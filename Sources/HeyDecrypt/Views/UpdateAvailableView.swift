import SwiftUI

/// Sheet shown when a newer GitHub release of HeyDecrypt is available.
struct UpdateAvailableView: View {
    @EnvironmentObject private var update: AppUpdateManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Update Available")
                                .font(.headline)
                            Text("HeyDecrypt \(update.latestDisplayVersion) is available. You have \(update.currentVersion).")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if !update.releaseNotes.isEmpty {
                    Section("What's New") {
                        Text(update.releaseNotes)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }

                Section {
                    Link(destination: update.releasePageURL ?? AppUpdateManager.releasesPageURL) {
                        Label("Open GitHub Release", systemImage: "arrow.up.right.square")
                    }
                } footer: {
                    Text("Download the new IPA and re-sign it to update.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("HeyDecrypt Update")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Later") {
                        update.dismissUpdatePopup()
                        dismiss()
                    }
                }
            }
        }
    }
}
