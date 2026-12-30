import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appUpdate: AppUpdateManager

    var body: some View {
        TabView(selection: $model.selectedTab) {
            NavigationStack {
                HomeView()
            }
            .tabItem {
                Label("Home", systemImage: "house")
            }
            .tag(AppTab.home)

            NavigationStack {
                AppStoreView()
            }
            .tabItem {
                Label("App Store", systemImage: "bag")
            }
            .tag(AppTab.store)

            NavigationStack {
                PurchasedView()
            }
            .tabItem {
                Label("Purchased", systemImage: "arrow.down.circle")
            }
            .tag(AppTab.purchased)

            NavigationStack {
                LibraryView()
            }
            .tabItem {
                Label("Files", systemImage: "folder")
            }
            .tag(AppTab.files)

            NavigationStack {
                SetupView()
            }
            .tabItem {
                Label("Setup", systemImage: "gearshape")
            }
            .tag(AppTab.setup)
        }
        .task {
            await model.bootstrap()
            await appUpdate.check(silent: true)
        }
        .sheet(isPresented: $model.showAppleIDSheet) {
            AppleIDSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: Binding(
            get: { appUpdate.showUpdatePopup },
            set: { isPresented in
                if !isPresented { appUpdate.dismissUpdatePopup() }
            }
        )) {
            UpdateAvailableView()
                .environmentObject(appUpdate)
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { model.errorBanner != nil },
            set: { if !$0 { model.errorBanner = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorBanner = nil }
        } message: {
            Text(model.errorBanner ?? "")
        }
    }
}
