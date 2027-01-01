import Combine
import Foundation

struct TestFlightDownloadResult: Sendable {
    let outputURL: URL
    let bundleID: String
    let buildID: String
}

/// TestFlight sign-in, catalog and encrypted IPA download. Uses AppleAuth for the
/// GrandSlam/Store/TestFlight session, then hands the encrypted IPA to the same
/// FairPlay decryptor used for App Store downloads.
@MainActor
final class TestFlightManager: ObservableObject {
    @Published private(set) var isLoggedIn = false
    @Published private(set) var accountEmail: String?
    @Published private(set) var apps: [TFBetaApp] = []
    @Published private(set) var iconURLs: [String: URL] = [:]
    @Published private(set) var isLoggingIn = false
    @Published private(set) var isLoadingCatalog = false
    @Published var requiresCode = false
    @Published var isVerifyingCode = false
    @Published private(set) var phoneOptions: [TFLogin.TrustedPhone] = []
    @Published var errorMessage: String?

    var logHandler: ((String) -> Void)?

    private var context: TFContext?
    private var session: TFSession?
    private var codeRelay: TFLogin.CodeRelay?
    private var phoneRelay: TFLogin.PhoneRelay?
    private var loginGeneration = UUID()
    private var hasRestored = false
    private var lastCatalogRefresh: Date?

    private struct StoredSession: Codable {
        let body: Data
        let hardware20: Data
        let storefront: String
        let headers: [String: String]
        let dsid: String
        let storeCookies: [String: String]
        let sessionID: String
        let sessionDsid: String
        let account: String
        let sessionHeaders: [String: String]
        let email: String?
        let apps: [TFBetaApp]
    }

    private var sessionFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("TestFlight", isDirectory: true)
            .appendingPathComponent("session.json")
    }

    init() {
        restoreSession()
    }

    var isBusy: Bool { isLoggingIn || isLoadingCatalog }

    // MARK: - Session persistence

    private func restoreSession() {
        guard !hasRestored else { return }
        hasRestored = true
        guard let data = try? Data(contentsOf: sessionFileURL),
              let stored = try? JSONDecoder().decode(StoredSession.self, from: data) else { return }
        context = TFContext(
            body: stored.body,
            hardware20: stored.hardware20,
            storefront: stored.storefront,
            headers: stored.headers,
            dsid: stored.dsid,
            storeCookies: stored.storeCookies
        )
        session = TFSession(
            id: stored.sessionID,
            dsid: stored.sessionDsid,
            account: stored.account,
            baseHeaders: stored.sessionHeaders
        )
        accountEmail = stored.email
        apps = stored.apps
        for app in stored.apps {
            if let asset = TFIcon.cachedAsset(appID: app.id),
               let template = asset.urlTemplate,
               let url = TFIcon.url(from: template, side: 128) {
                iconURLs[app.id] = url
            }
        }
        isLoggedIn = true
        AccountScope.activate(dsid: stored.dsid, log: { _ in })
    }

    private func saveSession() {
        guard let context, let session else { return }
        let stored = StoredSession(
            body: context.body,
            hardware20: context.hardware20,
            storefront: context.storefront,
            headers: context.headers,
            dsid: context.dsid,
            storeCookies: context.storeCookies,
            sessionID: session.id,
            sessionDsid: session.dsid,
            account: session.account,
            sessionHeaders: session.baseHeaders,
            email: accountEmail,
            apps: apps
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        let directory = sessionFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: sessionFileURL, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = sessionFileURL
        try? url.setResourceValues(values)
    }

    private func loadIcons(for apps: [TFBetaApp]) async {
        let missing = apps.filter { iconURLs[$0.id] == nil }
        guard !missing.isEmpty else { return }
        let log = makeLogHandler()
        let sessionSnapshot = session
        await withTaskGroup(of: (String, URL?, TFIconAsset?).self) { group in
            var iterator = missing.makeIterator()
            for _ in 0..<min(4, missing.count) {
                guard let app = iterator.next() else { break }
                group.addTask {
                    await Self.resolveIcon(app: app, session: sessionSnapshot, log: log)
                }
            }
            while let (id, url, asset) = await group.next() {
                if let url { iconURLs[id] = url }
                if let asset { TFIcon.saveAsset(asset, appID: id) }
                if let app = iterator.next() {
                    group.addTask {
                        await Self.resolveIcon(app: app, session: sessionSnapshot, log: log)
                    }
                }
            }
        }
    }

    nonisolated private static func resolveIcon(
        app: TFBetaApp,
        session: TFSession?,
        log: @escaping @Sendable (String) -> Void
    ) async -> (String, URL?, TFIconAsset?) {
        var asset = TFIcon.cachedAsset(appID: app.id)
        if asset?.urlTemplate == nil {
            asset = await TFIcon.publicArtworkAsset(appID: app.id, log: log)
        }
        if asset?.urlTemplate == nil, let session {
            asset = await TFAPI.iconAsset(appID: app.id, session: session, log: log)
        }
        let url = asset?.urlTemplate.flatMap { TFIcon.url(from: $0, side: 128) }
        return (app.id, url, asset)
    }

    /// Restores cached apps/icons immediately, then refreshes the TestFlight catalog.
    func warmUp() async {
        guard isLoggedIn else { return }
        if !apps.isEmpty {
            await loadIcons(for: apps)
        }
        await refreshCatalog(force: true)
    }

    private func clearSession(removeCookies: Bool) {
        if removeCookies {
            if let dsid = context?.dsid {
                AccountScope.remove(dsid: dsid)
            }
            AccountScope.clearSharedCookies()
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.removeItem(at: base.appendingPathComponent("TestFlightKit", isDirectory: true))
        }
        context = nil
        session = nil
        accountEmail = nil
        apps = []
        iconURLs = [:]
        isLoggedIn = false
        requiresCode = false
        isVerifyingCode = false
        phoneOptions = []
        codeRelay = nil
        phoneRelay = nil
        lastCatalogRefresh = nil
        try? FileManager.default.removeItem(at: sessionFileURL)
    }

    func logout() {
        loginGeneration = UUID()
        clearSession(removeCookies: true)
        errorMessage = nil
    }

    // MARK: - Login / 2FA

    func login(email: String, password: String) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !password.isEmpty else {
            errorMessage = "Enter your Apple ID and password."
            return
        }
        guard !isLoggingIn else { return }

        let generation = UUID()
        loginGeneration = generation
        isLoggingIn = true
        errorMessage = nil
        requiresCode = false
        isVerifyingCode = false
        phoneOptions = []

        let log = makeLogHandler()
        let newCodeRelay = TFLogin.CodeRelay(onRequest: { [weak self] in
            Task { @MainActor in
                guard let self, self.loginGeneration == generation else { return }
                self.requiresCode = true
            }
        })
        let newPhoneRelay = TFLogin.PhoneRelay(onRequest: { [weak self] phones in
            Task { @MainActor in
                guard let self, self.loginGeneration == generation else { return }
                self.phoneOptions = phones
            }
        })
        codeRelay = newCodeRelay
        phoneRelay = newPhoneRelay

        let logHandler = log
        let signInLog: @Sendable (String) -> Void = { line in logHandler(line) }

        do {
            log("signing in as \(email)")
            let newContext = try await TFLogin.signIn(
                email: email,
                password: password,
                relay: newCodeRelay,
                phoneRelay: newPhoneRelay,
                log: signInLog
            )
            guard loginGeneration == generation else { return }
            context = newContext
            let newSession = try await TFAPI.authenticate(context: newContext, log: signInLog)
            guard loginGeneration == generation else { return }
            session = newSession
            accountEmail = email
            let catalog = try await fetchCatalog(context: newContext, session: newSession, log: signInLog)
            guard loginGeneration == generation else { return }
            apps = catalog
            isLoggedIn = true
            requiresCode = false
            isVerifyingCode = false
            phoneOptions = []
            codeRelay = nil
            phoneRelay = nil
            lastCatalogRefresh = Date()
            saveSession()
            Task { [weak self] in await self?.loadIcons(for: catalog) }
            log("signed in, \(catalog.count) app(s)")
        } catch {
            guard loginGeneration == generation else { return }
            if isCancellation(error) {
                errorMessage = nil
            } else {
                errorMessage = friendlyError(error)
                log("sign-in failed: \(error.localizedDescription)")
            }
            requiresCode = false
            isVerifyingCode = false
            phoneOptions = []
            codeRelay = nil
            phoneRelay = nil
        }
        if loginGeneration == generation {
            isLoggingIn = false
        }
    }

    func submitCode(_ raw: String) {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, let relay = codeRelay else { return }
        isVerifyingCode = true
        Task { await relay.submit(code) }
    }

    func selectPhone(_ phone: TFLogin.TrustedPhone) {
        guard let relay = phoneRelay else { return }
        phoneOptions = []
        Task { await relay.select(phone.id) }
    }

    func cancelPhoneSelection() {
        guard let relay = phoneRelay else { return }
        phoneOptions = []
        Task { await relay.cancel() }
    }

    func cancelLogin() {
        loginGeneration = UUID()
        isLoggingIn = false
        requiresCode = false
        isVerifyingCode = false
        phoneOptions = []
        errorMessage = nil
        if let codeRelay { Task { await codeRelay.cancel() } }
        if let phoneRelay { Task { await phoneRelay.cancel() } }
        codeRelay = nil
        phoneRelay = nil
    }

    // MARK: - Catalog

    func refreshCatalog(force: Bool = false) async {
        guard isLoggedIn, let context, let session else { return }
        guard !isLoadingCatalog else { return }
        if !force, let last = lastCatalogRefresh, !apps.isEmpty,
           Date().timeIntervalSince(last) < 300 {
            return
        }
        isLoadingCatalog = true
        errorMessage = nil
        defer { isLoadingCatalog = false }

        let generation = loginGeneration
        let log = makeLogHandler()
        do {
            let catalog = try await fetchCatalog(context: context, session: session, log: log)
            guard loginGeneration == generation else { return }
            let details = await TFAPI.allAppDetailsV3(for: catalog, session: session, log: log)
            guard loginGeneration == generation else { return }
            let enriched = catalog.map { app -> TFBetaApp in
                let detail = details[app.id]
                let detailVersion = detail?.shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
                let version = (app.latestVersion?.isEmpty == false ? app.latestVersion : detailVersion)
                let size = detail?.fileSizeBytes ?? detail?.fileSizeUncompressedBytes ?? app.fileSizeBytes
                let availability = detail?.availability ?? app.availability
                return TFBetaApp(
                    id: app.id,
                    name: app.name,
                    bundleID: app.bundleID,
                    latestVersion: version,
                    buildCount: app.buildCount,
                    iconTemplate: app.iconTemplate,
                    developerName: app.developerName,
                    fileSizeBytes: size,
                    availability: availability
                )
            }
            apps = enriched
            lastCatalogRefresh = Date()
            saveSession()
            Task { [weak self] in await self?.loadIcons(for: enriched) }
            let unavailable = enriched.filter { !$0.isDownloadable }.count
            let sized = enriched.filter { ($0.fileSizeBytes ?? 0) > 0 }.count
            log("catalog refreshed, \(enriched.count) app(s), \(sized) with size, \(unavailable) unavailable")
        } catch {
            guard loginGeneration == generation else { return }
            if case let TFError.http(status, _, _) = error, status == 401 || status == 403 {
                clearSession(removeCookies: true)
                errorMessage = "Session expired. Sign in again."
            } else if !isCancellation(error) {
                errorMessage = friendlyError(error)
                log("catalog failed: \(error.localizedDescription)")
            }
        }
    }

    private func fetchCatalog(context: TFContext, session: TFSession,
                              log: @escaping @Sendable (String) -> Void) async throws -> [TFBetaApp] {
        do {
            return try await TFAPI.catalog(session: session, log: log)
        } catch let error as TFError {
            if case let TFError.http(status, _, _) = error, status == 401 || status == 403 {
                let fresh = try await TFAPI.authenticate(context: context, log: log)
                self.session = fresh
                return try await TFAPI.catalog(session: fresh, log: log)
            }
            throw error
        }
    }

    // MARK: - Download

    func download(
        app: TFBetaApp,
        isCancelled: @escaping @Sendable () -> Bool,
        progress: @escaping @MainActor (Double, Int64?, Int64?, String) -> Void
    ) async throws -> TestFlightDownloadResult {
        guard isLoggedIn, let context, let session else {
            throw TestFlightManagerError.notSignedIn
        }
        guard app.isDownloadable else {
            throw TestFlightManagerError.noActiveBuild
        }

        let log = makeLogHandler()
        let appID = app.id
        var bundle = app.bundleID
        if bundle.isEmpty {
            bundle = await TFAPI.resolveBundle(appID: appID, session: session, log: log)
        }
        if bundle.isEmpty {
            bundle = (try? await TFAPI.publicBundleID(appID: appID, log: log)) ?? ""
        }
        guard !bundle.isEmpty else { throw TestFlightManagerError.missingBundleID }

        let buildID = try await TFAPI.buildID(appID: appID, platform: "ios", session: session, log: log)
        let metadata = try await TFAPI.installMetadata(
            appID: appID,
            buildID: buildID,
            session: session,
            headers: context.headers,
            dsid: context.dsid,
            hardware20: context.hardware20,
            storefront: context.storefront,
            log: log
        )
        let progressSink: @Sendable (Double, Int64?, Int64?, String) -> Void = { fraction, done, total, message in
            Task { @MainActor in progress(fraction, done, total, message) }
        }
        do {
            return try await Self.performDownload(
                appID: appID,
                bundle: bundle,
                buildID: buildID,
                versionLabel: app.latestVersion,
                metadata: metadata,
                context: context,
                session: session,
                isCancelled: isCancelled,
                progress: progressSink,
                log: log
            )
        } catch {
            if let directory = try? TFDownload.buildDirectory(bundle: bundle, buildID: buildID) {
                cleanupDownload(TestFlightDownloadResult(
                    outputURL: directory.appendingPathComponent(bundle + ".ipa"),
                    bundleID: bundle,
                    buildID: buildID
                ))
            }
            if case let TFError.http(status, _, _) = error, status == 404 {
                throw TestFlightManagerError.noActiveBuild
            }
            throw error
        }
    }

    /// Converts low-level TestFlight errors into a concise English message for
    /// the job banner and diagnostics.
    func friendlyErrorMessage(for error: Error) -> String {
        friendlyError(error)
    }

    /// Runs the CDN transfer, transport unwrap and SINF splice off the main actor.
    nonisolated private static func performDownload(
        appID: String,
        bundle: String,
        buildID: String,
        versionLabel: String?,
        metadata: Data,
        context: TFContext,
        session: TFSession,
        isCancelled: @escaping @Sendable () -> Bool,
        progress: @escaping @Sendable (Double, Int64?, Int64?, String) -> Void,
        log: @escaping @Sendable (String) -> Void
    ) async throws -> TestFlightDownloadResult {
        let envelope = try TFDownload.envelope(
            dsid: context.dsid,
            headers: context.headers,
            storeCookies: context.storeCookies,
            udid: context.hardware20.map { String(format: "%02x", $0) }.joined()
        )
        let handle = TFTransferHandle()
        let headers = context.headers
        let dsid = context.dsid
        let hardware = context.hardware20
        let storefront = context.storefront

        do {
            progress(0.05, nil, nil, "Downloading from TestFlight…")
            let report = try await TFDownload.run(
                bundle: bundle,
                context: envelope,
                hardware20: context.hardware20,
                identity: context.headers,
                metadata: metadata,
                buildID: buildID,
                versionLabel: versionLabel,
                platform: "ios",
                handle: handle,
                progress: { done, total in
                    if isCancelled() {
                        handle.cancel()
                        return
                    }
                    guard total > 0 else { return }
                    let fraction = min(0.94, max(0.05, 0.05 + 0.89 * Double(done) / Double(total)))
                    progress(fraction, done, total, "Downloading from TestFlight…")
                },
                stage: { stage in
                    if isCancelled() { handle.cancel() }
                    if stage == "verifying" {
                        progress(0.96, nil, nil, "Verifying TestFlight build…")
                    }
                },
                refresh: {
                    try? await TFAPI.installMetadata(
                        appID: appID,
                        buildID: buildID,
                        session: session,
                        headers: headers,
                        dsid: dsid,
                        hardware20: hardware,
                        storefront: storefront,
                        log: log
                    )
                },
                log: log
            )
            if isCancelled() { throw CancellationError() }
            return TestFlightDownloadResult(outputURL: report.output, bundleID: bundle, buildID: buildID)
        } catch let error as TFError {
            if case .cancelled = error { throw CancellationError() }
            throw error
        }
    }

    func cleanupDownload(_ result: TestFlightDownloadResult) {
        let buildDirectory = result.outputURL.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: buildDirectory)
        let bundleDirectory = buildDirectory.deletingLastPathComponent()
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: bundleDirectory.path),
           remaining.isEmpty {
            try? FileManager.default.removeItem(at: bundleDirectory)
        }
    }

    // MARK: - Helpers

    private func makeLogHandler() -> @Sendable (String) -> Void {
        { [weak self] line in
            Task { @MainActor [weak self] in
                self?.logHandler?(line)
            }
        }
    }

    private func log(_ line: String) {
        logHandler?(line)
    }

    nonisolated private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) ||
            (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let tf = error as? TFError, case .cancelled = tf { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    private func friendlyError(_ error: Error) -> String {
        if let tf = error as? TFError {
            switch tf {
            case let .http(status, _, _):
                if status == 401 || status == 403 { return "Apple rejected the TestFlight sign-in. Check your Apple ID and password." }
                if status == 404 { return "This TestFlight app has no active build available." }
                if status == 429 { return "Apple rate-limited the request. Try again later." }
                if (500...599).contains(status) { return "TestFlight is temporarily unavailable. Try again later." }
                return "TestFlight request failed (HTTP \(status))."
            case .noAccount:
                return "Sign in with your Apple ID first."
            case .cancelled:
                return "Canceled."
            case .networkLost:
                return "Network lost. Check your connection."
            case .invariant:
                return "TestFlight session was rejected. Try again."
            case .malformed:
                return "TestFlight returned an unexpected response. Try again."
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "Network lost. Check your connection."
            case NSURLErrorTimedOut:
                return "The request timed out. Try again."
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost:
                return "Could not reach Apple. Check your connection."
            default:
                break
            }
        }
        if let managerError = error as? TestFlightManagerError {
            return managerError.errorDescription ?? "TestFlight request failed. Try again."
        }
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.contains("-29004") {
            return "Apple rejected the TestFlight device identity. Try again later."
        }
        if !raw.isEmpty, !Self.containsCJK(raw) { return raw }
        return "TestFlight request failed. Try again."
    }
}

enum TestFlightManagerError: LocalizedError {
    case notSignedIn
    case missingBundleID
    case noActiveBuild

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Sign in with your Apple ID first."
        case .missingBundleID: return "Could not find this TestFlight app's bundle ID."
        case .noActiveBuild: return "This TestFlight app has no active build available. It may have expired or been removed."
        }
    }
}
