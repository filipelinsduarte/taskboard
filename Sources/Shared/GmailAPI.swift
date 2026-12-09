import Foundation

private final class GmailSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

package struct GmailThreadMessage {
    package let id: String
    package let threadID: String
    package let internalDate: Date?
    package let fromHeader: String
    package let replyToHeader: String
    package let toHeader: String
    package let ccHeader: String
    package let subject: String
    package let snippet: String
    package let reply: GmailReply?
}

package struct GmailThreadContext {
    package let threadID: String
    package let messages: [GmailThreadMessage]
}

package struct GmailSearchHit: Encodable, Sendable {
    package let id: String
    package let threadId: String
    package let date: String
    package let from: String
    package let to: String
    package let cc: String
    package let subject: String
    package let snippet: String
    package let labelIds: [String]
}

package struct GmailRecentMessage: Codable, Sendable {
    package let id: String
    package let threadID: String
    package let dateISO: String
    package let timestamp: Double
    package let from: String
    package let to: String
    package let cc: String
    package let subject: String
    package let snippet: String
    package let labelIds: [String]
    package let direction: String
}

package struct GmailFullMessage: Encodable, Sendable {
    package let id: String
    package let threadId: String
    package let date: String
    package let from: String
    package let to: String
    package let cc: String
    package let subject: String
    package let snippet: String
    package let body: String
    package let labelIds: [String]
}

package struct GmailAPI {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let transport: Transport
    private static let mailbox = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!
    private static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!

    init(transport: Transport? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: GmailSessionDelegate(), delegateQueue: nil)
        self.transport = transport ?? { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GmailSendingError.unavailable }
            return (data, http)
        }
    }

    struct Token: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        let scope: String?
    }

    func exchange(client: GmailDesktopClient, parameters: [URLQueryItem]) async throws -> Token {
        let fields = parameters + [.init(name: "client_id", value: client.client_id),
                                    .init(name: "client_secret", value: client.client_secret)]
        var form = URLComponents()
        form.queryItems = fields
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else {
            let reason = (try? JSONDecoder().decode(OAuthError.self, from: data))?.error
            if reason == "invalid_grant" { throw GmailSendingError.disconnected }
            if reason == "invalid_client" { throw GmailSendingError.clientFile }
            if response.statusCode >= 500 || response.statusCode == 429 { throw GmailSendingError.unavailable }
            throw GmailSendingError.permission
        }
        let token = try decode(Token.self, data)
        guard !token.access_token.isEmpty, token.expires_in > 0 else { throw GmailSendingError.unavailable }
        return token
    }

    func account(token: String) async throws -> String {
        let profile: Profile = try await get("profile", token: token)
        return profile.emailAddress
    }

    func aliases(token: String) async throws -> [GmailAlias] {
        let response: Aliases = try await get("settings/sendAs", token: token)
        return response.sendAs
    }

    private static func isValidGmailIdentifier(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 256 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            ("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar)
                || ("0"..."9").contains(scalar) || scalar == "_" || scalar == "-"
        }
    }

    func draftMetadata(for link: GmailDraftLink, token: String) async throws -> GmailDraftMetadata {
        let metadata: Metadata
        switch link {
        case let .thread(id):
            guard Self.isValidGmailIdentifier(id) else { throw GmailSendingError.unavailable }
            do {
                let thread: Thread = try await get("threads/" + id, token: token, query: Self.metadataQuery)
                guard let latest = thread.messages.max(by: { ($0.time ?? 0) < ($1.time ?? 0) }) else {
                    throw GmailSendingError.unavailable
                }
                metadata = latest
            } catch GmailSendingError.rejected(404) {
                metadata = try await get("messages/" + id, token: token, query: Self.metadataQuery)
            }
        case let .message(id):
            guard Self.isValidGmailIdentifier(id) else { throw GmailSendingError.unavailable }
            metadata = try await get("messages/" + id, token: token, query: Self.metadataQuery)
        }
        guard let reply = metadata.reply else { throw GmailSendingError.unavailable }
        return GmailDraftMetadata(reply: reply, sender: metadata.addresses("Reply-To", fallback: "From"),
                                  to: metadata.addresses("To"), cc: metadata.addresses("Cc"))
    }

    func reply(to message: GmailMessage, token: String) async throws -> GmailReply? {
        guard message.subject.lowercased().hasPrefix("re:") else { return nil }
        let subject = GmailMessage.baseSubject(message.subject)
        guard !subject.isEmpty else { return nil }
        let escaped = subject.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let recipients = Set(message.to.map { $0.lowercased() })
        let terms = recipients.sorted().map { "from:\($0) to:\($0)" }.joined(separator: " ")
        let query = "subject:\"\(escaped)\" newer_than:60d {\(terms)}"
        var pageToken: String?
        var latest: (Int64, GmailReply)?
        repeat {
            var items: [URLQueryItem] = [.init(name: "q", value: query), .init(name: "maxResults", value: "100")]
            if let pageToken { items.append(.init(name: "pageToken", value: pageToken)) }
            let page: SearchPage = try await get("messages", token: token, query: items)
            for hit in page.messages ?? [] {
                let metadata: Metadata = try await get("messages/" + hit.id, token: token, query: Self.metadataQuery)
                if let candidate = metadata.reply(subject: subject, recipients: recipients),
                   latest.map({ candidate.0 > $0.0 }) ?? true {
                    latest = candidate
                }
            }
            guard page.nextPageToken == nil || page.nextPageToken != pageToken else { throw GmailSendingError.unavailable }
            pageToken = page.nextPageToken
        } while pageToken != nil
        return latest?.1
    }

    package func threadContext(threadID: String? = nil, query: String? = nil, maxResults: Int = 5, token: String) async throws -> [GmailThreadContext] {
        if let rawThreadID = threadID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawThreadID.isEmpty {
            guard Self.isValidGmailIdentifier(rawThreadID) else { throw GmailSendingError.unavailable }
            let detail: ThreadDetail
            do {
                detail = try await get("threads/" + rawThreadID, token: token, query: Self.threadContextQuery)
            } catch GmailSendingError.rejected(404) {
                let message: ThreadMessageDetail = try await get("messages/" + rawThreadID, token: token, query: Self.threadContextQuery)
                if let resolvedThreadID = message.threadId,
                   Self.isValidGmailIdentifier(resolvedThreadID),
                   resolvedThreadID != rawThreadID,
                   let fetched: ThreadDetail = try? await get("threads/" + resolvedThreadID, token: token, query: Self.threadContextQuery) {
                    detail = fetched
                } else {
                    let fallbackID = message.threadId ?? rawThreadID
                    return [GmailThreadContext(threadID: fallbackID, messages: [message.toContextMessage(fallbackThreadID: fallbackID)])]
                }
            }
            let tid = (detail.id?.isEmpty == false) ? detail.id! : rawThreadID
            let sorted = (detail.messages ?? []).sorted { ($0.timeMs ?? 0) < ($1.timeMs ?? 0) }
            return [GmailThreadContext(threadID: tid, messages: sorted.map { $0.toContextMessage(fallbackThreadID: tid) })]
        }

        if let rawQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines), !rawQuery.isEmpty {
            let limit = max(1, min(maxResults, 10))
            let items: [URLQueryItem] = [
                .init(name: "q", value: rawQuery),
                .init(name: "maxResults", value: String(limit))
            ]
            let page: ThreadListPage = try await get("threads", token: token, query: items)
            var contexts: [(Int64, GmailThreadContext)] = []
            for entry in (page.threads ?? []).prefix(limit) {
                try Task.checkCancellation()
                let detail: ThreadDetail
                do {
                    detail = try await get("threads/" + entry.id, token: token, query: Self.threadContextQuery)
                } catch GmailSendingError.disconnected {
                    throw GmailSendingError.disconnected
                } catch {
                    continue
                }
                let tid = (detail.id?.isEmpty == false) ? detail.id! : entry.id
                let sorted = (detail.messages ?? []).sorted { ($0.timeMs ?? 0) < ($1.timeMs ?? 0) }
                let latestTime = sorted.last?.timeMs ?? 0
                contexts.append((latestTime, GmailThreadContext(threadID: tid, messages: sorted.map { $0.toContextMessage(fallbackThreadID: tid) })))
            }
            return contexts.sorted { $0.0 > $1.0 }.map(\.1)
        }

        return []
    }

    package func searchMessages(query: String, limit: Int = 15, token: String) async throws -> [GmailSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let clamped = max(1, min(limit, 50))
        let page: SearchPage = try await get("messages", token: token, query: [
            .init(name: "q", value: trimmed),
            .init(name: "maxResults", value: String(clamped))
        ])
        var hits: [GmailSearchHit] = []
        for item in (page.messages ?? []).prefix(clamped) {
            try Task.checkCancellation()
            guard Self.isValidGmailIdentifier(item.id) else { continue }
            let detail: ThreadMessageDetail
            do {
                detail = try await get("messages/" + item.id, token: token, query: Self.threadContextQuery)
            } catch GmailSendingError.disconnected {
                throw GmailSendingError.disconnected
            } catch {
                continue
            }
            hits.append(GmailSearchHit(
                id: detail.id ?? item.id,
                threadId: detail.threadId ?? "",
                date: detail.header("Date") ?? "",
                from: detail.header("From") ?? "",
                to: detail.header("To") ?? "",
                cc: detail.header("Cc") ?? "",
                subject: detail.header("Subject").map(GmailMessage.decodeSubject) ?? "",
                snippet: String((detail.snippet ?? "").prefix(400)),
                labelIds: detail.labelIds ?? []
            ))
        }
        return hits
    }

    /// Lists recent messages using Gmail's `/messages` endpoint (strictly ordered by latest message
    /// timestamp, NEVER dropping replies to older threads the way `/threads` does).
    package func recentMessages(query: String, limit: Int = 50, direction: String, token: String) async throws -> [GmailRecentMessage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let clamped = max(1, min(limit, 150))
        var messageIDs: [String] = []
        var pageToken: String? = nil
        repeat {
            var qItems: [URLQueryItem] = [
                .init(name: "q", value: trimmed),
                .init(name: "maxResults", value: String(min(100, clamped - messageIDs.count)))
            ]
            if let pageToken { qItems.append(.init(name: "pageToken", value: pageToken)) }
            let page: SearchPage = try await get("messages", token: token, query: qItems)
            for item in page.messages ?? [] {
                if Self.isValidGmailIdentifier(item.id) {
                    messageIDs.append(item.id)
                }
            }
            guard page.nextPageToken != pageToken else { break }
            pageToken = page.nextPageToken
        } while pageToken != nil && messageIDs.count < clamped

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var results: [GmailRecentMessage] = []
        for msgID in messageIDs.prefix(clamped) {
            try Task.checkCancellation()
            let detail: ThreadMessageDetail
            do {
                detail = try await get("messages/" + msgID, token: token, query: Self.threadContextQuery)
            } catch GmailSendingError.disconnected {
                throw GmailSendingError.disconnected
            } catch {
                continue
            }
            guard let dt = detail.date else { continue }
            results.append(GmailRecentMessage(
                id: detail.id ?? msgID,
                threadID: detail.threadId ?? "",
                dateISO: iso.string(from: dt),
                timestamp: dt.timeIntervalSince1970,
                from: String((detail.header("From") ?? "").prefix(220)),
                to: String((detail.header("To") ?? "").prefix(320)),
                cc: String((detail.header("Cc") ?? "").prefix(240)),
                subject: String((detail.header("Subject").map(GmailMessage.decodeSubject) ?? "").prefix(240)),
                snippet: String((detail.snippet ?? "").prefix(500)),
                labelIds: detail.labelIds ?? [],
                direction: direction
            ))
        }
        return results.sorted { $0.timestamp > $1.timestamp }
    }

    package func fullThread(threadID: String, token: String) async throws -> [GmailFullMessage] {
        let trimmed = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidGmailIdentifier(trimmed) else { throw GmailSendingError.unavailable }
        let detail: FullThreadDetail = try await get("threads/" + trimmed, token: token, query: [
            .init(name: "format", value: "full")
        ])
        let sorted = (detail.messages ?? []).sorted { ($0.timeMs ?? 0) < ($1.timeMs ?? 0) }
        return sorted.map { msg in
            let plain = Self.extractBody(from: msg.payload, preferHTML: false)
            let bodyText: String
            if !plain.isEmpty {
                bodyText = plain
            } else {
                bodyText = Self.stripHTML(Self.extractBody(from: msg.payload, preferHTML: true))
            }
            return GmailFullMessage(
                id: msg.id ?? "",
                threadId: msg.threadId ?? trimmed,
                date: msg.header("Date") ?? "",
                from: msg.header("From") ?? "",
                to: msg.header("To") ?? "",
                cc: msg.header("Cc") ?? "",
                subject: msg.header("Subject").map(GmailMessage.decodeSubject) ?? "",
                snippet: String((msg.snippet ?? "").prefix(400)),
                body: String(bodyText.prefix(8000)),
                labelIds: msg.labelIds ?? []
            )
        }
    }

    private static func decodeBase64URL(_ encoded: String) -> String? {
        var s = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem != 0 {
            s.append(String(repeating: "=", count: 4 - rem))
        }
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func extractBody(from payload: FullMessagePart?, preferHTML: Bool) -> String {
        guard let payload else { return "" }
        let mime = (payload.mimeType ?? "").lowercased()
        if let encoded = payload.body?.data, !encoded.isEmpty {
            if preferHTML {
                if mime.contains("text/html"), let txt = decodeBase64URL(encoded) { return txt }
            } else {
                if (mime.contains("text/plain") || (payload.parts == nil && !mime.contains("text/html"))),
                   let txt = decodeBase64URL(encoded) {
                    return txt
                }
            }
        }
        for part in payload.parts ?? [] {
            let txt = extractBody(from: part, preferHTML: preferHTML)
            if !txt.isEmpty { return txt }
        }
        return ""
    }

    private static func stripHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        var s = html
        s = s.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|li|tr|h[1-6])>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func send(_ message: GmailMessage, reply: GmailReply?, token: String) async throws -> String {
        let payload = Outgoing(raw: Data(message.mime(reply: reply, at: Date()).utf8).gmailBase64URL,
                               threadId: reply?.threadID)
        var request = request("messages/send", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        let data = try await responseData(request, sending: true)
        guard let sent = try? JSONDecoder().decode(MessageID.self, from: data), !sent.id.isEmpty else {
            throw GmailSendingError.deliveryUnknown
        }
        return sent.id
    }

    private func request(_ path: String, token: String, query: [URLQueryItem] = []) -> URLRequest {
        var components = URLComponents(url: Self.mailbox.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    private func get<Value: Decodable>(_ path: String, token: String, query: [URLQueryItem] = []) async throws -> Value {
        let data = try await responseData(request(path, token: token, query: query))
        return try decode(Value.self, data)
    }

    private func perform(_ request: URLRequest, sending: Bool = false) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport(request)
        } catch {
            throw sending ? GmailSendingError.deliveryUnknown : GmailSendingError.unavailable
        }
    }

    private func responseData(_ request: URLRequest, sending: Bool = false) async throws -> Data {
        let (data, response) = try await perform(request, sending: sending)
        let status = response.statusCode
        if (200...299).contains(status) { return data }
        if status == 401 { throw GmailSendingError.disconnected }
        if status == 403 {
            let error = (try? JSONDecoder().decode(APIError.self, from: data))?.error
            if error?.details?.contains(where: { $0.reason == "SERVICE_DISABLED" }) == true
                || error?.errors?.contains(where: { $0.reason == "accessNotConfigured" }) == true {
                throw GmailSendingError.apiDisabled
            }
            throw GmailSendingError.permission
        }
        if status >= 500 || status == 408 { throw sending ? GmailSendingError.deliveryUnknown : GmailSendingError.unavailable }
        throw GmailSendingError.rejected(status)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        guard let result = try? JSONDecoder().decode(type, from: data) else { throw GmailSendingError.unavailable }
        return result
    }

    private static let metadataQuery = [.init(name: "format", value: "metadata")] as [URLQueryItem]
        + ["Subject", "From", "Reply-To", "To", "Cc", "Message-ID", "References"].map { .init(name: "metadataHeaders", value: $0) }
    private static let threadContextQuery = [.init(name: "format", value: "metadata")] as [URLQueryItem]
        + ["Subject", "From", "Reply-To", "To", "Cc", "Date", "Message-ID", "References"].map { .init(name: "metadataHeaders", value: $0) }

    private struct ThreadListPage: Decodable {
        struct Entry: Decodable { let id: String }
        let threads: [Entry]?
    }

    private struct ThreadDetail: Decodable {
        let id: String?
        let messages: [ThreadMessageDetail]?
    }

    private struct ThreadMessageDetail: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Payload: Decodable { let headers: [Header]? }
        let id: String?
        let threadId: String?
        let internalDate: String?
        let snippet: String?
        let labelIds: [String]?
        let payload: Payload?

        var timeMs: Int64? { internalDate.flatMap(Int64.init) }
        var date: Date? { timeMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) } }

        var reply: GmailReply? {
            guard let tid = threadId, !tid.isEmpty,
                  let rawSubject = header("Subject"),
                  let messageID = header("Message-ID")?.trimmingCharacters(in: .whitespaces),
                  GmailReply.validID(messageID) else { return nil }
            let references = (header("References") ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
            return GmailReply(threadID: tid, messageID: messageID, subject: GmailMessage.decodeSubject(rawSubject),
                              references: references)
        }

        func header(_ name: String) -> String? {
            payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        func toContextMessage(fallbackThreadID: String) -> GmailThreadMessage {
            let tid = (threadId?.isEmpty == false) ? threadId! : fallbackThreadID
            return GmailThreadMessage(
                id: id ?? "",
                threadID: tid,
                internalDate: date,
                fromHeader: header("From") ?? "",
                replyToHeader: header("Reply-To") ?? "",
                toHeader: header("To") ?? "",
                ccHeader: header("Cc") ?? "",
                subject: header("Subject").map(GmailMessage.decodeSubject) ?? "",
                snippet: snippet ?? "",
                reply: reply
            )
        }
    }

    private struct FullThreadDetail: Decodable {
        let id: String?
        let messages: [FullMessageDetail]?
    }

    private struct FullMessageBody: Decodable {
        let data: String?
    }

    private struct FullMessagePart: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        let mimeType: String?
        let headers: [Header]?
        let body: FullMessageBody?
        let parts: [FullMessagePart]?
    }

    private struct FullMessageDetail: Decodable {
        let id: String?
        let threadId: String?
        let internalDate: String?
        let snippet: String?
        let labelIds: [String]?
        let payload: FullMessagePart?

        var timeMs: Int64? { internalDate.flatMap(Int64.init) }

        func header(_ name: String) -> String? {
            payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    private struct OAuthError: Decodable { let error: String }
    private struct APIError: Decodable {
        struct Reason: Decodable { let reason: String? }
        struct Body: Decodable { let errors: [Reason]?; let details: [Reason]? }
        let error: Body
    }
    private struct Profile: Decodable { let emailAddress: String }
    private struct Aliases: Decodable { let sendAs: [GmailAlias] }
    private struct MessageID: Decodable { let id: String }
    private struct SearchPage: Decodable { let messages: [MessageID]?; let nextPageToken: String? }
    private struct Outgoing: Encodable { let raw: String; let threadId: String? }

    private struct Thread: Decodable { let messages: [Metadata] }

    private struct Metadata: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Payload: Decodable { let headers: [Header] }
        let threadId: String
        let internalDate: String
        let payload: Payload

        var time: Int64? { Int64(internalDate) }

        var reply: GmailReply? {
            guard let rawSubject = header("Subject"),
                  let id = header("Message-ID")?.trimmingCharacters(in: .whitespaces),
                  GmailReply.validID(id), !threadId.isEmpty else { return nil }
            let references = (header("References") ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
            return GmailReply(threadID: threadId, messageID: id, subject: GmailMessage.decodeSubject(rawSubject),
                              references: references)
        }

        func reply(subject: String, recipients: Set<String>) -> (Int64, GmailReply)? {
            guard let reply, let time,
                  GmailMessage.baseSubject(reply.subject).caseInsensitiveCompare(subject) == .orderedSame else { return nil }
            let participants = addresses("From") + addresses("To")
            guard participants.contains(where: { recipients.contains($0.lowercased()) }) else { return nil }
            return (time, reply)
        }

        func addresses(_ name: String, fallback: String = "") -> [String] {
            GmailRecipients.addresses(in: header(name) ?? header(fallback) ?? "").filter(GmailRecipients.isAddress)
        }

        private func header(_ name: String) -> String? {
            payload.headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

    }
}
