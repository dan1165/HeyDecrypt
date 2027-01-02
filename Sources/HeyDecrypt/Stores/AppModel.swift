import CryptoKit
import Foundation
import SwiftUI
import UIKit

enum AppTab: Hashable {
    case home
    case store
    case purchased
    case files
    case setup
}

/// Thread-safe cancellation flag shared with background decryption work.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

@MainActor
final class AppModel: ObservableObject {
    // Navigation
    @Published var selectedTab: AppTab = .home
    @Published var showAppleIDSheet = false

    // On-device engine
    @Published var account: StoreAccount = .signedOut
    @Published var storeRegion: String
    @Published var staging: StagingInfo?
    @Published var isResolvingStaging = false
    @Published var diagnostics: [String] = []

    // Jobs
    @Published var jobs: [Job] = []
    @Published var activeJobID: String?
    @Published var completedByJobID: [String: LibraryItem] = [:]
    @Published var isProcessingJob = false

    // Import
    @Published var isImporting = false
    @Published var importProgress: Double = 0

    // Library
    @Published var library: [LibraryItem] = []

    // Purchased apps
    @Published var ownedApps: [OwnedApp] = []
    @Published private(set) var ownedAppIDs: Set<Int64> = []
    @Published var isLoadingOwnedApps = false
    @Published var ownedAppsError: String?
    @Published var ownedAppsLoaded = false

    // Search
    @Published var searchResults: [StoreApp] = []
    @Published var isSearching = false
    @Published var searchError: String?
    @Published var lastSearchTerm = ""

    // Top charts
    @Published var chartKind: StoreChartKind = .free
    @Published private(set) var chartApps: [StoreApp] = []
    @Published private(set) var isLoadingChart = false
    @Published private(set) var chartError: String?

    // Errors
    @Published var errorBanner: String?

    let testFlight = TestFlightManager()
    let backgroundJobs = BackgroundJobManager()
    private let bridge = StoreBridge.shared
    private var searchGeneration = 0
    private var ownedAppsGeneration = 0
    private var accountGeneration = 0
    private var isAuthenticating = false
    private var didBootstrap = false
    private var cancelFlags: [String: CancelFlag] = [:]
    private var activeTask: Task<Void, Never>?
    private var pauseRequested: Set<String> = []
    private var nextQueueOrder = 1
    private var jobsSaveTask: Task<Void, Never>?

    private struct PersistedJobsFile: Codable {
        let jobs: [Job]
        let nextQueueOrder: Int?
    }

    private struct DownloadTracker {
        var lastBytes: Int64 = 0
        var lastTime = Date()
        var speed: Double = 0
    }
    private var testFlightDownloadTrackers: [String: DownloadTracker] = [:]
    private static let storeRegionKey = "heydecrypt.storeRegion"

    private struct OwnedAppsCacheFile: Codable {
        let version: Int?
        let email: String?
        let updated: Date
        let apps: [OwnedApp]
    }

    private struct CommerceCacheFile: Codable {
        let email: String?
        let updated: Date
        let result: CommerceHistoryResult
    }

    private struct MetadataCacheFile: Codable {
        let version: Int?
        let updated: Date
        let items: [String: PriceLookup.Price]
    }

    private struct ChartCacheFile: Codable {
        let version: Int?
        let updated: Date
        let apps: [StoreApp]
    }

    private var memoryCommerce: (email: String, updated: Date, result: CommerceHistoryResult)?
    private var memoryMetadata: [String: (updated: Date, items: [String: PriceLookup.Price])] = [:]
    private var memoryCharts: [String: (updated: Date, apps: [StoreApp])] = [:]
    private var ownedAppsFromCache = false
    private var currentChartKey = ""

    private static let ownedCacheTTL: TimeInterval = 6 * 3600
    private static let commerceCacheTTL: TimeInterval = 6 * 3600
    private static let metadataCacheTTL: TimeInterval = 6 * 3600
    private static let chartCacheTTL: TimeInterval = 30 * 60

    private var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("HeyDecryptCache", isDirectory: true)
    }

    private func ensureCacheDirectory() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    init() {
        let savedRegion = UserDefaults.standard.string(forKey: Self.storeRegionKey).flatMap(StoreRegion.normalize)
        let deviceRegion = Locale.current.region?.identifier.uppercased() ?? "US"
        storeRegion = savedRegion ?? StoreRegion.normalize(deviceRegion) ?? "US"
        library = LibraryStore.scan()
        testFlight.logHandler = { [weak self] line in
            self?.appendDiagnostic("[TestFlight] \(line)")
        }
        backgroundJobs.log = { [weak self] line in
            self?.appendDiagnostic("[Background] \(line)")
        }
        loadPersistedJobs()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        backgroundJobs.scenePhaseChanged(phase)
        if phase == .background {
            saveJobsNow()
        } else if phase == .active {
            scanSharedInbox()
        }
    }

    // MARK: - Lifecycle

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        appendDiagnostic("HeyDecrypt \(version) (\(build)) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
        refreshLibrary()
        await resolveStaging()
        await refreshAccount()
        if account.signedIn {
            loadCachedOwnedApps()
            Task { [weak self] in
                await self?.loadOwnedApps(force: true, bypassCache: false)
            }
            Task { [weak self] in
                await self?.loadChart(force: false)
            }
        }
        Task { [weak self] in
            await self?.testFlight.warmUp()
        }
        scanSharedInbox()
    }

    func scanSharedInbox() {
        guard staging?.available == true, let inbox = SharedInbox.inboxURL() else { return }
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: inbox,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for entry in entries {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let files = isDirectory
                ? ((try? manager.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                : [entry]
            for file in files where file.pathExtension.lowercased() == "ipa" {
                try? manager.createDirectory(at: ImportFileStore.importsDirectory, withIntermediateDirectories: true)
                var destination = ImportFileStore.importsDirectory.appendingPathComponent(file.lastPathComponent)
                if manager.fileExists(atPath: destination.path) {
                    let base = file.deletingPathExtension().lastPathComponent
                    destination = ImportFileStore.importsDirectory.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(8)).ipa")
                }
                do {
                    try manager.moveItem(at: file, to: destination)
                    appendDiagnostic("Received shared IPA: \(destination.lastPathComponent)")
                    Task { [weak self] in await self?.importIPA(from: destination) }
                } catch {
                    appendDiagnostic("Shared IPA import failed: \(error.localizedDescription)")
                }
            }
            if isDirectory { try? manager.removeItem(at: entry) }
        }
    }

    func refresh() async {
        refreshLibrary()
        guard !isProcessingJob else { return }
        await refreshAccount()
        startNextQueuedJobIfNeeded()
    }

    func resumeQueueIfPossible() {
        startNextQueuedJobIfNeeded()
    }

    func resolveStaging() async {
        guard !isResolvingStaging else { return }
        isResolvingStaging = true
        appendDiagnostic("Resolving FairPlay staging path…")
        let info = await Task.detached(priority: .userInitiated) { StagingResolver.resolve() }.value
        staging = info
        isResolvingStaging = false
        for line in info.logs { appendDiagnostic(line) }
        appendDiagnostic("Staging result: \(info.mode.title) — \(info.available ? info.path : info.detail)")
        if let root = info.rootURL {
            await Task.detached(priority: .utility) { StandaloneDecryptor.cleanupStale(under: root) }.value
        }
    }

    var stagingAvailable: Bool { staging?.available == true }

    // MARK: - Apple ID

    func refreshAccount() async {
        // A sign-in request owns the account state while it is in flight.
        guard !isAuthenticating else { return }
        let generation = accountGeneration
        do {
            let refreshed = try await bridge.accountInfo()
            guard generation == accountGeneration, !isAuthenticating else { return }
            if account.signedIn && (!refreshed.signedIn || account.email != refreshed.email) {
                appendDiagnostic(refreshed.signedIn ? "Account refresh: Apple ID changed" : "Account refresh: session is no longer signed in")
                clearOwnedApps()
            }
            account = refreshed
        } catch {
            guard generation == accountGeneration, !isAuthenticating else { return }
            appendDiagnostic("Account check failed: \(error.heyDisplayMessage)")
            // Keep a successfully signed-in account on transient engine/network
            // failures instead of dropping the user back to the login screen.
        }
    }

    func login(email: String, password: String, code: String?) async throws -> AuthResult {
        isAuthenticating = true
        accountGeneration += 1
        let generation = accountGeneration
        defer { isAuthenticating = false }
        do {
            let result = try await bridge.login(email: email, password: password, code: code)
            if result.isAuthenticated, let account = result.account {
                clearOwnedApps()
                guard generation == accountGeneration else { return result }
                self.account = account
                appendDiagnostic("Signed in as \(account.email ?? "Apple ID")")
                loadCachedOwnedApps()
                Task { [weak self] in
                    await self?.loadOwnedApps(force: true, bypassCache: false)
                }
                Task { [weak self] in
                    await self?.loadChart(force: false)
                }
                startNextQueuedJobIfNeeded()
            } else if result.requiresTwoFactor {
                appendDiagnostic("Apple ID sign-in requires a 2FA code")
            }
            return result
        } catch {
            appendDiagnostic("Apple ID sign-in failed: \(error.heyDisplayMessage)")
            if let api = error as? APIErrorEnvelope, let raw = api.raw {
                appendDiagnostic("Engine detail: \(raw)")
            }
            throw error
        }
    }

    func logoutAppleID() async {
        accountGeneration += 1
        do {
            try await bridge.logout()
            account = .signedOut
            clearOwnedApps()
            clearSearch()
            chartApps = []
            chartError = nil
            currentChartKey = ""
            appendDiagnostic("Signed out of the local App Store engine")
        } catch {
            errorBanner = error.heyDisplayMessage
        }
    }

    // MARK: - Purchased apps

    var freeOwnedApps: [OwnedApp] {
        ownedApps.filter { $0.isFree }
    }

    var paidOwnedApps: [OwnedApp] {
        ownedApps.filter { $0.isPaid }
    }

    var unknownPriceOwnedApps: [OwnedApp] {
        ownedApps.filter { !$0.isPriceKnown }
    }

    func clearOwnedApps() {
        ownedApps = []
        ownedAppIDs = []
        ownedAppsError = nil
        ownedAppsLoaded = false
        ownedAppsFromCache = false
        isLoadingOwnedApps = false
        ownedAppsGeneration += 1
    }

    // MARK: - Cache helpers

    private func loadCachedOwnedApps() {
        guard let email = account.email else { return }
        let file = cacheDirectory.appendingPathComponent("ownedApps.json")
        guard let data = try? Data(contentsOf: file),
              let cached = try? JSONDecoder().decode(OwnedAppsCacheFile.self, from: data),
              cached.version == 2,
              cached.email == email else { return }
        ownedApps = cached.apps
        ownedAppIDs = Set(cached.apps.map(\.id))
        ownedAppsLoaded = true
        ownedAppsFromCache = true
        appendDiagnostic("Loaded \(cached.apps.count) cached purchased app(s)")
    }

    private func saveOwnedAppsCache() {
        guard let email = account.email else { return }
        ensureCacheDirectory()
        let file = cacheDirectory.appendingPathComponent("ownedApps.json")
        let cached = OwnedAppsCacheFile(version: 2, email: email, updated: Date(), apps: ownedApps)
        guard let data = try? JSONEncoder().encode(cached) else { return }
        try? data.write(to: file, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = file
        try? url.setResourceValues(values)
    }

    private func loadCommerceHistory(email: String, allowStale: Bool) -> CommerceHistoryResult? {
        let now = Date()
        if let memory = memoryCommerce, memory.email == email,
           allowStale || now.timeIntervalSince(memory.updated) < Self.commerceCacheTTL {
            return memory.result
        }
        let file = cacheDirectory.appendingPathComponent("commerceHistory.json")
        guard let data = try? Data(contentsOf: file),
              let cached = try? JSONDecoder().decode(CommerceCacheFile.self, from: data),
              cached.email == email else { return nil }
        if !allowStale, now.timeIntervalSince(cached.updated) >= Self.commerceCacheTTL { return nil }
        memoryCommerce = (email, cached.updated, cached.result)
        return cached.result
    }

    private func saveCommerceHistory(_ result: CommerceHistoryResult, email: String) {
        let updated = Date()
        memoryCommerce = (email, updated, result)
        ensureCacheDirectory()
        let file = cacheDirectory.appendingPathComponent("commerceHistory.json")
        let cached = CommerceCacheFile(email: email, updated: updated, result: result)
        guard let data = try? JSONEncoder().encode(cached) else { return }
        try? data.write(to: file, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = file
        try? url.setResourceValues(values)
    }

    private func cachedMetadataLookup(ids: [Int64], country: String, bypassCache: Bool) async -> [Int64: PriceLookup.Price] {
        guard !ids.isEmpty else { return [:] }
        let country = country.lowercased()
        let now = Date()
        var entry = memoryMetadata[country]
        if entry == nil {
            let file = cacheDirectory.appendingPathComponent("metadata-\(country).json")
            if let data = try? Data(contentsOf: file),
               let cached = try? JSONDecoder().decode(MetadataCacheFile.self, from: data),
               cached.version == 2 {
                entry = (cached.updated, cached.items)
                memoryMetadata[country] = entry
            }
        }
        let cached = entry
        let fresh = cached.map { now.timeIntervalSince($0.updated) < Self.metadataCacheTTL } ?? false
        var result: [Int64: PriceLookup.Price] = [:]
        var fetchIDs: [Int64] = []
        for id in ids {
            if !bypassCache, fresh, let item = cached?.items[String(id)] {
                result[id] = item
            } else {
                fetchIDs.append(id)
            }
        }
        guard !fetchIDs.isEmpty else { return result }

        let fetched = await PriceLookup.lookup(ids: fetchIDs, country: country)
        var merged = cached?.items ?? [:]
        for (id, price) in fetched {
            merged[String(id)] = price
            result[id] = price
        }
        if !bypassCache, let stale = cached?.items {
            for id in fetchIDs where result[id] == nil {
                if let item = stale[String(id)] { result[id] = item }
            }
        }
        if !fetched.isEmpty {
            let updated = Date()
            memoryMetadata[country] = (updated, merged)
            ensureCacheDirectory()
            let file = cacheDirectory.appendingPathComponent("metadata-\(country).json")
            if let data = try? JSONEncoder().encode(MetadataCacheFile(version: 2, updated: updated, items: merged)) {
                try? data.write(to: file, options: .atomic)
            }
        }
        return result
    }

    private func loadChartCache(region: String, kind: StoreChartKind, allowStale: Bool) -> (apps: [StoreApp], fresh: Bool)? {
        let key = "\(region.lowercased())|\(kind.rawValue)"
        let now = Date()
        if let memory = memoryCharts[key] {
            let fresh = now.timeIntervalSince(memory.updated) < Self.chartCacheTTL
            if fresh || allowStale { return (memory.apps, fresh) }
            return nil
        }
        let file = cacheDirectory.appendingPathComponent("chart-\(region.lowercased())-\(kind.rawValue).json")
        guard let data = try? Data(contentsOf: file),
              let cached = try? JSONDecoder().decode(ChartCacheFile.self, from: data),
              cached.version == 2,
              !cached.apps.isEmpty else { return nil }
        memoryCharts[key] = (cached.updated, cached.apps)
        let fresh = now.timeIntervalSince(cached.updated) < Self.chartCacheTTL
        return (fresh || allowStale) ? (cached.apps, fresh) : nil
    }

    private func saveChartCache(_ apps: [StoreApp], region: String, kind: StoreChartKind) {
        guard !apps.isEmpty else { return }
        let key = "\(region.lowercased())|\(kind.rawValue)"
        let updated = Date()
        memoryCharts[key] = (updated, apps)
        ensureCacheDirectory()
        let file = cacheDirectory.appendingPathComponent("chart-\(region.lowercased())-\(kind.rawValue).json")
        if let data = try? JSONEncoder().encode(ChartCacheFile(version: 2, updated: updated, apps: apps)) {
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: - Top charts

    func loadChart(force: Bool = false) async {
        guard account.signedIn else {
            chartApps = []
            chartError = nil
            isLoadingChart = false
            currentChartKey = ""
            return
        }
        let region = storeRegion.lowercased()
        let kind = chartKind
        let key = "\(region)|\(kind.rawValue)"
        if currentChartKey != key {
            currentChartKey = key
            chartApps = []
            chartError = nil
        }
        if !force, let cached = loadChartCache(region: region, kind: kind, allowStale: true) {
            chartApps = cached.apps
            chartError = nil
            if cached.fresh {
                isLoadingChart = false
                return
            }
        }
        isLoadingChart = true
        chartError = nil
        do {
            let apps = try await StoreChartService.fetch(kind, country: region)
            guard key == "\(storeRegion.lowercased())|\(chartKind.rawValue)" else { return }
            chartApps = apps
            saveChartCache(apps, region: region, kind: kind)
        } catch {
            guard key == "\(storeRegion.lowercased())|\(chartKind.rawValue)" else { return }
            if chartApps.isEmpty {
                chartError = error.localizedDescription
            }
        }
        if key == "\(storeRegion.lowercased())|\(chartKind.rawValue)" {
            isLoadingChart = false
        }
    }

    /// Loads the signed-in account's App Store purchases, merges historical apps
    /// from Commerce purchase history, and enriches them with current metadata,
    /// icons and prices for the paid/free split.
    func loadOwnedApps(force: Bool = false, bypassCache: Bool = false) async {
        guard account.signedIn else {
            clearOwnedApps()
            return
        }
        if isLoadingOwnedApps { return }
        if ownedAppsLoaded && !force && !ownedAppsFromCache { return }
        if ownedAppsLoaded && ownedAppsFromCache && !force { return }

        ownedAppsFromCache = false
        ownedAppsGeneration += 1
        let generation = ownedAppsGeneration
        isLoadingOwnedApps = true
        ownedAppsError = nil
        defer {
            if generation == ownedAppsGeneration {
                isLoadingOwnedApps = false
            }
        }

        do {
            let apps = try await bridge.ownedApps()
            guard generation == ownedAppsGeneration else { return }
            ownedAppIDs = Set(apps.map(\.id))

            let email = account.email ?? ""
            let history: CommerceHistoryResult?
            if !bypassCache, let cached = loadCommerceHistory(email: email, allowStale: false) {
                history = cached
                appendDiagnostic("Using cached purchase history (\(cached.items?.count ?? 0) app(s))")
            } else {
                do {
                    let fresh = try await bridge.commercePayments()
                    history = fresh
                    saveCommerceHistory(fresh, email: email)
                } catch {
                    if let stale = loadCommerceHistory(email: email, allowStale: true) {
                        history = stale
                        appendDiagnostic("Purchase history refresh failed, using cached copy")
                    } else {
                        history = nil
                        appendDiagnostic("Purchase history lookup unavailable: \(error.heyDisplayMessage)")
                        if let api = error as? APIErrorEnvelope, let raw = api.raw {
                            appendDiagnostic("Purchase history detail: \(raw)")
                        }
                    }
                }
            }
            guard generation == ownedAppsGeneration else { return }

            var payments: [Int64: PurchasePayment] = [:]
            var historyItems: [CommerceHistoryItem] = []
            if let history {
                for payment in history.apps {
                    payments[payment.id] = payment
                }
                historyItems = history.items ?? []
                appendDiagnostic("Purchase history: \(historyItems.count) app(s), \(payments.count) priced, from \(history.invoices ?? 0) invoice(s)\(history.complete == false ? " (incomplete response)" : "")")
            }

            var combined = apps
            var seenIDs = Set(apps.map(\.id))
            var historicalIDs = Set<Int64>()
            for item in historyItems where item.id > 0 && !seenIDs.contains(item.id) {
                seenIDs.insert(item.id)
                historicalIDs.insert(item.id)
                let rawName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = rawName.isEmpty ? "App \(item.id)" : rawName
                let bundleID = item.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                combined.append(StoreApp(
                    id: item.id,
                    bundleID: bundleID,
                    name: name,
                    version: nil,
                    price: nil,
                    currency: item.currency,
                    iconURL: nil,
                    sizeBytes: nil
                ))
            }
            ownedAppIDs.formUnion(historicalIDs)

            let region = storeRegion.lowercased()
            let allIDs = combined.map(\.id)
            var details = await cachedMetadataLookup(ids: allIDs, country: region, bypassCache: bypassCache)
            let missing = allIDs.filter { details[$0] == nil }
            if !missing.isEmpty, region != "us" {
                let fallback = await cachedMetadataLookup(ids: missing, country: "us", bypassCache: bypassCache)
                details.merge(fallback) { current, _ in current }
            }
            guard generation == ownedAppsGeneration else { return }

            ownedApps = combined.map { app in
                let lookup = details[app.id]
                let bundleID = app.bundleID.isEmpty ? (lookup?.bundleID ?? "") : app.bundleID
                let name = app.name.isEmpty ? (lookup?.name ?? "App \(app.id)") : app.name
                let version = (app.version?.isEmpty == false ? app.version : lookup?.version)
                let iconURL = lookup?.iconURL ?? app.iconURL
                let sizeBytes = lookup?.sizeBytes ?? app.sizeBytes
                let isHistorical = historicalIDs.contains(app.id)

                if let payment = payments[app.id] {
                    return OwnedApp(
                        id: app.id,
                        bundleID: bundleID,
                        name: name,
                        version: version,
                        price: payment.price,
                        currency: payment.currency,
                        iconURL: iconURL,
                        sizeBytes: sizeBytes,
                        source: .purchaseHistory,
                        isHistorical: isHistorical
                    )
                }
                let fallbackPaidPrice = (app.price ?? 0) > 0 ? app.price : nil
                let resolvedPrice = lookup?.amount ?? fallbackPaidPrice
                let currency = resolvedPrice == nil ? nil : (lookup?.currency ?? app.currency)
                return OwnedApp(
                    id: app.id,
                    bundleID: bundleID,
                    name: name,
                    version: version,
                    price: resolvedPrice,
                    currency: currency,
                    iconURL: iconURL,
                    sizeBytes: sizeBytes,
                    source: resolvedPrice == nil ? .unavailable : .storeListing,
                    isHistorical: isHistorical
                )
            }
            ownedAppsLoaded = true
            saveOwnedAppsCache()
            let actualCount = ownedApps.filter { $0.source == .purchaseHistory }.count
            appendDiagnostic("Loaded \(ownedApps.count) purchased app(s): \(freeOwnedApps.count) free, \(paidOwnedApps.count) paid, \(unknownPriceOwnedApps.count) unknown price; \(historicalIDs.count) historical; \(actualCount) from actual purchase history")
        } catch {
            guard generation == ownedAppsGeneration else { return }
            ownedAppsError = error.heyDisplayMessage
            appendDiagnostic("Purchased apps load failed: \(error.heyDisplayMessage)")
            if let api = error as? APIErrorEnvelope, let raw = api.raw {
                appendDiagnostic("Engine detail: \(raw)")
            }
        }
    }

    func setStoreRegion(_ raw: String) {
        guard let normalized = StoreRegion.normalize(raw), normalized != storeRegion else { return }
        storeRegion = normalized
        UserDefaults.standard.set(normalized, forKey: Self.storeRegionKey)
        appendDiagnostic("App Store region set to \(normalized)")
        guard account.signedIn else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.loadOwnedApps(force: true, bypassCache: false)
            await self.loadChart(force: false)
            if !self.lastSearchTerm.isEmpty {
                await self.search(self.lastSearchTerm)
            }
        }
    }

    // MARK: - Search

    func search(_ rawQuery: String) async {
        searchGeneration += 1
        let generation = searchGeneration
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            searchError = nil
            isSearching = false
            lastSearchTerm = ""
            return
        }
        guard account.signedIn else {
            searchResults = []
            searchError = nil
            isSearching = false
            return
        }
        isSearching = true
        searchError = nil
        do {
            let apps = try await StoreSearch.search(query, country: storeRegion)
            guard generation == searchGeneration else { return }
            searchResults = apps
            lastSearchTerm = query
            isSearching = false
            appendDiagnostic("Search \"\(query)\" in \(storeRegion): \(apps.count) result(s)")
        } catch {
            guard generation == searchGeneration else { return }
            searchResults = []
            lastSearchTerm = query
            searchError = error.heyDisplayMessage
            isSearching = false
            appendDiagnostic("Search failed: \(error.localizedDescription)")
        }
    }

    func clearSearch() {
        searchGeneration += 1
        searchResults = []
        searchError = nil
        isSearching = false
        lastSearchTerm = ""
    }

    // MARK: - Jobs

    var activeJob: Job? {
        guard let id = activeJobID else { return nil }
        return jobs.first(where: { $0.id == id })
    }

    var completedItemForActiveJob: LibraryItem? {
        guard let id = activeJobID else { return nil }
        return completedByJobID[id]
    }

    func canStartDecryptForCurrentState() -> Bool {
        account.signedIn && stagingAvailable && !isProcessingJob
    }

    var pendingQueueJobs: [Job] {
        jobs.filter { $0.status == "queued" || $0.status == "paused" }
            .sorted {
                ($0.queueOrder ?? Int.max) < ($1.queueOrder ?? Int.max)
            }
    }

    private func allocateQueueOrder() -> Int {
        defer { nextQueueOrder += 1 }
        return nextQueueOrder
    }

    private var jobsFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("HeyDecryptJobs.json")
    }

    private func loadPersistedJobs() {
        guard let data = try? Data(contentsOf: jobsFileURL),
              let file = try? JSONDecoder().decode(PersistedJobsFile.self, from: data) else { return }
        var loaded = file.jobs
        nextQueueOrder = max(file.nextQueueOrder ?? 1, (loaded.compactMap(\.queueOrder).max() ?? 0) + 1)
        for index in loaded.indices {
            if loaded[index].status == "running" || loaded[index].status == "queued" {
                loaded[index].status = "paused"
                loaded[index].downloadSpeed = nil
                loaded[index].etaSeconds = nil
                loaded[index].message = "Interrupted — tap Resume to continue."
            }
            if loaded[index].status == "paused", loaded[index].queueOrder == nil {
                loaded[index].queueOrder = nextQueueOrder
                nextQueueOrder += 1
            }
        }
        jobs = loaded
        pruneJobs()
        if !jobs.isEmpty {
            appendDiagnostic("Restored \(jobs.count) job(s) from storage")
        }
    }

    private func saveJobsNow() {
        jobsSaveTask?.cancel()
        jobsSaveTask = nil
        let directory = jobsFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = PersistedJobsFile(jobs: jobs, nextQueueOrder: nextQueueOrder)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: jobsFileURL, options: .atomic)
        }
    }

    private func scheduleJobsSave() {
        jobsSaveTask?.cancel()
        jobsSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.saveJobsNow()
        }
    }

    private func pruneJobs() {
        var kept: [Job] = []
        var terminalCount = 0
        for job in jobs {
            if job.isTerminal {
                if terminalCount < 30 {
                    kept.append(job)
                    terminalCount += 1
                }
            } else {
                kept.append(job)
            }
        }
        jobs = kept
    }

    private func startNextQueuedJobIfNeeded() {
        guard !isProcessingJob, activeTask == nil else { return }
        guard let root = staging?.rootURL, staging?.available == true else { return }
        let queue = jobs.filter { $0.status == "queued" }
            .sorted { ($0.queueOrder ?? Int.max) < ($1.queueOrder ?? Int.max) }
        for job in queue {
            switch job.type {
            case "appstore":
                guard account.signedIn else {
                    update(job.id) { $0.message = "Sign in to your Apple ID to continue." }
                    continue
                }
                guard let app = job.storeApp else {
                    failQueuedJob(job.id, message: "This queued App Store job is missing app metadata.")
                    continue
                }
                startAppStoreJob(job, app: app, externalVersionID: job.externalVersionID, title: job.title, stagingRoot: root)
                return
            case "testflight":
                guard testFlight.isLoggedIn else {
                    update(job.id) { $0.message = "Sign in to TestFlight to continue." }
                    continue
                }
                guard let app = job.testFlightApp else {
                    failQueuedJob(job.id, message: "This queued TestFlight job is missing app metadata.")
                    continue
                }
                startTestFlightJob(job, app: app, title: job.title, stagingRoot: root)
                return
            case "import":
                startImportJob(job, title: job.title, stagingRoot: root)
                return
            default:
                failQueuedJob(job.id, message: "Unknown job type.")
            }
        }
    }

    private func failQueuedJob(_ jobID: String, message: String) {
        update(jobID) { job in
            job.status = "failed"
            job.stage = "failed"
            job.message = message
            job.error = APIError(code: "queue_error", message: message, hint: nil)
        }
        appendDiagnostic("Queued job \(jobID) failed: \(message)")
    }

    private func startAppStoreJob(_ job: Job, app: StoreApp, externalVersionID: String?, title: String, stagingRoot: URL) {
        pauseRequested.remove(job.id)
        let flag = CancelFlag()
        cancelFlags[job.id] = flag
        completedByJobID.removeValue(forKey: job.id)
        activeJobID = job.id
        isProcessingJob = true
        if let current = jobs.first(where: { $0.id == job.id }) {
            backgroundJobs.jobDidStart(current)
        }
        appendDiagnostic("Job \(job.id) started: \(title) [\(app.id)] bundle=\(app.bundleID.isEmpty ? "-" : app.bundleID)\(externalVersionID.map { " externalVersion=\($0)" } ?? "")")
        saveJobsNow()
        activeTask = Task { [weak self] in
            await self?.runAppStoreJob(jobID: job.id, app: app, externalVersionID: externalVersionID, title: title, stagingRoot: stagingRoot, flag: flag)
        }
    }

    private func startTestFlightJob(_ job: Job, app: TFBetaApp, title: String, stagingRoot: URL) {
        pauseRequested.remove(job.id)
        let flag = CancelFlag()
        cancelFlags[job.id] = flag
        completedByJobID.removeValue(forKey: job.id)
        activeJobID = job.id
        isProcessingJob = true
        if let current = jobs.first(where: { $0.id == job.id }) {
            backgroundJobs.jobDidStart(current)
        }
        appendDiagnostic("TestFlight job \(job.id) started: \(title) [\(app.id)] bundle=\(app.bundleID.isEmpty ? "-" : app.bundleID) build=\(app.latestVersion ?? "-")")
        saveJobsNow()
        activeTask = Task { [weak self] in
            await self?.runTestFlightJob(jobID: job.id, app: app, title: title, stagingRoot: stagingRoot, flag: flag)
        }
    }

    private func startImportJob(_ job: Job, title: String, stagingRoot: URL) {
        pauseRequested.remove(job.id)
        let flag = CancelFlag()
        cancelFlags[job.id] = flag
        completedByJobID.removeValue(forKey: job.id)
        activeJobID = job.id
        isProcessingJob = true
        if let current = jobs.first(where: { $0.id == job.id }) {
            backgroundJobs.jobDidStart(current)
        }
        appendDiagnostic("Import job \(job.id) started: \(title).ipa")
        saveJobsNow()
        let sourceURL = job.sourcePath.map { URL(fileURLWithPath: $0) }
        activeTask = Task { [weak self] in
            await self?.runImportJob(jobID: job.id, sourceURL: sourceURL, title: title, stagingRoot: stagingRoot, flag: flag)
        }
    }

    private func markJobPaused(_ jobID: String) {
        pauseRequested.remove(jobID)
        activeJobID = nil
        update(jobID) { job in
            job.status = "paused"
            job.downloadSpeed = nil
            job.etaSeconds = nil
            job.message = "Paused."
        }
        if let job = jobs.first(where: { $0.id == jobID }) {
            backgroundJobs.jobDidPause(job)
        }
        appendDiagnostic("Job \(jobID) paused")
        saveJobsNow()
    }

    func pauseActiveJob() {
        guard let id = activeJobID, let job = activeJob, job.isActive else { return }
        pauseRequested.insert(id)
        cancelFlags[id]?.cancel()
        bridge.cancelActiveDownload()
        update(id) { job in
            if job.isActive { job.message = "Pausing…" }
        }
        appendDiagnostic("Pause requested for job \(id)")
    }

    func resumeJob(_ jobID: String) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.isPaused else { return }
        pauseRequested.remove(jobID)
        update(jobID) { job in
            job.status = "queued"
            job.queueOrder = allocateQueueOrder()
            job.error = nil
            job.message = "Queued to resume."
            job.downloadSpeed = nil
            job.etaSeconds = nil
        }
        appendDiagnostic("Job \(jobID) queued to resume")
        saveJobsNow()
        startNextQueuedJobIfNeeded()
    }

    func cancelQueuedJob(_ jobID: String) {
        guard let job = jobs.first(where: { $0.id == jobID }), job.isQueued || job.isPaused else { return }
        pauseRequested.remove(jobID)
        if let root = staging?.rootURL {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("HeyDecryptJob-\(jobID)"))
        }
        update(jobID) { job in
            job.status = "canceled"
            job.stage = "canceled"
            job.message = "Job canceled."
            job.error = nil
            job.downloadSpeed = nil
            job.etaSeconds = nil
        }
        appendDiagnostic("Queued job \(jobID) canceled")
        saveJobsNow()
        startNextQueuedJobIfNeeded()
    }

    func beginTestFlightJob(_ app: TFBetaApp) {
        guard testFlight.isLoggedIn else {
            errorBanner = "Sign in to TestFlight first."
            return
        }
        guard app.isDownloadable else {
            errorBanner = "This TestFlight app has no active build available. It may have expired or been removed."
            return
        }
        guard staging?.available == true else {
            errorBanner = "No FairPlay staging path is available. Open Setup and check the diagnostics."
            selectedTab = .setup
            return
        }
        errorBanner = nil
        let version = app.latestVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = version.isEmpty ? app.name : "\(app.name) \(version)"
        var job = Job.queued(
            type: "testflight",
            title: title,
            bundleID: app.bundleID.isEmpty ? nil : app.bundleID,
            appID: Int64(app.id)
        )
        job.queueOrder = allocateQueueOrder()
        job.testFlightApp = app
        completedByJobID.removeValue(forKey: job.id)
        upsert(job)
        appendDiagnostic("TestFlight job \(job.id) queued: \(title) [\(app.id)]")
        saveJobsNow()
        startNextQueuedJobIfNeeded()
    }

    private func applyTestFlightDownloadProgress(
        jobID: String,
        fraction: Double,
        done: Int64?,
        total: Int64?,
        message: String
    ) {
        let progress = min(0.32, max(0.05, 0.05 + 0.27 * min(1, max(0, fraction))))
        if let done, let total, total > 0 {
            var tracker = testFlightDownloadTrackers[jobID] ?? DownloadTracker()
            let now = Date()
            if tracker.lastBytes == 0, done > 0 {
                tracker.lastTime = now
                tracker.lastBytes = done
            } else {
                let elapsed = now.timeIntervalSince(tracker.lastTime)
                if elapsed >= 0.35 {
                    let delta = max(0, done - tracker.lastBytes)
                    let instant = Double(delta) / elapsed
                    tracker.speed = tracker.speed == 0 ? instant : tracker.speed * 0.65 + instant * 0.35
                    tracker.lastBytes = done
                    tracker.lastTime = now
                }
            }
            testFlightDownloadTrackers[jobID] = tracker
            let eta: Double?
            if done >= total {
                eta = 0
            } else if tracker.speed > 0 {
                eta = Double(total - done) / tracker.speed
            } else {
                eta = nil
            }
            update(jobID) { job in
                guard job.status == "running" else { return }
                job.progress = max(job.progress, progress)
                job.message = message
                job.downloadedBytes = done
                job.totalBytes = total
                job.downloadSpeed = tracker.speed > 0 ? tracker.speed : nil
                job.etaSeconds = eta
            }
        } else {
            update(jobID) { job in
                guard job.status == "running" else { return }
                job.progress = max(job.progress, progress)
                job.message = message
            }
        }
    }

    private func runTestFlightJob(jobID: String, app: TFBetaApp, title: String, stagingRoot: URL, flag: CancelFlag) async {
        let manager = FileManager.default
        let work = stagingRoot.appendingPathComponent("HeyDecryptJob-\(jobID)", isDirectory: true)
        var downloaded: TestFlightDownloadResult?
        defer {
            if let downloaded {
                testFlight.cleanupDownload(downloaded)
            }
            testFlightDownloadTrackers.removeValue(forKey: jobID)
            let paused = pauseRequested.contains(jobID) || jobs.first(where: { $0.id == jobID })?.isPaused == true
            if !paused {
                try? manager.removeItem(at: work)
            } else {
                pauseRequested.remove(jobID)
            }
            finishJobBookkeeping(jobID)
            startNextQueuedJobIfNeeded()
        }
        do {
            try manager.createDirectory(at: work, withIntermediateDirectories: true)
            update(jobID) { job in
                job.status = "running"
                job.stage = "downloading"
                job.progress = 0.05
                job.message = "Starting TestFlight download…"
                job.downloadedBytes = 0
                job.totalBytes = nil
                job.downloadSpeed = nil
                job.etaSeconds = nil
            }
            appendDiagnostic("TestFlight download started: \(app.name) [\(app.id)] bundle=\(app.bundleID)")
            let downloadStarted = Date()
            testFlightDownloadTrackers.removeValue(forKey: jobID)
            let result = try await testFlight.download(
                app: app,
                isCancelled: { flag.isCancelled },
                progress: { [weak self] fraction, done, total, message in
                    guard let self, !flag.isCancelled else { return }
                    self.applyTestFlightDownloadProgress(
                        jobID: jobID,
                        fraction: fraction,
                        done: done,
                        total: total,
                        message: message
                    )
                }
            )
            downloaded = result
            testFlightDownloadTrackers.removeValue(forKey: jobID)
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                throw CancellationError()
            }
            if flag.isCancelled { throw CancellationError() }
            let downloadedSize = fileSize(result.outputURL)
            let elapsed = String(format: "%.1f", Date().timeIntervalSince(downloadStarted))
            appendDiagnostic("Downloaded encrypted TestFlight IPA (\(downloadedSize.byteCountText)) build=\(result.buildID) in \(elapsed)s")
            update(jobID) { job in
                job.stage = "decrypting"
                job.progress = 0.35
                job.message = "Unpacking and starting FairPlay…"
                job.downloadedBytes = downloadedSize
                job.totalBytes = downloadedSize
                job.downloadSpeed = nil
                job.etaSeconds = nil
            }
            let outcome = try await decryptInBackground(
                ipaURL: result.outputURL,
                stagingRoot: stagingRoot,
                title: title,
                jobID: jobID,
                flag: flag
            )
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                throw CancellationError()
            }
            guard !flag.isCancelled else { throw CancellationError() }
            try finishJob(jobID: jobID, outcome: outcome, title: title)
        } catch {
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                return
            }
            if !flag.isCancelled, !(error is CancellationError) {
                appendDiagnostic("TestFlight job \(jobID) error: \(error.localizedDescription)")
                failJob(
                    jobID: jobID,
                    error: DisplayMessageError(message: testFlight.friendlyErrorMessage(for: error)),
                    cancelled: false
                )
            } else {
                failJob(jobID: jobID, error: error, cancelled: flag.isCancelled)
            }
        }
    }

    private var versionNamesFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("HeyDecryptVersionNames.json")
    }

    private var versionNamesCache: [String: [String: String]]? {
        get { _versionNamesCache }
        set { _versionNamesCache = newValue }
    }
    private var _versionNamesCache: [String: [String: String]]?

    private func loadVersionNamesCacheIfNeeded() -> [String: [String: String]] {
        if let loaded = versionNamesCache { return loaded }
        guard let data = try? Data(contentsOf: versionNamesFileURL),
              let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) else {
            versionNamesCache = [:]
            return [:]
        }
        versionNamesCache = decoded
        return decoded
    }

    private func saveVersionNamesCache(_ cache: [String: [String: String]]) {
        versionNamesCache = cache
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: versionNamesFileURL, options: .atomic)
        }
    }

    func resolveVersionDisplayNames(for app: StoreApp, externalVersionIDs: [String]) async -> [String: String] {
        guard !externalVersionIDs.isEmpty else { return [:] }
        let key = String(app.id)
        var cache = loadVersionNamesCacheIfNeeded()
        var appCache = cache[key] ?? [:]
        let missing = externalVersionIDs.filter { appCache[$0] == nil }
        var resolved: [String: String] = [:]
        if !missing.isEmpty {
            let fetched = await bridge.versionDisplayNames(
                appID: app.id,
                bundleID: app.bundleID,
                externalVersionIDs: missing
            )
            if !fetched.isEmpty {
                for (id, version) in fetched {
                    appCache[id] = version
                    resolved[id] = version
                }
                cache[key] = appCache
                saveVersionNamesCache(cache)
            }
        }
        for id in externalVersionIDs {
            if resolved[id] == nil, let version = appCache[id] {
                resolved[id] = version
            }
        }
        return resolved
    }

    func loadVersions(for app: StoreApp) async throws -> [StoreVersion] {
        let ids = try await bridge.versions(appID: app.id, bundleID: app.bundleID)
        return await StoreVersionService.versions(for: app, externalIDs: ids, country: storeRegion)
    }

    func beginAppStoreJob(_ app: StoreApp, externalVersionID: String? = nil, versionLabel: String? = nil) async {
        guard account.signedIn else {
            errorBanner = "Sign in with your Apple ID first."
            showAppleIDSheet = true
            return
        }
        guard staging?.available == true else {
            errorBanner = "No FairPlay staging path is available. Open Setup and check the diagnostics."
            selectedTab = .setup
            return
        }
        errorBanner = nil
        let label = (versionLabel?.isEmpty == false ? versionLabel : app.version) ?? ""
        let title = label.isEmpty ? app.name : "\(app.name) \(label)"
        var job = Job.queued(type: "appstore", title: title, bundleID: app.bundleID, appID: app.id)
        job.queueOrder = allocateQueueOrder()
        job.externalVersionID = externalVersionID
        job.versionLabel = versionLabel
        job.storeApp = app
        completedByJobID.removeValue(forKey: job.id)
        upsert(job)
        appendDiagnostic("Job \(job.id) queued: \(title) [\(app.id)]")
        saveJobsNow()
        startNextQueuedJobIfNeeded()
    }

    private func monitorAppStoreDownload(jobID: String, outputURL: URL, flag: CancelFlag) async {
        let tmpURL = URL(fileURLWithPath: outputURL.path + ".tmp")
        let sizeURL = URL(fileURLWithPath: tmpURL.path + ".size")
        var lastSample = Date()
        var lastBytes: Int64 = 0
        var speed: Double = 0
        while !Task.isCancelled && !flag.isCancelled {
            let bytes = fileSize(tmpURL)
            let totalText = try? String(contentsOf: sizeURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let total = totalText.flatMap(Int64.init).flatMap { $0 > 0 ? $0 : nil }
            let now = Date()
            let elapsed = now.timeIntervalSince(lastSample)
            if lastBytes == 0, bytes > 0 {
                lastSample = now
                lastBytes = bytes
            } else if elapsed >= 0.35 {
                let delta = max(0, bytes - lastBytes)
                let instant = Double(delta) / elapsed
                if bytes > 0 {
                    speed = speed == 0 ? instant : speed * 0.65 + instant * 0.35
                } else {
                    speed = 0
                }
                lastBytes = bytes
                lastSample = now
            }
            var eta: Double?
            if let total {
                if bytes >= total {
                    eta = 0
                } else if speed > 0 {
                    eta = Double(total - bytes) / speed
                }
            }
            update(jobID) { job in
                guard job.stage == "downloading" else { return }
                if bytes > 0 {
                    job.message = "Downloading the encrypted IPA from the App Store…"
                }
                job.downloadedBytes = bytes
                job.totalBytes = total
                job.downloadSpeed = speed > 0 ? speed : nil
                job.etaSeconds = eta
                if let total {
                    let fraction = min(1.0, max(0.0, Double(bytes) / Double(total)))
                    job.progress = 0.05 + 0.30 * fraction
                }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func runAppStoreJob(jobID: String, app: StoreApp, externalVersionID: String?, title: String, stagingRoot: URL, flag: CancelFlag) async {
        let manager = FileManager.default
        let work = stagingRoot.appendingPathComponent("HeyDecryptJob-\(jobID)", isDirectory: true)
        let output = work.appendingPathComponent("encrypted.ipa")
        defer {
            let paused = pauseRequested.contains(jobID) || jobs.first(where: { $0.id == jobID })?.isPaused == true
            if !paused {
                try? manager.removeItem(at: work)
            } else {
                pauseRequested.remove(jobID)
            }
            finishJobBookkeeping(jobID)
            startNextQueuedJobIfNeeded()
        }
        do {
            try manager.createDirectory(at: work, withIntermediateDirectories: true)
            let alreadyDownloaded = manager.fileExists(atPath: output.path) && fileSize(output) > 0
            if !alreadyDownloaded {
                let partial = manager.fileExists(atPath: output.path + ".tmp")
                update(jobID) { job in
                    job.status = "running"
                    job.stage = "downloading"
                    if job.progress < 0.05 { job.progress = 0.05 }
                    job.message = partial ? "Resuming App Store download…" : "Starting the local App Store engine…"
                    if job.downloadedBytes == nil { job.downloadedBytes = 0 }
                    job.totalBytes = nil
                    job.downloadSpeed = nil
                    job.etaSeconds = nil
                }
                if pauseRequested.contains(jobID) {
                    markJobPaused(jobID)
                    throw CancellationError()
                }
                let downloadStarted = Date()
                appendDiagnostic("App Store download started: \(app.name) [\(app.id)]\(partial ? " (resuming partial file)" : "")")
                let monitor = Task { [weak self] in
                    await self?.monitorAppStoreDownload(jobID: jobID, outputURL: output, flag: flag)
                }
                defer { monitor.cancel() }
                let downloaded = try await bridge.download(
                    appID: app.id,
                    bundleID: app.bundleID,
                    externalVersionID: externalVersionID,
                    outputURL: output
                )
                monitor.cancel()
                if pauseRequested.contains(jobID) {
                    markJobPaused(jobID)
                    throw CancellationError()
                }
                if flag.isCancelled { throw CancellationError() }
                let downloadedSize = fileSize(downloaded)
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(downloadStarted))
                appendDiagnostic("Downloaded encrypted IPA (\(downloadedSize.byteCountText)) in \(elapsed)s")
            } else {
                appendDiagnostic("Resuming job \(jobID) from downloaded IPA")
            }
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                throw CancellationError()
            }
            let downloadedSize = fileSize(output)
            appendDiagnostic("Starting FairPlay decryption for job \(jobID)")
            update(jobID) { job in
                job.status = "running"
                job.stage = "decrypting"
                job.progress = max(job.progress, 0.35)
                job.message = "Unpacking and starting FairPlay…"
                job.downloadedBytes = downloadedSize
                job.totalBytes = downloadedSize
                job.downloadSpeed = nil
                job.etaSeconds = nil
            }
            let outcome = try await decryptInBackground(
                ipaURL: output,
                stagingRoot: stagingRoot,
                title: title,
                jobID: jobID,
                flag: flag
            )
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                throw CancellationError()
            }
            guard !flag.isCancelled else { throw CancellationError() }
            try finishJob(jobID: jobID, outcome: outcome, title: title)
        } catch {
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                return
            }
            failJob(jobID: jobID, error: error, cancelled: flag.isCancelled)
        }
    }

    func importIPA(from url: URL) async {
        guard staging?.available == true else {
            errorBanner = "No FairPlay staging path is available. Open Setup and check the diagnostics."
            selectedTab = .setup
            return
        }
        guard url.pathExtension.lowercased() == "ipa" else {
            errorBanner = "Pick a file ending in .ipa."
            return
        }
        errorBanner = nil
        let claimed: URL
        do {
            claimed = try await Task.detached(priority: .userInitiated) {
                try ImportFileStore.claim(url)
            }.value
        } catch {
            errorBanner = error.localizedDescription
            return
        }
        let title = claimed.deletingPathExtension().lastPathComponent
        var job = Job.queued(type: "import", title: title.isEmpty ? "App" : title, bundleID: nil, appID: nil)
        job.queueOrder = allocateQueueOrder()
        job.sourcePath = claimed.path
        completedByJobID.removeValue(forKey: job.id)
        upsert(job)
        appendDiagnostic("Import job \(job.id) queued: \(title).ipa")
        saveJobsNow()
        startNextQueuedJobIfNeeded()
    }

    private func runImportJob(jobID: String, sourceURL: URL?, title: String, stagingRoot: URL, flag: CancelFlag) async {
        let manager = FileManager.default
        let work = stagingRoot.appendingPathComponent("HeyDecryptJob-\(jobID)", isDirectory: true)
        defer {
            isImporting = false
            let paused = pauseRequested.contains(jobID) || jobs.first(where: { $0.id == jobID })?.isPaused == true
            if !paused {
                try? manager.removeItem(at: work)
                if let source = jobs.first(where: { $0.id == jobID })?.sourcePath {
                    ImportFileStore.removeIfOwned(URL(fileURLWithPath: source))
                }
            } else {
                pauseRequested.remove(jobID)
            }
            finishJobBookkeeping(jobID)
            startNextQueuedJobIfNeeded()
        }
        do {
            try manager.createDirectory(at: work, withIntermediateDirectories: true)
            let copied = work.appendingPathComponent("input.ipa")
            let alreadyCopied = manager.fileExists(atPath: copied.path) && fileSize(copied) > 0
            update(jobID) { job in
                job.status = "running"
                job.stage = "decrypting"
                job.progress = alreadyCopied ? max(job.progress, 0.35) : 0.12
                job.message = alreadyCopied ? "Resuming FairPlay decryption…" : "Copying IPA into staging…"
            }
            if !alreadyCopied {
                guard let sourceURL else {
                    throw DecryptFailure.badArchive("The original IPA file is no longer available. Choose it again.")
                }
                isImporting = true
                importProgress = 0
                let source = sourceURL
                let destination = copied
                try await Task.detached(priority: .userInitiated) {
                    if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
                    try manager.copyItem(at: source, to: destination)
                }.value
                isImporting = false
                importProgress = 1
                if pauseRequested.contains(jobID) {
                    markJobPaused(jobID)
                    throw CancellationError()
                }
                if flag.isCancelled { throw CancellationError() }
            }
            update(jobID) { job in
                job.stage = "decrypting"
                job.progress = max(job.progress, 0.35)
                job.message = "Unpacking and starting FairPlay…"
            }
            let outcome = try await decryptInBackground(
                ipaURL: copied,
                stagingRoot: stagingRoot,
                title: title,
                jobID: jobID,
                flag: flag
            )
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                throw CancellationError()
            }
            guard !flag.isCancelled else { throw CancellationError() }
            try finishJob(jobID: jobID, outcome: outcome, title: title)
        } catch {
            if pauseRequested.contains(jobID) {
                markJobPaused(jobID)
                return
            }
            isImporting = false
            importProgress = 0
            failJob(jobID: jobID, error: error, cancelled: flag.isCancelled)
        }
    }

    private func decryptInBackground(
        ipaURL: URL,
        stagingRoot: URL,
        title: String,
        jobID: String,
        flag: CancelFlag
    ) async throws -> DecryptOutcome {
        let outputDirectory = LibraryStore.decryptedDirectory
        let input = ipaURL
        let staging = stagingRoot
        let baseName = title
        return try await Task.detached(priority: .userInitiated) { [weak self] in
            try StandaloneDecryptor.decrypt(
                ipaURL: input,
                stagingRoot: staging,
                outputDirectory: outputDirectory,
                outputBaseName: baseName,
                report: { progress in
                    Task { @MainActor [weak self] in
                        self?.applyDecryptProgress(jobID: jobID, progress: progress)
                    }
                },
                log: { line in
                    Task { @MainActor [weak self] in
                        self?.appendDiagnostic("[\(line.kind.rawValue)] \(line.text)")
                    }
                },
                isCancelled: { flag.isCancelled }
            )
        }.value
    }

    private func applyDecryptProgress(jobID: String, progress: DecryptProgress) {
        let repacking = progress.phase == "Repacking IPA" || progress.phase == "Done"
        update(jobID) { job in
            guard job.status == "running" else { return }
            job.stage = repacking ? "saving" : "decrypting"
            job.progress = min(0.95, max(job.progress, 0.35 + 0.6 * progress.fraction))
            job.message = "\(progress.phase): \(progress.detail)"
        }
    }

    private func finishJob(jobID: String, outcome: DecryptOutcome, title: String) throws {
        let manager = FileManager.default
        let size = fileSize(outcome.outputURL)
        let sha = try fileSHA256(outcome.outputURL)
        let modified = (try? outcome.outputURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let item = LibraryItem(url: outcome.outputURL, filename: outcome.outputURL.lastPathComponent, bytes: size, modified: modified)
        completedByJobID[jobID] = item
        refreshLibrary()
        update(jobID) { job in
            job.status = "done"
            job.stage = "done"
            job.progress = 1
            job.error = nil
            job.message = "Decrypted IPA saved to Files."
            job.result = JobResult(filename: item.filename, bytes: size, sha256: sha, downloadPath: "")
        }
        appendDiagnostic("Job \(jobID) finished: \(item.filename) (\(size.byteCountText)), decrypted \(outcome.decrypted) of \(outcome.machOCount) encrypted Mach-O file(s) in \(String(format: "%.1f", outcome.elapsed))s")
        if outcome.decrypted == 0 {
            appendDiagnostic("Note: the imported IPA was already decrypted; a stripped clean copy was saved.")
        }
        finishBackgroundJob(jobID)
        saveJobsNow()
    }

    private func finishJobBookkeeping(_ jobID: String) {
        cancelFlags.removeValue(forKey: jobID)
        isProcessingJob = false
        activeTask = nil
    }

    private func failJob(jobID: String, error: Error, cancelled: Bool) {
        if cancelled || error is CancellationError {
            update(jobID) { job in
                job.status = "canceled"
                job.stage = "canceled"
                job.message = "Job canceled. Nothing was saved."
                job.error = nil
            }
            appendDiagnostic("Job \(jobID) canceled")
            finishBackgroundJob(jobID)
            saveJobsNow()
            return
        }
        let api: APIError
        if let envelope = error as? APIErrorEnvelope {
            api = APIError(code: envelope.code, message: envelope.message, hint: envelope.hint)
            if let raw = envelope.raw { appendDiagnostic("Engine error: \(raw)") }
        } else {
            api = APIError(code: "local_error", message: error.heyDisplayMessage, hint: "Check Setup → Diagnostics.")
        }
        update(jobID) { job in
            job.status = "failed"
            job.stage = "failed"
            job.error = api
            job.message = api.message
        }
        appendDiagnostic("Job \(jobID) failed [\(api.code)]: \(api.message)")
        finishBackgroundJob(jobID)
        saveJobsNow()
    }

    /// Removes the embedded engine's local session/cookies. Useful if a failed
    /// sign-in left the file-backed keyring or cookies in a bad state.
    func resetStoreEngineState() {
        let manager = FileManager.default
        let engineHome = StoreBridge.engineHomeURL
        try? manager.removeItem(at: engineHome.appendingPathComponent(".ipatool", isDirectory: true))
        try? manager.createDirectory(
            at: engineHome.appendingPathComponent(".ipatool", isDirectory: true),
            withIntermediateDirectories: true
        )
        account = .signedOut
        clearOwnedApps()
        clearSearch()
        appendDiagnostic("Cleared local App Store engine state at \(engineHome.path)/.ipatool. Sign in again.")
    }

    func cancelActiveJob() {
        guard let id = activeJobID else { return }
        pauseRequested.remove(id)
        cancelFlags[id]?.cancel()
        bridge.cancelActiveDownload()
        update(id) { job in
            if job.isActive {
                job.message = "Canceling…"
            }
        }
    }

    func dismissActiveJob() {
        guard let job = activeJob, job.isTerminal else { return }
        activeJobID = nil
    }

    private func update(_ jobID: String, _ mutate: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        mutate(&jobs[index])
        jobs[index].updatedAt = ISO8601DateFormatter().string(from: Date())
        backgroundJobs.jobDidUpdate(jobs[index])
        scheduleJobsSave()
    }

    private func finishBackgroundJob(_ jobID: String) {
        if let job = jobs.first(where: { $0.id == jobID }) {
            backgroundJobs.jobDidFinish(job)
        }
    }

    private func upsert(_ job: Job) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
        pruneJobs()
        scheduleJobsSave()
    }

    // MARK: - Library

    func refreshLibrary() {
        library = LibraryStore.scan()
    }

    func deleteLibraryItem(_ item: LibraryItem) {
        do {
            try LibraryStore.delete(item)
            refreshLibrary()
        } catch {
            errorBanner = "Couldn't delete \(item.filename): \(error.localizedDescription)"
        }
    }

    func requestExport(_ item: LibraryItem) {
        DocumentExporterPresenter.present(url: item.url)
    }

    // MARK: - Diagnostics

    func appendDiagnostic(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let clean = DiagnosticsRedactor.redact(line.replacingOccurrences(of: "\n", with: " "))
        diagnostics.append("[\(formatter.string(from: Date()))] \(clean)")
        if diagnostics.count > 1000 {
            diagnostics.removeFirst(diagnostics.count - 1000)
        }
    }

    func clearDiagnostics() {
        diagnostics = []
    }

    var diagnosticsText: String {
        DiagnosticsRedactor.redact(diagnostics.joined(separator: "\n"))
    }

    // MARK: - File helpers

    private func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func fileSHA256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
