#if os(macOS)
import Foundation
import Observation
import OSLog
import Shared

/// Direct Fireflies.ai GraphQL connection for TaskBoard v2.
/// Reads/stores the API key in macOS Keychain (`dev.taskboard.fireflies` / `api-key`)
/// with fallback to `~/.taskboard/secrets/fireflies_api_key`, calls `https://api.fireflies.ai/graphql`
/// directly from this Mac (no TaskBoard Brain hop), and triggers local call sync + autonomous agent dispatch.
@MainActor
@Observable
final class V2FirefliesService {
    static let shared = V2FirefliesService()

    struct RecentCall: Identifiable, Equatable, Sendable, Codable {
        let id: String
        let title: String
        let date: Date?
        let durationMinutes: Int?
    }

    private(set) var isConnected: Bool = false
    private(set) var hasStoredKey: Bool = false
    private(set) var accountEmail: String?
    private(set) var accountName: String?
    private(set) var recentCalls: [RecentCall] = []
    private(set) var lastCheckedAt: Date?
    private(set) var lastSyncedAt: Date?
    private(set) var checking: Bool = false
    private(set) var syncing: Bool = false
    private(set) var lastSyncSummary: String?
    private(set) var errorMessage: String?

    private static let logger = Logger(subsystem: "dev.taskboard.app", category: "V2Fireflies")
    private nonisolated static let endpointURL = URL(string: "https://api.fireflies.ai/graphql")!

    private nonisolated static var localSecretPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".taskboard/secrets/fireflies_api_key")
    }

    private nonisolated static var autoDispatchScriptPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskOS/taskos-autodispatch.py")
    }

    private init() {
        Task {
            await refreshStatusIfNeeded()
        }
    }

    var level: V2ConnectionLevel {
        if isConnected { return .ok }
        if hasStoredKey { return .attention }
        return .broken
    }

    var sidebarDetail: String {
        if isConnected {
            return "Direct API"
        }
        if hasStoredKey {
            return checking ? "Checking…" : "Check key"
        }
        return "Not connected"
    }

    func refreshStatusIfNeeded(force: Bool = false) async {
        if checking { return }
        if !force, let lastCheckedAt, Date().timeIntervalSince(lastCheckedAt) < 120, isConnected {
            return
        }
        checking = true
        defer { checking = false }

        let apiKey = await Task.detached(priority: .utility) {
            Self.loadAPIKey()
        }.value

        guard let apiKey, !apiKey.isEmpty else {
            hasStoredKey = false
            isConnected = false
            accountEmail = nil
            accountName = nil
            recentCalls = []
            errorMessage = nil
            lastCheckedAt = Date()
            return
        }

        hasStoredKey = true
        let result = await Task.detached(priority: .utility) {
            await Self.fetchAccountAndRecentCalls(apiKey: apiKey)
        }.value

        lastCheckedAt = Date()
        switch result {
        case .success(let payload):
            isConnected = true
            accountEmail = payload.email
            accountName = payload.name
            recentCalls = payload.calls
            errorMessage = nil
        case .failure(let err):
            isConnected = false
            errorMessage = err.localizedDescription
            Self.logger.error("Fireflies status check failed: \(err.localizedDescription, privacy: .public)")
        }
    }

    func saveAPIKey(_ rawKey: String) async throws {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "V2Fireflies", code: 1, userInfo: [NSLocalizedDescriptionKey: "Paste a Fireflies API key first."])
        }

        checking = true
        defer { checking = false }

        // Validate directly against Fireflies GraphQL before persisting
        let check = await Task.detached(priority: .utility) {
            await Self.fetchAccountAndRecentCalls(apiKey: trimmed)
        }.value

        switch check {
        case .failure(let err):
            throw err
        case .success(let payload):
            try await Task.detached(priority: .utility) {
                try V2Keychain.save(
                    service: V2Keychain.firefliesService,
                    account: V2Keychain.firefliesAccount,
                    value: trimmed
                )
                let path = Self.localSecretPath
                let dir = path.deletingLastPathComponent()
                let fm = FileManager.default
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
                let tmp = dir.appendingPathComponent(".fireflies_api_key.tmp.\(UUID().uuidString)")
                let data = Data((trimmed + "\n").utf8)
                if fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) {
                    if rename(tmp.path, path.path) != 0 {
                        try? fm.removeItem(at: tmp)
                    }
                }
            }.value

            hasStoredKey = true
            isConnected = true
            accountEmail = payload.email
            accountName = payload.name
            recentCalls = payload.calls
            lastCheckedAt = Date()
            errorMessage = nil
        }
    }

    func disconnect() {
        V2Keychain.delete(service: V2Keychain.firefliesService, account: V2Keychain.firefliesAccount)
        try? FileManager.default.removeItem(at: Self.localSecretPath)
        hasStoredKey = false
        isConnected = false
        accountEmail = nil
        accountName = nil
        recentCalls = []
        lastSyncSummary = nil
        errorMessage = nil
    }

    /// Runs direct Fireflies transcript sync + autonomous agent dispatch on open tasks.
    func syncCallsAndDispatchNow(dispatchAgents: Bool = true, onComplete: (() -> Void)? = nil) async {
        guard !syncing else { return }
        syncing = true
        errorMessage = nil
        defer { syncing = false }

        let output: (Int32, String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let tickArgs = dispatchAgents ? ["autopilot", "tick"] : ["autopilot", "tick", "--sync-only"]
                let res = BrainTransport.runBrainBin("taskboard-brain", args: tickArgs, stdinData: nil, timeoutSeconds: 60)
                if res.ok {
                    if let json = try? JSONSerialization.jsonObject(with: res.stdout) as? [String: Any],
                       let summary = json["summary"] as? String, !summary.isEmpty {
                        continuation.resume(returning: (0, summary))
                        return
                    }
                    let txt = res.stdoutText
                    continuation.resume(returning: (0, txt.isEmpty ? "Synced connectors and ran autonomous dispatch." : txt))
                    return
                }
                let scriptPath = Self.autoDispatchScriptPath.path
                if FileManager.default.fileExists(atPath: scriptPath) {
                    let args = dispatchAgents
                        ? [scriptPath, "--sync-fireflies", "--dispatch-now"]
                        : [scriptPath, "--sync-fireflies"]
                    continuation.resume(returning: Self.runPythonScriptSync(scriptPath: scriptPath, args: args, timeoutSeconds: 60))
                    return
                }
                let errMsg = res.launchError ?? (res.stderrText.isEmpty ? "Autopilot exited with status \(res.exitCode)." : res.stderrText)
                continuation.resume(returning: (res.exitCode, errMsg))
            }
        }

        lastSyncedAt = Date()
        if output.0 == 0 {
            lastSyncSummary = output.1.isEmpty ? "Synced Fireflies calls." : output.1.components(separatedBy: .newlines).last
            await refreshStatusIfNeeded(force: true)
            onComplete?()
        } else {
            errorMessage = output.1.isEmpty ? "Fireflies sync exited with status \(output.0)." : output.1
        }
    }

    // MARK: - Private Network & Key Helpers

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private nonisolated static let secureSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        return URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    private nonisolated static func runPythonScriptSync(scriptPath: String, args: [String], timeoutSeconds: Double = 60) -> (Int32, String) {
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            return (-1, "Auto-dispatch script not installed yet.")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = args
        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr
        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exitSem.signal() }
        do {
            try proc.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        final class Box: @unchecked Sendable { var data = Data() }
        let outBox = Box()
        let errBox = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if exitSem.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            proc.terminate()
            _ = exitSem.wait(timeout: .now() + 2)
            _ = group.wait(timeout: .now() + 2)
            return (-1, "Fireflies sync timed out after \(Int(timeoutSeconds))s.")
        }
        _ = group.wait(timeout: .now() + 3)
        let text = String(data: outBox.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errText = String(data: errBox.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (proc.terminationStatus, text.isEmpty ? errText : text)
    }

    private struct AccountPayload: Sendable {
        let email: String?
        let name: String?
        let calls: [RecentCall]
    }

    private nonisolated static func loadAPIKey() -> String? {
        if let fromKeychain = V2Keychain.read(
            service: V2Keychain.firefliesService,
            account: V2Keychain.firefliesAccount
        ), !fromKeychain.isEmpty {
            return fromKeychain
        }
        if let raw = try? String(contentsOf: localSecretPath, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try? V2Keychain.save(
                    service: V2Keychain.firefliesService,
                    account: V2Keychain.firefliesAccount,
                    value: trimmed
                )
                return trimmed
            }
        }
        return nil
    }

    private nonisolated static func fetchAccountAndRecentCalls(apiKey: String) async -> Result<AccountPayload, Error> {
        var req = URLRequest(url: endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("TaskBoard/2.0", forHTTPHeaderField: "User-Agent")

        let query = "{ user { email name } transcripts(limit: 8) { id title date duration } }"
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query]) else {
            return .failure(NSError(domain: "V2Fireflies", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to build Fireflies query."]))
        }
        req.httpBody = body

        do {
            let (data, response) = try await secureSession.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                return .failure(NSError(domain: "V2Fireflies", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: http.statusCode == 401
                        ? "Fireflies rejected this API key (HTTP 401)."
                        : "Fireflies returned HTTP \(http.statusCode)."
                ]))
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(NSError(domain: "V2Fireflies", code: 3, userInfo: [NSLocalizedDescriptionKey: "Unexpected response from Fireflies."]))
            }
            if let errors = json["errors"] as? [[String: Any]], let first = errors.first,
               let msg = first["message"] as? String {
                return .failure(NSError(domain: "V2Fireflies", code: 4, userInfo: [NSLocalizedDescriptionKey: msg]))
            }
            let dataObj = json["data"] as? [String: Any] ?? [:]
            let userObj = dataObj["user"] as? [String: Any] ?? [:]
            let email = userObj["email"] as? String
            let name = userObj["name"] as? String

            let rawTranscripts = dataObj["transcripts"] as? [[String: Any]] ?? []
            let calls: [RecentCall] = rawTranscripts.compactMap { item in
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Untitled call"
                var date: Date?
                if let ms = item["date"] as? Double {
                    date = Date(timeIntervalSince1970: ms / 1000.0)
                } else if let msInt = item["date"] as? Int64 {
                    date = Date(timeIntervalSince1970: Double(msInt) / 1000.0)
                }
                let durSec = item["duration"] as? Double
                let mins = durSec.map { max(1, Int(($0 / 60.0).rounded())) }
                return RecentCall(id: id, title: title, date: date, durationMinutes: mins)
            }
            return .success(AccountPayload(email: email, name: name, calls: calls))
        } catch {
            return .failure(error)
        }
    }
}
#endif
