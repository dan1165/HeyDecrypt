import SwiftUI

struct AppStoreView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var showRegionPicker = false
    @State private var versionApp: StoreApp?
    @State private var pendingVersionJob: PendingAppStoreJob?
    @State private var lockedPaidApp: StoreApp?

    private var jobSheetPresented: Binding<Bool> {
        Binding(
            get: { model.activeJobID != nil },
            set: { if !$0 { model.dismissActiveJob() } }
        )
    }

    private func startPendingVersionJob() {
        guard let pending = pendingVersionJob else { return }
        pendingVersionJob = nil
        Task { @MainActor in
            await Task.yield()
            await model.beginAppStoreJob(
                pending.app,
                externalVersionID: pending.externalVersionID,
                versionLabel: pending.versionLabel
            )
        }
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
            searchSection
            if trimmedQuery.isEmpty {
                storeOptionsSection
            }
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
        .sheet(isPresented: $showRegionPicker) {
            RegionPickerView()
                .environmentObject(model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $versionApp, onDismiss: startPendingVersionJob) { app in
            VersionPickerView(app: app) { selectedApp, externalID, label in
                pendingVersionJob = PendingAppStoreJob(
                    app: selectedApp,
                    externalVersionID: externalID,
                    versionLabel: label
                )
                versionApp = nil
            }
            .environmentObject(model)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .task(id: "\(model.storeRegion)|\(model.chartKind.rawValue)|\(model.account.signedIn)") {
            await model.loadChart()
        }
        .task(id: "\(model.account.signedIn)|\(model.account.email ?? "")") {
            if model.account.signedIn {
                await model.loadOwnedApps()
            }
        }
        .alert(
            "Paid App",
            isPresented: Binding(
                get: { lockedPaidApp != nil },
                set: { if !$0 { lockedPaidApp = nil } }
            )
        ) {
            Button("OK", role: .cancel) { lockedPaidApp = nil }
        } message: {
            Text("You can only decrypt paid apps that you already own or purchased with this Apple ID.")
        }
    }

    private var searchSection: some View {
        Section {
            SearchField(placeholder: "Search Apps, Bundle ID or URL", text: $query)
        }
    }

    private var storeOptionsSection: some View {
        Section {
            Button {
                showRegionPicker = true
            } label: {
                HStack(spacing: 12) {
                    Label("Region", systemImage: "globe")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text("\(StoreRegion.flag(model.storeRegion)) \(StoreRegion.name(model.storeRegion))")
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                TestFlightView()
            } label: {
                Label("TestFlight Apps", systemImage: "airplane")
            }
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
            chartSection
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
                    message: "No apps matched “\(model.lastSearchTerm)” in this region."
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
                        onVersions: {
                            versionApp = app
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

    @ViewBuilder
    private var chartSection: some View {
        Section {
            Picker("Chart", selection: $model.chartKind) {
                ForEach(StoreChartKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Top Charts")
        }

        if model.isLoadingChart && model.chartApps.isEmpty {
            Section {
                HStack(spacing: 10) {
                    Spacer()
                    ProgressView("Loading Top Charts…")
                    Spacer()
                }
                .padding(.vertical, 24)
            }
        } else if let chartError = model.chartError {
            Section {
                Label(chartError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                Button {
                    Task { await model.loadChart(force: true) }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
            }
        } else if model.chartApps.isEmpty {
            Section {
                EmptyStateView(
                    icon: "chart.bar",
                    title: "No Top Charts",
                    message: "Could not load top charts for this region."
                )
            }
        } else {
            Section {
                ForEach(Array(model.chartApps.enumerated()), id: \.element.id) { index, app in
                    let lockedPaid = model.chartKind == .paid && (app.price ?? 0) > 0 && !model.ownedAppIDs.contains(app.id)
                    StoreAppRow(
                        app: app,
                        rank: index + 1,
                        lockedPaid: lockedPaid,
                        onLockedTap: { lockedPaidApp = app },
                        mode: rowMode,
                        onDecrypt: {
                            Task { await model.beginAppStoreJob(app) }
                        },
                        onVersions: {
                            versionApp = app
                        },
                        onSetup: {
                            model.selectedTab = .setup
                        }
                    )
                }
            } header: {
                Text("\(model.chartKind.title) · \(StoreRegion.name(model.storeRegion))")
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
    var rank: Int? = nil
    var lockedPaid: Bool = false
    var onLockedTap: (() -> Void)? = nil
    let mode: Mode
    let onDecrypt: () -> Void
    let onVersions: () -> Void
    let onSetup: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                Text("\(rank)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .trailing)
            }
            AppIconView(url: app.iconURL, size: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .lineLimit(2)
                Text(app.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !app.bundleID.isEmpty {
                    Text(app.bundleID)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            switch mode {
            case .ready:
                if lockedPaid {
                    Button {
                        onLockedTap?()
                    } label: {
                        Text("Decrypt")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.gray)
                    .opacity(0.55)
                } else {
                    Menu {
                        Button {
                            onDecrypt()
                        } label: {
                            Label("Latest Version", systemImage: "arrow.down.circle")
                        }
                        Button {
                            onVersions()
                        } label: {
                            Label("Choose Version…", systemImage: "clock.arrow.circlepath")
                        }
                    } label: {
                        Text("Decrypt")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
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
