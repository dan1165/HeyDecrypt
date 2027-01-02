import ActivityKit
import Combine
import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// Keeps the active decryption job alive briefly after backgrounding, shows a
/// Live Activity on iOS 16.1+, and sends a completion notification only while
/// the app is in the background.
@MainActor
final class BackgroundJobManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var notifyOnFinish: Bool {
        didSet { UserDefaults.standard.set(notifyOnFinish, forKey: Self.notifyKey) }
    }
    @Published var liveActivitiesEnabled: Bool {
        didSet {
            UserDefaults.standard.set(liveActivitiesEnabled, forKey: Self.liveActivityKey)
            if !liveActivitiesEnabled {
                endLiveActivity(immediately: true)
            }
        }
    }
    @Published private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var liveActivitiesAvailable = false

    var log: ((String) -> Void)?

    private static let notifyKey = "heydecrypt.background.notifyOnFinish"
    private static let liveActivityKey = "heydecrypt.background.liveActivities"

    private var currentJob: Job?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var isInBackground = false
    private var lastLiveProgress = -1.0
    private var lastLiveStage = ""
    private var lastLiveUpdate = Date.distantPast

    override init() {
        let defaults = UserDefaults.standard
        notifyOnFinish = defaults.object(forKey: Self.notifyKey) as? Bool ?? true
        liveActivitiesEnabled = defaults.object(forKey: Self.liveActivityKey) as? Bool ?? true
        super.init()
        UNUserNotificationCenter.current().delegate = self
        refreshAvailability()
    }

    var supportsLiveActivities: Bool {
        if #available(iOS 16.1, *) { return true }
        return false
    }

    func refreshAvailability() {
        if #available(iOS 16.1, *) {
            liveActivitiesAvailable = ActivityAuthorizationInfo().areActivitiesEnabled
        } else {
            liveActivitiesAvailable = false
        }
    }

    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus
    }

    func requestNotificationAuthorizationIfNeeded() async {
        await refreshNotificationStatus()
        guard notifyOnFinish else { return }
        guard notificationStatus == .notDetermined else { return }
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            notificationStatus = granted ? .authorized : .denied
            log?("Background notifications \(granted ? "enabled" : "denied")")
        } catch {
            log?("Background notification permission failed: \(error.localizedDescription)")
        }
    }

    func jobDidStart(_ job: Job) {
        currentJob = job
        Task { await requestNotificationAuthorizationIfNeeded() }
        if liveActivitiesEnabled, supportsLiveActivities {
            startOrUpdateLiveActivity(job, force: true)
        }
    }

    func jobDidUpdate(_ job: Job) {
        guard currentJob?.id == job.id else { return }
        currentJob = job
        if liveActivitiesEnabled, supportsLiveActivities {
            startOrUpdateLiveActivity(job, force: false)
        }
    }

    func jobDidPause(_ job: Job) {
        currentJob = job
        endLiveActivity(immediately: true)
        endBackgroundTask()
    }

    func jobDidFinish(_ job: Job) {
        currentJob = job
        if liveActivitiesEnabled, supportsLiveActivities {
            updateLiveActivityFinal(job)
        }
        if isInBackground, notifyOnFinish {
            sendCompletionNotification(for: job)
        }
        endBackgroundTask()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            isInBackground = true
            guard currentJob?.isActive == true else { return }
            beginBackgroundTask()
            if liveActivitiesEnabled, supportsLiveActivities {
                if let job = currentJob {
                    startOrUpdateLiveActivity(job, force: true)
                }
            }
        case .active:
            isInBackground = false
            endBackgroundTask()
            endLiveActivity(immediately: true)
            refreshAvailability()
        default:
            break
        }
    }

    // MARK: - Background execution

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "HeyDecryptDecryption") { [weak self] in
            Task { @MainActor in
                self?.log?("Background time expired; the active job may pause until HeyDecrypt is reopened")
                self?.endBackgroundTask()
            }
        }
        if backgroundTaskID != .invalid {
            log?("Started background task for active job")
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    // MARK: - Notification

    private nonisolated func sendCompletionNotification(for job: Job) {
        let content = UNMutableNotificationContent()
        if job.isDone {
            content.title = "Decryption Complete"
            content.body = "\(job.title) is ready in HeyDecrypt → Files."
        } else if job.isFailed {
            content.title = "Decryption Failed"
            content.body = job.error?.message ?? job.message ?? "The job could not be completed."
        } else {
            content.title = "Decryption Canceled"
            content.body = job.message ?? "The job was canceled."
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: "heydecrypt.job.\(job.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // The completion notification is only for background delivery.
        completionHandler([])
    }

    // MARK: - Live Activity

    private func state(for job: Job) -> JobActivityAttributes.ContentState {
        let stage: String
        switch job.stage {
        case "downloading": stage = job.type == "testflight" ? "Downloading from TestFlight" : "Downloading from App Store"
        case "decrypting": stage = "Removing FairPlay"
        case "saving": stage = "Repacking IPA"
        case "done": stage = "Decrypted"
        case "failed": stage = "Failed"
        case "canceled": stage = "Canceled"
        default: stage = "Starting"
        }
        return JobActivityAttributes.ContentState(
            title: job.title,
            stage: stage,
            message: job.message,
            progress: min(1, max(0, job.progress)),
            downloadedBytes: job.downloadedBytes,
            totalBytes: job.totalBytes,
            speed: job.downloadSpeed,
            etaSeconds: job.etaSeconds,
            isFinished: job.isTerminal,
            isFailed: job.isFailed
        )
    }

    private func startOrUpdateLiveActivity(_ job: Job, force: Bool) {
        guard #available(iOS 16.1, *) else { return }
        guard liveActivitiesEnabled, liveActivitiesAvailable else { return }
        let now = Date()
        if !force,
           abs(job.progress - lastLiveProgress) < 0.02,
           job.stage == lastLiveStage,
           now.timeIntervalSince(lastLiveUpdate) < 0.8 {
            return
        }
        lastLiveProgress = job.progress
        lastLiveStage = job.stage
        lastLiveUpdate = now
        let newState = state(for: job)
        if let existing = Activity<JobActivityAttributes>.activities.first(where: { $0.attributes.jobID == job.id }) {
            Task { await existing.update(using: newState) }
            return
        }
        for other in Activity<JobActivityAttributes>.activities {
            Task { await other.end(using: nil, dismissalPolicy: .immediate) }
        }
        do {
            let attributes = JobActivityAttributes(jobID: job.id)
            let activity = try Activity.request(attributes: attributes, contentState: newState, pushType: nil)
            log?("Started Live Activity \(activity.id)")
        } catch {
            log?("Live Activity unavailable: \(error.localizedDescription)")
        }
    }

    private func updateLiveActivityFinal(_ job: Job) {
        guard #available(iOS 16.1, *) else { return }
        let finalState = state(for: job)
        for activity in Activity<JobActivityAttributes>.activities where activity.attributes.jobID == job.id {
            Task {
                await activity.end(using: finalState, dismissalPolicy: .after(Date().addingTimeInterval(5)))
            }
        }
    }

    private func endLiveActivity(immediately: Bool) {
        guard #available(iOS 16.1, *) else { return }
        let policy: ActivityUIDismissalPolicy = immediately ? .immediate : .default
        for activity in Activity<JobActivityAttributes>.activities {
            Task { await activity.end(using: nil, dismissalPolicy: policy) }
        }
    }
}
