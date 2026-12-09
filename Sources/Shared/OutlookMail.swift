#if os(macOS)
import AppKit
import CryptoKit
import Foundation
import Network
import Security

// MARK: - Identity, Auth Mode & Errors

package enum OutlookIdentity {
    package static let preferredAccount = ""
    package static let defaultTenantID = "common"
    package static let defaultClientID = ""
    fileprivate static let legacyTenantID = ""
    fileprivate static let legacyClientID = ""
    package static let scopes: [String] = [
        "offline_access",
        "openid",
        "profile",
        "email",
        "https://graph.microsoft.com/User.Read",
        "https://graph.microsoft.com/Mail.ReadWrite",
        "https://graph.microsoft.com/Mail.Send"
    ]
    package static let pinnedRedirectURI = "http://localhost:8766"
    package static let pinnedPort: UInt16 = 8766

    package static func isOutlookAddress(_ address: String, connectedAccount: String? = nil) -> Bool {
        let low = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return false }
        if let connected = connectedAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !connected.isEmpty {
            return low == connected
        }
        return low == preferredAccount
    }
}

package enum OutlookAuthMode: String, CaseIterable, Identifiable, Sendable {
    case publicPKCE = "public_pkce"
    case clientSecret = "client_secret"

    package var id: String { rawValue }

    package var label: String {
        switch self {
        case .publicPKCE: return "PKCE (No secret)"
        case .clientSecret: return "Client Secret"
        }
    }

    package var azureHint: String {
        switch self {
        case .publicPKCE:
            return "In Azure Portal -> App registrations -> Authentication: enable \"Allow public client flows\" and add Mobile & desktop redirect URI http://127.0.0.1 (no expiring secret needed)."
        case .clientSecret:
            return "In Azure Portal -> App registrations -> Certificates & secrets: create a new client secret and paste it below. Uses your existing redirect URI http://localhost:8766."
        }
    }
}

package enum OutlookSendingError: LocalizedError, Equatable {
    case missingConfig
    case missingSecret
    case secretExpired
    case publicClientDisabled
    case redirectMismatch
    case callback
    case consent
    case browser
    case wrongAccount(String)
    case disconnected
    case invalidDraft
    case permission
    case unavailable
    case rejected(Int, String?)

    package var errorDescription: String? {
        switch self {
        case .missingConfig:
            return "Enter your Azure Tenant ID and Application (Client) ID first."
        case .missingSecret:
            return "Paste your Azure Client Secret, or switch to PKCE (No secret) mode."
        case .secretExpired:
            return "The Azure client secret has expired (AADSTS7000222). Create a new secret in Azure Portal or switch to PKCE (No secret) mode."
        case .publicClientDisabled:
            return "Azure requires either a Client Secret or Public Client flows enabled (AADSTS7000218). In Azure Portal -> Authentication, turn on \"Allow public client flows\" and add Mobile & desktop redirect URI http://127.0.0.1."
        case .redirectMismatch:
            return "Redirect URI not registered in Azure (AADSTS50011). Add http://127.0.0.1 under Mobile & desktop applications (for PKCE) or http://localhost:8766 (for Client Secret)."
        case .callback:
            return "The Microsoft sign-in callback did not arrive. Try Connect Outlook again."
        case .consent:
            return "Microsoft did not grant offline Outlook mail access. Reconnect and approve Mail.ReadWrite and Mail.Send."
        case .browser:
            return "Could not open Microsoft sign-in in your browser."
        case let .wrongAccount(actual):
            return "Microsoft did not return a valid email address for this account (\(actual)). Try signing in with your Microsoft 365 or Outlook.com account."
        case .disconnected:
            return "Outlook is disconnected or expired. Reconnect in Settings -> Connections -> Outlook."
        case .invalidDraft:
            return "Check the email To, Cc, Bcc, Subject, and body before sending."
        case .permission:
            return "Microsoft Graph denied mail permission. Check Mail.ReadWrite and Mail.Send permissions and reconnect."
        case .unavailable:
            return "Microsoft Graph is temporarily unavailable. Try again."
        case let .rejected(code, detail):
            if let detail, !detail.isEmpty {
                return "Outlook request failed (HTTP \(code)): \(detail)"
            }
            return "Outlook request failed (HTTP \(code))."
        }
    }

    static func classifyOAuthError(status: Int, code: String?, description: String?) -> OutlookSendingError {
        let desc = (description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if desc.contains("AADSTS7000222") { return .secretExpired }
        if desc.contains("AADSTS7000218") { return .publicClientDisabled }
        if desc.contains("AADSTS50011") { return .redirectMismatch }
        if code == "invalid_grant" || desc.contains("AADSTS70008") || desc.contains("AADSTS50173") {
            return .disconnected
        }
        if code == "invalid_client" {
            return desc.lowercased().contains("expired") ? .secretExpired : .missingSecret
        }
        if status >= 500 || status == 429 { return .unavailable }
        if status == 401 || status == 403 { return .permission }
        return .rejected(status, desc.isEmpty ? code : String(desc.prefix(220)))
    }
}

// MARK: - OAuth PKCE Builder & Loopback Callback Listener

struct OutlookAuthorization {
    let tenantID: String
    let clientID: String
    let clientSecret: String?
    let verifier: String
    let state: String
    let redirectURI: String

    static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw OutlookSendingError.unavailable
        }
        return Data(bytes).gmailBase64URL
    }

    func consentURL(loginHint: String? = nil) -> URL {
        let safeTenant = tenantID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "common"
        var url = URLComponents(string: "https://login.microsoftonline.com/\(safeTenant)/oauth2/v2.0/authorize")!
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).gmailBase64URL
        var items: [URLQueryItem] = [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_mode", value: "query"),
            .init(name: "scope", value: OutlookIdentity.scopes.joined(separator: " ")),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "prompt", value: "select_account")
        ]
        if let hint = loginHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            items.append(.init(name: "login_hint", value: hint))
        }
        url.queryItems = items
        return url.url!
    }

    static func callback(_ target: String, state: String) -> Result<String, OutlookSendingError>? {
        guard target.hasPrefix("/?"), let items = URLComponents(string: target)?.queryItems else { return nil }
        let states = items.filter { $0.name == "state" }
        guard states.count == 1, states.first?.value == state else { return nil }
        if let err = items.first(where: { $0.name == "error" })?.value {
            let desc = items.first(where: { $0.name == "error_description" })?.value
            return .failure(OutlookSendingError.classifyOAuthError(status: 400, code: err, description: desc))
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else { return nil }
        return .success(code)
    }

    func exchangeParameters(code: String) -> [URLQueryItem] {
        var params: [URLQueryItem] = [
            .init(name: "client_id", value: clientID),
            .init(name: "grant_type", value: "authorization_code"),
            .init(name: "code", value: code),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "code_verifier", value: verifier),
            .init(name: "scope", value: OutlookIdentity.scopes.joined(separator: " "))
        ]
        if let secret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            params.append(.init(name: "client_secret", value: secret))
        }
        return params
    }
}

private final class OutlookLoopback: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.taskboard.taskos.outlook.loopback")
    private var listeners: [NWListener] = []
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    let events: AsyncThrowingStream<String, Error>
    private let state: String
    private let fixedRedirectURI: String?
    private var sockets: [ObjectIdentifier: NWConnection] = [:]
    private var handled = false
    private var yieldedRedirect = false

    init(state: String, pinnedPort: UInt16?) throws {
        self.state = state
        self.fixedRedirectURI = pinnedPort.map { "http://localhost:\($0)" }
        (events, continuation) = AsyncThrowingStream.makeStream()

        if let pinnedPort, let nwPort = NWEndpoint.Port(rawValue: pinnedPort) {
            // Listen on both 127.0.0.1 and ::1 so browsers resolving localhost over IPv4 or IPv6 always land cleanly.
            var startedAny = false
            for host in [NWEndpoint.Host("127.0.0.1"), NWEndpoint.Host("::1")] {
                let params = NWParameters.tcp
                params.requiredLocalEndpoint = .hostPort(host: host, port: nwPort)
                if let listener = try? NWListener(using: params) {
                    listeners.append(listener)
                    startedAny = true
                }
            }
            guard startedAny else { throw OutlookSendingError.callback }
        } else {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            do {
                listeners = [try NWListener(using: params)]
            } catch {
                throw OutlookSendingError.callback
            }
        }

        for listener in listeners {
            listener.stateUpdateHandler = { [weak self, weak listener] update in
                guard let self, let listener else { return }
                self.listenerChanged(listener, update: update)
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
        }

        queue.asyncAfter(deadline: .now() + 180) { [weak self] in
            self?.continuation.finish(throwing: OutlookSendingError.callback)
        }
    }

    func stop() {
        queue.async { [self] in
            for listener in listeners { listener.cancel() }
            listeners.removeAll()
            for socket in sockets.values { socket.cancel() }
            sockets.removeAll()
            continuation.finish()
        }
    }

    private func listenerChanged(_ listener: NWListener, update: NWListener.State) {
        switch update {
        case .ready:
            guard !yieldedRedirect else { return }
            if let fixedRedirectURI {
                yieldedRedirect = true
                continuation.yield(fixedRedirectURI)
            } else if let port = listener.port, port.rawValue != 0 {
                yieldedRedirect = true
                continuation.yield("http://127.0.0.1:\(port.rawValue)")
            } else {
                continuation.finish(throwing: OutlookSendingError.callback)
            }
        case .failed:
            // Only fail if no listener has become ready and all failed
            if !yieldedRedirect && listeners.count <= 1 {
                continuation.finish(throwing: OutlookSendingError.callback)
            }
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !handled, sockets.count < 8 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        sockets[id] = connection
        connection.start(queue: queue)
        read(connection, received: Data())
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            guard let connection else { return }
            self?.close(connection)
        }
    }

    private func read(_ connection: NWConnection, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak connection] data, _, done, error in
            guard let self, let connection, self.sockets[ObjectIdentifier(connection)] != nil else { return }
            let buffer = received + (data ?? Data())
            if buffer.count <= 8192, let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, request: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil || buffer.count >= 8192 {
                self.close(connection)
            } else {
                self.read(connection, received: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: String) {
        let line = request.components(separatedBy: "\r\n")[0].split(separator: " ")
        var result: Result<String, OutlookSendingError>?
        if !handled, line.count == 3, line[0] == "GET", line[2].hasPrefix("HTTP/1.") {
            result = OutlookAuthorization.callback(String(line[1]), state: state)
        }
        if result != nil { handled = true }
        let status = result == nil ? "400 Bad Request" : "200 OK"
        let body = result == nil
            ? "Invalid sign-in callback."
            : "Outlook connected to TaskBoard! You can close this tab and return to TaskBoard."
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self, weak connection] _ in
            guard let self, let connection else { return }
            self.close(connection)
            switch result {
            case let .success(code): self.continuation.yield(code)
            case let .failure(error): self.continuation.finish(throwing: error)
            case nil: break
            }
        })
    }

    private func close(_ connection: NWConnection) {
        sockets.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }
}

// MARK: - Microsoft Graph Mail API

private final class OutlookSessionDelegate: NSObject, URLSessionTaskDelegate {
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

struct OutlookGraphAPI {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let transport: Transport
    private static let graphBase = URL(string: "https://graph.microsoft.com/v1.0/")!

    init(transport: Transport? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: OutlookSessionDelegate(), delegateQueue: nil)
        self.transport = transport ?? { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw OutlookSendingError.unavailable }
            return (data, http)
        }
    }

    struct Token: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        let scope: String?
    }

    private struct OAuthErrorResponse: Decodable {
        let error: String?
        let error_description: String?
    }

    private struct GraphErrorEnvelope: Decodable {
        struct Detail: Decodable {
            let code: String?
            let message: String?
        }
        let error: Detail?
    }

    private struct Profile: Decodable {
        let mail: String?
        let userPrincipalName: String?
        let displayName: String?
    }

    private struct GraphEmailAddress: Decodable {
        let name: String?
        let address: String?

        var formatted: String {
            let addr = (address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nm = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if nm.isEmpty || nm.caseInsensitiveCompare(addr) == .orderedSame { return addr }
            return "\(nm) <\(addr)>"
        }
    }

    private struct GraphRecipient: Decodable {
        let emailAddress: GraphEmailAddress?
    }

    private struct GraphBody: Decodable {
        let contentType: String?
        let content: String?
    }

    private struct GraphMessage: Decodable {
        let id: String?
        let conversationId: String?
        let receivedDateTime: String?
        let sentDateTime: String?
        let subject: String?
        let bodyPreview: String?
        let body: GraphBody?
        let from: GraphRecipient?
        let toRecipients: [GraphRecipient]?
        let ccRecipients: [GraphRecipient]?
        let isRead: Bool?
        let isDraft: Bool?

        var effectiveISO: String {
            receivedDateTime ?? sentDateTime ?? ""
        }

        var parsedDate: Date? {
            let raw = effectiveISO
            guard !raw.isEmpty else { return nil }
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = frac.date(from: raw) { return d }
            let basic = ISO8601DateFormatter()
            basic.formatOptions = [.withInternetDateTime]
            return basic.date(from: raw)
        }

        var fromString: String { from?.emailAddress?.formatted ?? "" }
        var toString: String { (toRecipients ?? []).compactMap { $0.emailAddress?.formatted }.filter { !$0.isEmpty }.joined(separator: ", ") }
        var ccString: String { (ccRecipients ?? []).compactMap { $0.emailAddress?.formatted }.filter { !$0.isEmpty }.joined(separator: ", ") }
    }

    private struct MessageListPage: Decodable {
        let value: [GraphMessage]?
    }

    func exchange(tenantID: String, parameters: [URLQueryItem]) async throws -> Token {
        let safeTenant = tenantID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "organizations"
        guard let url = URL(string: "https://login.microsoftonline.com/\(safeTenant)/oauth2/v2.0/token") else {
            throw OutlookSendingError.missingConfig
        }
        var form = URLComponents()
        form.queryItems = parameters
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)

        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            let err = try? JSONDecoder().decode(OAuthErrorResponse.self, from: data)
            throw OutlookSendingError.classifyOAuthError(
                status: response.statusCode,
                code: err?.error,
                description: err?.error_description
            )
        }
        guard let tok = try? JSONDecoder().decode(Token.self, from: data),
              !tok.access_token.isEmpty, tok.expires_in > 0 else {
            throw OutlookSendingError.unavailable
        }
        return tok
    }

    func me(token: String) async throws -> (email: String, displayName: String) {
        let profile: Profile = try await get(
            path: "me",
            query: [.init(name: "$select", value: "mail,userPrincipalName,displayName")],
            token: token
        )
        let email = (profile.mail ?? profile.userPrincipalName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !email.isEmpty else { throw OutlookSendingError.unavailable }
        return (email, profile.displayName ?? email)
    }

    func searchMessages(query: String, limit: Int = 15, token: String) async throws -> [GmailSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let clamped = max(1, min(limit, 50))
        let safeQuery = trimmed.replacingOccurrences(of: "\"", with: "")
        let page: MessageListPage = try await get(
            path: "me/messages",
            query: [
                .init(name: "$search", value: "\"\(safeQuery)\""),
                .init(name: "$top", value: String(clamped)),
                .init(name: "$select", value: "id,conversationId,receivedDateTime,sentDateTime,from,toRecipients,ccRecipients,subject,bodyPreview,isRead,isDraft")
            ],
            extraHeaders: ["ConsistencyLevel": "eventual"],
            token: token
        )
        return (page.value ?? []).map { msg in
            var labels = ["OUTLOOK"]
            if msg.isRead == false { labels.append("UNREAD") }
            if msg.isDraft == true { labels.append("DRAFT") }
            return GmailSearchHit(
                id: msg.id ?? "",
                threadId: msg.conversationId ?? msg.id ?? "",
                date: msg.effectiveISO,
                from: msg.fromString,
                to: msg.toString,
                cc: msg.ccString,
                subject: msg.subject ?? "",
                snippet: String((msg.bodyPreview ?? "").prefix(400)),
                labelIds: labels
            )
        }
    }

    func recentMessages(folder: String, sinceDays: Int, limit: Int, direction: String, token: String) async throws -> [GmailRecentMessage] {
        let clamped = max(1, min(limit, 100))
        let cutoff = Date().addingTimeInterval(-Double(max(1, sinceDays)) * 86_400)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let cutoffStr = iso.string(from: cutoff)

        let page: MessageListPage = try await get(
            path: "me/mailFolders/\(folder)/messages",
            query: [
                .init(name: "$filter", value: "receivedDateTime ge \(cutoffStr)"),
                .init(name: "$orderby", value: "receivedDateTime desc"),
                .init(name: "$top", value: String(clamped)),
                .init(name: "$select", value: "id,conversationId,receivedDateTime,sentDateTime,from,toRecipients,ccRecipients,subject,bodyPreview,isRead,isDraft")
            ],
            token: token
        )
        return (page.value ?? []).compactMap { msg -> GmailRecentMessage? in
            guard msg.isDraft != true, let dt = msg.parsedDate else { return nil }
            var labels = ["OUTLOOK", folder.uppercased()]
            if msg.isRead == false { labels.append("UNREAD") }
            return GmailRecentMessage(
                id: msg.id ?? "",
                threadID: msg.conversationId ?? msg.id ?? "",
                dateISO: iso.string(from: dt),
                timestamp: dt.timeIntervalSince1970,
                from: String(msg.fromString.prefix(220)),
                to: String(msg.toString.prefix(320)),
                cc: String(msg.ccString.prefix(240)),
                subject: String((msg.subject ?? "").prefix(240)),
                snippet: String((msg.bodyPreview ?? "").prefix(500)),
                labelIds: labels,
                direction: direction
            )
        }
    }

    func fullThread(conversationID: String, token: String) async throws -> [GmailFullMessage] {
        let trimmed = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { throw OutlookSendingError.unavailable }
        let escaped = trimmed.replacingOccurrences(of: "'", with: "''")
        let page: MessageListPage = try await get(
            path: "me/messages",
            query: [
                .init(name: "$filter", value: "conversationId eq '\(escaped)'"),
                .init(name: "$top", value: "25"),
                .init(name: "$select", value: "id,conversationId,receivedDateTime,sentDateTime,from,toRecipients,ccRecipients,subject,bodyPreview,body,isRead")
            ],
            extraHeaders: ["Prefer": "outlook.body-content-type=\"text\""],
            token: token
        )
        let sorted = (page.value ?? []).sorted { ($0.parsedDate ?? .distantPast) < ($1.parsedDate ?? .distantPast) }
        return sorted.map { msg in
            let bodyRaw = (msg.body?.content ?? msg.bodyPreview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return GmailFullMessage(
                id: msg.id ?? "",
                threadId: msg.conversationId ?? trimmed,
                date: msg.effectiveISO,
                from: msg.fromString,
                to: msg.toString,
                cc: msg.ccString,
                subject: msg.subject ?? "",
                snippet: String((msg.bodyPreview ?? "").prefix(400)),
                body: String(bodyRaw.prefix(8000)),
                labelIds: ["OUTLOOK"]
            )
        }
    }

    static func buildSendMailPayload(message: GmailMessage) throws -> Data {
        func mapRecipients(_ addrs: [String]) -> [[String: [String: String]]] {
            addrs.map { ["emailAddress": ["address": $0]] }
        }
        var msgObj: [String: Any] = [
            "subject": message.subject,
            "body": [
                "contentType": "Text",
                "content": message.body
            ],
            "toRecipients": mapRecipients(message.to)
        ]
        if !message.cc.isEmpty {
            msgObj["ccRecipients"] = mapRecipients(message.cc)
        }
        if !message.bcc.isEmpty {
            msgObj["bccRecipients"] = mapRecipients(message.bcc)
        }
        let body: [String: Any] = [
            "message": msgObj,
            "saveToSentItems": true
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }

    func send(_ message: GmailMessage, token: String) async throws -> String {
        let payload = try Self.buildSendMailPayload(message: message)
        let url = Self.graphBase.appendingPathComponent("me/sendMail")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload

        let (data, response) = try await perform(req)
        guard (200...299).contains(response.statusCode) else {
            let env = try? JSONDecoder().decode(GraphErrorEnvelope.self, from: data)
            if response.statusCode == 401 { throw OutlookSendingError.disconnected }
            if response.statusCode == 403 { throw OutlookSendingError.permission }
            if response.statusCode >= 500 || response.statusCode == 429 { throw OutlookSendingError.unavailable }
            throw OutlookSendingError.rejected(response.statusCode, env?.error?.message)
        }
        return "outlook-\(UUID().uuidString.lowercased())"
    }

    private func get<Value: Decodable>(
        path: String,
        query: [URLQueryItem] = [],
        extraHeaders: [String: String] = [:],
        token: String
    ) async throws -> Value {
        var comps = URLComponents(url: Self.graphBase.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            let env = try? JSONDecoder().decode(GraphErrorEnvelope.self, from: data)
            if response.statusCode == 401 { throw OutlookSendingError.disconnected }
            if response.statusCode == 403 { throw OutlookSendingError.permission }
            if response.statusCode >= 500 || response.statusCode == 429 { throw OutlookSendingError.unavailable }
            throw OutlookSendingError.rejected(response.statusCode, env?.error?.message)
        }
        guard let decoded = try? JSONDecoder().decode(Value.self, from: data) else {
            throw OutlookSendingError.unavailable
        }
        return decoded
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport(request)
        } catch let err as OutlookSendingError {
            throw err
        } catch {
            throw OutlookSendingError.unavailable
        }
    }
}

// MARK: - OutlookSender (Keychain OAuth + Graph Delivery + Brain host Read-Only Sync)

@MainActor
package final class OutlookSender: MessageSender {
    package static let shared = OutlookSender()
    package static let service = "dev.taskboard.taskos.outlook"
    package static let preferences = UserDefaults(suiteName: service) ?? .standard
    package static let connectedKey = "outlookConnectedAccount"
    package static let tenantIDKey = "outlookTenantID"
    package static let clientIDKey = "outlookClientID"
    package static let authModeKey = "outlookAuthMode"
    package static let refreshTokenAccount = "refresh_token"
    package static let clientSecretAccount = "client_secret"

    private let api = OutlookGraphAPI()
    private var access: (token: String, expires: Date)?
    private var accountGeneration = 0

    package var account: String? {
        let raw = Self.preferences.string(forKey: Self.connectedKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    package var isConnected: Bool { account != nil }

    package var tenantID: String {
        let raw = Self.preferences.string(forKey: Self.tenantIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty, raw.caseInsensitiveCompare(OutlookIdentity.legacyTenantID) != .orderedSame else {
            return OutlookIdentity.defaultTenantID
        }
        return raw
    }

    package var clientID: String {
        let raw = Self.preferences.string(forKey: Self.clientIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty, raw.caseInsensitiveCompare(OutlookIdentity.legacyClientID) != .orderedSame else {
            return OutlookIdentity.defaultClientID
        }
        return raw
    }

    package var authMode: OutlookAuthMode {
        let raw = Self.preferences.string(forKey: Self.authModeKey) ?? ""
        return OutlookAuthMode(rawValue: raw) ?? .publicPKCE
    }

    package var hasStoredClientSecret: Bool {
        guard let sec = try? KeychainService.readToken(account: Self.clientSecretAccount, service: Self.service) else {
            return false
        }
        return !sec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    package func saveConfig(tenantID: String, clientID: String, authMode: OutlookAuthMode, clientSecret: String?) throws {
        let cleanTenant = tenantID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanClient = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTenant.isEmpty, !cleanClient.isEmpty else { throw OutlookSendingError.missingConfig }
        Self.preferences.set(cleanTenant, forKey: Self.tenantIDKey)
        Self.preferences.set(cleanClient, forKey: Self.clientIDKey)
        Self.preferences.set(authMode.rawValue, forKey: Self.authModeKey)
        if let secret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            try KeychainService.saveToken(secret, account: Self.clientSecretAccount, service: Self.service)
        }
    }

    package func connect(
        tenantID: String? = nil,
        clientID: String? = nil,
        authMode: OutlookAuthMode? = nil,
        clientSecret: String? = nil
    ) async throws -> String {
        let resolvedTenant = (tenantID ?? self.tenantID).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedClient = (clientID ?? self.clientID).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMode = authMode ?? self.authMode
        guard !resolvedTenant.isEmpty, !resolvedClient.isEmpty else { throw OutlookSendingError.missingConfig }

        var resolvedSecret: String? = nil
        if resolvedMode == .clientSecret {
            let incoming = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
            let stored = (try? KeychainService.readToken(account: Self.clientSecretAccount, service: Self.service))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let effective = (incoming?.isEmpty == false) ? incoming : stored
            guard let effective, !effective.isEmpty else { throw OutlookSendingError.missingSecret }
            resolvedSecret = effective
        }

        try saveConfig(
            tenantID: resolvedTenant,
            clientID: resolvedClient,
            authMode: resolvedMode,
            clientSecret: resolvedSecret
        )

        let state = try OutlookAuthorization.random()
        let verifier = try OutlookAuthorization.random()
        let pinnedPort: UInt16? = (resolvedMode == .clientSecret) ? OutlookIdentity.pinnedPort : nil
        let listener = try OutlookLoopback(state: state, pinnedPort: pinnedPort)
        defer { listener.stop() }

        var events = listener.events.makeAsyncIterator()
        guard let redirectURI = try await events.next() else { throw OutlookSendingError.callback }

        let flow = OutlookAuthorization(
            tenantID: resolvedTenant,
            clientID: resolvedClient,
            clientSecret: resolvedSecret,
            verifier: verifier,
            state: state,
            redirectURI: redirectURI
        )
        guard NSWorkspace.shared.open(flow.consentURL(loginHint: nil)) else {
            throw OutlookSendingError.browser
        }
        guard let code = try await events.next() else { throw OutlookSendingError.callback }

        let token = try await api.exchange(tenantID: resolvedTenant, parameters: flow.exchangeParameters(code: code))
        guard let refresh = token.refresh_token, !refresh.isEmpty else { throw OutlookSendingError.consent }

        let profile = try await api.me(token: token.access_token)
        guard profile.email.contains("@") else {
            throw OutlookSendingError.wrongAccount(profile.email)
        }

        try saveRefresh(refresh)
        accountGeneration += 1
        Self.preferences.set(profile.email, forKey: Self.connectedKey)
        remember(token)
        Self.syncBrainOutlookToken(
            account: profile.email,
            tenantID: resolvedTenant,
            clientID: resolvedClient,
            clientSecret: resolvedSecret,
            authMode: resolvedMode,
            refreshToken: refresh
        )
        return profile.email
    }

    package func disconnect() throws {
        try? KeychainService.deleteToken(account: Self.refreshTokenAccount, service: Self.service)
        try? KeychainService.deleteToken(account: Self.clientSecretAccount, service: Self.service)
        accountGeneration += 1
        access = nil
        Self.preferences.removeObject(forKey: Self.connectedKey)
        let localSecret = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".taskboard/secrets/outlook/token.json")
        try? FileManager.default.removeItem(at: localSecret)
    }

    package func testConnection() async throws -> String {
        let profile = try await withAccess { try await api.me(token: $0) }
        return profile.email
    }

    package func searchMessages(query: String, limit: Int = 15) async throws -> [GmailSearchHit] {
        try await withAccess { try await api.searchMessages(query: query, limit: limit, token: $0) }
    }

    package func recentMessages(folder: String, sinceDays: Int, limit: Int, direction: String) async throws -> [GmailRecentMessage] {
        try await withAccess {
            try await api.recentMessages(folder: folder, sinceDays: sinceDays, limit: limit, direction: direction, token: $0)
        }
    }

    package func fullThread(conversationID: String) async throws -> [GmailFullMessage] {
        try await withAccess { try await api.fullThread(conversationID: conversationID, token: $0) }
    }

    package func prepare(_ draft: EmailDraft) async throws -> PreparedEmail {
        guard let connected = account else { throw OutlookSendingError.disconnected }
        let from = OutlookIdentity.isOutlookAddress(draft.from, connectedAccount: connected) ? connected : connected
        let msg = try GmailMessage(draft: draft, from: from)
        return PreparedEmail(message: msg, reply: nil)
    }

    package func send(_ prepared: PreparedEmail) async throws -> String {
        guard let connected = account,
              OutlookIdentity.isOutlookAddress(prepared.message.from, connectedAccount: connected) else {
            throw OutlookSendingError.disconnected
        }
        let token = try await accessToken()
        do {
            return try await api.send(prepared.message, token: token)
        } catch OutlookSendingError.disconnected {
            access = nil
            throw OutlookSendingError.disconnected
        }
    }

    private func withAccess<Value>(_ work: (String) async throws -> Value) async throws -> Value {
        let token = try await accessToken()
        do {
            return try await work(token)
        } catch OutlookSendingError.disconnected {
            if access?.token == token { access = nil }
            return try await work(accessToken())
        }
    }

    private func accessToken() async throws -> String {
        guard let connected = account else {
            access = nil
            throw OutlookSendingError.disconnected
        }
        if let access, access.expires.timeIntervalSinceNow > 60 { return access.token }
        let generation = accountGeneration
        guard let refresh = try? KeychainService.readToken(account: Self.refreshTokenAccount, service: Self.service),
              !refresh.isEmpty else {
            throw OutlookSendingError.disconnected
        }
        let curTenant = tenantID
        let curClient = clientID
        let curMode = authMode
        var params: [URLQueryItem] = [
            .init(name: "client_id", value: curClient),
            .init(name: "grant_type", value: "refresh_token"),
            .init(name: "refresh_token", value: refresh),
            .init(name: "scope", value: OutlookIdentity.scopes.joined(separator: " "))
        ]
        var curSecret: String? = nil
        if curMode == .clientSecret,
           let stored = try? KeychainService.readToken(account: Self.clientSecretAccount, service: Self.service),
           !stored.isEmpty {
            params.append(.init(name: "client_secret", value: stored))
            curSecret = stored
        }
        let token = try await api.exchange(tenantID: curTenant, parameters: params)
        guard generation == accountGeneration, account == connected else { throw OutlookSendingError.disconnected }
        if let rotated = token.refresh_token, !rotated.isEmpty, rotated != refresh {
            try saveRefresh(rotated)
            Self.syncBrainOutlookToken(
                account: connected,
                tenantID: curTenant,
                clientID: curClient,
                clientSecret: curSecret,
                authMode: curMode,
                refreshToken: rotated
            )
        }
        remember(token)
        return token.access_token
    }

    private func saveRefresh(_ refresh: String) throws {
        do {
            try KeychainService.saveToken(refresh, account: Self.refreshTokenAccount, service: Self.service)
        } catch {
            throw OutlookSendingError.disconnected
        }
    }

    private func remember(_ token: OutlookGraphAPI.Token) {
        access = (token.access_token, Date().addingTimeInterval(Double(token.expires_in)))
    }

    /// Writes a 0600 read-only token bundle to ~/.taskboard/secrets/outlook/token.json (outside ~/Desktop)
    /// and atomically syncs it over SSH stdin to Brain host so all 11 autonomous agents can read team@example.com.
    nonisolated private static func syncBrainOutlookToken(
        account: String,
        tenantID: String,
        clientID: String,
        clientSecret: String?,
        authMode: OutlookAuthMode,
        refreshToken: String
    ) {
        var obj: [String: String] = [
            "account": account,
            "tenant_id": tenantID,
            "client_id": clientID,
            "auth_mode": authMode.rawValue,
            "refresh_token": refreshToken,
            "updated_at": ISO8601DateFormatter().string(from: Date())
        ]
        if let clientSecret, !clientSecret.isEmpty {
            obj["client_secret"] = clientSecret
        }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        let localDir = BrainConfig.current.brainHome
            .appendingPathComponent("secrets/outlook", isDirectory: true)
        let localFile = localDir.appendingPathComponent("token.json")
        do {
            try FileManager.default.createDirectory(
                at: localDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: localFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: localFile.path)
        } catch {
            // Non-fatal
        }

        // Mirror to optional remote Brain host only when configured in ~/.taskboard/config.json
        if BrainConfig.current.remoteEnabled {
            Task.detached(priority: .utility) {
                BrainTransport.mirrorBrainFileIfRemote(relativePath: "secrets/outlook/token.json", data: data)
            }
        }
    }

    /// Deterministic self-test for Outlook OAuth callback validation, error classification,
    /// and Microsoft Graph sendMail payload construction.
    package nonisolated static func selfTest() -> [String] {
        var failures: [String] = []

        // 1. OAuth callback state verification
        if case let .success(code)? = OutlookAuthorization.callback("/?code=abc123&state=goodstate", state: "goodstate") {
            if code != "abc123" { failures.append("OutlookAuthorization: unexpected code \(code)") }
        } else {
            failures.append("OutlookAuthorization: failed to parse valid callback")
        }
        if OutlookAuthorization.callback("/?code=abc123&state=wrongstate", state: "goodstate") != nil {
            failures.append("OutlookAuthorization: accepted mismatched CSRF state")
        }
        if case .failure(.secretExpired)? = OutlookAuthorization.callback("/?error=invalid_client&error_description=AADSTS7000222+expired&state=s1", state: "s1") {
            // ok
        } else {
            failures.append("OutlookAuthorization: failed to classify AADSTS7000222 expired secret")
        }

        // 2. Error classifier
        if OutlookSendingError.classifyOAuthError(status: 400, code: "invalid_client", description: "AADSTS7000218: The request body must contain client_assertion or client_secret") != .publicClientDisabled {
            failures.append("OutlookSendingError: failed to classify AADSTS7000218")
        }
        if OutlookSendingError.classifyOAuthError(status: 400, code: "invalid_request", description: "AADSTS50011: The redirect URI does not match") != .redirectMismatch {
            failures.append("OutlookSendingError: failed to classify AADSTS50011")
        }

        // 3. Graph sendMail payload
        let draft = EmailDraft(
            to: "Alex <alex@example.com>",
            subject: "Quick update",
            body: "Hey Alex,\n\nAll set.\n\nThanks,\nAlex",
            cc: "sarah@example.com",
            bcc: "",
            from: OutlookIdentity.preferredAccount
        )
        do {
            let msg = try GmailMessage(draft: draft, from: "team@example.com")
            let data = try OutlookGraphAPI.buildSendMailPayload(message: msg)
            let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let inner = parsed?["message"] as? [String: Any]
            if parsed?["saveToSentItems"] as? Bool != true || inner?["subject"] as? String != "Quick update" {
                failures.append("OutlookGraphAPI: sendMail payload missing subject or saveToSentItems")
            }
        } catch {
            failures.append("OutlookGraphAPI: payload serialization failed: \(error.localizedDescription)")
        }

        // 4. Multi-tenant connector config + address matching
        if OutlookIdentity.defaultTenantID != "common" {
            failures.append("OutlookIdentity: expected common multi-tenant default")
        }
        let multiAuth = OutlookAuthorization(
            tenantID: OutlookIdentity.defaultTenantID,
            clientID: "00000000-0000-0000-0000-000000000001",
            clientSecret: nil,
            verifier: "test-verifier-1234567890",
            state: "state-1",
            redirectURI: "http://127.0.0.1:54321"
        )
        let consentStr = multiAuth.consentURL(loginHint: nil).absoluteString
        if !consentStr.hasPrefix("https://login.microsoftonline.com/common/oauth2/v2.0/authorize?") || consentStr.contains("login_hint=") {
            failures.append("OutlookAuthorization: unexpected multi-tenant consentURL \(consentStr)")
        }
        if !OutlookIdentity.isOutlookAddress("TEAM@EXAMPLE.COM", connectedAccount: "team@example.com") {
            failures.append("OutlookIdentity: failed case-insensitive team@example.com match")
        }
        if !OutlookIdentity.isOutlookAddress("Alex@Contoso.com", connectedAccount: "alex@contoso.com") {
            failures.append("OutlookIdentity: failed multi-tenant connected account match")
        }
        if OutlookIdentity.isOutlookAddress("alex@example.com", connectedAccount: "team@example.com") {
            failures.append("OutlookIdentity: falsely matched alex@example.com as Outlook")
        }

        return failures
    }
}
#endif
