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
        } footer: {
            Text("Choose an encrypted IPA, or decrypt from the App Store tab.")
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
