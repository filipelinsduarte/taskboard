import AppKit
import Foundation

@MainActor
package protocol MessageSender {
    associatedtype Draft
    associatedtype Prepared
    func prepare(_ draft: Draft) async throws -> Prepared
    func send(_ prepared: Prepared) async throws -> String
}

package struct PreparedEmail {
    package let message: GmailMessage
    package let reply: GmailReply?

    package init(message: GmailMessage, reply: GmailReply?) {
        self.message = message
        self.reply = reply
    }
}

@MainActor
package final class GmailSender: MessageSender {
    package static let shared = GmailSender()
    package static let service = "dev.taskboard.gmail"
    package static let preferences = UserDefaults(suiteName: service) ?? .standard
    package static let connectedKey = "gmailConnectedAccount"
    package static let fromKey = "gmailFromAddress"

    private let api = GmailAPI()
    private var access: (token: String, expires: Date)?
    private var cachedAliases: (items: [GmailAlias], fetchedAt: Date, generation: Int)?
    private var accountGeneration = 0

    package var account: String? { Self.preferences.string(forKey: Self.connectedKey) }
    package var selectedFrom: String? { Self.preferences.string(forKey: Self.fromKey) }

    /// Verified non-primary aliases from the last recent fetch (valid for 5 minutes),
    /// allowing UI cards to enable Send immediately when switching cards.
    package var cachedVerifiedAliases: [String] {
        guard let cached = cachedAliases,
              cached.generation == accountGeneration,
              account == GmailIdentity.account,
              Date().timeIntervalSince(cached.fetchedAt) < 300 else {
            return []
        }
        return GmailIdentity.choices(cached.items)
    }

    package func connect() async throws -> [GmailAlias] {
        let client = try loadClient()
        let state = try GmailAuthorization.random()
        let verifier = try GmailAuthorization.random()
        let listener = try GmailLoopback(state: state)
        defer { listener.stop() }
        var events = listener.events.makeAsyncIterator()
        guard let redirect = try await events.next() else { throw GmailSendingError.callback }
        let flow = GmailAuthorization(verifier: verifier, state: state, redirect: redirect)
        guard NSWorkspace.shared.open(flow.consentURL(clientID: client.client_id)) else { throw GmailSendingError.browser }
        guard let code = try await events.next() else { throw GmailSendingError.callback }
        let token = try await api.exchange(client: client, parameters: flow.exchangeParameters(code: code))
        let scopes = Set(token.scope?.split(separator: " ").map(String.init) ?? [])
        guard GmailAuthorization.scopes.isSubset(of: scopes),
              let refresh = token.refresh_token, !refresh.isEmpty else { throw GmailSendingError.consent }
        let account = try await api.account(token: token.access_token).lowercased()
        guard account == GmailIdentity.account else { throw GmailSendingError.wrongAccount }
        let aliases = try await api.aliases(token: token.access_token)
        try saveRefresh(refresh)
        accountGeneration += 1
        cachedAliases = (aliases, Date(), accountGeneration)
        Self.preferences.set(account, forKey: Self.connectedKey)
        remember(token)
        return aliases
    }

    package func disconnect() throws {
        do {
            try KeychainService.deleteToken(account: GmailIdentity.account, service: Self.service)
        } catch { throw GmailSendingError.disconnected }
        accountGeneration += 1
        access = nil
        cachedAliases = nil
        Self.preferences.removeObject(forKey: Self.connectedKey)
        Self.preferences.removeObject(forKey: Self.fromKey)
    }

    package func aliases(forceRefresh: Bool = false) async throws -> [GmailAlias] {
        if !forceRefresh,
           let cached = cachedAliases,
           cached.generation == accountGeneration,
           account == GmailIdentity.account,
           Date().timeIntervalSince(cached.fetchedAt) < 300 {
            return cached.items
        }
        let gen = accountGeneration
        let fetched = try await withAccess { try await api.aliases(token: $0) }
        if gen == accountGeneration, account == GmailIdentity.account {
            cachedAliases = (fetched, Date(), gen)
        }
        return fetched
    }

    package func readOnlyAccessToken() async throws -> String {
        try await accessToken()
    }

    package func draftMetadata(for link: GmailDraftLink) async throws -> GmailDraftMetadata {
        try await withAccess { try await api.draftMetadata(for: link, token: $0) }
    }

    package func threadContext(threadID: String? = nil, query: String? = nil, maxResults: Int = 5) async throws -> [GmailThreadContext] {
        try await withAccess { try await api.threadContext(threadID: threadID, query: query, maxResults: maxResults, token: $0) }
    }

    package func searchMessages(query: String, limit: Int = 15) async throws -> [GmailSearchHit] {
        try await withAccess { try await api.searchMessages(query: query, limit: limit, token: $0) }
    }

    package func recentMessages(query: String, limit: Int = 50, direction: String) async throws -> [GmailRecentMessage] {
        try await withAccess { try await api.recentMessages(query: query, limit: limit, direction: direction, token: $0) }
    }

    package func fullThread(threadID: String) async throws -> [GmailFullMessage] {
        try await withAccess { try await api.fullThread(threadID: threadID, token: $0) }
    }

    package func originalReply(for draft: EmailDraft) async throws -> GmailReply? {
        guard let message = try? GmailMessage(draft: draft, from: draft.from) else { return nil }
        return try await withAccess { try await api.reply(to: message, token: $0) }
    }

    package func prepare(_ draft: EmailDraft) async throws -> PreparedEmail {
        try await prepare(draft, reply: originalReply(for: draft))
    }

    package func prepare(_ draft: EmailDraft, reply: GmailReply?) async throws -> PreparedEmail {
        let from = try await verifiedFrom(draft.from)
        return PreparedEmail(message: try GmailMessage(draft: draft, from: from), reply: reply)
    }

    package func send(_ prepared: PreparedEmail) async throws -> String {
        _ = try await verifiedFrom(prepared.message.from)
        let token = try await accessToken()
        do {
            return try await api.send(prepared.message, reply: prepared.reply, token: token)
        } catch GmailSendingError.disconnected {
            access = nil
            throw GmailSendingError.disconnected
        }
    }

    private func verifiedFrom(_ requested: String) async throws -> String {
        let choices = GmailIdentity.choices(try await aliases())
        guard choices.contains(where: { $0.caseInsensitiveCompare(GmailIdentity.preferredFrom) == .orderedSame }) else {
            throw GmailSendingError.missingAlias
        }
        guard let selected = choices.first(where: { $0.caseInsensitiveCompare(requested) == .orderedSame }) else {
            throw GmailSendingError.fromChanged
        }
        return selected
    }

    private func withAccess<Value>(_ read: (String) async throws -> Value) async throws -> Value {
        let token = try await accessToken()
        do { return try await read(token) }
        catch GmailSendingError.disconnected {
            if access?.token == token { access = nil }
            return try await read(accessToken())
        }
    }

    private func accessToken() async throws -> String {
        guard account == GmailIdentity.account else {
            access = nil
            throw GmailSendingError.disconnected
        }
        if let access, access.expires.timeIntervalSinceNow > 60 { return access.token }
        let generation = accountGeneration
        guard let refresh = try? KeychainService.readToken(account: GmailIdentity.account, service: Self.service),
              !refresh.isEmpty else { throw GmailSendingError.disconnected }
        let token = try await api.exchange(client: loadClient(), parameters: [
            .init(name: "grant_type", value: "refresh_token"), .init(name: "refresh_token", value: refresh)
        ])
        guard generation == accountGeneration, account == GmailIdentity.account else { throw GmailSendingError.disconnected }
        if let rotated = token.refresh_token, !rotated.isEmpty { try saveRefresh(rotated) }
        remember(token)
        return token.access_token
    }

    private func loadClient() throws -> GmailDesktopClient {
        let path = UserDefaults.standard.string(forKey: "gmailClientSecretPath")
            ?? Self.preferences.string(forKey: "gmailClientSecretPath")
        return try GmailDesktopClient.load(path: path)
    }

    private func saveRefresh(_ refresh: String) throws {
        do {
            try KeychainService.saveToken(refresh, account: GmailIdentity.account, service: Self.service)
        } catch { throw GmailSendingError.disconnected }
    }

    private func remember(_ token: GmailAPI.Token) {
        access = (token.access_token, Date().addingTimeInterval(Double(token.expires_in)))
    }
}

@MainActor
package struct TaskEmailDelivery<Sender: MessageSender> where Sender.Draft == EmailDraft, Sender.Prepared == PreparedEmail {
    package let sender: Sender
    package let store: TaskStore

    package init(sender: Sender, store: TaskStore) {
        self.sender = sender
        self.store = store
    }

    package func send(_ prepared: PreparedEmail, reviewed: TodoItem, revision: Int) async throws -> EmailDraftReceipt {
        let mail = prepared.message
        let lease = try store.reserveEmail(taskID: reviewed.id, revision: revision, body: mail.body, reviewed: reviewed)
        let messageID: String
        do {
            messageID = try await sender.send(prepared)
        } catch GmailSendingError.deliveryUnknown {
            throw GmailSendingError.deliveryUnknown
        } catch {
            try? store.releaseEmail(lease)
            throw error
        }
        let receipt = EmailDraftReceipt(at: Date(), to: mail.to, cc: mail.cc, bcc: mail.bcc, subject: mail.subject)
        do {
            try store.recordEmail(lease, messageID: messageID, to: mail.to, at: receipt.at, draftReceipt: receipt)
        } catch {
            throw GmailSendingError.receiptFailed
        }
        return receipt
    }
}

package struct SlackSender: MessageSender {
    package nonisolated static let unavailableMessage = "Slack sending coming soon"
    package let canSend = false

    package init() {}

    package func prepare(_ draft: SlackDraft) async throws -> SlackDraft { throw Unavailable() }
    package func send(_ prepared: SlackDraft) async throws -> String { throw Unavailable() }

    private struct Unavailable: LocalizedError {
        var errorDescription: String? { SlackSender.unavailableMessage }
    }
}
