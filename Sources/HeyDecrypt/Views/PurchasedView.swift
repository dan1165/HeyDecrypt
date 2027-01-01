import SwiftUI

struct PurchasedView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case paid = "Paid"
        case free = "Free"

        var id: String { rawValue }
    }

    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var versionApp: StoreApp?
    @State private var pendingVersionJob: PendingAppStoreJob?

    private var jobSheetPresented: Binding<Bool> {
        Binding(
            get: { model.activeJobID != nil },
            set: { if !$0 { model.dismissActiveJob() } }
        )
    }

    private var accountKey: String {
        model.account.signedIn ? (model.account.email ?? "signed-in") : "signed-out"
    }

    private var rowMode: StoreAppRow.Mode {
        if model.isProcessingJob { return .busy }
        if model.stagingAvailable && model.account.signedIn { return .ready }
        return .setup
    }

    private var filteredFree: [OwnedApp] { filtered(model.freeOwnedApps) }
    private var filteredPaid: [OwnedApp] { filtered(model.paidOwnedApps) }
    private var filteredUnknown: [OwnedApp] { filtered(model.unknownPriceOwnedApps) }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsPaidSection: Bool { filter == .all || filter == .paid }
    private var showsFreeSection: Bool { filter == .all || filter == .free }
    private var showsUnknownSection: Bool { filter == .all }

    private var hasVisibleResults: Bool {
        (showsPaidSection && !filteredPaid.isEmpty) ||
        (showsFreeSection && !filteredFree.isEmpty) ||
        (showsUnknownSection && !filteredUnknown.isEmpty)
    }

    var body: some View {
        List {
            if model.account.signedIn {
                Section {
                    SearchField(placeholder: "Search Purchases", text: $query)
                }
            }
            if !model.account.signedIn {
                signInSection
            } else {
                if let error = model.ownedAppsError {
                    errorSection(error)
                }

                if model.isLoadingOwnedApps && model.ownedApps.isEmpty {
                    loadingSection
                } else if model.ownedAppsLoaded && model.ownedApps.isEmpty {
                    emptySection
                } else if !model.ownedApps.isEmpty {
                    filterSection
                    if model.ownedAppsLoaded && !hasVisibleResults {
                        noResultsSection
                    } else {
                        if showsPaidSection { paidSection }
                        if showsFreeSection { freeSection }
                        if showsUnknownSection { unknownSection }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Purchased")
        .refreshable {
            await model.loadOwnedApps(force: true)
        }
        .onAppear {
            Task { await model.loadOwnedApps() }
        }
        .onChange(of: accountKey) { _ in
            Task { await model.loadOwnedApps() }
        }
        .toolbar {
            if model.account.signedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Group {
                        if model.isLoadingOwnedApps {
                            ProgressView()
                        } else {
                            Button {
                                Task { await model.loadOwnedApps(force: true) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .accessibilityLabel("Reload Purchases")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: jobSheetPresented) {
            JobProgressView()
                .environmentObject(model)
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

    private func filtered(_ apps: [OwnedApp]) -> [OwnedApp] {
        let text = trimmedQuery
        guard !text.isEmpty else { return apps }
        return apps.filter {
            $0.name.localizedCaseInsensitiveContains(text) ||
            $0.bundleID.localizedCaseInsensitiveContains(text)
        }
    }

    private var filterSection: some View {
        Section {
            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - States

    private var signInSection: some View {
        Group {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                    Text("Sign In to View Purchases")
                        .font(.headline)
                    Text("Free and paid apps from this Apple ID.")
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

    private var loadingSection: some View {
        Section {
            HStack {
                Spacer()
                ProgressView("Loading Purchases…")
                Spacer()
            }
            .padding(.vertical, 28)
        }
    }

    private func errorSection(_ error: String) -> some View {
        Section {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
            Button {
                Task { await model.loadOwnedApps(force: true) }
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
        } header: {
            Text("Purchased Apps")
        }
    }

    private var emptySection: some View {
        Section {
            EmptyStateView(
                icon: "shippingbox",
                title: "No Purchased Apps",
                message: "Apps purchased with this Apple ID will appear here.",
                actionTitle: "Reload",
                action: { Task { await model.loadOwnedApps(force: true) } }
            )
        }
    }

    private var noResultsSection: some View {
        Section {
            if trimmedQuery.isEmpty {
                switch filter {
                case .paid:
                    EmptyStateView(
                        icon: "creditcard",
                        title: "No Paid Apps",
                        message: "No paid apps found."
                    )
                case .free:
                    EmptyStateView(
                        icon: "gift",
                        title: "No Free Apps",
                        message: "No free apps found."
                    )
                case .all:
                    EmptyStateView(
                        icon: "shippingbox",
                        title: "No Purchased Apps",
                        message: "Apps purchased with this Apple ID will appear here."
                    )
                }
            } else {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "No Results",
                    message: "No purchased apps match “\(trimmedQuery)”."
                )
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var freeSection: some View {
        if !filteredFree.isEmpty {
            Section {
                ForEach(filteredFree) { app in
                    OwnedAppRow(
                        app: app,
                        mode: rowMode,
                        onDecrypt: { Task { await model.beginAppStoreJob(app.asStoreApp) } },
                        onVersions: { versionApp = app.asStoreApp },
                        onSetup: { model.selectedTab = .setup }
                    )
                }
            } header: {
                Text("Free Apps (\(filteredFree.count))")
            } footer: {
                Text("Apps obtained for free.")
            }
        }
    }

    @ViewBuilder
    private var paidSection: some View {
        if !filteredPaid.isEmpty {
            Section {
                ForEach(filteredPaid) { app in
                    OwnedAppRow(
                        app: app,
                        mode: rowMode,
                        onDecrypt: { Task { await model.beginAppStoreJob(app.asStoreApp) } },
                        onVersions: { versionApp = app.asStoreApp },
                        onSetup: { model.selectedTab = .setup }
                    )
                }
            } header: {
                Text("Paid Apps (\(filteredPaid.count))")
            } footer: {
                Text("Apps you paid for.")
            }
        }
    }

    @ViewBuilder
    private var unknownSection: some View {
        if !filteredUnknown.isEmpty {
            Section {
                ForEach(filteredUnknown) { app in
                    OwnedAppRow(
                        app: app,
                        mode: rowMode,
                        onDecrypt: { Task { await model.beginAppStoreJob(app.asStoreApp) } },
                        onVersions: { versionApp = app.asStoreApp },
                        onSetup: { model.selectedTab = .setup }
                    )
                }
            } header: {
                Text("Price Unavailable (\(filteredUnknown.count))")
            } footer: {
                Text("No current App Store price.")
            }
        }
    }
}

struct OwnedAppRow: View {
    let app: OwnedApp
    let mode: StoreAppRow.Mode
    let onDecrypt: () -> Void
    let onVersions: () -> Void
    let onSetup: () -> Void

    var body: some View {
        HStack(spacing: 12) {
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
                } else if app.isHistorical {
                    Text("Historical purchase")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 8)

            switch mode {
            case .ready:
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
