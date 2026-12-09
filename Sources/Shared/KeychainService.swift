#if os(macOS)
import Foundation
import Security

package enum KeychainService {
    package static let service = "dev.taskboard.app"
    package static let notionAccount = "notion-token"

    private static func tokenQuery(_ account: String, service: String = service) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    package struct Failure: Error {
        let status: OSStatus
    }

    package static func readToken(account: String = notionAccount, service: String = service) throws -> String? {
        var query = tokenQuery(account, service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // Never block the main thread or background LaunchAgents on a modal SecurityAgent prompt.
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess,
           let data = result as? Data,
           let token = String(data: data, encoding: .utf8),
           !token.isEmpty {
            return token
        }
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecItemNotFound {
            if let cliToken = readViaSecurityCLI(service: service, account: account), !cliToken.isEmpty {
                return cliToken
            }
        }
        if status == errSecItemNotFound {
            return nil
        }
        throw Failure(status: status)
    }

    private static func readViaSecurityCLI(service: String, account: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
        let outPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }
        do {
            try proc.run()
        } catch {
            return nil
        }
        if sem.wait(timeout: .now() + 5.0) == .timedOut {
            proc.terminate()
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    package static func localAPIToken() throws -> String {
        let account = "taskos-local-api-token"
        if let token = try readToken(account: account), !token.isEmpty { return token }
        var bytes = [UInt8](repeating: 0, count: 32)
        let random = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard random == errSecSuccess else { throw Failure(status: random) }
        var query = tokenQuery(account)
        query[kSecValueData as String] = Data(Data(bytes).base64EncodedString().utf8)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw Failure(status: status) }
        guard let token = try readToken(account: account), !token.isEmpty else {
            throw Failure(status: errSecDecode)
        }
        return token
    }

    package static func saveToken(_ token: String, account: String = notionAccount, service: String = service) throws {
        let tokenQuery = tokenQuery(account, service: service)
        let fields = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(tokenQuery as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            var query = tokenQuery
            query[kSecValueData as String] = Data(token.utf8)
            status = SecItemAdd(query as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(tokenQuery as CFDictionary, fields as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    package static func deleteToken(account: String, service: String) throws {
        let status = SecItemDelete(tokenQuery(account, service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
#endif
