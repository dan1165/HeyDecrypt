import Foundation
import CEngine

/// In-process wrapper around the embedded ipatool engine (Go c-archive + Unicorn
/// x86 interpreter). Runs locally in the app sandbox; no helper or server.
final class StoreBridge: @unchecked Sendable {
    static let shared = StoreBridge()

    private let queue = DispatchQueue(label: "com.heydecrypt.store-engine", qos: .userInitiated)
    private let keychainPassphrase = "heydecrypt-local-ipatool-v1"
    private let outputCapacity = 8 << 20
    private var outputBuffer: [CChar]

    /// A writable home for the Go engine. On recent iOS the app data container
    /// root rejects newly-created top-level entries such as `.ipatool` with
    /// EPERM, so the engine gets its own directory under Library/Application
    /// Support (Library is writable and not exposed in the Files app).
    static let engineHomeURL: URL = {
        let manager = FileManager.default
        let base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        let home = base.appendingPathComponent("HeyDecryptEngine", isDirectory: true)
        try? manager.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }()

    private init() {
        outputBuffer = [CChar](repeating: 0, count: 8 << 20)
        let home = Self.engineHomeURL
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("HOME", home.path, 1)
        unsetenv("XDG_STATE_HOME")
        unsetenv("XDG_DATA_HOME")
        let stateDir = home.appendingPathComponent(".ipatool", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        } catch {
            // The Go engine will report a precise state-directory error if this
            // still fails (for example due to a full data volume).
        }
    }

    struct RawResult {
        let code: Int32
        let output: String
    }

    private struct EngineLog: Decodable {
        let level: String?
        let message: String?
        let error: String?
        let success: Bool?
        let email: String?
        let name: String?
        let output: String?
        let apps: [StoreApp]?
        let externalVersionIdentifiers: [String]?
        let displayVersion: String?
        let count: Int?
        let totalCount: Int?
        let page: Int?
    }

    // MARK: - Raw bridge

    private func runSync(_ extraArgs: [String]) -> RawResult {
        let args = ["--non-interactive", "--format", "json", "--keychain-passphrase=\(keychainPassphrase)"] + extraArgs
        // Send the app container home explicitly: the Go bridge calls os.Setenv
        // before initialising, so HOME is correct even if launchd's environment
        // was missing it or the RFC3339 path differs from Foundation's.
        let payload: [String: Any] = ["home": Self.engineHomeURL.path, "args": args]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: jsonData, encoding: .utf8) else {
            return RawResult(code: 2, output: "")
        }
        let code: Int32 = outputBuffer.withUnsafeMutableBufferPointer { buffer in
            json.withCString { pointer in
                HeyDecryptRun(UnsafeMutablePointer(mutating: pointer), buffer.baseAddress, Int32(buffer.count))
            }
        }
        return RawResult(code: code, output: String(cString: outputBuffer))
    }

    func run(_ extraArgs: [String]) async -> RawResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.runSync(extraArgs))
            }
        }
    }

    private func parseLogs(_ output: String) -> [EngineLog] {
        let decoder = JSONDecoder()
        var logs: [EngineLog] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.hasPrefix("{"), let data = text.data(using: .utf8) else { continue }
            if let entry = try? decoder.decode(EngineLog.self, from: data) {
                logs.append(entry)
            }
        }
        return logs
    }

    private func accountFrom(_ logs: [EngineLog]) -> StoreAccount? {
        for entry in logs.reversed() {
            if entry.success == true, let email = entry.email, !email.isEmpty {
                return StoreAccount(signedIn: true, email: email, name: entry.name)
            }
        }
        return nil
    }

    private func summarize(_ logs: [EngineLog], output: String, code: Int32) -> String {
        var parts: [String] = []
        for entry in logs {
            if let error = entry.error, !error.isEmpty {
                parts.append(error)
            } else if entry.level == "error", let message = entry.message, !message.isEmpty {
                parts.append(message)
            }
        }
        if parts.isEmpty {
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(String(trimmed.prefix(800))) }
        }
        if parts.isEmpty { parts.append("engine exited with code \(code)") }
        return parts.joined(separator: " | ")
    }

    private func classify(_ message: String, raw: String?) -> APIErrorEnvelope {
        let lower = message.lowercased()
        let code: String
        let userMessage: String
        let hint: String?
        switch true {
        case lower.contains("2fa code is required"):
            code = "two_factor_required"
            userMessage = "Apple ID two-factor authentication is required."
            hint = "Enter the 6-digit code sent to your devices."
        case lower.contains("auth code"), lower.contains("2fa"), lower.contains("verification code"):
            code = "invalid_two_factor_code"
            userMessage = "That verification code was not accepted."
            hint = "Request a new code and try again."
        case lower.contains("could not be found in the key"), lower.contains("failed to get account"),
             lower.contains("failed to get item"), lower.contains("not signed in"),
             lower.contains("password token expired"), lower.contains("sign in required"):
            code = "not_signed_in"
            userMessage = "Sign in with your Apple ID first."
            hint = "Sign in from Home or App Store."
        case lower.contains("license is required"), lower.contains("license required"):
            code = "license_required"
            userMessage = "This Apple ID does not own this app."
            hint = "Get the app in the App Store with the same Apple ID, then try again."
        case lower.contains("app not found"):
            code = "app_not_found"
            userMessage = "The App Store did not return that app."
            hint = "Check the bundle identifier or search for the app again."
        case lower.contains("invalid credentials"), lower.contains("incorrect"), lower.contains("wrong password"),
             lower.contains("bad login"), lower.contains("authentication failed"), lower.contains("could not sign in"),
             lower.contains("password was"), lower.contains("password is"), lower.contains("account or password"):
            code = "invalid_credentials"
            userMessage = "Apple ID or password was not accepted."
            hint = "Check your Apple ID and password, then try again."
        default:
            code = "store_engine_failed"
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let short = detail.count > 320 ? String(detail.prefix(320)) + "…" : detail
            if short.isEmpty {
                userMessage = "The store request failed."
            } else {
                userMessage = "Store error: \(short)"
            }
            hint = "Check your connection, then try again. Details are in Setup → Diagnostics."
        }
        return APIErrorEnvelope(code: code, message: userMessage, hint: hint, raw: raw)
    }

    private func failure(logs: [EngineLog], result: RawResult) -> APIErrorEnvelope {
        let summary = summarize(logs, output: result.output, code: result.code)
        return classify(summary, raw: summary)
    }

    // MARK: - High-level store operations

    func accountInfo() async throws -> StoreAccount {
        let result = await run(["auth", "info"])
        let logs = parseLogs(result.output)
        if result.code == 0, let account = accountFrom(logs) {
            return account
        }
        let error = failure(logs: logs, result: result)
        if error.code == "not_signed_in" {
            return .signedOut
        }
        throw error
    }

    func login(email: String, password: String, code: String?) async throws -> AuthResult {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else {
            throw APIErrorEnvelope(code: "missing_email", message: "Enter your Apple ID.", hint: nil)
        }
        guard !password.isEmpty else {
            throw APIErrorEnvelope(code: "missing_password", message: "Enter your Apple ID password.", hint: nil)
        }
        var args = ["auth", "login", "--email=\(trimmedEmail)", "--password=\(password)"]
        if let code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append("--auth-code=\(code.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let result = await run(args)
        let logs = parseLogs(result.output)
        if let account = accountFrom(logs) {
            return AuthResult(state: "authenticated", account: account, message: nil)
        }
        if logs.contains(where: { ($0.message ?? "").lowercased().contains("2fa code is required") }) {
            return AuthResult(state: "twofa_required", account: nil, message: "Enter the 6-digit code sent to your devices.")
        }
        throw failure(logs: logs, result: result)
    }

    func logout() async throws {
        let result = await run(["auth", "revoke"])
        if result.code == 0 { return }
        let logs = parseLogs(result.output)
        let error = failure(logs: logs, result: result)
        if error.code == "not_signed_in" { return }
        throw error
    }

    func search(term: String, limit: Int = 20) async throws -> [StoreApp] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let result = await run(["search", "--limit=\(limit)", "--platform=iphone", "--", query])
        let logs = parseLogs(result.output)
        if result.code != 0 {
            throw failure(logs: logs, result: result)
        }
        for entry in logs.reversed() {
            if let apps = entry.apps {
                return apps
            }
        }
        return []
    }

    /// Fetches every iPhone/iPad app in the signed-in account's App Store
    /// purchase history. ipatool refetches the whole history for every page, so
    /// we ask for one large page (the engine patch raises the limit to 5000)
    /// instead of walking 100-app pages and multiplying the work.
    func ownedApps() async throws -> [StoreApp] {
        let result = await run([
            "list-purchases",
            "--platform=iphone",
            "--page=1",
            "--max-results=5000"
        ])
        let logs = parseLogs(result.output)
        if result.code != 0 {
            throw failure(logs: logs, result: result)
        }
        for entry in logs.reversed() {
            if let apps = entry.apps {
                return apps
            }
        }
        return []
    }

    /// Lists the external version identifiers available for an owned app.
    func versions(appID: Int64, bundleID: String?) async throws -> [String] {
        var args = ["list-versions", "--platform=iphone"]
        if appID != 0 {
            args.append("--app-id=\(appID)")
        } else if let bundleID, !bundleID.isEmpty {
            args.append("--bundle-identifier=\(bundleID)")
        }
        let result = await run(args)
        let logs = parseLogs(result.output)
        if result.code != 0 {
            throw failure(logs: logs, result: result)
        }
        for entry in logs.reversed() {
            if let ids = entry.externalVersionIdentifiers {
                return ids
            }
        }
        return []
    }

    private struct VersionMetadataResponse: Decodable {
        struct Row: Decodable {
            let externalVersionID: String
            let displayVersion: String?
            let error: String?
        }
        let results: [Row]?
        let error: String?
    }

    /// Resolves App Store marketing versions for several external IDs in one
    /// engine call. The Go side fetches them with a bounded worker pool.
    func versionDisplayNames(appID: Int64, bundleID: String?, externalVersionIDs: [String]) async -> [String: String] {
        guard !externalVersionIDs.isEmpty else { return [:] }
        var args = [
            "__version_metadata",
            "--platform=iphone",
            "--external-version-ids=\(externalVersionIDs.joined(separator: ","))"
        ]
        if appID != 0 {
            args.append("--app-id=\(appID)")
        } else if let bundleID, !bundleID.isEmpty {
            args.append("--bundle-identifier=\(bundleID)")
        }
        let result = await run(args)
        guard result.code == 0 else { return [:] }
        let candidates = result.output
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("{") && $0.hasSuffix("}") }
        guard let line = candidates.last, let data = line.data(using: .utf8),
              let response = try? JSONDecoder().decode(VersionMetadataResponse.self, from: data),
              let rows = response.results else { return [:] }
        var names: [String: String] = [:]
        for row in rows {
            if let version = row.displayVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty {
                names[row.externalVersionID] = version
            }
        }
        return names
    }

    /// Resolves the App Store marketing version for one external version ID.
    func versionDisplayName(appID: Int64, bundleID: String?, externalVersionID: String) async -> String? {
        var args = [
            "get-version-metadata",
            "--platform=iphone",
            "--external-version-id=\(externalVersionID)"
        ]
        if appID != 0 {
            args.append("--app-id=\(appID)")
        } else if let bundleID, !bundleID.isEmpty {
            args.append("--bundle-identifier=\(bundleID)")
        }
        let result = await run(args)
        guard result.code == 0 else { return nil }
        for entry in parseLogs(result.output).reversed() {
            if entry.success == true, let displayVersion = entry.displayVersion, !displayVersion.isEmpty {
                return displayVersion
            }
        }
        return nil
    }

    /// Reads Apple's Commerce purchase history and extracts what was actually
    /// paid for each app, when Apple exposes the amount in an invoice/item.
    func commercePayments() async throws -> CommerceHistoryResult {
        let result = await run(["__commerce_history"])
        let logs = parseLogs(result.output)
        if result.code != 0 {
            throw failure(logs: logs, result: result)
        }
        let candidates = result.output
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("{") && $0.hasSuffix("}") }
        guard let line = candidates.last, let data = line.data(using: .utf8) else {
            throw APIErrorEnvelope(
                code: "purchase_history_unavailable",
                message: "Purchase history returned no usable data.",
                hint: "Falling back to App Store listing prices."
            )
        }
        let decoded: CommerceHistoryResult
        do {
            decoded = try JSONDecoder().decode(CommerceHistoryResult.self, from: data)
        } catch {
            throw APIErrorEnvelope(
                code: "purchase_history_unavailable",
                message: "Could not read Apple's purchase history response.",
                hint: "Falling back to App Store listing prices.",
                raw: line
            )
        }
        if let error = decoded.error, !error.isEmpty {
            throw APIErrorEnvelope(code: "purchase_history_unavailable", message: error, hint: nil, raw: line)
        }
        return decoded
    }

    @discardableResult
    /// Requests cancellation of the active embedded-engine download. Partial data
    /// stays in `.tmp` so a later download call can resume with an HTTP Range request.
    nonisolated func cancelActiveDownload() {
        HeyDecryptCancel()
    }

    func download(appID: Int64?, bundleID: String?, externalVersionID: String? = nil, outputURL: URL) async throws -> URL {
        var args = ["download", "--platform=iphone", "--purchase", "--output=\(outputURL.path)"]
        if let appID, appID != 0 {
            // The numeric App Store ID is enough; passing a bundle ID makes
            // ipatool perform an extra lookup request before downloading.
            args.append("--app-id=\(appID)")
        } else if let bundleID, !bundleID.isEmpty {
            args.append("--bundle-identifier=\(bundleID)")
        }
        if let externalVersionID, !externalVersionID.isEmpty {
            args.append("--external-version-id=\(externalVersionID)")
        }
        let result = await run(args)
        let logs = parseLogs(result.output)
        if result.code != 0 {
            throw failure(logs: logs, result: result)
        }
        var produced = outputURL
        if let reported = logs.reversed().compactMap(\.output).first(where: { !$0.isEmpty }) {
            produced = URL(fileURLWithPath: reported)
        }
        guard FileManager.default.fileExists(atPath: produced.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: produced.path),
              let size = attrs[.size] as? NSNumber, size.int64Value > 0 else {
            throw APIErrorEnvelope(
                code: "download_failed",
                message: "No IPA was produced.",
                hint: "Try again, or check Setup → Diagnostics."
            )
        }
        return produced
    }
}
