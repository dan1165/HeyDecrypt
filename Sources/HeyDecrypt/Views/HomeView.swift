import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: AppModel

    private var jobSheetPresented: Binding<Bool> {
        Binding(
            get: { model.activeJobID != nil },
            set: { if !$0 { model.dismissActiveJob() } }
        )
    }

    var body: some View {
        List {
            engineSection
            appleIDSection
            decryptSection

            if let job = model.activeJob, job.isActive {
                activeJobSection(job)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("HeyDecrypt")
        .refreshable {
            await model.refresh()
        }
        .sheet(isPresented: jobSheetPresented) {
            JobProgressView()
                .environmentObject(model)
        }
    }

    // MARK: - On-device engine

    @ViewBuilder
    private var engineSection: some View {
        Section {
            LabeledContent("Staging") {
                if model.isResolvingStaging {
                    ProgressView()
                } else {
                    Text(model.staging?.mode.title ?? "Checking…")
                }
            }

            if let staging = model.staging {
                LabeledContent("Staging Status") {
                    Text(staging.available ? "Ready" : "Unavailable")
                        .foregroundStyle(staging.available ? .green : .orange)
                }

                if !staging.available {
                    Label(staging.detail, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if staging.mode == .bundle {
                    Text("Using app bundle fallback. Check Setup for details.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else if !model.isResolvingStaging {
                Text("Staging not resolved.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Apple ID

    @ViewBuilder
    private var appleIDSection: some View {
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
                    Label("Sign In with Apple ID", systemImage: "person.crop.circle.badge.plus")
                }
            }
        } header: {
            Text("Apple ID")
        } footer: {
            Text("Sign in with the Apple ID used in the App Store on this iPhone.")
        }
    }

    // MARK: - Decrypt from Files

    @ViewBuilder
    private var decryptSection: some View {
        Section {
            if model.isImporting {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Copying IPA…")
                        Spacer()
                        Text("\(Int(model.importProgress * 100))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: model.importProgress)
                }
            } else {
                Button {
                    DocumentPickerPresenter.shared.presentIPAPicker { url in
                        guard let url else { return }
                        Task { await model.importIPA(from: url) }
                    }
                } label: {
                    Label("Choose IPA from Files", systemImage: "doc.badge.plus")
                }
                .disabled(model.isProcessingJob || !model.stagingAvailable)

                if model.isProcessingJob {
                    Label("A decryption job is currently running.", systemImage: "hourglass")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !model.stagingAvailable {
                    Label("FairPlay staging is unavailable. Open Setup to fix it.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Decrypt an IPA")
        } footer: {
            Text("Select encrypted IPA files. FairPlay will be removed. No login needed.")
        }
    }

    // MARK: - Active job

    private func activeJobSection(_ job: Job) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(job.title)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(job.progress * 100))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: job.progress)
                if let message = job.message, !message.isEmpty {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        } header: {
            Text("In Progress")
        }
    }
}
