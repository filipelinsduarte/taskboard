#if os(macOS)
import Foundation
import Shared

enum V2RecipientResolutionSource: String, Equatable, Sendable {
    case thread
    case draftLink
    case gmailSearch
    case taskText

    var caption: String {
        switch self {
        case .thread, .draftLink:
            return "Found from this email thread"
        case .gmailSearch:
            return "Found in Gmail"
        case .taskText:
            return "Found in task notes"
        }
    }
}

struct V2ThreadContextSummary: Equatable, Sendable {
    let threadID: String?
    let lastFromName: String
    let lastFromEmail: String
    let lastDate: Date?
    let lastDateLabel: String
    let snippet: String
    let whoWroteLast: String
    let originalAsk: String?

    var gmailURL: URL? {
        V2GmailThreadLink.url(threadID: threadID, subject: nil, recipient: nil)
    }

    var collapsedSummary: String {
        if !whoWroteLast.isEmpty {
            if !lastDateLabel.isEmpty {
                return "\(whoWroteLast) wrote last, \(lastDateLabel)"
            }
            return "\(whoWroteLast) wrote last"
        }
        if !lastDateLabel.isEmpty {
            return "Last message, \(lastDateLabel)"
        }
        return "Previous messages"
    }

    var formattedLastFrom: String {
        if !lastFromName.isEmpty && !lastFromEmail.isEmpty && lastFromName.caseInsensitiveCompare(lastFromEmail) != .orderedSame {
            return "\(lastFromName) <\(lastFromEmail)>"
        }
        return !lastFromName.isEmpty ? lastFromName : lastFromEmail
    }

    static func fromDraft(_ draft: V2EditableEmailDraft) -> V2ThreadContextSummary? {
        guard draft.hasInlineContext else { return nil }
        let rawFrom = draft.contextLastFrom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedFrom = V2RecipientResolver.parseSenderNameAndEmail(rawFrom)
        let lastDateLabel = draft.contextLastDate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let snippet = V2RecipientResolver.cleanSnippet(draft.contextSnippet ?? "")
        let originalAsk = draft.contextOriginalAsk.map { V2RecipientResolver.cleanSnippet($0) }.flatMap { $0.isEmpty ? nil : $0 }

        let who: String
        if !parsedFrom.name.isEmpty {
            who = parsedFrom.name
        } else if !parsedFrom.email.isEmpty {
            who = parsedFrom.email
        } else {
            who = ""
        }

        return V2ThreadContextSummary(
            threadID: draft.threadID,
            lastFromName: parsedFrom.name,
            lastFromEmail: parsedFrom.email,
            lastDate: nil,
            lastDateLabel: lastDateLabel,
            snippet: snippet,
            whoWroteLast: who,
            originalAsk: originalAsk
        )
    }
}

struct V2RecipientResolution {
    let to: [String]
    let cc: [String]
    let threadID: String?
    let reply: GmailReply?
    let context: V2ThreadContextSummary?
    let source: V2RecipientResolutionSource?
    let subjectSuggestion: String?
}

@MainActor
final class V2RecipientResolver {
    static let shared = V2RecipientResolver()

    private nonisolated static let subjectPrefixRegex = #/(?i)^(?:(?:re|fwd|fw)\s*:\s*)+/#
    private nonisolated static let rfc2047WordRegex = #/(?i)=\?([^?]+)\?([BQ])\?([^?]*)\?=/#
    private nonisolated static let numericEntityRegex = #/&#([0-9]+);/#
    private nonisolated static let hexEntityRegex = #/(?i)&#x([0-9a-f]+);/#

    private var cache: [String: V2RecipientResolution] = [:]

    func cached(for taskID: String) -> V2RecipientResolution? {
        cache[taskID]
    }

    func clearCache(for taskID: String) {
        cache.removeValue(forKey: taskID)
    }

    func clearAllCache() {
        cache.removeAll()
    }

    /// Resolves missing recipients and thread context without ever triggering interactive auth.
    /// Order:
    /// a. `draft.threadID` -> Gmail thread metadata
    /// b. Task's `gmailDraftLink` / `sourceURL` -> Gmail thread/message metadata
    /// c. Gmail read-only search by stripped Subject + person/client
    /// d. Non-own email addresses in task title, notes, person, or proposed action
    func resolve(
        item: TodoItem,
        record: TaskRecord?,
        draft: V2EditableEmailDraft,
        ownAliases: [String],
        gmailConnected: Bool
    ) async -> V2RecipientResolution {
        if let existing = cache[item.id] {
            let needsGmailUpgrade = gmailConnected && existing.context == nil && existing.reply == nil
            if !needsGmailUpgrade {
                V2Perf.shared.recordCache(name: "gmail_resolve", hit: true)
                return existing
            }
        }
        V2Perf.shared.recordCache(name: "gmail_resolve", hit: false)
        let perfToken = V2Perf.shared.begin("GmailResolve", event: "gmail.resolve")
        defer { _ = V2Perf.shared.end(perfToken, detail: String(item.id.prefix(12))) }

        let own = Self.ownAddressSet(aliases: ownAliases)
        let needsRecipient = draft.validToAddresses.isEmpty
        let effectiveGmailConnected = gmailConnected && V2ConnectionsHelper.readGmailConnectedAccount() != nil

        // a0. Reply-To-Message ID from draft (if it is a Gmail message ID rather than RFC <...@...>)
        if effectiveGmailConnected,
           let replyMsgID = draft.replyToMessageID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !replyMsgID.isEmpty,
           !replyMsgID.hasPrefix("<") {
            if let resolved = await resolveFromDraftLink(.message(replyMsgID), own: own),
               !needsRecipient || !resolved.to.isEmpty {
                cache[item.id] = resolved
                return resolved
            }
        }

        // a. Thread ID from draft
        if effectiveGmailConnected,
           let threadID = draft.threadID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !threadID.isEmpty {
            if let contexts = try? await GmailSender.shared.threadContext(threadID: threadID),
               let thread = contexts.first,
               let resolved = buildResolution(from: thread, own: own, source: .thread),
               !needsRecipient || !resolved.to.isEmpty {
                cache[item.id] = resolved
                return resolved
            }
        }

        // b. Task's email draft link / source_url pointing at a Gmail message or thread
        if effectiveGmailConnected, let link = gmailLink(for: item, record: record) {
            if let resolved = await resolveFromDraftLink(link, own: own),
               !needsRecipient || !resolved.to.isEmpty {
                cache[item.id] = resolved
                return resolved
            }
        }

        // c. Read-only Gmail search using stripped Subject and person/client
        if effectiveGmailConnected {
            let person = record?.input.person
            if let resolved = await resolveFromGmailSearch(
                draft: draft,
                person: person,
                client: item.client,
                own: own,
                needsRecipient: needsRecipient
            ) {
                cache[item.id] = resolved
                return resolved
            }
        }

        // d. Local fallback: any non-own email address in task title, notes, person, or proposed action
        if needsRecipient {
            let localCandidates = extractNonOwnRecipientsFromTask(
                item: item,
                person: record?.input.person,
                own: own
            )
            if !localCandidates.isEmpty {
                let resolved = V2RecipientResolution(
                    to: localCandidates,
                    cc: [],
                    threadID: draft.threadID,
                    reply: nil,
                    context: V2ThreadContextSummary.fromDraft(draft),
                    source: .taskText,
                    subjectSuggestion: nil
                )
                cache[item.id] = resolved
                return resolved
            }
        }

        let fallback = V2RecipientResolution(
            to: [],
            cc: [],
            threadID: draft.threadID,
            reply: nil,
            context: V2ThreadContextSummary.fromDraft(draft),
            source: nil,
            subjectSuggestion: nil
        )
        cache[item.id] = fallback
        return fallback
    }

    private func gmailLink(for item: TodoItem, record: TaskRecord?) -> GmailDraftLink? {
        if let link = item.gmailDraftLink { return link }
        if let sourceURL = record?.input.sourceURL.flatMap(TodoItem.webURL),
           let link = GmailDraftLink(url: sourceURL) {
            return link
        }
        return nil
    }

    private func resolveFromDraftLink(_ link: GmailDraftLink, own: Set<String>) async -> V2RecipientResolution? {
        switch link {
        case let .thread(tid):
            if let contexts = try? await GmailSender.shared.threadContext(threadID: tid),
               let thread = contexts.first,
               let resolved = buildResolution(from: thread, own: own, source: .draftLink) {
                return resolved
            }
            if let metadata = try? await GmailSender.shared.draftMetadata(for: link) {
                return buildResolution(from: metadata, own: own, source: .draftLink)
            }
            return nil

        case .message:
            guard let metadata = try? await GmailSender.shared.draftMetadata(for: link) else {
                return nil
            }
            if !metadata.reply.threadID.isEmpty,
               let contexts = try? await GmailSender.shared.threadContext(threadID: metadata.reply.threadID),
               let thread = contexts.first,
               let resolved = buildResolution(from: thread, own: own, source: .draftLink) {
                return resolved
            }
            return buildResolution(from: metadata, own: own, source: .draftLink)
        }
    }

    private func resolveFromGmailSearch(
        draft: V2EditableEmailDraft,
        person: String?,
        client: String?,
        own: Set<String>,
        needsRecipient: Bool
    ) async -> V2RecipientResolution? {
        let baseSubject = Self.stripSubjectPrefixes(draft.subject)
        let personQueryName = Self.cleanPersonQueryName(person: person, client: client)

        // When To is already populated, only search if the subject looks like a reply/forward or we have a subject.
        if !needsRecipient && baseSubject.isEmpty {
            return nil
        }

        var queries: [String] = []
        if !baseSubject.isEmpty {
            let escaped = Self.escapeGmailQueryPhrase(baseSubject)
            if !needsRecipient, let firstTo = draft.validToAddresses.first {
                queries.append("subject:\"\(escaped)\" (from:\(firstTo) OR to:\(firstTo)) newer_than:90d")
            }
            queries.append("subject:\"\(escaped)\" newer_than:90d")
        }
        if needsRecipient, let personQueryName {
            let escapedPerson = Self.escapeGmailQueryTerm(personQueryName)
            queries.append("(from:(\(escapedPerson)) OR to:(\(escapedPerson))) newer_than:90d")
        }

        let personTokens = personQueryName?
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 2 } ?? []

        for query in queries {
            guard !Task.isCancelled else { return nil }
            guard let threads = try? await GmailSender.shared.threadContext(query: query, maxResults: 5),
                  !threads.isEmpty else {
                continue
            }
            let matching = threads.filter { threadHasNonOwnParticipant($0, own: own) }
            guard !matching.isEmpty else { continue }

            let chosen: GmailThreadContext
            if !personTokens.isEmpty,
               let personMatch = matching.first(where: { threadMentionsTokens($0, tokens: personTokens) }) {
                chosen = personMatch
            } else {
                chosen = matching[0]
            }

            if let resolved = buildResolution(from: chosen, own: own, source: .gmailSearch),
               !needsRecipient || !resolved.to.isEmpty {
                return resolved
            }
        }
        return nil
    }

    private func threadHasNonOwnParticipant(_ thread: GmailThreadContext, own: Set<String>) -> Bool {
        thread.messages.contains { msg in
            let combined = [msg.fromHeader, msg.replyToHeader, msg.toHeader].joined(separator: ", ")
            return V2DraftParser.extractEmails(in: combined).contains { !own.contains($0.lowercased()) }
        }
    }

    private func threadMentionsTokens(_ thread: GmailThreadContext, tokens: [String]) -> Bool {
        let haystack = thread.messages.map {
            Self.decodeRFC2047($0.fromHeader) + " " + Self.decodeRFC2047($0.toHeader) + " " + $0.subject
        }.joined(separator: " ").lowercased()
        return tokens.contains { haystack.contains($0) }
    }

    private func buildResolution(
        from thread: GmailThreadContext,
        own: Set<String>,
        source: V2RecipientResolutionSource
    ) -> V2RecipientResolution? {
        let messages = thread.messages
        guard let lastMsg = messages.last else { return nil }

        let lastInbound = messages.last { !Self.isOwnMessage($0, own: own) }
        let firstInbound = messages.first { !Self.isOwnMessage($0, own: own) }

        // Recipients: sender of last inbound message, else To of last outbound message
        let primaryTo: [String]
        if let lastInbound {
            let replyToParsed = Self.filterNonOwnRecipients(
                V2DraftParser.parseRecipients(Self.decodeRFC2047(lastInbound.replyToHeader)),
                own: own
            )
            if !replyToParsed.isEmpty {
                primaryTo = replyToParsed
            } else {
                primaryTo = Self.filterNonOwnRecipients(
                    V2DraftParser.parseRecipients(Self.decodeRFC2047(lastInbound.fromHeader)),
                    own: own
                )
            }
        } else {
            primaryTo = Self.filterNonOwnRecipients(
                V2DraftParser.parseRecipients(Self.decodeRFC2047(lastMsg.toHeader)),
                own: own
            )
        }

        let toEmailKeys = Set(primaryTo.flatMap { V2DraftParser.extractEmails(in: $0).map { $0.lowercased() } })

        // Cc: other non-own participants only if the original thread had them
        let referenceMsg = lastInbound ?? lastMsg
        let rawCcCandidates = V2DraftParser.parseRecipients(Self.decodeRFC2047(referenceMsg.ccHeader))
        let extraToCandidates: [String]
        if let lastInbound {
            extraToCandidates = V2DraftParser.parseRecipients(Self.decodeRFC2047(lastInbound.toHeader))
        } else {
            extraToCandidates = []
        }
        let cc = Self.deduplicateRecipients(rawCcCandidates + extraToCandidates).filter { recipient in
            let emails = V2DraftParser.extractEmails(in: recipient).map { $0.lowercased() }
            return !emails.isEmpty && emails.allSatisfy { !own.contains($0) && !toEmailKeys.contains($0) }
        }

        let replyTarget = messages.last(where: { $0.reply != nil })?.reply

        let decodedFrom = Self.decodeRFC2047(lastMsg.fromHeader)
        let sender = Self.parseSenderNameAndEmail(decodedFrom)
        let lastIsOwn = Self.isOwnMessage(lastMsg, own: own)
        let whoWroteLast: String
        if lastIsOwn {
            whoWroteLast = "Alex"
        } else if !sender.name.isEmpty {
            whoWroteLast = sender.name
        } else if !sender.email.isEmpty {
            whoWroteLast = sender.email
        } else {
            whoWroteLast = "Contact"
        }

        let dateLabel = lastMsg.internalDate.map(Self.formatLocalDate) ?? ""
        let lastSnippet = Self.cleanSnippet(lastMsg.snippet)

        let originalAsk: String?
        if let firstInbound {
            let cleanedFirst = Self.cleanSnippet(firstInbound.snippet)
            if !cleanedFirst.isEmpty && (firstInbound.id != lastMsg.id || cleanedFirst != lastSnippet) {
                originalAsk = cleanedFirst
            } else {
                originalAsk = nil
            }
        } else {
            originalAsk = nil
        }

        let context = V2ThreadContextSummary(
            threadID: thread.threadID,
            lastFromName: lastIsOwn ? "Alex" : sender.name,
            lastFromEmail: sender.email,
            lastDate: lastMsg.internalDate,
            lastDateLabel: dateLabel,
            snippet: lastSnippet,
            whoWroteLast: whoWroteLast,
            originalAsk: originalAsk
        )

        let baseSubj = Self.stripSubjectPrefixes(replyTarget?.subject ?? lastMsg.subject)
        let subjectSuggestion = baseSubj.isEmpty ? nil : "Re: \(baseSubj)"

        return V2RecipientResolution(
            to: primaryTo,
            cc: cc,
            threadID: thread.threadID,
            reply: replyTarget,
            context: context,
            source: source,
            subjectSuggestion: subjectSuggestion
        )
    }

    private func buildResolution(
        from metadata: GmailDraftMetadata,
        own: Set<String>,
        source: V2RecipientResolutionSource
    ) -> V2RecipientResolution {
        let sender = metadata.sender.filter { !own.contains($0.lowercased()) }
        let recipients = metadata.to.filter { !own.contains($0.lowercased()) }
        let to = sender.isEmpty ? recipients : sender
        let toKeys = Set(to.map { $0.lowercased() })
        let cc = metadata.cc.filter { !own.contains($0.lowercased()) && !toKeys.contains($0.lowercased()) }
        let baseSubj = Self.stripSubjectPrefixes(metadata.reply.subject)
        let subjectSuggestion = baseSubj.isEmpty ? nil : "Re: \(baseSubj)"

        return V2RecipientResolution(
            to: to,
            cc: cc,
            threadID: metadata.reply.threadID,
            reply: metadata.reply,
            context: nil,
            source: source,
            subjectSuggestion: subjectSuggestion
        )
    }

    private func extractNonOwnRecipientsFromTask(
        item: TodoItem,
        person: String?,
        own: Set<String>
    ) -> [String] {
        let sources: [String] = [person, item.title, item.notes, item.proposedAction].compactMap { $0 }
        var collected: [String] = []
        for text in sources {
            let parsed = V2DraftParser.parseRecipients(text)
            let filtered = Self.filterNonOwnRecipients(parsed, own: own)
            collected.append(contentsOf: filtered)
        }
        return Self.deduplicateRecipients(collected)
    }

    // MARK: - Static Helpers

    nonisolated static func ownAddressSet(aliases: [String]) -> Set<String> {
        var set: Set<String> = [
            GmailIdentity.account.lowercased(),
            GmailIdentity.preferredFrom.lowercased()
        ]
        for alias in aliases {
            for addr in V2DraftParser.extractEmails(in: alias) {
                set.insert(addr.lowercased())
            }
        }
        return set
    }

    nonisolated static func isOwnMessage(_ message: GmailThreadMessage, own: Set<String>) -> Bool {
        let fromEmails = V2DraftParser.extractEmails(in: message.fromHeader).map { $0.lowercased() }
        guard !fromEmails.isEmpty else { return false }
        return fromEmails.allSatisfy { own.contains($0) }
    }

    nonisolated static func filterNonOwnRecipients(_ recipients: [String], own: Set<String>) -> [String] {
        deduplicateRecipients(recipients.filter { recipient in
            let emails = V2DraftParser.extractEmails(in: recipient).map { $0.lowercased() }
            return !emails.isEmpty && emails.allSatisfy { !own.contains($0) }
        })
    }

    nonisolated static func deduplicateRecipients(_ recipients: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for recipient in recipients {
            let key = V2DraftParser.extractEmails(in: recipient).first?.lowercased() ?? recipient.lowercased()
            if seen.insert(key).inserted {
                result.append(recipient)
            }
        }
        return result
    }

    nonisolated static func stripSubjectPrefixes(_ subject: String) -> String {
        var value = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        while let match = value.firstMatch(of: subjectPrefixRegex) {
            value = String(value[match.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    nonisolated static func cleanPersonQueryName(person: String?, client: String?) -> String? {
        let candidate = [person, client]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let candidate else { return nil }
        let emails = V2DraftParser.extractEmails(in: candidate)
        if let email = emails.first {
            return email
        }
        let cleaned = candidate
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count >= 2 ? cleaned : nil
    }

    nonisolated static func escapeGmailQueryPhrase(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    nonisolated static func escapeGmailQueryTerm(_ text: String) -> String {
        let escaped = escapeGmailQueryPhrase(text)
        if escaped.contains(where: \.isWhitespace) {
            return "\"\(escaped)\""
        }
        return escaped
    }

    nonisolated static func formatLocalDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC") ?? .current
        formatter.dateFormat = "d MMM, HH:mm"
        return formatter.string(from: date)
    }

    nonisolated static func parseSenderNameAndEmail(_ raw: String) -> (name: String, email: String) {
        let decoded = decodeRFC2047(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = V2DraftParser.parseRecipients(decoded)
        if let first = parsed.first {
            let email = V2DraftParser.extractEmails(in: first).first ?? ""
            if let lt = first.firstIndex(of: "<") {
                let name = String(first[..<lt])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                return (name, email)
            }
            return ("", email)
        }
        return (decoded, "")
    }

    nonisolated static func cleanSnippet(_ raw: String, limit: Int = 280) -> String {
        let decoded = decodeHTMLEntities(raw)
        let collapsed = decoded
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }
        let idx = collapsed.index(collapsed.startIndex, offsetBy: max(0, limit - 3))
        return String(collapsed[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    nonisolated static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        let named: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
            ("&hellip;", "..."),
            ("&ndash;", "-"),
            ("&mdash;", " - ")
        ]
        for (entity, replacement) in named {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        for match in result.matches(of: numericEntityRegex).reversed() {
            if let code = UInt32(match.1), let scalar = UnicodeScalar(code) {
                result.replaceSubrange(match.range, with: String(scalar))
            }
        }
        for match in result.matches(of: hexEntityRegex).reversed() {
            if let code = UInt32(match.1, radix: 16), let scalar = UnicodeScalar(code) {
                result.replaceSubrange(match.range, with: String(scalar))
            }
        }
        return result
    }

    nonisolated static func decodeRFC2047(_ value: String) -> String {
        guard value.contains("=?") else { return value }
        var result = ""
        var start = value.startIndex
        var previousEncoded = false
        for match in value.matches(of: rfc2047WordRegex) {
            let data: Data?
            if match.2.lowercased() == "b" {
                data = Data(base64Encoded: String(match.3))
            } else {
                let text = match.3.replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "%", with: "%25")
                    .replacingOccurrences(of: "=", with: "%")
                data = (text as NSString).removingPercentEncoding.map { Data($0.utf8) }
            }
            let gap = value[start..<match.range.lowerBound]
            if let data, ["utf-8", "us-ascii", "iso-8859-1"].contains(match.1.lowercased()),
               let word = String(data: data, encoding: match.1.lowercased() == "iso-8859-1" ? .isoLatin1 : .utf8) {
                if !previousEncoded || !gap.allSatisfy(\.isWhitespace) { result += gap }
                result += word
                previousEncoded = true
            } else {
                result += gap + match.0
                previousEncoded = false
            }
            start = match.range.upperBound
        }
        return result + value[start...]
    }
}

/// Builds the browser link for a Gmail conversation. Uses the connected Gmail account
/// (the mailbox the thread ids come from), falling back to alex@example.com.
enum V2GmailThreadLink {
    static var authUser: String {
        let connected = UserDefaults(suiteName: "dev.taskboard.gmail")?.string(forKey: "gmailConnectedAccount")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return connected.isEmpty ? "alex@example.com" : connected
    }

    static func url(threadID: String?, subject: String?, recipient: String?) -> URL? {
        var components = URLComponents(string: "https://mail.google.com/mail/u/")
        components?.queryItems = [URLQueryItem(name: "authuser", value: authUser)]
        let tid = threadID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !tid.isEmpty, tid != "-" {
            components?.fragment = "all/" + tid
            return components?.url
        }
        var terms: [String] = []
        let cleanSubject = V2RecipientResolver.stripSubjectPrefixes(subject ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSubject.isEmpty {
            terms.append("subject:\"" + cleanSubject.replacingOccurrences(of: "\"", with: "") + "\"")
        }
        if let recipient = recipient?.trimmingCharacters(in: .whitespacesAndNewlines), !recipient.isEmpty {
            terms.append("(from:\(recipient) OR to:\(recipient))")
        }
        guard !terms.isEmpty else { return nil }
        let query = terms.joined(separator: " ")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.subtracting(CharacterSet(charactersIn: "/#"))) ?? query
        guard var base = components?.url?.absoluteString else { return nil }
        base += "#search/" + encoded
        return URL(string: base)
    }
}
#endif
