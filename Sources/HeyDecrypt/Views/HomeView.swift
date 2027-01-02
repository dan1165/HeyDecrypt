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
            if !model.pendingQueueJobs.isEmpty {
                queueSection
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

    // MARK: - Queue

    private var queueSection: some View {
        Section {
            ForEach(model.pendingQueueJobs) { job in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(job.title)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(job.isPaused ? "Paused" : "Queued")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if job.isPaused, let message = job.message, !message.isEmpty {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 12) {
                        if job.isPaused {
                            Button {
                                model.resumeJob(job.id)
                            } label: {
                                Label("Resume", systemImage: "play.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Button(role: .destructive) {
                            model.cancelQueuedJob(job.id)
                        } label: {
                            Label("Remove", systemImage: "xmark.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Paused & Queued Jobs (\(model.pendingQueueJobs.count))")
        } footer: {
            Text("Jobs interrupted by closing the app are paused here. Tap Resume to continue from saved progress.")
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
                Button {
                    model.pauseActiveJob()
                } label: {
                    Label("Pause Job", systemImage: "pause.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } header: {
            Text("In Progress")
        }
    }
}
