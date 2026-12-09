#if os(macOS)
import Foundation
import OSLog
import Security

enum V2KeychainError: LocalizedError, Sendable {
    case saveFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .saveFailed:
            return "Couldn’t save key to the macOS Keychain."
        }
    }
}

/// Resilient macOS Keychain helper for TaskBoard v2.
/// Tries `SecItemCopyMatching` with `kSecUseAuthenticationUISkip` (never prompts),
/// then falls back to `/usr/bin/security find-generic-password -w` (5s timeout).
/// Caches successful reads in memory for the session. Never prints or logs token values.
enum V2Keychain {
    static let notionService = "dev.taskboard.app"
    static let notionAccount = "notion-token"
    static let firefliesService = "dev.taskboard.fireflies"
    static let firefliesAccount = "api-key"

    enum Source: String, Sendable {
        case secitem
        case security
        case cache
        case none
    }

    struct ReadResult: Sendable, Equatable {
        let value: String?
        let source: Source
    }

    private static let logger = Logger(subsystem: "dev.taskboard.app", category: "V2Keychain")

    private final class SessionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String] = [:]

        func get(service: String, account: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key(service: service, account: account)]
        }

        func set(service: String, account: String, value: String) {
            lock.lock()
            defer { lock.unlock() }
            storage[key(service: service, account: account)] = value
        }

        func remove(service: String, account: String) {
            lock.lock()
            defer { lock.unlock() }
            storage.removeValue(forKey: key(service: service, account: account))
        }

        func removeAll() {
            lock.lock()
            defer { lock.unlock() }
            storage.removeAll()
        }

        private func key(service: String, account: String) -> String {
            "\(service)\u{0}\(account)"
        }
    }

    private static let cache = SessionCache()

    static func read(service: String, account: String) -> String? {
        readDetailed(service: service, account: account).value
    }

    static func readDetailed(
        service: String,
        account: String,
        bypassCache: Bool = false,
        secItemReader: (@Sendable (String, String) -> String?)? = nil,
        securityCLIReader: (@Sendable (String, String) -> String?)? = nil
    ) -> ReadResult {
        let usingCustomRunners = secItemReader != nil || securityCLIReader != nil
        if !bypassCache, !usingCustomRunners, let cached = cache.get(service: service, account: account) {
            return ReadResult(value: cached, source: .cache)
        }

        let secReader = secItemReader ?? defaultSecItemRead
        if let token = secReader(service, account), !token.isEmpty {
            if !usingCustomRunners {
                cache.set(service: service, account: account, value: token)
                logger.info("keychain read status=found source=secitem")
            }
            return ReadResult(value: token, source: .secitem)
        }

        let cliReader = securityCLIReader ?? defaultSecurityCLIRead
        if let token = cliReader(service, account), !token.isEmpty {
            if !usingCustomRunners {
                cache.set(service: service, account: account, value: token)
                logger.info("keychain read status=found source=security")
            }
            return ReadResult(value: token, source: .security)
        }

        if !usingCustomRunners {
            logger.info("keychain read status=not found source=none")
        }
        return ReadResult(value: nil, source: .none)
    }

    static func save(service: String, account: String, value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = Data(trimmed.utf8)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            cache.set(service: service, account: account, value: trimmed)
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw V2KeychainError.saveFailed(addStatus)
            }
            cache.set(service: service, account: account, value: trimmed)
            return
        }

        // Only delete and re-add on duplicate item conflicts; avoid deleting existing items on transient/auth errors.
        guard updateStatus == errSecDuplicateItem else {
            throw V2KeychainError.saveFailed(updateStatus)
        }
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw V2KeychainError.saveFailed(addStatus)
        }
        cache.set(service: service, account: account, value: trimmed)
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        cache.remove(service: service, account: account)
    }

    static func clearCache(service: String? = nil, account: String? = nil) {
        if let service, let account {
            cache.remove(service: service, account: account)
        } else {
            cache.removeAll()
        }
    }

    // MARK: - Default Readers

    private static let defaultSecItemRead: @Sendable (String, String) -> String? = { service, account in
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let defaultSecurityCLIRead: @Sendable (String, String) -> String? = { service, account in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = [
            "find-generic-password",
            "-s", service,
            "-a", account,
            "-w"
        ]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            done.signal()
        }

        do {
            try process.run()
        } catch {
            return nil
        }

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let box = DataBox()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            box.data = stdout.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let waitResult = done.wait(timeout: .now() + 5.0)
        if waitResult == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 0.5)
            return nil
        }

        _ = readGroup.wait(timeout: .now() + 1.0)
        guard process.terminationStatus == 0,
              let raw = String(data: box.data, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - CLI Self-Test (--selftest-keychain)

    @MainActor
    static func runSelfTestCLI() -> Int32 {
        let notionResult = readDetailed(
            service: notionService,
            account: notionAccount,
            bypassCache: true
        )
        if let token = notionResult.value {
            print("Notion (\(notionService) / \(notionAccount)): found (len=\(token.count), source=\(notionResult.source.rawValue))")
            let status = checkNotionUsersMeStatus(token: token)
            if let status {
                print("Notion GET /v1/users/me: HTTP \(status)")
            } else {
                print("Notion GET /v1/users/me: request failed")
            }
        } else {
            print("Notion (\(notionService) / \(notionAccount)): not found (len=0, source=none)")
        }

        let workspaces = V2SlackAccounts.shared.workspaces
        if workspaces.isEmpty {
            print("Slack workspaces: none indexed")
        } else {
            for ws in workspaces {
                let res = readDetailed(
                    service: V2SlackAccounts.keychainService,
                    account: ws.teamID,
                    bypassCache: true
                )
                if let token = res.value {
                    print("Slack [\(ws.teamName) / \(ws.teamID)]: found (len=\(token.count), source=\(res.source.rawValue))")
                } else {
                    print("Slack [\(ws.teamName) / \(ws.teamID)]: not found (len=0, source=none)")
                }
            }
        }
        return 0
    }

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static func checkNotionUsersMeStatus(token: String) -> Int? {
        guard let url = URL(string: "https://api.notion.com/v1/users/me") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("2025-09-03", forHTTPHeaderField: "Notion-Version")

        final class StatusBox: @unchecked Sendable {
            var code: Int?
        }
        let box = StatusBox()
        let sem = DispatchSemaphore(value: 0)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        session.dataTask(with: request) { _, response, _ in
            box.code = (response as? HTTPURLResponse)?.statusCode
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 12.0)
        session.invalidateAndCancel()
        return box.code
    }

    // MARK: - Unit-Style Self-Test (--selftest-draft-meta)

    static func selfTestFallback() -> [String] {
        var failures: [String] = []

        // 1. SecItem succeeds -> returns .secitem, does not invoke CLI fallback
        final class Counter: @unchecked Sendable {
            var count = 0
        }
        let cliCalls1 = Counter()
        let res1 = readDetailed(
            service: "test.svc",
            account: "acct-1",
            bypassCache: true,
            secItemReader: { _, _ in "fake-secitem-val" },
            securityCLIReader: { _, _ in
                cliCalls1.count += 1
                return "fake-cli-val"
            }
        )
        if res1.value != "fake-secitem-val" || res1.source != .secitem {
            failures.append("V2Keychain.selfTestFallback: expected .secitem hit, got source=\(res1.source.rawValue)")
        }
        if cliCalls1.count != 0 {
            failures.append("V2Keychain.selfTestFallback: CLI fallback should not run when SecItem succeeds")
        }

        // 2. SecItem returns nil -> falls back to /usr/bin/security runner
        let cliCalls2 = Counter()
        let res2 = readDetailed(
            service: "test.svc",
            account: "acct-2",
            bypassCache: true,
            secItemReader: { _, _ in nil },
            securityCLIReader: { _, _ in
                cliCalls2.count += 1
                return "fake-cli-val"
            }
        )
        if res2.value != "fake-cli-val" || res2.source != .security || cliCalls2.count != 1 {
            failures.append("V2Keychain.selfTestFallback: expected .security fallback hit, got source=\(res2.source.rawValue) calls=\(cliCalls2.count)")
        }

        // 3. Both return nil -> returns nil with .none
        let res3 = readDetailed(
            service: "test.svc",
            account: "acct-3",
            bypassCache: true,
            secItemReader: { _, _ in nil },
            securityCLIReader: { _, _ in nil }
        )
        if res3.value != nil || res3.source != .none {
            failures.append("V2Keychain.selfTestFallback: expected nil/.none when both readers fail")
        }

        return failures
    }
}
#endif
