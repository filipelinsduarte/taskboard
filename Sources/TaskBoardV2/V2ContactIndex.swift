#if os(macOS)
import Contacts
import Foundation
import os
import Shared

enum V2ContactSource: String, Codable, Hashable, Sendable {
    case gmailSent = "gmail_sent"
    case gmailReceived = "gmail_received"
    case googleContacts = "google_contacts"
    case macContacts = "mac_contacts"
    case brain = "brain"

    var symbolName: String {
        switch self {
        case .gmailSent: return "paperplane.fill"
        case .gmailReceived: return "envelope.fill"
        case .googleContacts: return "person.crop.circle"
        case .macContacts: return "person.crop.square"
        case .brain: return "brain"
        }
    }

    var label: String {
        switch self {
        case .gmailSent: return "Gmail Sent"
        case .gmailReceived: return "Gmail"
        case .googleContacts: return "Google Contacts"
        case .macContacts: return "macOS Contacts"
        case .brain: return "Brain"
        }
    }

    var priority: Int {
        switch self {
        case .gmailSent: return 5
        case .brain: return 4
        case .googleContacts: return 3
        case .macContacts: return 2
        case .gmailReceived: return 1
        }
    }
}

struct V2ContactRecord: Codable, Hashable, Sendable {
    var email: String
    var name: String
    var sources: Set<V2ContactSource>
    var lastSeen: Date
    var sentCount: Int
    var receivedCount: Int
}

struct V2ContactSuggestion: Identifiable, Hashable, Sendable {
    var id: String { email }
    let email: String
    let name: String
    let primarySource: V2ContactSource
    let sources: Set<V2ContactSource>
    let score: Double

    var chipDisplayValue: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty, trimmedName.lowercased() != email.lowercased() {
            return "\(trimmedName) <\(email)>"
        }
        return email
    }
}

enum V2RecipientTokenizer {
    /// Strict email address validation (single address, no spaces or angle brackets).
    static func isValidEmail(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 254 else { return false }
        guard !trimmed.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "," || $0 == ";" }) else {
            return false
        }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty, local.count <= 64, !domain.isEmpty, domain.count <= 253 else { return false }
        guard !local.hasPrefix("."), !local.hasSuffix("."), !local.contains("..") else { return false }
        guard domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix("."), !domain.contains("..") else {
            return false
        }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
        }
        return true
    }

    /// Checks whether a chip string (either `a@b.com` or `Name <a@b.com>`) contains a valid email address.
    static func isValidRecipientChip(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if isValidEmail(trimmed) { return true }
        if let parsed = parseSingleHeaderEntry(trimmed), isValidEmail(parsed.email) {
            return true
        }
        return false
    }

    /// Extracts canonical lowercased email from a chip string, if valid.
    static func canonicalEmail(from chip: String) -> String? {
        let trimmed = chip.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidEmail(trimmed) { return trimmed.lowercased() }
        if let parsed = parseSingleHeaderEntry(trimmed), isValidEmail(parsed.email) {
            return parsed.email.lowercased()
        }
        return nil
    }

    /// Parses a single RFC-style entry such as `Name <a@b.com>`, `"Last, First" <a@b.com>`, or `a@b.com`.
    static func parseSingleHeaderEntry(_ raw: String) -> (name: String, email: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let lt = trimmed.lastIndex(of: "<"), let gt = trimmed.lastIndex(of: ">"), lt < gt {
            let emailPart = String(trimmed[trimmed.index(after: lt)..<gt]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidEmail(emailPart) else { return nil }
            var namePart = String(trimmed[..<lt]).trimmingCharacters(in: .whitespacesAndNewlines)
            if namePart.hasPrefix("\""), namePart.hasSuffix("\""), namePart.count >= 2 {
                namePart = String(namePart.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return (namePart, emailPart.lowercased())
        }
        if isValidEmail(trimmed) {
            return ("", trimmed.lowercased())
        }
        return nil
    }

    /// Splits a raw header or pasted recipient list (`"Name <a@b.com>, c@d.com"`, semicolons, newlines,
    /// or space-separated valid emails) into individual chip tokens.
    static func tokenize(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var segments: [String] = []
        var current = ""
        var inQuotes = false
        var angleDepth = 0

        for ch in trimmed {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == "<", !inQuotes {
                angleDepth += 1
                current.append(ch)
            } else if ch == ">", !inQuotes, angleDepth > 0 {
                angleDepth -= 1
                current.append(ch)
            } else if (ch == "," || ch == ";" || ch == "\n" || ch == "\r"), !inQuotes, angleDepth == 0 {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { segments.append(piece) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { segments.append(tail) }

        var result: [String] = []
        for segment in segments {
            if let parsed = parseSingleHeaderEntry(segment) {
                if !parsed.name.isEmpty {
                    result.append("\(parsed.name) <\(parsed.email)>")
                } else {
                    result.append(parsed.email)
                }
            } else if segment.contains(" ") {
                let words = segment.split(whereSeparator: \.isWhitespace).map(String.init)
                if !words.isEmpty && words.allSatisfy({ isValidEmail($0) }) {
                    result.append(contentsOf: words.map { $0.lowercased() })
                } else {
                    result.append(segment)
                }
            } else {
                result.append(segment)
            }
        }
        return result
    }

    /// Parses all `(name, email)` pairs from an RFC email header (`From`, `To`, `Cc`).
    static func parseHeaderAddresses(_ header: String) -> [(name: String, email: String)] {
        tokenize(header).compactMap { parseSingleHeaderEntry($0) }
    }
}

private struct V2ContactCachePayload: Codable, Sendable {
    var version: Int
    var lastRefreshAt: Date?
    var newestSentInternalDateMs: Int64?
    var newestReceivedInternalDateMs: Int64?
    var contacts: [V2ContactRecord]
}

actor V2ContactIndex {
    static let shared = V2ContactIndex()

    private static let cacheVersion = 1
    private static let refreshIntervalSeconds: TimeInterval = 30 * 60
    private static let maxSentMessages = 1500
    private static let maxReceivedMessages = 1500
    private static let metadataConcurrency = 10

    private static let builtInExcludedAddresses: Set<String> = [
        "alex@example.com",
        "alex@example.com"
    ]

    private static let automatedLocalPartTokens: [String] = [
        "noreply",
        "no-reply",
        "donotreply",
        "do-not-reply",
        "notifications",
        "notification",
        "mailer-daemon",
        "postmaster",
        "autoreply",
        "auto-reply",
        "bounces"
    ]

    private let snapshotLock = OSAllocatedUnfairLock(initialState: [V2ContactRecord]())
    private var recordsByEmail: [String: V2ContactRecord] = [:]
    private var lastRefreshAt: Date?
    private var newestSentInternalDateMs: Int64?
    private var newestReceivedInternalDateMs: Int64?
    private var dynamicExcludedAddresses: Set<String> = []
    private var cacheLoaded = false
    private var refreshInFlight = false
    private var macContactsRequested = false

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

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    static var cacheFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskBoard/contacts-cache.json")
    }

    // MARK: - Launch & Lazy Triggers

    nonisolated func loadCacheAndScheduleRefresh() {
        Task.detached(priority: .utility) {
            await self.bootstrap()
        }
    }

    nonisolated func requestMacContactsIfNeeded() {
        Task.detached(priority: .utility) {
            await self.loadMacContactsLazily()
        }
    }

    /// Fast in-memory suggestion lookup (<5 ms, never blocks on network or actor refresh).
    nonisolated func suggest(query: String, excluding: Set<String> = [], limit: Int = 8) -> [V2ContactSuggestion] {
        let startNanos = DispatchTime.now().uptimeNanoseconds
        let snapshot = snapshotLock.withLock { $0 }
        let results = Self.rank(query: query, in: snapshot, excluding: excluding, limit: limit)
        let ms = Double(DispatchTime.now().uptimeNanoseconds &- startNanos) / 1_000_000.0
        V2Perf.shared.record(
            event: "recipient.suggest",
            ms: ms,
            detail: "q=\(query.trimmingCharacters(in: .whitespacesAndNewlines).count) hits=\(results.count)"
        )
        return results
    }

    // MARK: - Ranking (Pure, Testable)

    static func rank(
        query: String,
        in contacts: [V2ContactRecord],
        excluding: Set<String> = [],
        now: Date = Date(),
        limit: Int = 8
    ) -> [V2ContactSuggestion] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty, limit > 0 else { return [] }

        let excludedLower = Set(excluding.map { $0.lowercased() })
        var scored: [V2ContactSuggestion] = []
        scored.reserveCapacity(min(contacts.count, 32))

        for record in contacts {
            let email = record.email.lowercased()
            if excludedLower.contains(email) || isExcludedEmail(email, extraExcluded: []) {
                continue
            }

            guard let matchQuality = matchScore(query: q, name: record.name, email: email) else {
                continue
            }

            let sentBoost = log(1.0 + Double(max(0, record.sentCount))) * 3.0
            let receivedBoost = log(1.0 + Double(max(0, record.receivedCount)))
            let ageDays = max(0.0, now.timeIntervalSince(record.lastSeen) / 86_400.0)
            let recencyBoost = 2.0 * pow(0.5, ageDays / 30.0)
            let sentTierBonus = record.sentCount > 0 ? 2.5 : 0.0
            let totalScore = matchQuality + sentBoost + receivedBoost + recencyBoost + sentTierBonus

            let primarySource = record.sources.max(by: { $0.priority < $1.priority }) ?? .gmailReceived
            scored.append(
                V2ContactSuggestion(
                    email: email,
                    name: record.name,
                    primarySource: primarySource,
                    sources: record.sources,
                    score: totalScore
                )
            )
        }

        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.0001 {
                return lhs.score > rhs.score
            }
            return lhs.email < rhs.email
        }

        if scored.count > limit {
            return Array(scored.prefix(limit))
        }
        return scored
    }

    private static func matchScore(query q: String, name: String, email: String) -> Double? {
        let lowerName = name.lowercased()
        let atParts = email.split(separator: "@", maxSplits: 1)
        let localPart = atParts.first.map(String.init) ?? email
        let domainPart = atParts.count > 1 ? String(atParts[1]) : ""

        if email == q || (!lowerName.isEmpty && lowerName == q) {
            return 100.0
        }

        let nameTokens = lowerName.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if let first = nameTokens.first, first.hasPrefix(q) {
            return 72.0
        }
        if nameTokens.dropFirst().contains(where: { $0.hasPrefix(q) }) {
            return 66.0
        }
        if !lowerName.isEmpty, lowerName.hasPrefix(q) {
            return 68.0
        }
        if localPart.hasPrefix(q) {
            return 60.0
        }
        if domainPart.hasPrefix(q) {
            return 42.0
        }
        if !lowerName.isEmpty, lowerName.contains(q) {
            return 24.0
        }
        if email.contains(q) {
            return 20.0
        }
        return nil
    }

    static func isExcludedEmail(_ email: String, extraExcluded: Set<String>) -> Bool {
        let lower = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard V2RecipientTokenizer.isValidEmail(lower) else { return true }
        if builtInExcludedAddresses.contains(lower) || extraExcluded.contains(lower) {
            return true
        }
        let local = lower.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
        for token in automatedLocalPartTokens {
            if local == token || local.contains(token) {
                return true
            }
        }
        return false
    }

    // MARK: - Bootstrap & Incremental Refresh

    private func bootstrap() async {
        if !cacheLoaded {
            cacheLoaded = true
            loadCacheFromDisk()
            loadBrainContacts()
            publishSnapshot()
        }
        let shouldRefresh: Bool
        if let lastRefreshAt {
            shouldRefresh = Date().timeIntervalSince(lastRefreshAt) >= Self.refreshIntervalSeconds
        } else {
            shouldRefresh = true
        }
        if shouldRefresh {
            await refreshInBackground()
        }
    }

    private func refreshInBackground() async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer { refreshInFlight = false }

        await refreshExcludedSenderAddresses()
        loadBrainContacts()

        if let token = await fetchReadOnlyGmailToken() {
            await refreshGmailHeaders(token: token)
            await refreshPeopleAPI(token: token)
        }

        if CNContactStore.authorizationStatus(for: .contacts) == .authorized {
            loadAuthorizedMacContacts()
        }

        lastRefreshAt = Date()
        pruneExcludedRecords()
        publishSnapshot()
        saveCacheToDisk()
    }

    private func loadMacContactsLazily() async {
        guard !macContactsRequested else { return }
        macContactsRequested = true

        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            loadAuthorizedMacContacts()
            pruneExcludedRecords()
            publishSnapshot()
            saveCacheToDisk()
        case .notDetermined:
            let store = CNContactStore()
            let granted = await withCheckedContinuation { continuation in
                store.requestAccess(for: .contacts) { ok, _ in
                    continuation.resume(returning: ok)
                }
            }
            if granted {
                loadAuthorizedMacContacts()
                pruneExcludedRecords()
                publishSnapshot()
                saveCacheToDisk()
            }
        case .denied, .restricted:
            return
        @unknown default:
            return
        }
    }

    private func loadAuthorizedMacContacts() {
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        let now = Date()
        var harvested: [(email: String, name: String)] = []
        try? store.enumerateContacts(with: request) { contact, _ in
            let fullName = [contact.givenName, contact.familyName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let displayName = fullName.isEmpty ? contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines) : fullName
            for labeled in contact.emailAddresses {
                let email = (labeled.value as String).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                harvested.append((email: email, name: displayName))
            }
        }
        for entry in harvested {
            self.merge(
                email: entry.email,
                name: entry.name,
                source: .macContacts,
                seenAt: now,
                sentDelta: 0,
                receivedDelta: 0
            )
        }
    }

    // MARK: - Source (a): Gmail Read-Only Metadata

    private func fetchReadOnlyGmailToken() async -> String? {
        let hasAccount = await MainActor.run { GmailSender.shared.account != nil }
        guard hasAccount else { return nil }
        return try? await GmailSender.shared.readOnlyAccessToken()
    }

    private func refreshExcludedSenderAddresses() async {
        let (account, selectedFrom) = await MainActor.run {
            (GmailSender.shared.account, GmailSender.shared.selectedFrom)
        }
        if let account, !account.isEmpty { dynamicExcludedAddresses.insert(account.lowercased()) }
        if let selectedFrom, !selectedFrom.isEmpty { dynamicExcludedAddresses.insert(selectedFrom.lowercased()) }
        if let aliases = try? await GmailSender.shared.aliases() {
            for alias in aliases where !alias.sendAsEmail.isEmpty {
                dynamicExcludedAddresses.insert(alias.sendAsEmail.lowercased())
            }
        }
    }

    private func refreshGmailHeaders(token: String) async {
        let sentQuery: String
        if let newestSent = newestSentInternalDateMs, newestSent > 0 {
            let afterSeconds = max(0, (newestSent / 1000) - 60)
            sentQuery = "in:sent after:\(afterSeconds)"
        } else {
            sentQuery = "in:sent newer_than:1y"
        }

        let receivedQuery: String
        if let newestReceived = newestReceivedInternalDateMs, newestReceived > 0 {
            let afterSeconds = max(0, (newestReceived / 1000) - 60)
            receivedQuery = "after:\(afterSeconds) -category:promotions -category:social"
        } else {
            receivedQuery = "newer_than:180d -category:promotions -category:social"
        }

        if let maxSent = await fetchGmailMessages(query: sentQuery, maxCount: Self.maxSentMessages, isSent: true, token: token) {
            newestSentInternalDateMs = max(newestSentInternalDateMs ?? 0, maxSent)
        }
        if let maxReceived = await fetchGmailMessages(query: receivedQuery, maxCount: Self.maxReceivedMessages, isSent: false, token: token) {
            newestReceivedInternalDateMs = max(newestReceivedInternalDateMs ?? 0, maxReceived)
        }
    }

    private func fetchGmailMessages(query: String, maxCount: Int, isSent: Bool, token: String) async -> Int64? {
        let ids = await listGmailMessageIDs(query: query, maxCount: maxCount, token: token)
        guard !ids.isEmpty else { return nil }

        var newestMs: Int64 = 0
        var index = 0
        while index < ids.count {
            if Task.isCancelled { break }
            let end = min(index + Self.metadataConcurrency, ids.count)
            let batch = Array(ids[index..<end])
            index = end

            let metas = await withTaskGroup(of: GmailMetadataResponse?.self) { group in
                for id in batch {
                    group.addTask { [session] in
                        await Self.fetchMessageMetadata(id: id, token: token, session: session)
                    }
                }
                var collected: [GmailMetadataResponse] = []
                for await item in group {
                    if let item { collected.append(item) }
                }
                return collected
            }

            for meta in metas {
                let ms = meta.internalDate.flatMap(Int64.init) ?? 0
                if ms > newestMs { newestMs = ms }
                let seenAt = ms > 0 ? Date(timeIntervalSince1970: Double(ms) / 1000.0) : Date()
                let headers = meta.payload?.headers ?? []
                let fromHeader = headers.first(where: { $0.name.caseInsensitiveCompare("From") == .orderedSame })?.value ?? ""
                let toHeader = headers.first(where: { $0.name.caseInsensitiveCompare("To") == .orderedSame })?.value ?? ""
                let ccHeader = headers.first(where: { $0.name.caseInsensitiveCompare("Cc") == .orderedSame })?.value ?? ""

                if isSent {
                    for entry in V2RecipientTokenizer.parseHeaderAddresses(toHeader) + V2RecipientTokenizer.parseHeaderAddresses(ccHeader) {
                        merge(email: entry.email, name: entry.name, source: .gmailSent, seenAt: seenAt, sentDelta: 1, receivedDelta: 0)
                    }
                } else {
                    for entry in V2RecipientTokenizer.parseHeaderAddresses(fromHeader)
                        + V2RecipientTokenizer.parseHeaderAddresses(toHeader)
                        + V2RecipientTokenizer.parseHeaderAddresses(ccHeader) {
                        merge(email: entry.email, name: entry.name, source: .gmailReceived, seenAt: seenAt, sentDelta: 0, receivedDelta: 1)
                    }
                }
            }
        }
        return newestMs > 0 ? newestMs : nil
    }

    private func listGmailMessageIDs(query: String, maxCount: Int, token: String) async -> [String] {
        var ids: [String] = []
        var pageToken: String?
        while ids.count < maxCount {
            if Task.isCancelled { break }
            let remaining = maxCount - ids.count
            let pageSize = min(500, remaining)
            var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
            var items = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "maxResults", value: String(pageSize))
            ]
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            components.queryItems = items
            guard let url = components.url else { break }

            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let page = try? JSONDecoder().decode(GmailListResponse.self, from: data) else {
                break
            }
            if let messages = page.messages {
                ids.append(contentsOf: messages.map(\.id))
            }
            guard let next = page.nextPageToken, !next.isEmpty, next != pageToken else { break }
            pageToken = next
        }
        return Array(ids.prefix(maxCount))
    }

    private static func fetchMessageMetadata(id: String, token: String, session: URLSession) async -> GmailMetadataResponse? {
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(id)")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "To"),
            URLQueryItem(name: "metadataHeaders", value: "Cc")
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        return try? JSONDecoder().decode(GmailMetadataResponse.self, from: data)
    }

    // MARK: - Source (b): People API (Optional, Silent 403 Skip)

    private func refreshPeopleAPI(token: String) async {
        await fetchPeopleEndpoint(
            urlString: "https://people.googleapis.com/v1/people/me/connections?personFields=names,emailAddresses&pageSize=1000",
            keyPath: \.connections,
            token: token
        )
        await fetchPeopleEndpoint(
            urlString: "https://people.googleapis.com/v1/otherContacts?readMask=names,emailAddresses&pageSize=1000",
            keyPath: \.otherContacts,
            token: token
        )
    }

    private func fetchPeopleEndpoint(
        urlString: String,
        keyPath: KeyPath<PeopleAPIResponse, [PeoplePerson]?>,
        token: String
    ) async {
        guard let url = URL(string: urlString) else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return
        }
        if http.statusCode == 403 || http.statusCode == 401 {
            return
        }
        guard (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(PeopleAPIResponse.self, from: data),
              let people = decoded[keyPath: keyPath] else {
            return
        }
        let now = Date()
        for person in people {
            let name = person.names?.first?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            for emailObj in person.emailAddresses ?? [] {
                guard let email = emailObj.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { continue }
                merge(email: email, name: name, source: .googleContacts, seenAt: now, sentDelta: 0, receivedDelta: 0)
            }
        }
    }

    // MARK: - Source (d): Brain Memory Contacts (Read-Only)

    private func loadBrainContacts() {
        let memoryDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".taskboard/memory")
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: memoryDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let now = Date()
        for url in items {
            let name = url.lastPathComponent
            if name == "BUSINESS-MAP.md" {
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    for entry in Self.extractContactsFromMarkdown(text) {
                        merge(email: entry.email, name: entry.name, source: .brain, seenAt: now, sentDelta: 0, receivedDelta: 0)
                    }
                }
            } else if name.hasSuffix(".json"), name.lowercased().contains("entit") {
                if let data = try? Data(contentsOf: url) {
                    for entry in Self.extractContactsFromEntitiesJSON(data) {
                        merge(email: entry.email, name: entry.name, source: .brain, seenAt: now, sentDelta: 0, receivedDelta: 0)
                    }
                }
            }
        }
    }

    private static func extractContactsFromEntitiesJSON(_ data: Data) -> [(name: String, email: String)] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var found: [(String, String)] = []
        collectJSONContacts(from: root, inheritedName: "", into: &found)
        return found
    }

    private static func collectJSONContacts(from node: Any, inheritedName: String, into out: inout [(String, String)]) {
        if let dict = node as? [String: Any] {
            let localName = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? inheritedName
            for (_, value) in dict {
                collectJSONContacts(from: value, inheritedName: localName, into: &out)
            }
        } else if let array = node as? [Any] {
            for item in array {
                collectJSONContacts(from: item, inheritedName: inheritedName, into: &out)
            }
        } else if let str = node as? String, str.contains("@") {
            let emails = extractEmailsRegex(in: str)
            for email in emails {
                out.append((inheritedName, email))
            }
        }
    }

    private static func extractContactsFromMarkdown(_ text: String) -> [(name: String, email: String)] {
        var results: [(String, String)] = []
        for line in text.components(separatedBy: .newlines) where line.contains("@") {
            let parsed = V2RecipientTokenizer.parseHeaderAddresses(line)
            if !parsed.isEmpty {
                results.append(contentsOf: parsed)
            } else {
                for email in extractEmailsRegex(in: line) {
                    results.append(("", email))
                }
            }
        }
        return results
    }

    private static let emailNSRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    )

    private static func extractEmailsRegex(in text: String) -> [String] {
        guard let regex = emailNSRegex else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: text) else { return nil }
            let email = String(text[swiftRange]).lowercased()
            return V2RecipientTokenizer.isValidEmail(email) ? email : nil
        }
    }

    // MARK: - Merge & Cache Persistence

    private func merge(
        email rawEmail: String,
        name rawName: String,
        source: V2ContactSource,
        seenAt: Date,
        sentDelta: Int,
        receivedDelta: Int
    ) {
        let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !Self.isExcludedEmail(email, extraExcluded: dynamicExcludedAddresses) else { return }
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)

        if var existing = recordsByEmail[email] {
            existing.sources.insert(source)
            if !cleanName.isEmpty {
                if existing.name.isEmpty || (cleanName.count > existing.name.count && !cleanName.contains("@")) {
                    existing.name = cleanName
                }
            }
            if seenAt > existing.lastSeen {
                existing.lastSeen = seenAt
            }
            existing.sentCount += sentDelta
            existing.receivedCount += receivedDelta
            recordsByEmail[email] = existing
        } else {
            recordsByEmail[email] = V2ContactRecord(
                email: email,
                name: cleanName.contains("@") ? "" : cleanName,
                sources: [source],
                lastSeen: seenAt,
                sentCount: sentDelta,
                receivedCount: receivedDelta
            )
        }
    }

    private func pruneExcludedRecords() {
        recordsByEmail = recordsByEmail.filter { email, _ in
            !Self.isExcludedEmail(email, extraExcluded: dynamicExcludedAddresses)
        }
    }

    private func publishSnapshot() {
        let values = Array(recordsByEmail.values)
        snapshotLock.withLock { $0 = values }
    }

    private func loadCacheFromDisk() {
        let url = Self.cacheFileURL
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(V2ContactCachePayload.self, from: data),
              payload.version == Self.cacheVersion else {
            return
        }
        lastRefreshAt = payload.lastRefreshAt
        newestSentInternalDateMs = payload.newestSentInternalDateMs
        newestReceivedInternalDateMs = payload.newestReceivedInternalDateMs
        var map: [String: V2ContactRecord] = [:]
        map.reserveCapacity(payload.contacts.count)
        for record in payload.contacts {
            let email = record.email.lowercased()
            if !Self.isExcludedEmail(email, extraExcluded: dynamicExcludedAddresses) {
                map[email] = record
            }
        }
        recordsByEmail = map
    }

    private func saveCacheToDisk() {
        let url = Self.cacheFileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let payload = V2ContactCachePayload(
            version: Self.cacheVersion,
            lastRefreshAt: lastRefreshAt,
            newestSentInternalDateMs: newestSentInternalDateMs,
            newestReceivedInternalDateMs: newestReceivedInternalDateMs,
            contacts: Array(recordsByEmail.values)
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    // MARK: - API Wire Models

    private struct GmailListResponse: Decodable {
        struct Ref: Decodable { let id: String }
        let messages: [Ref]?
        let nextPageToken: String?
    }

    private struct GmailMetadataResponse: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Payload: Decodable { let headers: [Header]? }
        let id: String?
        let internalDate: String?
        let payload: Payload?
    }

    private struct PeopleAPIResponse: Decodable {
        let connections: [PeoplePerson]?
        let otherContacts: [PeoplePerson]?
    }

    private struct PeoplePerson: Decodable {
        struct Name: Decodable { let displayName: String? }
        struct Email: Decodable { let value: String? }
        let names: [Name]?
        let emailAddresses: [Email]?
    }

    // MARK: - Offline Self-Test (No Network)

    static func selfTestRankingAndTokenising() -> [String] {
        var failures: [String] = []
        let now = Date(timeIntervalSince1970: 1_795_000_000)

        let contacts: [V2ContactRecord] = [
            V2ContactRecord(
                email: "alice.smith@acme.com",
                name: "Alice Smith",
                sources: [.gmailSent],
                lastSeen: now.addingTimeInterval(-2 * 86_400),
                sentCount: 8,
                receivedCount: 4
            ),
            V2ContactRecord(
                email: "alice.jones@other.com",
                name: "Alice Jones",
                sources: [.gmailReceived],
                lastSeen: now.addingTimeInterval(-1 * 86_400),
                sentCount: 0,
                receivedCount: 15
            ),
            V2ContactRecord(
                email: "alex@example.com",
                name: "Alex Rivera",
                sources: [.gmailSent],
                lastSeen: now,
                sentCount: 100,
                receivedCount: 100
            ),
            V2ContactRecord(
                email: "noreply@github.com",
                name: "GitHub",
                sources: [.gmailReceived],
                lastSeen: now,
                sentCount: 0,
                receivedCount: 50
            ),
            V2ContactRecord(
                email: "bob@acme.com",
                name: "Bob Builder",
                sources: [.brain],
                lastSeen: now.addingTimeInterval(-60 * 86_400),
                sentCount: 1,
                receivedCount: 0
            )
        ]

        // 1. Sent-to person ranks above received-only for same prefix
        let aliceResults = rank(query: "ali", in: contacts, now: now)
        if aliceResults.first?.email != "alice.smith@acme.com" {
            failures.append("Expected sent-to contact alice.smith@acme.com to rank first for 'ali', got \(aliceResults.first?.email ?? "nil")")
        }
        if aliceResults.count != 2 {
            failures.append("Expected 2 results for 'ali', got \(aliceResults.count)")
        }

        // 2. Own addresses & noreply excluded
        let ownResults = rank(query: "alex", in: contacts, now: now)
        if !ownResults.isEmpty {
            failures.append("Expected Your own address to be excluded, got \(ownResults.map(\.email))")
        }
        let noreplyResults = rank(query: "noreply", in: contacts, now: now)
        if !noreplyResults.isEmpty {
            failures.append("Expected noreply address to be excluded, got \(noreplyResults.map(\.email))")
        }

        // 3. Domain prefix match works
        let domainResults = rank(query: "acme", in: contacts, now: now)
        if domainResults.count != 2 {
            failures.append("Expected 2 domain matches for 'acme', got \(domainResults.count)")
        }

        // 4. Tokenising pasted multi-recipient string
        let tokens = V2RecipientTokenizer.tokenize("Name <a@b.com>, c@d.com; \"Last, First\" <e@f.org>")
        if tokens != ["Name <a@b.com>", "c@d.com", "Last, First <e@f.org>"] {
            failures.append("Unexpected tokenize output: \(tokens)")
        }

        // 5. Validation distinguishes valid vs invalid raw addresses
        if !V2RecipientTokenizer.isValidRecipientChip("Name <a@b.com>") {
            failures.append("Expected 'Name <a@b.com>' to be valid")
        }
        if V2RecipientTokenizer.isValidRecipientChip("not-an-email") {
            failures.append("Expected 'not-an-email' to be invalid")
        }

        return failures
    }
}
#endif
