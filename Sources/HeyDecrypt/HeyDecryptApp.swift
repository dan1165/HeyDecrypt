import SwiftUI

@main
struct HeyDecryptApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var appUpdate = AppUpdateManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(model)
                .environmentObject(appUpdate)
                .environmentObject(model.testFlight)
                .environmentObject(model.backgroundJobs)
                .onChange(of: scenePhase) { phase in
                    model.scenePhaseChanged(phase)
                    if phase == .active {
                        Task { await model.refresh() }
                    }
                }
                .onOpenURL { _ in
                    model.scanSharedInbox()
                }
        }
    }
}
