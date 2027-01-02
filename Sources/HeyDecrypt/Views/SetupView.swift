import SwiftUI
import UIKit

struct SetupView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appUpdate: AppUpdateManager
    @EnvironmentObject private var backgroundJobs: BackgroundJobManager
    @State private var showResetConfirmation = false

    var body: some View {
        List {
            stagingSection
            accountSection
            updatesSection
            backgroundSection
            aboutSection
            maintenanceSection
            creditsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Setup")
        .confirmationDialog("Reset Store State?", isPresented: $showResetConfirmation) {
            Button("Reset & Sign Out", role: .destructive) {
                model.resetStoreEngineState()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears HeyDecrypt's saved Apple ID session. Your App Store sign-in and decrypted files are not affected.")
        }
    }

    // MARK: - Staging

    @ViewBuilder
    private var stagingSection: some View {
        Section {
            LabeledContent("Mode") {
                if model.isResolvingStaging {
                    ProgressView()
                } else {
                    Text(model.staging?.mode.title ?? "Checking…")
                }
            }

            if let staging = model.staging {
                LabeledContent("Status") {
                    Text(staging.available ? "Ready" : "Unavailable")
                        .foregroundStyle(staging.available ? .green : .orange)
                }

                if staging.available {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Location")
                        Text(staging.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                if !staging.identifier.isEmpty {
                    LabeledContent("Identifier") {
                        Text(staging.identifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                    }
                }

                if !staging.available {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(staging.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Button {
                Task { await model.resolveStaging() }
            } label: {
                Label("Rescan Staging", systemImage: "arrow.clockwise")
            }
            .disabled(model.isResolvingStaging || model.isProcessingJob)
        } header: {
            Text("FairPlay Staging")
        } footer: {
            Text("Supported on iOS 16.0–27.3 RC. FairPlay needs App Group staging; hotd0g handles free-signed builds.")
        }
    }

    // MARK: - Account

    @ViewBuilder
    private var accountSection: some View {
        Section {
            if model.account.signedIn {
                LabeledContent("Name", value: model.account.displayName)
                if let email = model.account.email {
                    LabeledContent("Apple ID", value: email)
                }
                Button("Sign Out", role: .destructive) {
                    Task { await model.logoutAppleID() }
                }
            } else {
                Button {
                    model.showAppleIDSheet = true
                } label: {
                    Label("Sign In with Apple ID", systemImage: "person.badge.key")
                }
            }
        } header: {
            Text("Apple ID")
        } footer: {
            Text("Use the same Apple ID signed into the App Store on this iPhone.")
        }
    }

    // MARK: - App Update

    private var updatesSection: some View {
        Section {
            Button {
                Task { await appUpdate.check() }
            } label: {
                HStack(spacing: 8) {
                    if appUpdate.isWorking {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    Text(appUpdate.isWorking ? "Checking for Update…" : "Check for App Update")
                }
            }
            .disabled(appUpdate.isWorking)

            if appUpdate.phase != .idle && !appUpdate.isWorking {
                Label(appUpdate.phase.statusText, systemImage: statusIcon(appUpdate.phase))
                    .font(.footnote)
                    .foregroundStyle(statusColor(appUpdate.phase))
            }

            if case .updateAvailable = appUpdate.phase {
                Link(destination: appUpdate.releasePageURL ?? AppUpdateManager.releasesPageURL) {
                    Label("Open GitHub Release", systemImage: "arrow.up.right.square")
                }

                if !appUpdate.releaseNotes.isEmpty {
                    DisclosureGroup("Release Notes \(appUpdate.latestVersion)") {
                        MarkdownChangelogView(markdown: String(appUpdate.releaseNotes.prefix(8000)))
                            .padding(.vertical, 4)
                    }
                }
            }
        } header: {
            Text("App Update")
        } footer: {
            Text("Checks GitHub for updates at launch.")
        }
    }

    // MARK: - Background Jobs

    private var backgroundSection: some View {
        Section {
            Toggle("Notify When Job Finishes", isOn: $backgroundJobs.notifyOnFinish)
                .onChange(of: backgroundJobs.notifyOnFinish) { enabled in
                    if enabled {
                        Task { await backgroundJobs.requestNotificationAuthorizationIfNeeded() }
                    }
                }

            if backgroundJobs.supportsLiveActivities {
                Toggle("Live Activities", isOn: $backgroundJobs.liveActivitiesEnabled)
                    .disabled(!backgroundJobs.liveActivitiesAvailable)
                if !backgroundJobs.liveActivitiesAvailable {
                    Text("Live Activities are disabled in iOS Settings.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if backgroundJobs.notifyOnFinish, backgroundJobs.notificationStatus == .denied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("Open Notification Settings", systemImage: "bell.badge")
                }
            }
        } header: {
            Text("Background Jobs")
        } footer: {
            if backgroundJobs.supportsLiveActivities {
                Text("Live Activities show progress on the Lock Screen and Dynamic Island while HeyDecrypt runs in the background. Completion notifications are only sent when the app is in the background. Long jobs may pause if iOS ends background time.")
            } else {
                Text("This iPhone uses background completion notifications; Live Activities require iOS 16.1 or later. Notifications are only sent when the app is in the background. Long jobs may pause if iOS ends background time.")
            }
        }
    }

    private func statusIcon(_ phase: AppUpdatePhase) -> String {
        switch phase {
        case .upToDate: return "checkmark.circle.fill"
        case .updateAvailable: return "arrow.down.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "arrow.down.circle"
        }
    }

    private func statusColor(_ phase: AppUpdatePhase) -> Color {
        switch phase {
        case .upToDate: return .green
        case .updateAvailable: return .accentColor
        case .failed: return .red
        case .checking, .idle: return .secondary
        }
    }

    // MARK: - About

    private static let repositoryURL = URL(string: "https://github.com/dan1165/HeyDecrypt")!
    private static let licenseURL = URL(string: "https://github.com/dan1165/HeyDecrypt/blob/main/LICENSE")!
    private static let noticesURL = URL(string: "https://github.com/dan1165/HeyDecrypt/blob/main/THIRD_PARTY_NOTICES.md")!

    private var aboutSection: some View {
        Section {
            LabeledContent("Version") {
                Text("\(appUpdate.currentVersion) (\(appUpdate.currentBuild))")
                    .monospacedDigit()
            }
            LabeledContent("Bundle ID") {
                Text(Bundle.main.bundleIdentifier ?? "com.dan1165.heydecrypt")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Link(destination: Self.repositoryURL) {
                Label("GitHub Repository", systemImage: "link")
            }
            Link(destination: Self.licenseURL) {
                Label("License (GPL-3.0-or-later)", systemImage: "doc.text")
            }
            Link(destination: Self.noticesURL) {
                Label("Third-Party Notices", systemImage: "doc.text.magnifyingglass")
            }
        } header: {
            Text("About")
        }
    }

    // MARK: - Maintenance

    private var maintenanceSection: some View {
        Section {
            NavigationLink {
                DiagnosticsView()
            } label: {
                Label("Diagnostics Log", systemImage: "doc.text.magnifyingglass")
            }

            Button(role: .destructive) {
                showResetConfirmation = true
            } label: {
                Label("Reset Store State", systemImage: "trash")
            }
            .disabled(model.isProcessingJob)
        } header: {
            Text("Maintenance")
        }
    }

    // MARK: - Credits

    private var creditsSection: some View {
        Section("Credits") {
            Text("iPadn / FairPlayCore & TestFlight helpers (GPL-2.0-or-later). AppleAuth (MIT). hotd0g (GPL-3.0). ipatool (MIT). Unicorn TCI (GPL-2.0). ZIPFoundation (MIT). TrollDecrypt (inspiration).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            Section {
                if model.diagnostics.isEmpty {
                    Text("No diagnostics yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(model.diagnostics.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            } header: {
                HStack {
                    Text("Log")
                    Spacer()
                    Button("Copy") {
                        UIPasteboard.general.string = model.diagnosticsText
                    }
                    .font(.caption)
                    .textCase(nil)
                    .disabled(model.diagnostics.isEmpty)
                }
            } footer: {
                Text("Emails, passwords, tokens and account identifiers are redacted from logs.")
            }

            Section {
                ShareLink(item: model.diagnosticsText) {
                    Label("Share Log", systemImage: "square.and.arrow.up")
                }
                .disabled(model.diagnostics.isEmpty)

                Button {
                    Task { await model.resolveStaging() }
                } label: {
                    Label("Rescan Staging", systemImage: "arrow.clockwise")
                }
                .disabled(model.isResolvingStaging || model.isProcessingJob)

                Button(role: .destructive) {
                    model.clearDiagnostics()
                } label: {
                    Label("Clear Diagnostics", systemImage: "trash")
                }
                .disabled(model.diagnostics.isEmpty)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}
