import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var itemToDelete: LibraryItem?
    @State private var wifiItem: LibraryItem?

    var body: some View {
        List {
            if model.library.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "folder.badge.plus",
                        title: "No Decrypted IPAs",
                        message: "Decrypt or import an IPA to see it here.",
                        actionTitle: "Go to Home",
                        action: { model.selectedTab = .home }
                    )
                }
            } else {
                Section {
                    ForEach(model.library) { item in
                        LibraryFileRow(item: item, showExportActions: true, onDelete: {
                            itemToDelete = item
                        }, onWiFiTransfer: {
                            wifiItem = item
                        })
                    }
                } footer: {
                    Text("Files app → On My iPhone → HeyDecrypt → Decrypted")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Files")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.refreshLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh Files")
            }
        }
        .task {
            await MainActor.run { model.refreshLibrary() }
        }
        .sheet(item: $wifiItem) { item in
            WiFiTransferView(item: item)
        }
        .alert("Delete IPA?", isPresented: Binding(
            get: { itemToDelete != nil },
            set: { if !$0 { itemToDelete = nil } }
        ), presenting: itemToDelete) { item in
            Button("Delete", role: .destructive) {
                model.deleteLibraryItem(item)
                itemToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                itemToDelete = nil
            }
        } message: { item in
            Text("Removes \(item.filename) from HeyDecrypt. Copies saved elsewhere are not affected.")
        }
    }
}

/// File row shared by Home and Files.
struct LibraryFileRow: View {
    @EnvironmentObject private var model: AppModel
    let item: LibraryItem
    var showExportActions: Bool = true
    var onDelete: (() -> Void)? = nil
    var onWiFiTransfer: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.zipper")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename)
                    .lineLimit(2)
                Text("\(item.bytes.byteCountText) · \(item.modified.heyRelativeText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if showExportActions {
                Menu {
                    ShareLink(item: item.url) {
                        Label("Share IPA", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        model.requestExport(item)
                    } label: {
                        Label("Save to Files", systemImage: "folder.badge.plus")
                    }
                    if let onWiFiTransfer {
                        Button(action: onWiFiTransfer) {
                            Label("Wi-Fi Transfer", systemImage: "wifi")
                        }
                    }
                    if let onDelete {
                        Divider()
                        Button(role: .destructive, action: onDelete) {
                            Label("Delete IPA", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("More actions for \(item.filename)")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if showExportActions {
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete", systemImage: "trash")
                    }
                }
                Button {
                    model.requestExport(item)
                } label: {
                    Label("Save to Files", systemImage: "folder.badge.plus")
                }
                .tint(.blue)
            }
        }
        .contextMenu {
            if showExportActions {
                ShareLink(item: item.url) {
                    Label("Share IPA", systemImage: "square.and.arrow.up")
                }
                Button {
                    model.requestExport(item)
                } label: {
                    Label("Save to Files", systemImage: "folder.badge.plus")
                }
                if let onWiFiTransfer {
                    Button(action: onWiFiTransfer) {
                        Label("Wi-Fi Transfer", systemImage: "wifi")
                    }
                }
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete IPA", systemImage: "trash")
                    }
                }
            }
        }
    }
}
