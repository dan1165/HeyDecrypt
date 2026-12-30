import SwiftUI

struct AppStoreView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""

    private var jobSheetPresented: Binding<Bool> {
        Binding(
            get: { model.activeJobID != nil },
            set: { if !$0 { model.dismissActiveJob() } }
        )
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var rowMode: StoreAppRow.Mode {
        if model.isProcessingJob { return .busy }
        if model.stagingAvailable && model.account.signedIn { return .ready }
        return .setup
    }

    var body: some View {
        List {
            if !model.account.signedIn {
                signInSection
            } else {
                if model.isProcessingJob || !model.stagingAvailable {
                    statusSection
                }
                resultsContent
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("App Store")
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search Apps"
        )
        .toolbar {
            if model.account.signedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.showAppleIDSheet = true
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                    .accessibilityLabel("Apple ID Account")
                }
            }
        }
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                await MainActor.run { model.clearSearch() }
                return
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            await model.search(trimmed)
        }
        .sheet(isPresented: jobSheetPresented) {
            JobProgressView()
                .environmentObject(model)
        }
    }

    // MARK: - Sign in

    private var signInSection: some View {
        Group {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                    Text("Sign In to Search the App Store")
                        .font(.headline)
                    Text("Use the Apple ID that owns the apps.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                Button {
                    model.showAppleIDSheet = true
                } label: {
                    Label("Sign In with Apple ID", systemImage: "person.badge.key")
                }
            }
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var statusSection: some View {
        Section {
            if model.isProcessingJob {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("A decryption job is running.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("Staging unavailable. Decryption needs Setup.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Button("Open Setup") {
                    model.selectedTab = .setup
                }
            }
        }
    }

    // MARK: - Results

    @ViewBuilder
    private var resultsContent: some View {
        if let searchError = model.searchError {
            Section {
                Label(searchError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } else if trimmedQuery.isEmpty {
            Section {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "Search the App Store",
                    message: "Search by name. Paid apps must already be owned by this Apple ID."
                )
            }
        } else if model.isSearching && model.searchResults.isEmpty {
            Section {
                HStack {
                    Spacer()
                    ProgressView("Searching…")
                    Spacer()
                }
                .padding(.vertical, 24)
            }
        } else if model.searchResults.isEmpty {
            Section {
                EmptyStateView(
                    icon: "questionmark.folder",
                    title: "No Results",
                    message: "No apps matched “\(model.lastSearchTerm)”. Try the full app name."
                )
            }
        } else {
            Section {
                ForEach(model.searchResults) { app in
                    StoreAppRow(
                        app: app,
                        mode: rowMode,
                        onDecrypt: {
                            Task { await model.beginAppStoreJob(app) }
                        },
                        onSetup: {
                            model.selectedTab = .setup
                        }
                    )
                }
            } header: {
                Text(model.isSearching ? "Updating…" : "\(model.searchResults.count) \(model.searchResults.count == 1 ? "App" : "Apps")")
            }
        }
    }
}

struct StoreAppRow: View {
    enum Mode {
        case ready
        case setup
        case busy
    }

    let app: StoreApp
    let mode: Mode
    let onDecrypt: () -> Void
    let onSetup: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "app.fill")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .lineLimit(2)
                Text(app.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(app.bundleID)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            switch mode {
            case .ready:
                Button("Decrypt", action: onDecrypt)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            case .setup:
                Button("Setup", action: onSetup)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            case .busy:
                ProgressView()
            }
        }
        .padding(.vertical, 2)
    }
}
