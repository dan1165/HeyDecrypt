import SwiftUI

struct WiFiTransferView: View {
    @Environment(\.dismiss) private var dismiss
    let item: LibraryItem
    @StateObject private var server: LANShareServer

    init(item: LibraryItem) {
        self.item = item
        _server = StateObject(wrappedValue: LANShareServer(file: item.url))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.zipper")
                            .font(.title3)
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.filename)
                                .lineLimit(2)
                            Text(item.bytes.byteCountText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let error = server.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button("Retry") { server.start() }
                    }
                } else if let url = server.url {
                    Section {
                        Text(url.absoluteString)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                        ShareLink(item: url) {
                            Label("Share Link", systemImage: "square.and.arrow.up")
                        }
                    } header: {
                        Text("Open in a Browser")
                    } footer: {
                        Text("Connect to the same Wi-Fi network on a computer and open this address. Transfer stops when you close this screen.")
                    }
                } else {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView("Starting Wi-Fi Transfer…")
                            Spacer()
                        }
                        .padding(.vertical, 24)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Wi-Fi Transfer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { server.start() }
        .onDisappear { server.stop() }
    }
}
