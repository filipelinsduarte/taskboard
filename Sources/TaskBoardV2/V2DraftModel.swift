#if os(macOS)
import Foundation
import Shared

struct V2EditableEmailDraft: Equatable, Sendable {
    var from: String = GmailIdentity.preferredFrom
    var to: [String]
    var cc: [String]
    var bcc: [String] = []
    var subject: String
    var body: String
    var threadID: String? = nil
    var replyToMessageID: String? = nil
    var contextLastFrom: String? = nil
    var contextLastDate: String? = nil
    var contextSnippet: String? = nil
    var contextOriginalAsk: String? = nil
    var agentNotes: String = ""
    var hadInlineNotes: Bool = false

    var cleanBody: String {
        V2DraftParser.scrubEmailMetaLines(from: body)
    }

    var fromAddress: String {
        let trimmed = from.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? GmailIdentity.preferredFrom : trimmed
    }

    var toLine: String {
        to.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    var ccLine: String {
        cc.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    var bccLine: String {
        bcc.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    var validToAddresses: [String] {
        to.flatMap { V2DraftParser.extractEmails(in: $0) }
    }

    var hasInlineContext: Bool {
        let fields = [threadID, contextLastFrom, contextLastDate, contextSnippet, contextOriginalAsk]
        return fields.contains { value in
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Body-only clipboard text (never includes From/To/Cc/Bcc/Subject headers).
    var clipboardText: String {
        EmailDraft.stripLeadingHeaders(from: cleanBody)
    }

    /// Full email representation with envelope headers for Notion decision records and classification.
    var decisionText: String {
        var parts: [String] = []
        parts.append("From: " + fromAddress)
        if !toLine.isEmpty { parts.append("To: " + toLine) }
        if !ccLine.isEmpty { parts.append("Cc: " + ccLine) }
        if !bccLine.isEmpty { parts.append("Bcc: " + bccLine) }
        if !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Subject: " + subject.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !parts.isEmpty { parts.append("") }
        parts.append(cleanBody.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts.joined(separator: "\n")
    }

    func toEmailDraft() -> EmailDraft {
        let normalizedTo = V2DraftParser.parseRecipients(toLine).joined(separator: ", ")
        let normalizedCc = V2DraftParser.parseRecipients(ccLine).joined(separator: ", ")
        let normalizedBcc = V2DraftParser.parseRecipients(bccLine).joined(separator: ", ")
        return EmailDraft(
            to: normalizedTo.isEmpty ? toLine : normalizedTo,
            subject: subject.trimmingCharacters(in: .whitespacesAndNewlines),
            body: cleanBody,
            cc: normalizedCc.isEmpty ? ccLine : normalizedCc,
            bcc: normalizedBcc.isEmpty ? bccLine : normalizedBcc,
            from: fromAddress
        )
    }

    static func fromEmailDraft(_ email: EmailDraft) -> V2EditableEmailDraft {
        let toRaw = email.displayTo.isEmpty ? email.to : email.displayTo
        let ccRaw = email.displayCc.isEmpty ? email.cc : email.displayCc
        let resolvedFrom = email.from.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedTo = V2DraftParser.parseRecipients(toRaw)
        if parsedTo.isEmpty, !email.to.isEmpty {
            parsedTo = V2DraftParser.parseRecipients(email.to)
        }
        var parsedCc = V2DraftParser.parseRecipients(ccRaw)
        if parsedCc.isEmpty, !email.cc.isEmpty {
            parsedCc = V2DraftParser.parseRecipients(email.cc)
        }
        let parsedBcc = V2DraftParser.parseRecipients(email.bcc)
        return V2EditableEmailDraft(
            from: resolvedFrom.isEmpty ? GmailIdentity.preferredFrom : resolvedFrom,
            to: parsedTo,
            cc: parsedCc,
            bcc: parsedBcc,
            subject: email.subject,
            body: email.body
        )
    }
}

enum V2DraftChannel: String, Codable, Equatable, Sendable {
    case slack
    case email
    case unknown
}

enum V2ChannelChoiceStore {
    private static let keyPrefix = "taskBoardV2ChannelChoice."

    static func choice(for taskID: String) -> V2DraftChannel? {
        guard let raw = UserDefaults.standard.string(forKey: keyPrefix + taskID) else { return nil }
        return V2DraftChannel(rawValue: raw)
    }

    static func setChoice(_ channel: V2DraftChannel?, for taskID: String) {
        if let channel {
            UserDefaults.standard.set(channel.rawValue, forKey: keyPrefix + taskID)
        } else {
            UserDefaults.standard.removeObject(forKey: keyPrefix + taskID)
        }
        V2ActionParseCache.shared.invalidate(taskID: taskID)
    }
}

struct V2AmbiguousDraft: Equatable, Sendable {
    var recipientHint: String
    var subjectHint: String
    var body: String
    var rawText: String
    var emailCandidate: V2EditableEmailDraft
    var slackCandidate: V2EditableSlackDraft
}

struct V2EditableSlackDraft: Equatable, Sendable {
    var workspace: String
    var channel: String
    var body: String
    var channelName: String? = nil
    var channelID: String? = nil
    var threadTS: String? = nil
    var slackLink: String? = nil
    var threadNote: String? = nil
    var teamID: String? = nil
    var recipientName: String? = nil
    var agentNotes: String = ""
    var hadInlineNotes: Bool = false

    var cleanBody: String {
        V2DraftParser.scrubSlackAndEmailMetaLines(from: body)
    }

    var clipboardText: String {
        cleanBody.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Rich human-readable Slack destination header, e.g.
    /// "#acme-meridianmetalsgroup, thread on Nick's 19 Nov message" or "DM with Mateo Silva".
    var displayHeader: String {
        let baseChannel: String = {
            if let name = channelName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                let dmInfo = V2DraftParser.parseDMTarget(from: name)
                if let dmName = dmInfo {
                    return "DM with \(dmName)"
                }
                if name.hasPrefix("@") { return name }
                return name.hasPrefix("#") ? name : "#\(name)"
            }
            if let recipient = recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !recipient.isEmpty {
                return "DM with \(recipient)"
            }
            let ch = channel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ch.isEmpty {
                if let dmName = V2DraftParser.parseDMTarget(from: ch) {
                    return "DM with \(dmName)"
                }
                return ch
            }
            return ""
        }()

        let note = threadNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !baseChannel.isEmpty && !note.isEmpty {
            if baseChannel.localizedCaseInsensitiveContains(note) {
                return baseChannel
            }
            return "\(baseChannel), \(note)"
        }
        if !baseChannel.isEmpty { return baseChannel }
        return note
    }

    /// Best deep link to open this channel/thread in Slack:
    /// 1. `slack://channel?team=<T>&id=<C>[&message=<ts>&thread_ts=<ts>]` (or `slack://user` for U/W IDs)
    ///    using explicit `teamID`, else resolved from known/connected workspaces.
    /// 2. `https://<knownSubdomain>.slack.com/archives/<C>...` only when subdomain is explicitly known.
    /// 3. Explicit `slackLink` URL when provided.
    /// 4. Fallback `slack://open` (with `needsWorkspaceSwitch = true`) so we never guess a wrong subdomain.
    func resolvedDeepLink(
        connectedWorkspaces: [V2SlackWorkspaceRecord] = [],
        localDirectory: V2SlackLocalDirectory = .shared
    ) -> (url: URL, needsWorkspaceSwitch: Bool, workspaceLabel: String?) {
        var cleanCID = channelID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explicitTeam = teamID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawTS = threadTS?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanTS: String = {
            if let m = rawTS.firstMatch(of: #/\b(\d{10}\.\d{6})\b/#) {
                return String(m.1)
            }
            return rawTS
        }()
        // Infer workspace hint from explicit workspace (ignoring generic/bogus prose), else slackLink host, else channel prefix
        let effectiveWorkspaceHint: String = {
            let trimmedWS = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedWS.isEmpty && V2DraftParser.isValidWorkspaceName(trimmedWS) { return trimmedWS }
            if let link = slackLink?.trimmingCharacters(in: .whitespacesAndNewlines),
               let u = URL(string: link),
               let host = u.host?.lowercased() {
                if host.hasSuffix(".slack.com") {
                    return host.replacingOccurrences(of: ".slack.com", with: "")
                }
                if u.scheme?.lowercased() == "slack",
                   !["open", "channel", "user", "file", "search", "settings"].contains(host) {
                    return host
                }
            }
            let chHint = [channelName ?? "", channel].joined(separator: " ").lowercased()
            for known in V2SlackAccounts.allKnownWorkspaces {
                if known.aliases.contains(where: { $0.count >= 4 && chHint.contains($0) }) {
                    return known.displayName
                }
            }
            return ""
        }()
        let wsInfo = V2SlackAccounts.resolveTeamAndSubdomain(
            workspaceHint: effectiveWorkspaceHint,
            connectedWorkspaces: connectedWorkspaces
        )
        var resolvedTeam = !explicitTeam.isEmpty ? explicitTeam : (wsInfo.teamID ?? "")
        let knownSubdomain = wsInfo.subdomain
        var workspaceLabel = wsInfo.displayName

        // When channelID is not explicitly embedded in the card, consult the local Acme Analytics
        // channel/DM directory cache (0ms, covers Slack Connect channels & external DMs) ONLY when
        // targeting Acme Analytics or when workspace is unspecified.
        if cleanCID.isEmpty,
           (resolvedTeam.caseInsensitiveCompare(V2SlackLocalDirectory.primaryWorkspaceTeamID) == .orderedSame
            || (resolvedTeam.isEmpty && effectiveWorkspaceHint.isEmpty)),
           let localHit = localDirectory.resolveDestination(
            channelName: channelName,
            channel: channel,
            recipientName: recipientName
           ) {
            cleanCID = localHit.channelID
            if resolvedTeam.isEmpty { resolvedTeam = localHit.teamID }
            if workspaceLabel == nil || workspaceLabel?.isEmpty == true {
                workspaceLabel = "Acme Analytics"
            }
        }

        if !resolvedTeam.isEmpty && !cleanCID.isEmpty {
            var comps = URLComponents()
            comps.scheme = "slack"
            comps.host = cleanCID.hasPrefix("U") || cleanCID.hasPrefix("W") ? "user" : "channel"
            var query: [URLQueryItem] = [
                URLQueryItem(name: "team", value: resolvedTeam),
                URLQueryItem(name: "id", value: cleanCID)
            ]
            if !cleanTS.isEmpty && comps.host == "channel" {
                query.append(URLQueryItem(name: "message", value: cleanTS))
                query.append(URLQueryItem(name: "thread_ts", value: cleanTS))
            }
            comps.queryItems = query
            if let url = comps.url {
                return (url, false, workspaceLabel)
            }
        }

        if let subdomain = knownSubdomain, !subdomain.isEmpty, !cleanCID.isEmpty {
            if !cleanTS.isEmpty {
                let pTS = cleanTS.replacingOccurrences(of: ".", with: "")
                if let url = URL(string: "https://\(subdomain).slack.com/archives/\(cleanCID)/p\(pTS)?thread_ts=\(cleanTS)&cid=\(cleanCID)") {
                    return (url, false, workspaceLabel)
                }
            }
            if let url = URL(string: "https://\(subdomain).slack.com/archives/\(cleanCID)") {
                return (url, false, workspaceLabel)
            }
        }

        // Only pass through real https://*.slack.com/... or valid slack://(channel|user|open|file)?... URLs
        // (reject synthetic non-standard slugs like slack://outreach-pro/dm/casey-hart).
        if let link = slackLink?.trimmingCharacters(in: .whitespacesAndNewlines),
           !link.isEmpty,
           V2DraftParser.isSlackURL(link),
           let url = URL(string: link) {
            let scheme = url.scheme?.lowercased() ?? ""
            let host = url.host?.lowercased() ?? ""
            let isRealSlackScheme = (scheme == "https" && (host == "slack.com" || host.hasSuffix(".slack.com")))
                || (scheme == "slack" && ["channel", "user", "open", "file"].contains(host) && (url.query?.isEmpty == false))
            if isRealSlackScheme {
                return (url, false, workspaceLabel)
            }
        }

        // Switch Slack Desktop straight to the target workspace whenever we know its validated Team ID!
        let validTeamPattern = #/^[A-Z0-9]{6,16}$/#
        if !resolvedTeam.isEmpty,
           resolvedTeam.wholeMatch(of: validTeamPattern) != nil {
            var comps = URLComponents()
            comps.scheme = "slack"
            comps.host = "open"
            comps.queryItems = [URLQueryItem(name: "team", value: resolvedTeam)]
            if let teamOpenURL = comps.url {
                return (teamOpenURL, false, workspaceLabel)
            }
        }

        if let subdomain = knownSubdomain, !subdomain.isEmpty,
           let webURL = URL(string: "https://\(subdomain).slack.com/") {
            return (webURL, false, workspaceLabel)
        }

        return (URL(string: "slack://open")!, true, workspaceLabel)
    }

    var deepLinkURL: URL? {
        resolvedDeepLink().url
    }

    var decisionText: String {
        var parts: [String] = []
        let trimmedChannel = displayHeader.isEmpty ? channel.trimmingCharacters(in: .whitespacesAndNewlines) : displayHeader
        let trimmedWorkspace = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedChannel.isEmpty { parts.append("Channel: " + trimmedChannel) }
        if !trimmedWorkspace.isEmpty { parts.append("Workspace: " + trimmedWorkspace) }
        if let cid = channelID, !cid.isEmpty { parts.append("Channel ID: " + cid) }
        if let ts = threadTS, !ts.isEmpty { parts.append("Thread ts: " + ts) }
        if let link = slackLink, !link.isEmpty { parts.append("Slack link: " + link) }
        if !parts.isEmpty { parts.append("") }
        parts.append(cleanBody.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts.joined(separator: "\n")
    }
}

enum V2DraftKind: Equatable, Sendable {
    case email(V2EditableEmailDraft)
    case slack(V2EditableSlackDraft)
    case ambiguous(V2AmbiguousDraft)
    case plain(String)

    var isMessageDraft: Bool {
        switch self {
        case .email, .slack, .ambiguous: return true
        case .plain: return false
        }
    }

    var fingerprint: Int {
        switch self {
        case let .email(d):
            return 1 ^ d.toLine.hashValue ^ d.subject.hashValue ^ d.body.hashValue
        case let .slack(d):
            return 2 ^ d.channel.hashValue ^ (d.channelID?.hashValue ?? 0) ^ d.body.hashValue
        case let .ambiguous(d):
            return 3 ^ d.body.hashValue ^ d.recipientHint.hashValue
        case let .plain(t):
            return 4 ^ t.hashValue
        }
    }

    /// Text sent in the Notion "Alex decision" section and handed to the originating agent.
    var decisionText: String {
        switch self {
        case let .email(draft): return draft.decisionText
        case let .slack(draft): return draft.decisionText
        case let .ambiguous(draft): return draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        case let .plain(text): return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Body-only text for `TaskStore.approve(editedBody:)`.
    var approvalEditedBody: String {
        switch self {
        case let .email(draft): return draft.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines)
        case let .slack(draft): return draft.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines)
        case let .ambiguous(draft): return V2DraftParser.scrubSlackAndEmailMetaLines(from: draft.body).trimmingCharacters(in: .whitespacesAndNewlines)
        case let .plain(text): return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

struct V2ParsedProposedAction: Equatable, Sendable {
    var kind: V2DraftKind
    var actionSummary: String
    var agentTake: [String]
    var nextSteps: [String]

    /// Renders the entire `## Proposed action` section into Notion paragraph strings
    /// using the exact header format `ProposedAction.parse` understands so Task OS sync re-parses it cleanly.
    func renderNotionParagraphs() -> [String] {
        var paragraphs: [String] = []

        let trimmedAction = actionSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAction.isEmpty {
            paragraphs.append("Action: \(trimmedAction)")
        }

        if !agentTake.isEmpty {
            var takeLines = ["Agent's take:"]
            for point in agentTake {
                let p = point.trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty { takeLines.append("- \(p)") }
            }
            if takeLines.count > 1 {
                paragraphs.append(takeLines.joined(separator: "\n"))
            }
        }

        switch kind {
        case let .email(draft):
            let toLine = draft.toLine
            let ccLine = draft.ccLine
            let bccLine = draft.bccLine
            let subjectLine = draft.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            if !toLine.isEmpty { paragraphs.append("To: \(toLine)") }
            if !ccLine.isEmpty { paragraphs.append("Cc: \(ccLine)") }
            if !bccLine.isEmpty { paragraphs.append("Bcc: \(bccLine)") }
            if !subjectLine.isEmpty || toLine.isEmpty {
                paragraphs.append("Subject: \(subjectLine)")
            }
            paragraphs.append(contentsOf: V2RevisionService.splitParagraphs(draft.cleanBody))

        case let .slack(draft):
            let channelLine = draft.channelName ?? draft.channel.trimmingCharacters(in: .whitespacesAndNewlines)
            let workspaceLine = draft.workspace.trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphs.append("Channel type: Slack")
            if let cid = draft.channelID, !cid.isEmpty {
                let name = channelLine.isEmpty ? "Slack" : channelLine
                paragraphs.append("Channel: \(name) (\(cid))")
            } else {
                paragraphs.append("Channel: \(channelLine.isEmpty ? "Slack" : channelLine)")
            }
            if !workspaceLine.isEmpty {
                paragraphs.append("Workspace: \(workspaceLine)")
            }
            if let ts = draft.threadTS, !ts.isEmpty {
                paragraphs.append("Thread ts: \(ts)")
            }
            if let link = draft.slackLink, !link.isEmpty {
                paragraphs.append("Slack link: \(link)")
            }
            paragraphs.append(contentsOf: V2RevisionService.splitParagraphs(draft.cleanBody))

        case let .ambiguous(draft):
            paragraphs.append(contentsOf: V2RevisionService.splitParagraphs(draft.rawText))

        case let .plain(text):
            paragraphs.append(contentsOf: V2RevisionService.splitParagraphs(text))
        }

        if !nextSteps.isEmpty {
            paragraphs.append("Next steps:")
            for step in nextSteps {
                let trimmed = step.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { paragraphs.append(trimmed) }
            }
        }

        return paragraphs
    }
}

enum V2DraftParser {
    private static let originalDraftMarker = #/(?im)^\s*(?:\*\*)?original\s+draft\s*\(/#
    private static let fencedBlockRegex = #/(?s)```([A-Za-z0-9_-]*)[ \t]*\n(.*?)\n```/#
    private static let emailHeaderLine = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?(To|Cc|Bcc|Subject)(?:\*\*)?:\s*(?:\*\*)?\s*(.*)$/#
    private static let emailMetaHeaderLine = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?(Thread(?:\s+ID)?|Reply-To-Message|In-Reply-To|Message-ID|Context|Last\s+message|Who\s+wrote\s+last|Snippet|Original\s+ask|Last\s+from|Last\s+date)(?:\*\*)?:\s*(?:\*\*)?\s*(.*)$/#
    private static let slackHeaderLine = #/(?i)^\s*(?:\*\*)?(?:Slack|Channel|DM)(?:\*\*)?:\s*(.*)$/#
    private static let greetingLine = #/(?i)^\s*(?:Hi|Hey|Hello|Dear|Good morning|Good afternoon|Olá|Ola|Ciao|Oi|Hola|Bom dia|Boa tarde|Boa noite)\b/#
    private static let emailRegex = #/[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/#
    private static let markdownMailtoRegex = #/\[([^\]]+)\]\(\s*(?:mailto:)?([^\s\)]+)\s*\)/#
    private static let trailingParenRegex = #/^\(([^()]+)\)/#
    private static let threadIDRegex = #/^[A-Za-z0-9_-]{6,256}$/#
    private static let rfcMessageIDRegex = #/^<[^\s<>@]+@[^\s<>@]+>$/#
    private static let lastMessageStructuredRegex = #/^(.+?)\s*\(([^()]+)\)\s*:\s*(.*)$/#
    private static let stepsHeadingTrimSet = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#*:"))

    struct ExtractedDraftMeta: Equatable {
        var threadID: String?
        var replyToMessageID: String?
        var contextLastFrom: String?
        var contextLastDate: String?
        var contextSnippet: String?
        var contextOriginalAsk: String?
    }

    struct ParsedEmailHeaders {
        var to: [String] = []
        var cc: [String] = []
        var bcc: [String] = []
        var subject: String?
    }

    /// Strips any collapsed "Original draft (...)" toggle content that NotionSyncService may have pulled into proposedAction.
    static func stripOriginalDraftCopy(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if let match = normalized.firstMatch(of: originalDraftMarker) {
            return String(normalized[..<match.range.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isValidEmail(_ value: String) -> Bool {
        guard value.utf8.count <= 254, value.wholeMatch(of: emailRegex) != nil else { return false }
        let parts = value.split(separator: "@")
        guard parts.count == 2,
              let local = parts.first, local.utf8.count <= 64,
              !local.hasPrefix("."), !local.hasSuffix("."), !local.contains(".."),
              let domain = parts.last, domain.contains(".") else {
            return false
        }
        return domain.split(separator: ".").allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
        }
    }

    static func extractEmails(in text: String) -> [String] {
        var seen: Set<String> = []
        var results: [String] = []
        for match in text.matches(of: emailRegex) {
            let candidate = String(match.output)
            guard isValidEmail(candidate) else { continue }
            let lower = candidate.lowercased()
            if seen.insert(lower).inserted {
                results.append(candidate)
            }
        }
        return results
    }

    /// Parses To/Cc/Bcc recipient strings accepting:
    /// `a@b.c`, `Name <a@b.c>`, `Name a@b.c`, `"Name" <a@b.c>`, comma/semicolon lists,
    /// trailing text like `(Wayne)`, markdown links, and multiple addresses per line.
    /// Always extracts every valid email address and preserves display names in canonical RFC format.
    static func parseRecipients(_ raw: String) -> [String] {
        let precleaned = preprocessMarkdownRecipients(raw)
        let segments = splitSegments(precleaned)

        var orderedKeys: [String] = []
        var entriesByKey: [String: (name: String?, email: String)] = [:]

        for segment in segments {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let matches = trimmed.matches(of: emailRegex).filter { isValidEmail(String($0.output)) }
            guard !matches.isEmpty else { continue }

            if matches.count == 1, let match = matches.first {
                let email = String(match.output)
                let before = String(trimmed[..<match.range.lowerBound])
                let after = String(trimmed[match.range.upperBound...])
                let displayName = extractDisplayName(before: before, after: after, email: email)
                recordRecipient(name: displayName, email: email, orderedKeys: &orderedKeys, entriesByKey: &entriesByKey)
            } else {
                var cursor = trimmed.startIndex
                for (index, match) in matches.enumerated() {
                    let email = String(match.output)
                    let before = String(trimmed[cursor..<match.range.lowerBound])
                    let nextStart = (index + 1 < matches.count) ? matches[index + 1].range.lowerBound : trimmed.endIndex
                    let after = String(trimmed[match.range.upperBound..<nextStart])
                    let displayName = extractDisplayName(before: before, after: after, email: email)
                    recordRecipient(name: displayName, email: email, orderedKeys: &orderedKeys, entriesByKey: &entriesByKey)
                    cursor = advanceCursorPastClosingDelimiters(in: trimmed, from: match.range.upperBound)
                }
            }
        }

        return orderedKeys.compactMap { key in
            guard let entry = entriesByKey[key] else { return nil }
            return formatRecipient(name: entry.name, email: entry.email)
        }
    }

    static func splitRecipients(_ raw: String) -> [String] {
        parseRecipients(raw)
    }

    static func formatRecipient(name: String?, email: String) -> String {
        guard let name, !name.isEmpty else { return email }
        if name.contains(",") || name.contains(";") {
            let escaped = name.replacingOccurrences(of: "\"", with: "")
            return "\"\(escaped)\" <\(email)>"
        }
        return "\(name) <\(email)>"
    }

    private static func recordRecipient(
        name: String?,
        email: String,
        orderedKeys: inout [String],
        entriesByKey: inout [String: (name: String?, email: String)]
    ) {
        let key = email.lowercased()
        if let existing = entriesByKey[key] {
            if existing.name == nil, let name, !name.isEmpty {
                entriesByKey[key] = (name: name, email: existing.email)
            }
        } else {
            orderedKeys.append(key)
            entriesByKey[key] = (name: name, email: email)
        }
    }

    private static func preprocessMarkdownRecipients(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        // Replace markdown links like [Sam Carter](mailto:sam@datacircle.example) or [a@b.c](mailto:a@b.c)
        let linkMatches = text.matches(of: markdownMailtoRegex)
        for match in linkMatches.reversed() {
            let label = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let target = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidEmail(target) {
                if label.isEmpty || label.caseInsensitiveCompare(target) == .orderedSame || !extractEmails(in: label).isEmpty {
                    text.replaceSubrange(match.range, with: target)
                } else {
                    text.replaceSubrange(match.range, with: "\(label) <\(target)>")
                }
            }
        }
        return text.replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive)
    }

    private static func splitSegments(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        var angleDepth = 0
        var parenDepth = 0

        for ch in raw {
            if escaped {
                escaped = false
                current.append(ch)
                continue
            }
            if inQuotes && ch == "\\" {
                escaped = true
                current.append(ch)
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if !inQuotes {
                if ch == "<" {
                    angleDepth += 1
                    current.append(ch)
                } else if ch == ">" {
                    angleDepth = max(0, angleDepth - 1)
                    current.append(ch)
                } else if ch == "(" {
                    parenDepth += 1
                    current.append(ch)
                } else if ch == ")" {
                    parenDepth = max(0, parenDepth - 1)
                    current.append(ch)
                } else if (ch == "," || ch == ";") && angleDepth == 0 && parenDepth == 0 {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { result.append(trimmed) }
                    current = ""
                } else {
                    current.append(ch)
                }
            } else {
                current.append(ch)
            }
        }
        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty { result.append(trailing) }
        return result
    }

    private static func advanceCursorPastClosingDelimiters(in text: String, from index: String.Index) -> String.Index {
        var idx = index
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == ">" || ch == ")" || ch == "]" || ch == "," || ch == ";" || ch.isWhitespace {
                idx = text.index(after: idx)
            } else {
                break
            }
        }
        return idx
    }

    private static func extractDisplayName(before: String, after: String, email: String) -> String? {
        if let cleanedBefore = sanitizeDisplayName(before, email: email) {
            return cleanedBefore
        }
        var trimmedAfter = after.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmedAfter.hasPrefix(">") {
            trimmedAfter = String(trimmedAfter.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let match = trimmedAfter.firstMatch(of: trailingParenRegex) {
            return sanitizeDisplayName(String(match.1), email: email)
        }
        return nil
    }

    private static func sanitizeDisplayName(_ raw: String, email: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading/trailing wrapper punctuation left over from `<...>` or `(...)` or quotes
        let trimChars = CharacterSet(charactersIn: "<>[]():;,")
            .union(.whitespacesAndNewlines)
        value = value.trimmingCharacters(in: trimChars)

        // Strip balanced outer quotes (straight or curly)
        let quotePairs: [(Character, Character)] = [("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’")]
        var stripped = true
        while stripped && value.count >= 2 {
            stripped = false
            for (open, close) in quotePairs {
                if value.first == open && value.last == close {
                    value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                    stripped = true
                }
            }
        }

        // Strip trailing dash/colon separators like "Sam Carter - "
        while value.hasSuffix("-") || value.hasSuffix(":") || value.hasSuffix("|") {
            value = String(value.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Remove forbidden header chars and control chars
        value = value
            .replacingOccurrences(of: "<", with: "")
            .replacingOccurrences(of: ">", with: "")
            .replacingOccurrences(of: "@", with: "")
            .replacingOccurrences(of: "\"", with: "")
        value = String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        value = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        guard !value.isEmpty,
              value.caseInsensitiveCompare(email) != .orderedSame,
              value.lowercased() != "mailto",
              value.rangeOfCharacter(from: .alphanumerics) != nil else {
            return nil
        }
        return value
    }

    static func isSlackURL(_ value: String?) -> Bool {
        guard let value, let url = URL(string: value), url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        if url.scheme?.lowercased() == "slack" { return !host.isEmpty }
        if url.scheme?.lowercased() == "https" {
            return host == "slack.com" || host.hasSuffix(".slack.com")
        }
        return false
    }

    private static func isStepsHeading(_ line: String) -> Bool {
        let heading = line.trimmingCharacters(in: stepsHeadingTrimSet)
        return heading.lowercased() == "next steps"
    }

    private static func cleanedOptionalField(_ raw: String) -> String? {
        let trimmed = raw
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if trimmed.isEmpty || ["-", "none", "n/a", "null", "unknown", "(none)"].contains(lower) {
            return nil
        }
        return trimmed
    }

    private static func cleanedThreadID(_ raw: String) -> String? {
        guard let value = cleanedOptionalField(raw) else { return nil }
        let token = value
            .trimmingCharacters(in: CharacterSet(charactersIn: "`<>[]()\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.wholeMatch(of: threadIDRegex) != nil else { return nil }
        return token
    }

    private static func cleanedMessageID(_ raw: String) -> String? {
        guard let value = cleanedOptionalField(raw) else { return nil }
        let trimmed = value
            .trimmingCharacters(in: CharacterSet(charactersIn: "`\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.wholeMatch(of: rfcMessageIDRegex) != nil {
            return trimmed
        }
        let token = trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>[]()"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.wholeMatch(of: threadIDRegex) != nil else { return nil }
        return token
    }

    struct CleanDraftSplit: Equatable, Sendable {
        var cleanBody: String
        var agentNotes: String
        var hadInlineNotes: Bool
    }

    private static let cleanDraftHorizontalRuleRegex = #/^\s*(?:---+|___+|\*\*\*+)\s*$/#
    private static let cleanDraftSectionBreakRegex = #/(?i)^\s*(?:#{1,6}\s*|▸\s*|>\s*)?(?:\*\*)?(?:agent\s+notes(?:\s*/\s*sources)?|evidence|steps?|resolved\s+(?:product\s+details|findings)(?:\s*\([^)]*\))?|earlier\s+proposed\s+action(?:\s*\([^)]*\))?|revision\s+request(?:\s*\([^)]*\))?|message\s+from\b.*|agent\s+step\s+status(?:\s*\([^)]*\))?|alex\s+decision(?:\s*\([^)]*\))?|flags\s*/\s*issues)(?:\*\*)?\s*:?\s*$/#
    private static let cleanDraftTailTriggerRegex = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?(?:links?|open\s+questions?|notion\s+(?:task\s+)?card|taskboard\s+card|reference\s+links?|internal\s+notes?|note\s+for\s+alex|alex\s+note|fireflies(?:\s+transcript)?|from\s+fireflies(?:\s+call)?|from\s+call|recording|sources?|call\s+transcript|transcript(?:\s+link)?|context(?:\s+links?)?|card\s+check|verified\s+by|prepared\s+by|proactive\s+idea|ready\s+to\s+send|ready\s+for\s+review)(?:\*\*)?\s*:/#
    private static let cleanDraftUpdateLineRegex = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?(?:live\s+context\s+update(?:\s*\([^)]*\))?|update\s+\d{1,2}\s+[A-Za-z]{3,9}(?:[^:\n]{0,40})?)(?:\*\*)?\s*:/#
    private static let supersededDraftLineRegex = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?superseded\s+(?:earlier\s+)?draft\b/#
    private static let proseFollowUpLeadInRegex = #/(?i)^(.*?)(?:send(?:\s+(?:this|it|a\s+nudge|the\s+nudge|a\s+follow-?up|this\s+slack\s+dm|a\s+slack\s+dm))?(?:\s+(?:in\s+(?:the\s+)?(?:same\s+|that\s+)?(?:#[A-Za-z0-9_\-]+\s+)?(?:email\s+|slack\s+)?(?:thread|channel)|in\s+#[A-Za-z0-9_\-]+(?:\s+thread)?|as\s+a\s+reply|on\s+\w+|to\s+[^:\n]{1,50}))?|reply\s+(?:in\s+(?:the\s+)?(?:same\s+|that\s+|your\s+)?(?:#[A-Za-z0-9_\-]+\s+)?(?:email\s+|slack\s+)?(?:thread|channel|dm)|in\s+#[A-Za-z0-9_\-]+(?:\s+thread)?|to\s+[^:\n]{1,50})|post(?:\s+(?:this|it))?\s+in\s+(?:the\s+)?(?:same\s+)?(?:#[A-Za-z0-9_\-]+(?:\s+thread)?|thread)|answer\s+(?:her|him|them)\s+in\s+(?:that|the\s+same)\s+thread)\s*(?:[^:\n]{0,80})?:\s*$/#
    private static let followUpTimingCueRegex = #/(?i)\b(?:no\s+nudge\s+due|no\s+message\s+due|no\s+follow-?up\s+due|if\s+nothing\s+arrives|if\s+no\s+(?:reply|report|response|update)|if\s+[A-Z][a-z]+\s+has(?:\s+not|n['’]t)\s+replied|if\s+there['’]?s\s+no\b|when\s+[^:\n]{3,50}\s+go(?:es)?\s+live|hold\s+until|wait\s+until|do\s+not\s+nudge\s+until|don['’]t\s+nudge\s+until)\b/#
    private static let bogusDMTargets: Set<String> = [
        "reply", "thread", "same thread", "that thread", "this thread", "the thread", "the same thread",
        "video thread", "slack thread", "dm thread", "message", "slack", "dm", "channel",
        "the", "this", "that", "your", "our", "them", "him", "her", "email", "team", "everyone", "all", "group"
    ]

    static func isBogusDMTarget(_ raw: String) -> Bool {
        let lower = raw
            .trimmingCharacters(in: CharacterSet(charactersIn: "@#:().,- ").union(.whitespacesAndNewlines))
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !lower.isEmpty else { return true }
        if bogusDMTargets.contains(lower) { return true }
        if lower.hasPrefix("the ") || lower.hasPrefix("same ") || lower.contains(" thread") { return true }
        return false
    }

    static func isValidWorkspaceName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return false }
        let lower = trimmed.lowercased()
        let generic: Set<String> = ["slack", "dm", "direct message", "unknown", "default", "n/a", "none", "thread", "same thread"]
        if generic.contains(lower) { return false }
        if lower.contains(" thread") || lower.hasPrefix("the ") || lower.contains("once ") || lower.contains(" is ready") {
            return false
        }
        return true
    }

    static func isFollowUpTimingNote(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.firstMatch(of: followUpTimingCueRegex) != nil
    }
    private static let cleanDraftInternalNotionURLRegex = #/(?i)https?:\/\/(?:www\.|app\.)?(?:app\.notion\.com|notion\.so|fireflies\.ai)\//#
    private static let cleanDraftInlineContextURLRegex = #/(?i)\s*(?:\(\s*)?https?:\/\/(?:www\.|app\.)?(?:app\.notion\.com|notion\.so|fireflies\.ai)\/[^\s)\]]+(?:\s*\))?/#
    private static let cleanDraftNoteLineRegex = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?(?:prepared\s+by\b|sources?\s*:|evidence\s*:|steps?\s*:|links?\s*:|open\s+questions?\s*:|notion\s+(?:task\s+)?card\s*:|taskboard\s+card\s*:|booking\s+link\s*:|internal\s+notes?\s*:|owed\s+to\b|commitment\s+made\b|update\s+[^:\n]*\(tracker\)|note\s*:|\[reviewer\b|fireflies\s*[:"]|transcript\s*:|proposed\s+action\s*\(prepared\b)/#
    private static let cleanDraftChecklistRegex = #/^\s*[-*•]\s*\[[ xX]\]\s+/#
    private static let cleanDraftInlineReviewerRegex = #/(?i)\s*(?:\(\s*too\s+long[^)]*\)|\[\s*too\s+long[^\]]*\]|\[\s*reviewer[^\]]*\])/#
    private static let signOffGreetingLineRegex = #/(?i)^\s*(?:thanks|thank\s+you|best|cheers|um\s+abra[cç]o|obrigado|kind\s+regards|best\s+regards),?\s*$/#
    private static let signOffNameLineRegex = #/^\s*[A-ZÀ-ÖØ-Þ][A-Za-zÀ-ÖØ-öø-ÿ'-]{1,24}(?:\s+[A-ZÀ-ÖØ-Þ][A-Za-zÀ-ÖØ-öø-ÿ'-]{1,24})?\s*$/#
    private static let singleLineSignOffRegex = #/(?i)^\s*(?:thanks|best|cheers|um\s+abra[cç]o|obrigado),\s+[A-Za-zÀ-ÖØ-öø-ÿ'-]{2,24}(?:\s+[A-Za-zÀ-ÖØ-öø-ÿ'-]{2,24})?\s*$/#

    private static let instructionDraftStartRegex = #/(?i)^\s*(?:[-*•]\s+)?(?:no\s+(?:nudge|follow-?up|message|reply)\s+(?:due\s+|needed\s+)?(?:yet|now|today)?\b|wait\s+for\s+[A-Z]|send\s+(?:a\s+|an\s+|the\s+)?(?:short\s+|quick\s+)?(?:message|email|slack(?:\s+message)?|note|reply|dm|follow-?up)\s+to\b|reply\s+to\s+[A-Z]|follow\s+up\s+with\s+[A-Z]|message\s+[A-Z][a-z]+\s+(?:asking|to|about|on)\b|email\s+[A-Z][a-z]+\s+(?:asking|to|about|on)\b|slack\s+[A-Z][a-z]+\s+(?:asking|to|about|on)\b|ask\s+[A-Z][a-z]+\s+(?:for|to|about|whether|if)\b|tell\s+[A-Z][a-z]+\s+(?:that|about|to)\b|chase\s+[A-Z][a-z]+|nudge\s+[A-Z][a-z]+|reach\s+out\s+to\s+[A-Z]|draft\s+(?:a|an)\s+(?:message|email|slack|reply))/#
    private static let realMessageGreetingRegex = #/(?im)^\s*(?:hey|hi|hello|dear|ol[aá]|ciao|oi|hola|bom\s+dia|boa\s+tarde|boa\s+noite|good\s+(?:morning|afternoon|evening)|thanks\s+(?:so\s+much\s+)?for)\b/#

    /// Returns true if a draft body reads like an instruction ("Send a message to X asking...")
    /// rather than a real sendable message to the recipient.
    static func isInstructionStyleDraft(_ body: String) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.firstMatch(of: realMessageGreetingRegex) != nil {
            return false
        }
        return trimmed.firstMatch(of: instructionDraftStartRegex) != nil
    }

    /// Splits a raw draft body into the clean sendable message (greeting..sign-off)
    /// and any stripped agent notes / sources / reviewer annotations.
    static func splitDraftAndNotes(from rawBody: String) -> CleanDraftSplit {
        let normalized = rawBody
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var keptLines: [String] = []
        var noteLines: [String] = []
        var strippedIndices: [Int] = []
        var inlineNoteFound = false
        var tailNotesMode = false
        var seenCompleteSignOff = false
        var pendingSignOffGreeting = false

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let plain = trimmed.replacingOccurrences(of: "**", with: "")

            if tailNotesMode {
                noteLines.append(rawLine)
                continue
            }

            // If we already captured a complete email sign-off (e.g. "Thanks,\nAlex") and
            // additional non-empty lines appear below it, preserve intentional P.S. notes while
            // treating trailing Fireflies/Notion context or duplicate drafts as agent notes.
            if seenCompleteSignOff {
                if !trimmed.isEmpty {
                    let psCheck = plain.lowercased()
                    if psCheck.hasPrefix("p.s.") || psCheck.hasPrefix("ps:") || psCheck.hasPrefix("p.s:") {
                        keptLines.append(rawLine)
                        continue
                    }
                    tailNotesMode = true
                    noteLines.append(rawLine)
                }
                continue
            }

            // Horizontal rule "---" and everything after goes to agent notes
            if trimmed.wholeMatch(of: cleanDraftHorizontalRuleRegex) != nil {
                tailNotesMode = true
                noteLines.append(rawLine)
                continue
            }

            // Section headings like "Agent notes / sources", "Evidence", "Steps" and everything after.
            // Guard: if a misplaced "Agent notes / sources" toggle title appears BEFORE any message body
            // has been collected, skip that stray line instead of swallowing the draft below it.
            if plain.wholeMatch(of: cleanDraftSectionBreakRegex) != nil {
                if keptLines.isEmpty && plain.lowercased().hasPrefix("agent notes") {
                    noteLines.append(rawLine)
                    continue
                }
                tailNotesMode = true
                noteLines.append(rawLine)
                continue
            }

            // Tail-note triggers appended after a draft (Links:, Open questions:, Notion card:, Fireflies/Notion URLs)
            // Note: "Update 25 Nov 18:21: ..." can appear as a lead-in header at the TOP of a follow-up draft,
            // so only treat update/superseded lines as tail notes once we have already captured draft body lines.
            if plain.firstMatch(of: cleanDraftTailTriggerRegex) != nil {
                tailNotesMode = true
                noteLines.append(rawLine)
                continue
            }
            if !keptLines.isEmpty && (plain.firstMatch(of: cleanDraftUpdateLineRegex) != nil || plain.firstMatch(of: supersededDraftLineRegex) != nil) {
                tailNotesMode = true
                noteLines.append(rawLine)
                continue
            }
            if !keptLines.isEmpty && rawLine.firstMatch(of: cleanDraftInternalNotionURLRegex) != nil {
                let withoutURL = rawLine.replacing(cleanDraftInlineContextURLRegex, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                noteLines.append(rawLine)
                if withoutURL.isEmpty || withoutURL.count <= 24 {
                    // Whole line was just a contextual Fireflies/Notion link
                    strippedIndices.append(idx)
                    continue
                }
                // Strip only the embedded internal Fireflies/Notion URL while preserving the sentence
                keptLines.append(withoutURL)
                inlineNoteFound = true
                continue
            }

            // Standalone note/meta/checklist lines
            if plain.firstMatch(of: cleanDraftNoteLineRegex) != nil
                || trimmed.firstMatch(of: cleanDraftChecklistRegex) != nil {
                noteLines.append(rawLine)
                strippedIndices.append(idx)
                continue
            }

            // Standalone reviewer "(too long)" line
            let lower = plain.lowercased()
            if lower == "too long" || lower == "(too long)" || lower == "[too long]" {
                noteLines.append(rawLine)
                strippedIndices.append(idx)
                inlineNoteFound = true
                continue
            }

            // Inline reviewer annotations like "(too long)" or "[Reviewer: ...]"
            if rawLine.firstMatch(of: cleanDraftInlineReviewerRegex) != nil {
                let matches = rawLine.matches(of: cleanDraftInlineReviewerRegex)
                let extracted = matches.map { String($0.0).trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                if !extracted.isEmpty {
                    noteLines.append("Reviewer note: \(extracted)")
                }
                let cleanedLine = rawLine.replacing(cleanDraftInlineReviewerRegex, with: "")
                    .trimmingCharacters(in: .whitespaces)
                inlineNoteFound = true
                if !cleanedLine.isEmpty {
                    keptLines.append(cleanedLine)
                }
                continue
            }

            // Strip any inline Fireflies/Notion context URL if it slipped into the first line too
            let finalLine: String
            if rawLine.firstMatch(of: cleanDraftInternalNotionURLRegex) != nil {
                noteLines.append(rawLine)
                finalLine = rawLine.replacing(cleanDraftInlineContextURLRegex, with: "")
                    .trimmingCharacters(in: .whitespaces)
                if finalLine.isEmpty {
                    strippedIndices.append(idx)
                    continue
                }
            } else {
                finalLine = rawLine
            }

            keptLines.append(finalLine)

            // Detect complete sign-off ("Thanks,\nAlex" or "Thanks, Alex") to prevent duplicate email tails
            let finalTrimmed = finalLine.trimmingCharacters(in: .whitespaces)
            if finalTrimmed.wholeMatch(of: singleLineSignOffRegex) != nil {
                seenCompleteSignOff = true
                pendingSignOffGreeting = false
            } else if pendingSignOffGreeting && finalTrimmed.wholeMatch(of: signOffNameLineRegex) != nil {
                seenCompleteSignOff = true
                pendingSignOffGreeting = false
            } else if finalTrimmed.wholeMatch(of: signOffGreetingLineRegex) != nil {
                pendingSignOffGreeting = true
            } else if !finalTrimmed.isEmpty {
                pendingSignOffGreeting = false
            }
        }

        // Trim leading/trailing blank lines from keptLines
        while let first = keptLines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            keptLines.removeFirst()
        }
        while let last = keptLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            keptLines.removeLast()
        }

        // Trim leading/trailing blank lines from noteLines
        while let first = noteLines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            noteLines.removeFirst()
        }
        while let last = noteLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            noteLines.removeLast()
        }

        // Check if any stripped line appeared inside the greeting..sign-off span
        if !inlineNoteFound && !strippedIndices.isEmpty && !keptLines.isEmpty {
            let firstKeptIndex = lines.firstIndex(where: { $0 == keptLines.first }) ?? 0
            let lastKeptIndex = lines.lastIndex(where: { $0 == keptLines.last }) ?? (lines.count - 1)
            if strippedIndices.contains(where: { $0 > firstKeptIndex && $0 < lastKeptIndex }) {
                inlineNoteFound = true
            }
        }

        return CleanDraftSplit(
            cleanBody: keptLines.joined(separator: "\n"),
            agentNotes: noteLines.joined(separator: "\n"),
            hadInlineNotes: inlineNoteFound
        )
    }

    /// Defensive scrub: removes any remaining draft meta lines (e.g. `Thread:`, `Reply-To-Message:`,
    /// `Context:`, `Last message:`, `Who wrote last:`, `Snippet:`, `Original ask:`, `Last from:`,
    /// `Last date:`, `Thread ID:`, `In-Reply-To:`, `Message-ID:`) at the top or bottom of an email body.
    static func scrubEmailMetaLines(from body: String) -> String {
        var lines = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        // Strip leading blank lines, meta header lines, and prose follow-up/nudge lead-ins (only when body lines follow)
        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || first.firstMatch(of: emailMetaHeaderLine) != nil {
                lines.removeFirst()
            } else if parseProseFollowUpLeadIn(from: first) != nil,
                      lines.dropFirst().contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                lines.removeFirst()
            } else {
                break
            }
        }

        // Strip trailing blank lines and meta header lines
        while let last = lines.last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || last.firstMatch(of: emailMetaHeaderLine) != nil {
                lines.removeLast()
            } else {
                break
            }
        }

        return splitDraftAndNotes(from: lines.joined(separator: "\n")).cleanBody
    }

    private static let stepDirectiveLineRegex = #/(?i)^\s*(?:[-*•]\s+)?Step\s+\d+\s*\[[^\]]+\](?:\s*\([^)]*\))?\s*:/#

    /// Defensive scrub for Slack bodies: removes any remaining Slack or email meta header lines
    /// and any leaked `Step N [send_slack]: ...` / `Draft:` directive lines at top or bottom.
    static func scrubSlackAndEmailMetaLines(from body: String) -> String {
        var lines = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            let plain = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = plain.lowercased()
            let hasRemainingBody = lines.dropFirst().contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if trimmed.isEmpty
                || first.firstMatch(of: slackMetaHeaderLine) != nil
                || first.firstMatch(of: emailMetaHeaderLine) != nil
                || plain.firstMatch(of: stepDirectiveLineRegex) != nil
                || lower == "draft:"
                || lower == "agent notes / sources"
                || (hasRemainingBody && (parseProseSlackLeadIn(from: first) != nil || parseProseFollowUpLeadIn(from: first) != nil)) {
                lines.removeFirst()
            } else {
                break
            }
        }

        while let last = lines.last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty
                || last.firstMatch(of: slackMetaHeaderLine) != nil
                || last.firstMatch(of: emailMetaHeaderLine) != nil {
                lines.removeLast()
            } else {
                break
            }
        }

        return splitDraftAndNotes(from: lines.joined(separator: "\n")).cleanBody
    }

    /// Extracts optional draft metadata lines (`Thread:`, `Thread ID:`, `Reply-To-Message:`,
    /// `In-Reply-To:`, `Message-ID:`, `Context:`, `Last message:`, `Who wrote last:`,
    /// `Snippet:`, `Original ask:`, `Last from:`, `Last date:`) and returns both the metadata
    /// and the text with those metadata lines stripped so they do not leak into the email body.
    static func extractEmailMetadata(from text: String) -> (cleanedText: String, meta: ExtractedDraftMeta) {
        let lines = text.components(separatedBy: "\n")
        var meta = ExtractedDraftMeta()
        var keptLines: [String] = []
        var inBody = false
        var seenAnyEmailHeader = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isStepsHeading(trimmed) {
                inBody = false
                keptLines.append(line)
                continue
            }

            if !inBody, let match = line.firstMatch(of: emailMetaHeaderLine) {
                let key = String(match.1).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let value = String(match.2)
                switch key {
                case "thread", "thread id":
                    if meta.threadID == nil {
                        meta.threadID = cleanedThreadID(value)
                    }
                case "reply-to-message", "in-reply-to", "message-id":
                    if meta.replyToMessageID == nil {
                        meta.replyToMessageID = cleanedMessageID(value)
                    }
                case "context", "snippet":
                    if let cleaned = cleanedOptionalField(value) {
                        if meta.contextSnippet == nil {
                            meta.contextSnippet = cleaned
                        }
                    }
                case "who wrote last", "last from":
                    if let cleaned = cleanedOptionalField(value), meta.contextLastFrom == nil {
                        meta.contextLastFrom = cleaned
                    }
                case "last date":
                    if let cleaned = cleanedOptionalField(value), meta.contextLastDate == nil {
                        meta.contextLastDate = cleaned
                    }
                case "last message":
                    if let cleaned = cleanedOptionalField(value) {
                        if let structured = cleaned.firstMatch(of: lastMessageStructuredRegex) {
                            let fromPart = String(structured.1).trimmingCharacters(in: .whitespacesAndNewlines)
                            let datePart = String(structured.2).trimmingCharacters(in: .whitespacesAndNewlines)
                            let snippetPart = String(structured.3).trimmingCharacters(in: .whitespacesAndNewlines)
                                .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
                            if !fromPart.isEmpty { meta.contextLastFrom = fromPart }
                            if !datePart.isEmpty { meta.contextLastDate = datePart }
                            if !snippetPart.isEmpty { meta.contextSnippet = snippetPart }
                        } else {
                            meta.contextSnippet = cleaned
                        }
                    }
                case "original ask":
                    if let cleaned = cleanedOptionalField(value) {
                        meta.contextOriginalAsk = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
                    }
                default:
                    break
                }
                continue
            }

            if !inBody {
                if line.firstMatch(of: emailHeaderLine) != nil {
                    seenAnyEmailHeader = true
                } else if seenAnyEmailHeader && trimmed.isEmpty {
                    inBody = true
                } else if seenAnyEmailHeader && line.firstMatch(of: greetingLine) != nil {
                    inBody = true
                }
            }

            keptLines.append(line)
        }

        // Also strip any trailing meta lines at the bottom of the draft block
        while let last = keptLines.last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                keptLines.removeLast()
            } else if let match = last.firstMatch(of: emailMetaHeaderLine) {
                let key = String(match.1).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let value = String(match.2)
                if (key == "thread" || key == "thread id"), meta.threadID == nil {
                    meta.threadID = cleanedThreadID(value)
                } else if (key == "reply-to-message" || key == "in-reply-to" || key == "message-id"), meta.replyToMessageID == nil {
                    meta.replyToMessageID = cleanedMessageID(value)
                }
                keptLines.removeLast()
            } else {
                break
            }
        }

        return (keptLines.joined(separator: "\n"), meta)
    }

    /// Scans the header block of an email draft section for To/Cc/Bcc/Subject lines with robust parsing.
    private static func extractEmailHeaderOverrides(from text: String) -> ParsedEmailHeaders {
        let lines = text.components(separatedBy: "\n")
        var result = ParsedEmailHeaders()
        var startedHeaders = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isStepsHeading(trimmed) { break }
            if startedHeaders && trimmed.isEmpty { break }
            if let match = line.firstMatch(of: emailHeaderLine) {
                startedHeaders = true
                let key = String(match.1).lowercased()
                let value = String(match.2).trimmingCharacters(in: .whitespaces)
                switch key {
                case "to":
                    result.to = parseRecipients(value)
                case "cc":
                    result.cc = parseRecipients(value)
                case "bcc":
                    result.bcc = parseRecipients(value)
                case "subject":
                    let cleanedSubject = value.replacingOccurrences(of: "**", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    result.subject = cleanedSubject
                default:
                    break
                }
            } else if startedHeaders {
                break
            }
        }
        return result
    }

    private static func normalizeLeadingBulletsOnEmailHeaders(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            if let match = line.firstMatch(of: emailHeaderLine) {
                let key = String(match.1)
                let val = String(match.2)
                return "\(key): \(val)"
            }
            return line
        }.joined(separator: "\n")
    }

    private static func applyMeta(_ meta: ExtractedDraftMeta, to draft: V2EditableEmailDraft) -> V2EditableEmailDraft {
        var copy = draft
        let split = splitDraftAndNotes(from: copy.body)
        copy.body = scrubEmailMetaLines(from: split.cleanBody)
        copy.agentNotes = split.agentNotes
        copy.hadInlineNotes = split.hadInlineNotes
        if copy.threadID == nil { copy.threadID = meta.threadID }
        if copy.replyToMessageID == nil { copy.replyToMessageID = meta.replyToMessageID }
        if copy.contextLastFrom == nil { copy.contextLastFrom = meta.contextLastFrom }
        if copy.contextLastDate == nil { copy.contextLastDate = meta.contextLastDate }
        if copy.contextSnippet == nil { copy.contextSnippet = meta.contextSnippet }
        if copy.contextOriginalAsk == nil { copy.contextOriginalAsk = meta.contextOriginalAsk }
        return copy
    }

    private static let slackMetaHeaderLine = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?(Channel\s+type|Workspace|Channel|Thread\s+ts|Slack\s+link|Team|Slack|DM)(?:\*\*)?:\s*(?:\*\*)?\s*(.*)$/#
    private static let slackArchiveURLRegex = #/https?:\/\/([A-Za-z0-9\-]+)\.slack\.com\/archives\/([CDG][A-Z0-9]{6,})(?:\/p(\d{10})(\d{6}))?/#
    private static let slackDeepLinkRegex = #/slack:\/\/channel\?[^\s)]+/#
    private static let slackChannelIDInParensRegex = #/\(([CDG][A-Z0-9]{6,})\)/#
    private static let slackHashChannelRegex = #/(?:^|[\s,(])(#[A-Za-z0-9][A-Za-z0-9_\-]{1,79})/#
    private static let slackDMTokenRegex = #/(?i)\bDM\b/#
    private static let slackThreadNoteRegex = #/\((thread[^()]*)\)/#
    private static let actionLineRegex = #/(?im)^\s*(?:[-*•]\s+)?(?:\*\*)?Action(?:\*\*)?:\s*(.+)$/#
    private static let actionSlackCueRegex = #/(?i)\b(?:in\s+slack|on\s+slack|via\s+slack|slack\s+dm|\bdm\b|post\s+in\s+#|slack\s+thread|slack\s+message)\b/#
    private static let subjectSlackCueRegex = #/(?i)(?:\(\s*slack\b|\bslack\s+(?:thread|message|reply|dm|draft)\b)/#

    struct ProseSlackLeadIn: Equatable, Sendable {
        var actionPrefix: String?
        var recipientName: String?
        var channelName: String?
        var workspace: String?
        var threadNote: String? = nil
        var isDM: Bool
    }

    private static func cleanProseActionPrefix(prefix: String, fullWithoutColon: String) -> String? {
        var cleanFull = fullWithoutColon.trimmingCharacters(in: .whitespacesAndNewlines)
        if let updateMatch = cleanFull.firstMatch(of: cleanDraftUpdateLineRegex) {
            cleanFull = String(cleanFull[updateMatch.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cleanPrefix = prefix.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*")))
        // When the line is a nudge/follow-up timing instruction or `prefix` ends mid-sentence (e.g. "If Michael has not replied by Mon 30 Nov,"),
        // preserve the complete sentence so the timing card outside the message draft reads naturally and completely.
        if isFollowUpTimingNote(fullWithoutColon) {
            return cleanFull.isEmpty ? nil : cleanFull
        }
        if !cleanPrefix.isEmpty {
            let endsCleanSentence = cleanPrefix.hasSuffix(".") || cleanPrefix.hasSuffix("!") || cleanPrefix.hasSuffix("?")
            if endsCleanSentence {
                return cleanPrefix
            }
            return cleanFull.isEmpty ? cleanPrefix : cleanFull
        }
        return nil
    }

    /// Parses natural-language Slack DM / channel lead-in lines such as:
    /// - `"Check with John today. Slack DM to John in Acme Slack:"`
    /// - `"Reply in your DM with Taylor:"`
    /// - `"DM to Mateo Silva in Acme Analytics Slack:"`
    /// - `"Send a Slack message to John in Acme:"`
    /// - `"Post in #acme-velagoods (Acme Analytics Slack):"`
    /// - `"No nudge due yet (asked 27 Nov, 13:47). If Michael has not replied by Mon 30 Nov, reply in the same #acme-northstar thread:"`
    /// - `"No nudge due yet. If no report by Mon 30 Nov, send this Slack DM to Mateo:"`
    static func parseProseSlackLeadIn(from rawLine: String) -> ProseSlackLeadIn? {
        let trimmed = rawLine
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(":"), trimmed.count <= 520 else { return nil }
        // Ignore explicit key-value headers handled elsewhere
        let withoutColon = String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !withoutColon.isEmpty else { return nil }
        let lower = withoutColon.lowercased()
        if lower == "draft" || lower == "action" || lower == "agent's take" || lower == "agent’s take"
            || lower == "next steps" || lower == "evidence" || lower == "links" {
            return nil
        }

        // Pattern 1: Channel post/reply ending with `:`, e.g.
        // "Post in #acme-velagoods (Acme Analytics Slack):"
        // "No nudge due yet (asked 27 Nov, 13:47). If Michael has not replied by Mon 30 Nov, reply in the same #acme-northstar thread:"
        if let chMatch = withoutColon.firstMatch(of: #/(?i)^(.*?)(?:(?:post|reply|send(?:\s+(?:this|it|a|an|the))?(?:\s+(?:slack\s+)?(?:message|reply|nudge|follow-?up))?|message)\s+in\s+(?:(?:the\s+)?(?:same\s+|that\s+|your\s+|our\s+)?(?:slack\s+)?)?|slack\s+)(#[A-Za-z0-9][A-Za-z0-9_\-]{1,79})(?:\s+(thread|channel))?(?:\s+(?:in|on)\s+(.+?)|\s*\(([^()]+)\))?\s*$/#) {
            let prefix = String(chMatch.1).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*")))
            let ch = String(chMatch.2).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffixWord = chMatch.3.map { String($0).lowercased() }
            let wsRaw = (chMatch.4.map(String.init) ?? chMatch.5.map(String.init))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let ws: String? = {
                guard let wsRaw, !wsRaw.isEmpty else { return nil }
                let low = wsRaw.lowercased()
                if low.contains("thread") || !isValidWorkspaceName(wsRaw) { return nil }
                // Ignore date phrases like "on Mon 30 Nov" / "on Wed 2 Dec"
                if low.firstMatch(of: #/^(?:mon|tue|wed|thu|fri|sat|sun|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d{1,2})\b/#) != nil {
                    return nil
                }
                return wsRaw
            }()
            let threadNote: String? = {
                if suffixWord == "thread" {
                    return lower.contains("same \(ch.lowercased()) thread") || lower.contains("same thread") ? "same thread" : "thread"
                }
                if let wsRaw, wsRaw.lowercased().contains("thread") {
                    return wsRaw
                }
                return nil
            }()
            return ProseSlackLeadIn(
                actionPrefix: cleanProseActionPrefix(prefix: prefix, fullWithoutColon: withoutColon),
                recipientName: nil,
                channelName: ch,
                workspace: ws,
                threadNote: threadNote,
                isDM: false
            )
        }

        // Pattern 2: DM lead-in, e.g.
        // "Check with John today. Slack DM to John in Acme Slack:"
        // "Reply in your DM with Taylor:"
        // "DM to Mateo Silva (Acme Analytics Slack):"
        // "No nudge due yet. If no report by Mon 30 Nov, send this Slack DM to Mateo:"
        if let dmMatch = withoutColon.firstMatch(of: #/(?i)^(.*?)(?:(?:reply\s+in\s+(?:your\s+)?(?:slack\s+)?|send\s+(?:this\s+|it\s+|a\s+|an\s+|the\s+)?(?:slack\s+)?)?(?:slack\s+dm|dm|slack\s+message)\s+(?:to|with)\s+|(?:message|ping|slack)\s+)([\p{L}@][\p{L}0-9'’.\-@]+(?:\s+[\p{L}][\p{L}0-9'’.\-]+){0,2})(?:\s+(?:in|on)\s+(.+?)|\s*\(([^()]+)\))?\s*$/#) {
            let prefix = String(dmMatch.1).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*")))
            let rawToken = String(dmMatch.2).trimmingCharacters(in: CharacterSet(charactersIn: " ,:;-"))
            let rawName = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            let wsRaw = (dmMatch.3.map(String.init) ?? dmMatch.4.map(String.init))?.trimmingCharacters(in: .whitespacesAndNewlines)
            // Require explicit Slack/DM cue either in the matched phrase or the workspace qualifier
            let hasExplicitCue = lower.contains("slack") || lower.contains(" dm ") || lower.hasPrefix("dm ") || lower.contains("dm with") || lower.contains("dm to")
            guard hasExplicitCue, !rawName.isEmpty, !isBogusDMTarget(rawName) else { return nil }
            // Require capitalized first letter (or @handle) so "Message team in slack:" doesn't false-match
            if !rawToken.hasPrefix("@"), let firstChar = rawName.first, !firstChar.isUppercase {
                return nil
            }
            let ws: String? = {
                guard let wsRaw, !wsRaw.isEmpty, isValidWorkspaceName(wsRaw) else { return nil }
                return wsRaw
            }()
            return ProseSlackLeadIn(
                actionPrefix: cleanProseActionPrefix(prefix: prefix, fullWithoutColon: withoutColon),
                recipientName: rawName,
                channelName: nil,
                workspace: ws,
                threadNote: nil,
                isDM: true
            )
        }

        return nil
    }

    /// Detects natural-language follow-up lead-in lines such as:
    /// - `"Update 25 Nov 18:21: Alisha wants ... If nothing arrives, send this in the same thread on Wed 2 Dec:"`
    /// - `"No nudge due yet (asked 27 Nov, 13:47). If Michael has not replied by Mon 30 Nov, reply in the same #acme-northstar thread:"`
    /// - `"No nudge due yet. If nothing arrives by Tue 1 Dec, send:"`
    /// - `"No message due now. When per-brand plans go live, send this in the same thread:"`
    /// - `"Dom replied on 25 Nov ... If there's no live date by Wed 9 Dec, send this as a reply in the same thread:"`
    static func parseProseFollowUpLeadIn(from rawLine: String) -> String? {
        let trimmed = rawLine
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(":"), trimmed.count >= 16, trimmed.count <= 520 else { return nil }
        guard trimmed.firstMatch(of: proseFollowUpLeadInRegex) != nil else { return nil }
        // Clean optional leading "Update 25 Nov 18:21:" prefix for a crisp human actionSummary
        var summary = String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        // Guard bare trailing "send" (without "this"/"it"/destination) so only real conditional/timing cues match
        let lower = summary.lowercased()
        if lower.hasSuffix(" send") || lower == "send" {
            guard isFollowUpTimingNote(summary) || lower.contains("if ") || lower.contains("when ") || lower.contains("once ") else {
                return nil
            }
        }
        if let updateMatch = summary.firstMatch(of: cleanDraftUpdateLineRegex) {
            summary = String(summary[updateMatch.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return summary.isEmpty ? nil : summary
    }

    struct ExtractedSlackMetadata: Equatable, Sendable {
        var channelType: String?
        var workspace: String?
        var channelName: String?
        var channelID: String?
        var threadTS: String?
        var slackLink: String?
        var threadNote: String?
        var teamID: String?
        var recipientName: String?
        var rawToLine: String?
        var rawSubjectLine: String?
        var rawActionLine: String?
        var proseActionPrefix: String?
        var hasExplicitSlackHeader: Bool = false
        var hasExplicitEmailHeader: Bool = false
    }

    static func isExplicitEmailChannelValue(_ raw: String) -> Bool {
        let lowered = raw
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !lowered.isEmpty else { return false }
        if lowered.hasPrefix("#") || lowered.contains("slack.com") || lowered.hasPrefix("slack://") {
            return false
        }
        return lowered.firstMatch(of: #/^(?:e-?mail|gmail|outlook|mail)\b/#) != nil
    }

    static func isExplicitNonSlackChannelValue(_ raw: String) -> Bool {
        let lowered = raw
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !lowered.isEmpty else { return false }
        if lowered.hasPrefix("#") || lowered.contains("slack.com") || lowered.hasPrefix("slack://") {
            return false
        }
        return lowered.firstMatch(of: #/^(?:e-?mail|gmail|outlook|mail|whatsapp|linkedin|phone|call|sms|zoom|meet|notion|none|unknown|n\/a|tbd)\b/#) != nil
    }

    static func extractSlackAndChannelMetadata(from text: String, itemURL: String?) -> ExtractedSlackMetadata {
        var meta = ExtractedSlackMetadata()
        let lines = text.components(separatedBy: "\n")

        if let actionMatch = text.firstMatch(of: actionLineRegex) {
            meta.rawActionLine = String(actionMatch.1)
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let nonDraftSectionRegex = #/(?i)^\s*(?:#{1,6}\s*)?(?:\*\*)?(?:evidence|flags\s*/\s*issues|links|open\s+questions|earlier\s+proposed\s+action|what|steps)(?:\*\*)?\s*:?\s*$/#
        let bulletSlackEvidenceRegex = #/(?i)^\s*[-*•]\s+Slack\s*:/#
        var inAgentTake = false
        var draftOnlyLinesForURLScan: [String] = []

        for (lineIdx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let plain = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = plain.lowercased()
            if isStepsHeading(trimmed) { break }
            if trimmed.wholeMatch(of: cleanDraftHorizontalRuleRegex) != nil { break }
            if plain.wholeMatch(of: nonDraftSectionRegex) != nil { break }
            if plain.firstMatch(of: cleanDraftTailTriggerRegex) != nil { break }
            // A "Superseded earlier draft ..." section may still hold the only explicit #channel name
            // (e.g. `#acme-beaconcare`) when the active Update above only said "in the same thread".
            if plain.firstMatch(of: supersededDraftLineRegex) != nil {
                if meta.channelName == nil, let hashMatch = plain.firstMatch(of: slackHashChannelRegex) {
                    meta.channelName = String(hashMatch.1)
                }
                break
            }
            // Skip stray misplaced "Agent notes / sources" toggle heading so headers below it are still parsed
            if lower == "agent notes / sources" || lower == "agent notes" || lower == "agent notes / sources:" { continue }

            // Skip Agent's take bullets AND any Notion-wrapped continuation lines until an explicit
            // Action:/Step/To:/Subject:/Channel/Draft boundary is reached so research mentions never trigger Slack mode
            if lower.hasPrefix("agent's take:") || lower.hasPrefix("agent’s take:") {
                inAgentTake = true
                continue
            }
            if inAgentTake {
                let isBulletedLine = trimmed.hasPrefix("-") || trimmed.hasPrefix("*") || trimmed.hasPrefix("•")
                let endsOnSlackHeader: Bool = {
                    guard let m = line.firstMatch(of: slackMetaHeaderLine) else { return false }
                    let key = String(m.1).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    let val = String(m.2).replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if key == "channel" || key == "channel type" {
                        if isExplicitEmailChannelValue(val) {
                            meta.hasExplicitEmailHeader = true
                            if meta.channelType == nil { meta.channelType = "Email" }
                            return false
                        }
                        if isExplicitNonSlackChannelValue(val) {
                            return false
                        }
                    }
                    // Inside Agent's take, bulleted notes like "- Slack: ..." or "• Channel: ..." are commentary
                    // unless they explicitly declare a Slack channel/DM/URL destination.
                    if isBulletedLine && (key == "slack" || key == "channel") {
                        return val.contains("#")
                            || val.lowercased().hasPrefix("dm")
                            || val.lowercased().contains("slack.com")
                            || val.lowercased().hasPrefix("slack://")
                            || val.firstMatch(of: slackChannelIDInParensRegex) != nil
                    }
                    return true
                }()
                let endsAgentTake = lower.hasPrefix("action:")
                    || lower == "draft:"
                    || plain.firstMatch(of: stepDirectiveLineRegex) != nil
                    || line.firstMatch(of: emailHeaderLine) != nil
                    || endsOnSlackHeader
                    || parseProseSlackLeadIn(from: line) != nil
                if !endsAgentTake {
                    continue
                }
                inAgentTake = false
            }

            // Never treat a bulleted "- Slack: ..." research/evidence line as an explicit Slack draft header
            if line.firstMatch(of: bulletSlackEvidenceRegex) != nil {
                continue
            }
            draftOnlyLinesForURLScan.append(line)

            if let match = line.firstMatch(of: slackMetaHeaderLine) {
                let key = String(match.1).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let val = String(match.2)
                    .replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                switch key {
                case "channel type":
                    if !val.isEmpty { meta.channelType = val }
                    if val.lowercased().contains("slack") {
                        meta.hasExplicitSlackHeader = true
                    } else if isExplicitEmailChannelValue(val) {
                        meta.hasExplicitEmailHeader = true
                    }
                case "workspace":
                    if !val.isEmpty {
                        if isValidWorkspaceName(val) {
                            meta.workspace = val
                        }
                        meta.hasExplicitSlackHeader = true
                    }
                case "team":
                    let upper = val.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if upper.wholeMatch(of: #/^[A-Z0-9]{6,16}$/#) != nil {
                        meta.teamID = upper
                    }
                case "channel", "slack", "dm":
                    if !val.isEmpty {
                        if key == "channel" && isExplicitEmailChannelValue(val) {
                            meta.hasExplicitEmailHeader = true
                            if meta.channelType == nil { meta.channelType = "Email" }
                        } else if key == "channel" && isExplicitNonSlackChannelValue(val) {
                            // Explicit non-Slack channel (WhatsApp, LinkedIn, none, etc.) must never hijack to Slack
                        } else {
                            // For bare "Slack:", only treat as explicit Slack header if value looks like a channel/DM/URL
                            let looksLikeSlackDest = key != "slack"
                                || val.contains("#")
                                || val.lowercased().hasPrefix("dm")
                                || val.lowercased().contains("slack.com")
                                || val.lowercased().hasPrefix("slack://")
                                || val.firstMatch(of: slackChannelIDInParensRegex) != nil
                            if looksLikeSlackDest {
                                meta.hasExplicitSlackHeader = true
                                parseChannelValue(val, into: &meta, isDM: key == "dm")
                            }
                        }
                    }
                case "thread ts":
                    if !val.isEmpty {
                        let cleanedVal = val.trimmingCharacters(in: CharacterSet(charactersIn: "`\"'"))
                        if let tsMatch = cleanedVal.firstMatch(of: #/\b(\d{10}\.\d{6})\b/#) {
                            meta.threadTS = String(tsMatch.1)
                            let remainder = cleanedVal.replacingOccurrences(of: String(tsMatch.1), with: "")
                                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()")))
                            if !remainder.isEmpty && meta.threadNote == nil {
                                meta.threadNote = remainder
                            }
                        } else {
                            meta.threadTS = cleanedVal
                        }
                        meta.hasExplicitSlackHeader = true
                    }
                case "slack link":
                    if !val.isEmpty {
                        meta.slackLink = extractFirstURLToken(val) ?? val
                        meta.hasExplicitSlackHeader = true
                    }
                default:
                    break
                }
            } else if let match = line.firstMatch(of: emailHeaderLine) {
                let key = String(match.1).lowercased()
                let val = String(match.2)
                    .replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if key == "to" && meta.rawToLine == nil {
                    meta.rawToLine = val
                } else if key == "subject" && meta.rawSubjectLine == nil {
                    meta.rawSubjectLine = val
                }
            } else if !meta.hasExplicitSlackHeader, let prose = parseProseSlackLeadIn(from: line) {
                // Only treat a prose Slack lead-in as an explicit Slack draft when actual message lines follow it
                let hasFollowingBody = lines[(lineIdx + 1)...].contains { nextRaw in
                    let nt = nextRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !nt.isEmpty else { return false }
                    if nt.wholeMatch(of: cleanDraftHorizontalRuleRegex) != nil { return false }
                    if nt.replacingOccurrences(of: "**", with: "").wholeMatch(of: nonDraftSectionRegex) != nil { return false }
                    return true
                }
                if hasFollowingBody {
                    meta.hasExplicitSlackHeader = true
                    if meta.channelType == nil {
                        meta.channelType = prose.isDM ? "Slack DM" : "Slack message"
                    }
                    if meta.recipientName == nil, let r = prose.recipientName {
                        meta.recipientName = r
                    }
                    if meta.channelName == nil, let ch = prose.channelName {
                        meta.channelName = ch
                    }
                    if meta.workspace == nil, let ws = prose.workspace {
                        meta.workspace = ws
                    }
                    if meta.threadNote == nil, let tn = prose.threadNote {
                        meta.threadNote = tn
                    }
                    if meta.proseActionPrefix == nil, let pref = prose.actionPrefix {
                        meta.proseActionPrefix = pref
                    }
                }
            } else if meta.proseActionPrefix == nil, let followUpSummary = parseProseFollowUpLeadIn(from: line) {
                let hasFollowingBody = lines[(lineIdx + 1)...].contains { nextRaw in
                    let nt = nextRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !nt.isEmpty else { return false }
                    if nt.wholeMatch(of: cleanDraftHorizontalRuleRegex) != nil { return false }
                    if nt.replacingOccurrences(of: "**", with: "").firstMatch(of: supersededDraftLineRegex) != nil { return false }
                    return true
                }
                if hasFollowingBody {
                    meta.proseActionPrefix = followUpSummary
                    if meta.channelName == nil, let hashMatch = line.firstMatch(of: slackHashChannelRegex) {
                        meta.channelName = String(hashMatch.1)
                        meta.hasExplicitSlackHeader = true
                        if meta.channelType == nil { meta.channelType = "Slack message" }
                    }
                    if meta.threadNote == nil, line.lowercased().contains("same ") && line.lowercased().contains("thread") {
                        meta.threadNote = "same thread"
                    }
                }
            }
        }

        // Parse Slack URLs ONLY from explicit Slack headers, the draft section itself (NEVER Links:/Evidence:/Agent's take:),
        // or itemURL to fill workspace, channelID, threadTS, slackLink.
        let draftSectionOnly = draftOnlyLinesForURLScan.joined(separator: "\n")
        let urlHaystacks = [meta.slackLink, draftSectionOnly, itemURL].compactMap { $0 }
        for hay in urlHaystacks {
            if let m = hay.firstMatch(of: slackArchiveURLRegex) {
                if meta.slackLink == nil { meta.slackLink = String(m.0) }
                if meta.workspace == nil { meta.workspace = String(m.1) }
                if meta.channelID == nil { meta.channelID = String(m.2) }
                if meta.threadTS == nil, let sec = m.3, let frac = m.4 {
                    meta.threadTS = "\(sec).\(frac)"
                }
            } else if let m = hay.firstMatch(of: slackDeepLinkRegex) {
                let raw = String(m.0)
                if meta.slackLink == nil { meta.slackLink = raw }
                if let comps = URLComponents(string: raw), let items = comps.queryItems {
                    if meta.teamID == nil, let team = items.first(where: { $0.name == "team" })?.value {
                        meta.teamID = team
                    }
                    if meta.channelID == nil, let cid = items.first(where: { $0.name == "id" })?.value {
                        meta.channelID = cid
                    }
                    if meta.threadTS == nil, let ts = items.first(where: { $0.name == "message" })?.value {
                        meta.threadTS = ts
                    }
                }
            }
        }

        // Parse channel, thread note, and recipient name from `To:` line when Slack-formatted
        if let toLine = meta.rawToLine {
            if meta.channelName == nil, let hashMatch = toLine.firstMatch(of: slackHashChannelRegex) {
                meta.channelName = String(hashMatch.1)
            }
            if meta.channelID == nil, let cidMatch = toLine.firstMatch(of: slackChannelIDInParensRegex) {
                meta.channelID = String(cidMatch.1)
            }
            if meta.threadNote == nil, let noteMatch = toLine.firstMatch(of: slackThreadNoteRegex) {
                meta.threadNote = String(noteMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if meta.recipientName == nil {
                meta.recipientName = extractSlackRecipientName(from: toLine)
            }
        }

        if let subject = meta.rawSubjectLine, meta.threadNote == nil,
           let noteMatch = subject.firstMatch(of: slackThreadNoteRegex) {
            let note = String(noteMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.lowercased().contains("no subject") {
                meta.threadNote = note
            }
        }

        return meta
    }

    /// Extracts Slack routing hints (URLs, channel IDs, thread timestamps, workspace, `#channel`)
    /// from task notes / source URL. Only called AFTER channel routing has already selected Slack.
    static func extractSlackHintsFromNotes(_ notes: String, itemURL: String?) -> ExtractedSlackMetadata {
        var meta = ExtractedSlackMetadata()
        let haystacks = [itemURL, notes].compactMap { $0 }.filter { !$0.isEmpty }
        for hay in haystacks {
            if let m = hay.firstMatch(of: slackArchiveURLRegex) {
                if meta.slackLink == nil { meta.slackLink = String(m.0) }
                if meta.workspace == nil { meta.workspace = String(m.1) }
                if meta.channelID == nil { meta.channelID = String(m.2) }
                if meta.threadTS == nil, let sec = m.3, let frac = m.4 {
                    meta.threadTS = "\(sec).\(frac)"
                }
            } else if let m = hay.firstMatch(of: slackDeepLinkRegex) {
                let raw = String(m.0)
                if meta.slackLink == nil { meta.slackLink = raw }
                if let comps = URLComponents(string: raw), let items = comps.queryItems {
                    if meta.teamID == nil, let team = items.first(where: { $0.name == "team" })?.value {
                        meta.teamID = team
                    }
                    if meta.channelID == nil, let cid = items.first(where: { $0.name == "id" })?.value {
                        meta.channelID = cid
                    }
                    if meta.threadTS == nil, let ts = items.first(where: { $0.name == "message" })?.value {
                        meta.threadTS = ts
                    }
                }
            }
            if meta.channelName == nil, let hashMatch = hay.firstMatch(of: slackHashChannelRegex) {
                meta.channelName = String(hashMatch.1)
            }
            if meta.workspace == nil, let wsMatch = hay.firstMatch(of: #/(?im)^\s*Workspace\s*:\s*([^\n]+)$/#) {
                let candidate = String(wsMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
                if isValidWorkspaceName(candidate) {
                    meta.workspace = candidate
                }
            }
        }
        return meta
    }

    /// Extracts the recipient name from DM-formatted strings like "DM to Mateo Silva",
    /// "DM with Claire Brooks", "DM: Mateo", "#DM to Mateo Silva", or "Slack DM with Mateo".
    static func parseDMTarget(from raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            let withoutHash = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if withoutHash.lowercased().hasPrefix("dm ") || withoutHash.lowercased().hasPrefix("dm:") {
                cleaned = withoutHash
            } else {
                return nil
            }
        }
        if let m = cleaned.firstMatch(of: #/(?i)^(?:slack\s+)?dm(?:\s+(?:to|with)|:)?\s+(.+)$/#) {
            var name = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if let cidMatch = name.firstMatch(of: slackChannelIDInParensRegex) {
                name.removeSubrange(cidMatch.range)
            }
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: "()@:,- "))
            if name.isEmpty || isBogusDMTarget(name) { return nil }
            return name
        }
        return nil
    }

    private static func parseChannelValue(_ val: String, into meta: inout ExtractedSlackMetadata, isDM: Bool) {
        if let cidMatch = val.firstMatch(of: slackChannelIDInParensRegex) {
            meta.channelID = String(cidMatch.1)
        }
        if let noteMatch = val.firstMatch(of: slackThreadNoteRegex) {
            meta.threadNote = String(noteMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var cleaned = val
        if let cidMatch = cleaned.firstMatch(of: slackChannelIDInParensRegex) {
            cleaned.removeSubrange(cidMatch.range)
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        let channelTypeIsDM = meta.channelType?.lowercased().contains("dm") == true
        if let dmTarget = parseDMTarget(from: cleaned) {
            meta.recipientName = dmTarget
            return
        }
        if isDM || channelTypeIsDM {
            let strippedDM = cleaned.replacingOccurrences(of: #"(?i)^(?:slack\s+)?dm(?:\s+(?:to|with)|:)?\s*"#, with: "", options: .regularExpression)
            let name = strippedDM.trimmingCharacters(in: CharacterSet(charactersIn: "@#: "))
            if !name.isEmpty && !isBogusDMTarget(name) {
                meta.recipientName = name
            }
            return
        }
        if let hashMatch = cleaned.firstMatch(of: slackHashChannelRegex) {
            meta.channelName = String(hashMatch.1)
        } else if !cleaned.isEmpty {
            if cleaned.hasPrefix("@") {
                let handle = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !handle.isEmpty && !isBogusDMTarget(handle) {
                    meta.recipientName = handle
                }
            } else if meta.channelName == nil && !isBogusDMTarget(cleaned) {
                meta.channelName = cleaned
            }
        }
    }

    private static func extractFirstURLToken(_ raw: String) -> String? {
        if let m = raw.firstMatch(of: #/(?:https?:\/\/|slack:\/\/)[^\s)>\]]+/#) {
            return String(m.0)
        }
        return nil
    }

    /// Extracts a person's name from a Slack To line such as
    /// `Sam Brooks nick.brooks@meridianmetals.example, Slack #acme-meridianmetalsgroup (thread on ...)`
    /// while ignoring any embedded email address.
    private static func extractSlackRecipientName(from toLine: String) -> String? {
        let firstPart = toLine.components(separatedBy: ",").first ?? toLine
        var cleaned = firstPart
        for match in cleaned.matches(of: emailRegex).reversed() {
            cleaned.removeSubrange(match.range)
        }
        cleaned = cleaned
            .replacingOccurrences(of: "<", with: "")
            .replacingOccurrences(of: ">", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: #"(?i)\bslack\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bdm\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"#[A-Za-z0-9_\-]+"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ",-:| "))
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Decides reply channel BEFORE any email/Slack draft parsing.
    /// Rule: reply on the channel the request came from; flag as `.unknown` when unclear. Never guess.
    static func decideChannel(
        text: String,
        meta: ExtractedSlackMetadata,
        slackSource: Bool,
        linkedEmail: Bool
    ) -> V2DraftChannel {
        // Explicit typed step cues take strong precedence
        let hasSendEmailStep = text.range(of: #"(?i)\[\s*send[_\s-]?email\s*\]"#, options: .regularExpression) != nil
        let hasSendSlackStep = text.range(of: #"(?i)\[\s*send[_\s-]?slack\s*\]"#, options: .regularExpression) != nil

        // Explicit Slack signals
        let channelTypeIsSlack = meta.channelType?.lowercased().contains("slack") == true
        let channelTypeIsEmail = meta.hasExplicitEmailHeader || {
            guard let ct = meta.channelType?.lowercased() else { return false }
            return (ct.contains("email") || ct.contains("mail")) && !ct.contains("slack")
        }()
        let toLine = meta.rawToLine ?? ""
        let toMentionsSlack = toLine.range(of: #"(?i)\bslack\b"#, options: .regularExpression) != nil
            || toLine.firstMatch(of: slackHashChannelRegex) != nil
            || toLine.firstMatch(of: slackDMTokenRegex) != nil
        let subjectLine = meta.rawSubjectLine ?? ""
        let subjectMentionsSlack = subjectLine.firstMatch(of: subjectSlackCueRegex) != nil
        let actionLine = meta.rawActionLine ?? ""
        let actionMentionsSlack = actionLine.firstMatch(of: actionSlackCueRegex) != nil
            || actionLine.range(of: #"(?i)\bslack\b"#, options: .regularExpression) != nil
        let hasSlackLinkOrHeader = meta.slackLink != nil || meta.hasExplicitSlackHeader

        let toHasEmail = !extractEmails(in: toLine).isEmpty
        let toIsExplicitEmailOnly = toHasEmail && !toMentionsSlack

        // 1. Explicit [send_email] step + explicit email-only To: wins unless there is also an explicit Slack draft header
        // (reference Slack links in itemURL or research MUST NEVER hijack an explicit email draft into Slack!)
        if hasSendEmailStep && !hasSendSlackStep && toIsExplicitEmailOnly && !channelTypeIsSlack && !meta.hasExplicitSlackHeader {
            return .email
        }

        // 2. Explicit Slack signals (channel headers, Slack link, Slack To/Subject/Action, [send_slack] step)
        if channelTypeIsSlack || toMentionsSlack || subjectMentionsSlack || actionMentionsSlack || hasSlackLinkOrHeader || (hasSendSlackStep && !hasSendEmailStep) {
            return .slack
        }

        // 3. Task's Notion Source is Slack and there is no explicit email-address-only To
        if slackSource && !toIsExplicitEmailOnly && !hasSendEmailStep {
            return .slack
        }

        // 4. Explicit Email signals: To has an email address (or Gmail-backed or [send_email] or Channel type: Email)
        if (toHasEmail || linkedEmail || hasSendEmailStep || channelTypeIsEmail) && !actionMentionsSlack {
            return .email
        }

        return .unknown
    }

    /// Infers the counterparty person name from an explicit `TaskRecord.input.person`, `Client (Person Name): ...`
    /// in `item.title`, or `Counterparty:` / `Who owes it:` (excluding Alex) in `item.notes`.
    static func inferPersonName(from item: TodoItem, explicitPerson: String? = nil) -> String? {
        func cleanPerson(_ raw: String) -> String? {
            let first = raw
                .components(separatedBy: ",")
                .first?
                .replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "()@:,- ").union(.whitespacesAndNewlines)) ?? ""
            let configuredSelf = BrainConfig.current.userName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !first.isEmpty,
                  first.count <= 48,
                  !isBogusDMTarget(first),
                  first.lowercased() != "alex",
                  first.lowercased() != "alex morgan",
                  configuredSelf.isEmpty || first.lowercased() != configuredSelf else {
                return nil
            }
            if let ch = first.first, !ch.isUppercase { return nil }
            let lower = first.lowercased()
            let nonPersonTags: Set<String> = [
                "partner", "distribution", "client", "internal", "urgent", "draft",
                "follow-up", "follow up", "seo", "geo", "pr", "ads", "stripe", "slack", "email"
            ]
            if nonPersonTags.contains(lower) { return nil }
            if first.firstMatch(of: #/^\d/#) != nil { return nil }
            return first
        }

        if let explicitPerson, let cleaned = cleanPerson(explicitPerson) {
            return cleaned
        }

        // Check `Client (Person Name): ...` prefix in title (taking the last valid person paren, e.g. `Reddit (partner) (DJ):`)
        let titlePrefix = item.title.components(separatedBy: ":").first ?? item.title
        var titlePerson: String?
        for match in titlePrefix.matches(of: #/\(([^()]{2,48})\)/#) {
            let inside = String(match.1)
            if let cleaned = cleanPerson(inside) {
                titlePerson = cleaned
            }
        }
        if let titlePerson { return titlePerson }

        // Check `Who owes it:` / `Counterparty:` in notes (ignoring Alex)
        if let notes = item.notes, !notes.isEmpty {
            if let m = notes.firstMatch(of: #/(?im)^\s*(?:Counterparty|Who\s+owes\s+it)\s*:\s*([^\n]+)$/#),
               let cleaned = cleanPerson(String(m.1)) {
                return cleaned
            }
        }

        // Fallback: bare person prefix before `:` (e.g. `Mateo: Check Mateo starts...`) when item has no client
        if (item.client?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
           item.title.contains(":"),
           !titlePrefix.contains("(") {
            let words = titlePrefix.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
            if (1...3).contains(words.count), let cleaned = cleanPerson(titlePrefix) {
                return cleaned
            }
        }

        return nil
    }

    /// Builds a rich `V2EditableSlackDraft` stripping Slack/legacy email headers so only the message body remains.
    static func buildSlackDraft(from text: String, meta: ExtractedSlackMetadata, item: TodoItem? = nil) -> V2EditableSlackDraft {
        var effMeta = meta
        // Enrich missing Slack metadata from task notes / URL / title person ONLY after channel routing chose Slack
        if let item {
            let noteHints = extractSlackHintsFromNotes(item.notes ?? "", itemURL: item.urlString)
            if effMeta.slackLink == nil { effMeta.slackLink = noteHints.slackLink }
            if effMeta.channelID == nil { effMeta.channelID = noteHints.channelID }
            if effMeta.teamID == nil { effMeta.teamID = noteHints.teamID }
            if effMeta.threadTS == nil { effMeta.threadTS = noteHints.threadTS }
            if effMeta.workspace == nil, let ws = noteHints.workspace, isValidWorkspaceName(ws) {
                effMeta.workspace = ws
            }
            if effMeta.channelName == nil && effMeta.recipientName == nil, let ch = noteHints.channelName {
                effMeta.channelName = ch
            }
            if let inferredPerson = inferPersonName(from: item) {
                if let existing = effMeta.recipientName, !existing.contains(" "),
                   inferredPerson.lowercased().hasPrefix(existing.lowercased() + " ") {
                    effMeta.recipientName = inferredPerson
                } else if effMeta.channelName == nil && effMeta.recipientName == nil {
                    effMeta.recipientName = inferredPerson
                }
            }
        }

        let body = extractSlackMessageBody(from: text)
        let fallbackParsed = V2TextHelpers.parseSlackDraft(from: text)
        let rawWS = effMeta.workspace ?? fallbackParsed?.workspace ?? ""
        var workspace = isValidWorkspaceName(rawWS) ? rawWS : ""
        let channel: String = {
            if let name = effMeta.channelName, !name.isEmpty { return name }
            if let recipient = effMeta.recipientName, !recipient.isEmpty,
               (effMeta.rawToLine?.firstMatch(of: slackDMTokenRegex) != nil
                || effMeta.channelType?.lowercased().contains("dm") == true
                || effMeta.channelName == nil) {
                return "DM: \(recipient)"
            }
            if let dest = fallbackParsed?.destination, !dest.isEmpty {
                // Strip any embedded email addresses from destination display
                var cleaned = dest
                for m in cleaned.matches(of: emailRegex).reversed() {
                    cleaned.removeSubrange(m.range)
                }
                cleaned = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ", "))
                if !cleaned.isEmpty, !isBogusDMTarget(cleaned),
                   (parseDMTarget(from: cleaned) != nil || !cleaned.lowercased().hasPrefix("dm ")) {
                    return cleaned
                }
            }
            if let recipient = effMeta.recipientName, !recipient.isEmpty { return recipient }
            return ""
        }()

        // Infer workspace display name when not explicitly written (e.g. #acme-northstar -> Acme Analytics)
        if workspace.isEmpty {
            let chHint = [effMeta.channelName ?? "", channel].joined(separator: " ").lowercased()
            if !chHint.isEmpty,
               let known = V2SlackAccounts.allKnownWorkspaces.first(where: { ws in
                   ws.aliases.contains(where: { $0.count >= 4 && chHint.contains($0) })
               }) {
                workspace = known.displayName
            } else if let link = effMeta.slackLink,
                      let u = URL(string: link),
                      let host = u.host?.lowercased() {
                let domHint = host.hasSuffix(".slack.com") ? host.replacingOccurrences(of: ".slack.com", with: "") : host
                if let known = V2SlackAccounts.matchKnownWorkspace(hint: domHint) {
                    workspace = known.displayName
                }
            } else if let client = item?.client, !client.isEmpty,
                      let known = V2SlackAccounts.matchKnownWorkspace(hint: client) {
                workspace = known.displayName
            } else if V2SlackLocalDirectory.shared.resolveDestination(
                channelName: effMeta.channelName,
                channel: channel,
                recipientName: effMeta.recipientName
            ) != nil {
                workspace = "Acme Analytics"
            }
        }

        let rawBody = body.isEmpty ? (fallbackParsed?.body ?? "") : body
        let split = splitDraftAndNotes(from: rawBody)
        let decodedBody = V2PlainText.decodeEmojiAndEscapes(scrubSlackAndEmailMetaLines(from: split.cleanBody))
        // Preserve any Superseded earlier draft section inside agentNotes so Alex can still inspect it if needed
        let supersededTail: String = {
            let lines = text.components(separatedBy: "\n")
            if let idx = lines.firstIndex(where: { $0.replacingOccurrences(of: "**", with: "").firstMatch(of: supersededDraftLineRegex) != nil }) {
                return lines[idx...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return ""
        }()
        let combinedNotes = [split.agentNotes, supersededTail]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return V2EditableSlackDraft(
            workspace: workspace,
            channel: channel,
            body: decodedBody,
            channelName: effMeta.channelName,
            channelID: effMeta.channelID,
            threadTS: effMeta.threadTS,
            slackLink: effMeta.slackLink,
            threadNote: effMeta.threadNote,
            teamID: effMeta.teamID,
            recipientName: effMeta.recipientName,
            agentNotes: combinedNotes,
            hadInlineNotes: split.hadInlineNotes
        )
    }

    private static func extractSlackMessageBody(from text: String) -> String {
        // If there is a fenced draft block, extract its inner content first
        if let match = text.firstMatch(of: fencedBlockRegex) {
            let lang = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let nonDraftCodeLangs: Set<String> = [
                "bash", "sh", "zsh", "shell", "python", "py", "swift", "js", "ts",
                "javascript", "typescript", "json", "yaml", "yml", "sql", "html", "css", "diff", "actions"
            ]
            if !nonDraftCodeLangs.contains(lang) {
                let inner = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanedInner = stripSlackAndEmailHeaders(from: inner)
                if !cleanedInner.isEmpty { return cleanedInner }
            }
        }
        return stripSlackAndEmailHeaders(from: text)
    }

    private static func stripSlackAndEmailHeaders(from text: String) -> String {
        let lines = text.components(separatedBy: "\n")

        // Pre-scan for the explicit draft header block (Channel type/Channel/DM/To/Subject/Step N [send_*])
        // BEFORE any tail notes section so wrapped Agent's take lines or preamble NEVER leak into the draft body.
        var tailStartIdx = lines.count
        var sawMessageBodyBeforeTail = false
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let plain = trimmed.replacingOccurrences(of: "**", with: "")
            let isSuperseded = idx > 0 && plain.firstMatch(of: supersededDraftLineRegex) != nil
            let isTrailingUpdate = sawMessageBodyBeforeTail && plain.firstMatch(of: cleanDraftUpdateLineRegex) != nil
            let isTailMarker = trimmed.wholeMatch(of: cleanDraftHorizontalRuleRegex) != nil
                || plain.firstMatch(of: cleanDraftTailTriggerRegex) != nil
                || isSuperseded
                || isTrailingUpdate
                || (idx > 0 && plain.wholeMatch(of: cleanDraftSectionBreakRegex) != nil)
            if isTailMarker {
                // If a misplaced "Agent notes / sources" toggle precedes the actual draft headers
                // (e.g. "Channel type: Slack DM" / "DM:" / "To:" / "Subject:"), skip it instead of truncating the draft.
                let hasExplicitDraftHeadersAfter = !isSuperseded && lines[(idx + 1)...].contains { nextLine in
                    let np = nextLine.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "").lowercased()
                    return np.hasPrefix("channel type:") || np.hasPrefix("dm:") || nextLine.firstMatch(of: emailHeaderLine) != nil
                }
                if !hasExplicitDraftHeadersAfter {
                    tailStartIdx = idx
                    break
                }
            }
            if !trimmed.isEmpty
                && line.firstMatch(of: greetingLine) != nil
                && parseProseFollowUpLeadIn(from: line) == nil {
                sawMessageBodyBeforeTail = true
            }
        }

        var lastExplicitHeaderIdx: Int? = nil
        for idx in 0..<tailStartIdx {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let plain = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = plain.lowercased()
            let isExplicitHeader = line.firstMatch(of: slackMetaHeaderLine) != nil
                || line.firstMatch(of: emailHeaderLine) != nil
                || line.firstMatch(of: emailMetaHeaderLine) != nil
                || plain.firstMatch(of: stepDirectiveLineRegex) != nil
                || lower.hasPrefix("action:")
                || parseProseSlackLeadIn(from: line) != nil
                || parseProseFollowUpLeadIn(from: line) != nil
            if isExplicitHeader {
                // Only advance while still inside the header zone (before any substantive multi-sentence greeting body)
                if lastExplicitHeaderIdx == nil || idx <= (lastExplicitHeaderIdx! + 8) {
                    lastExplicitHeaderIdx = idx
                } else {
                    // If a brand new Channel type:/To: block appears later (e.g. after wrapped Agent's take), jump to it!
                    if lower.hasPrefix("channel type:") || line.firstMatch(of: emailHeaderLine) != nil || plain.firstMatch(of: stepDirectiveLineRegex) != nil {
                        lastExplicitHeaderIdx = idx
                    }
                }
            }
        }

        let startIdx = (lastExplicitHeaderIdx.map { $0 + 1 }) ?? 0
        var bodyLines: [String] = []
        var startedBody = false
        var skippingTake = false

        for idx in startIdx..<tailStartIdx {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let plain = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = plain.lowercased()

            if isStepsHeading(trimmed) {
                if startedBody { break }
                continue
            }
            if startedBody && (lower.hasPrefix("links:") || lower.hasPrefix("card check:") || lower.hasPrefix("evidence:") || lower.hasPrefix("open questions:") || lower.hasPrefix("## flags") || plain.firstMatch(of: cleanDraftTailTriggerRegex) != nil) {
                break
            }
            if startedBody && lower.hasPrefix("channel type:") {
                bodyLines.removeAll()
                startedBody = false
                continue
            }
            if !startedBody {
                if trimmed.isEmpty { continue }
                if lower == "## proposed action" || lower == "proposed action:" || lower == "draft:" { continue }
                if lower == "agent notes / sources" || lower == "agent notes" || lower == "agent notes / sources:" { continue }
                if lower.hasPrefix("### ") && lower.contains("slack") && lower.contains("draft") { continue }
                if lower.hasPrefix("action:") { skippingTake = false; continue }
                if lower.hasPrefix("agent's take:") || lower.hasPrefix("agent’s take:") { skippingTake = true; continue }
                if skippingTake && (trimmed.hasPrefix("-") || trimmed.hasPrefix("*") || trimmed.hasPrefix("•")) { continue }
                skippingTake = false

                if plain.firstMatch(of: stepDirectiveLineRegex) != nil { continue }
                if line.firstMatch(of: slackMetaHeaderLine) != nil { continue }
                if line.firstMatch(of: emailHeaderLine) != nil { continue }
                if line.firstMatch(of: emailMetaHeaderLine) != nil { continue }
                if parseProseSlackLeadIn(from: line) != nil { continue }
                if parseProseFollowUpLeadIn(from: line) != nil { continue }
                startedBody = true
            }
            bodyLines.append(line)
        }

        return bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractStructuredEnvelope(from text: String) -> (action: String, take: [String], steps: [String]) {
        let lines = text.components(separatedBy: "\n")
        var action = ""
        var take: [String] = []
        var steps: [String] = []
        var readingTake = false
        var readingSteps = false

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let label = line.replacingOccurrences(of: "**", with: "")
            let lower = label.lowercased()
            if line.isEmpty { continue }
            if lower == "## proposed action" || lower == "proposed action:" { continue }

            if lower.hasPrefix("action:") && action.isEmpty {
                readingTake = false
                readingSteps = false
                action = String(label.dropFirst("Action:".count)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if lower.hasPrefix("agent's take:") || lower.hasPrefix("agent’s take:") {
                readingTake = true
                readingSteps = false
                let val = label.dropFirst("Agent's take:".count).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty { take.append(val) }
                continue
            }
            if isStepsHeading(line) {
                readingTake = false
                readingSteps = true
                continue
            }
            if readingSteps {
                steps.append(line)
            } else if readingTake {
                let endsTakeOnHeader: Bool = {
                    if line.firstMatch(of: emailHeaderLine) != nil { return true }
                    if let m = line.firstMatch(of: slackMetaHeaderLine) {
                        let key = String(m.1).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        let val = String(m.2).replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if (key == "channel" || key == "channel type") && isExplicitNonSlackChannelValue(val) {
                            return false
                        }
                        let isBulleted = line.hasPrefix("-") || line.hasPrefix("*") || line.hasPrefix("•")
                        if isBulleted && (key == "slack" || key == "channel") {
                            return false
                        }
                        return true
                    }
                    return false
                }()
                if endsTakeOnHeader {
                    readingTake = false
                } else if line.hasPrefix("-") || line.hasPrefix("*") || line.hasPrefix("•") {
                    take.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                } else {
                    readingTake = false
                }
            }
        }
        return (action, take, steps)
    }

    static func parse(item: TodoItem, overrideRaw: String? = nil) -> V2ParsedProposedAction? {
        V2ActionParseCache.shared.parsedAction(for: item, overrideRaw: overrideRaw)
    }

    static func parseUncached(item: TodoItem, overrideRaw: String? = nil) -> V2ParsedProposedAction? {
        guard let rawSource = overrideRaw ?? item.proposedAction else { return nil }
        let stripped = stripOriginalDraftCopy(TaskDetailText.sanitize(rawSource))
        guard !stripped.isEmpty else { return nil }

        let (withoutMeta, meta) = extractEmailMetadata(from: stripped)
        let cleaned = normalizeLeadingBulletsOnEmailHeaders(withoutMeta)
        guard !cleaned.isEmpty else { return nil }

        let notesLower = (item.notes ?? "").lowercased()
        let notesHasSlackSource = notesLower.range(of: #"(?m)^\s*source\s*:\s*slack\b"#, options: .regularExpression) != nil
        let notesHasEmailSource = notesLower.range(of: #"(?m)^\s*source\s*:\s*(?:email|gmail)\b"#, options: .regularExpression) != nil
        let bodyMentionsSlackGroupDM = cleaned.range(of: #"(?i)\b(?:slack\s+group\s+dm|in\s+the\s+(?:same\s+)?(?:slack\s+)?group\s+dm)\b"#, options: .regularExpression) != nil
        let slackSource = item.origin == .slack
            || item.source?.trimmingCharacters(in: .whitespaces).lowercased() == "slack"
            || notesHasSlackSource
            || bodyMentionsSlackGroupDM
            || isSlackURL(item.urlString)
        let linkedEmail = item.isGmailBacked || notesHasEmailSource
        let envelope = extractStructuredEnvelope(from: cleaned)

        // STEP 0: Decide channel FIRST before any email/Slack draft parsing.
        let slackMeta = extractSlackAndChannelMetadata(from: cleaned, itemURL: item.urlString)
        let detectedChannel = decideChannel(
            text: cleaned,
            meta: slackMeta,
            slackSource: slackSource,
            linkedEmail: linkedEmail
        )
        let userOverride = V2ChannelChoiceStore.choice(for: item.id)
        let effectiveChannel: V2DraftChannel = userOverride ?? detectedChannel

        // If channel is definitively Slack (or user chose Slack for an ambiguous card), build a Slack draft first
        // so embedded `To: Name email@domain, Slack #channel` NEVER gets misrouted as email.
        if effectiveChannel == .slack {
            let hasDraftBodyOrHeader = slackMeta.hasExplicitSlackHeader
                || slackMeta.rawToLine != nil
                || slackMeta.rawSubjectLine != nil
                || cleaned.firstMatch(of: fencedBlockRegex) != nil
                || !extractSlackMessageBody(from: cleaned).isEmpty
            if hasDraftBodyOrHeader {
                let slackDraft = buildSlackDraft(from: cleaned, meta: slackMeta, item: item)
                if !slackDraft.body.isEmpty || !slackDraft.channel.isEmpty || !slackDraft.displayHeader.isEmpty {
                    let effectiveSummary = envelope.action.isEmpty ? (slackMeta.proseActionPrefix ?? "") : envelope.action
                    return V2ParsedProposedAction(
                        kind: .slack(slackDraft),
                        actionSummary: effectiveSummary,
                        agentTake: envelope.take,
                        nextSteps: envelope.steps
                    )
                }
            }
        }

        let headerOverrides = extractEmailHeaderOverrides(from: cleaned)

        // If channel is unknown AND the card actually looks like a message draft (has To:/Subject: or fenced greeting draft),
        // NEVER silently default to email: present the ambiguous channel banner ("Treat as Slack" / "Treat as email").
        if effectiveChannel == .unknown {
            if let ambiguous = buildAmbiguousDraftIfApplicable(
                cleaned: cleaned,
                meta: meta,
                slackMeta: slackMeta,
                headerOverrides: headerOverrides
            ) {
                return V2ParsedProposedAction(
                    kind: .ambiguous(ambiguous),
                    actionSummary: envelope.action,
                    agentTake: envelope.take,
                    nextSteps: envelope.steps
                )
            }
            return V2ParsedProposedAction(
                kind: .plain(cleaned),
                actionSummary: envelope.action,
                agentTake: envelope.take,
                nextSteps: envelope.steps
            )
        }

        // Strip stray misplaced "Agent notes / sources" toggle line before email parsing so
        // Shared's ProposedAction.parse sees To:/Subject: directly followed by the message body.
        let emailParseInput = cleaned
            .components(separatedBy: "\n")
            .filter { line in
                let low = line.replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                return low != "agent notes / sources" && low != "agent notes"
            }
            .joined(separator: "\n")

        // Channel is `.email` (either detected or user-overridden).
        // 1. Try Shared's ProposedAction.parse first
        if let structured = ProposedAction.parse(emailParseInput, linked: linkedEmail || userOverride == .email, slackSource: false) {
            if let email = structured.email {
                let usingSavedDraft: Bool
                let sourceEmail: EmailDraft
                if overrideRaw == nil,
                   let savedState = item.emailDraftState,
                   savedState.receipt == nil,
                   !savedState.dismissed,
                   let savedDraft = savedState.draft {
                    sourceEmail = savedDraft
                    usingSavedDraft = true
                } else {
                    sourceEmail = email
                    usingSavedDraft = false
                }
                var editable = V2EditableEmailDraft.fromEmailDraft(sourceEmail)
                if !usingSavedDraft {
                    if !headerOverrides.to.isEmpty { editable.to = headerOverrides.to }
                    if !headerOverrides.cc.isEmpty { editable.cc = headerOverrides.cc }
                    if !headerOverrides.bcc.isEmpty { editable.bcc = headerOverrides.bcc }
                    if let subj = headerOverrides.subject, !subj.isEmpty, editable.subject.isEmpty {
                        editable.subject = subj
                    }
                }
                editable = applyMeta(meta, to: editable)
                if userOverride == .email {
                    editable.body = V2PlainText.decodeEmojiAndEscapes(editable.body)
                    if editable.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if let colon = item.title.range(of: ": ") {
                            editable.subject = String(item.title[colon.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        } else {
                            editable.subject = item.title
                        }
                    }
                }
                return V2ParsedProposedAction(
                    kind: .email(editable),
                    actionSummary: structured.action.isEmpty ? (slackMeta.proseActionPrefix ?? "") : structured.action,
                    agentTake: structured.take,
                    nextSteps: structured.steps
                )
            }

            if let detected = detectFallbackEmailDraft(in: cleaned, linkedEmail: linkedEmail || userOverride == .email, meta: meta) {
                return V2ParsedProposedAction(
                    kind: .email(detected),
                    actionSummary: structured.action,
                    agentTake: structured.take,
                    nextSteps: structured.steps
                )
            }

            if userOverride != .email {
                return V2ParsedProposedAction(
                    kind: .plain(cleaned),
                    actionSummary: structured.action,
                    agentTake: structured.take,
                    nextSteps: structured.steps
                )
            }
        }

        // 2. Fallback email detection directly on cleaned text
        if let detected = detectFallbackEmailDraft(in: cleaned, linkedEmail: linkedEmail || userOverride == .email, meta: meta) {
            return V2ParsedProposedAction(
                kind: .email(detected),
                actionSummary: envelope.action.isEmpty ? (slackMeta.proseActionPrefix ?? "") : envelope.action,
                agentTake: envelope.take,
                nextSteps: envelope.steps
            )
        }

        // 3. When user explicitly switched a Slack / prose message draft to Email (e.g. to send via Gmail),
        // synthesize a clean editable email draft directly from the message body so Gmail Send & Copy unlock.
        if userOverride == .email {
            let extractedBody = V2PlainText.decodeEmojiAndEscapes(extractSlackMessageBody(from: cleaned))
            if !extractedBody.isEmpty {
                let fallbackSubject: String = {
                    if let subj = headerOverrides.subject, !subj.isEmpty { return subj }
                    if let colon = item.title.range(of: ": ") {
                        return String(item.title[colon.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    return item.title
                }()
                let synthesized = applyMeta(
                    meta,
                    to: V2EditableEmailDraft(
                        to: headerOverrides.to,
                        cc: headerOverrides.cc,
                        bcc: headerOverrides.bcc,
                        subject: fallbackSubject,
                        body: extractedBody
                    )
                )
                return V2ParsedProposedAction(
                    kind: .email(synthesized),
                    actionSummary: envelope.action.isEmpty ? (slackMeta.proseActionPrefix ?? "") : envelope.action,
                    agentTake: envelope.take,
                    nextSteps: envelope.steps
                )
            }
        }

        return V2ParsedProposedAction(
            kind: .plain(cleaned),
            actionSummary: envelope.action,
            agentTake: envelope.take,
            nextSteps: envelope.steps
        )
    }

    private static func buildAmbiguousDraftIfApplicable(
        cleaned: String,
        meta: ExtractedDraftMeta,
        slackMeta: ExtractedSlackMetadata,
        headerOverrides: ParsedEmailHeaders
    ) -> V2AmbiguousDraft? {
        let hasMessageHeaders = slackMeta.rawToLine != nil || slackMeta.rawSubjectLine != nil
        var bodyCandidate = ""

        if let match = cleaned.firstMatch(of: fencedBlockRegex) {
            let lang = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let nonDraftCodeLangs: Set<String> = [
                "bash", "sh", "zsh", "shell", "python", "py", "swift", "js", "ts",
                "javascript", "typescript", "json", "yaml", "yml", "sql", "html", "css", "diff", "actions"
            ]
            if !nonDraftCodeLangs.contains(lang) {
                let inner = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty && (["draft", "message", ""].contains(lang) || inner.firstMatch(of: greetingLine) != nil || hasMessageHeaders) {
                    bodyCandidate = stripSlackAndEmailHeaders(from: inner)
                }
            }
        }

        if bodyCandidate.isEmpty && hasMessageHeaders {
            bodyCandidate = stripSlackAndEmailHeaders(from: cleaned)
        }

        guard !bodyCandidate.isEmpty else { return nil }

        let emailCandidate = applyMeta(
            meta,
            to: V2EditableEmailDraft(
                to: headerOverrides.to,
                cc: headerOverrides.cc,
                bcc: headerOverrides.bcc,
                subject: headerOverrides.subject ?? slackMeta.rawSubjectLine ?? "",
                body: bodyCandidate
            )
        )
        let slackCandidate = buildSlackDraft(from: cleaned, meta: slackMeta)
        return V2AmbiguousDraft(
            recipientHint: slackMeta.rawToLine ?? "",
            subjectHint: slackMeta.rawSubjectLine ?? "",
            body: bodyCandidate,
            rawText: cleaned,
            emailCandidate: emailCandidate,
            slackCandidate: slackCandidate
        )
    }

    private static func detectFallbackEmailDraft(
        in text: String,
        linkedEmail: Bool,
        meta: ExtractedDraftMeta = ExtractedDraftMeta()
    ) -> V2EditableEmailDraft? {
        // A. Fenced ``` draft blocks (skip ```actions and code blocks)
        if let match = text.firstMatch(of: fencedBlockRegex) {
            let lang = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let content = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                let nonDraftCodeLangs: Set<String> = [
                    "bash", "sh", "zsh", "shell", "python", "py", "swift", "js", "ts",
                    "javascript", "typescript", "json", "yaml", "yml", "sql", "html", "css", "diff", "actions"
                ]
                if !nonDraftCodeLangs.contains(lang) {
                    let (fencedNoMeta, fencedMeta) = extractEmailMetadata(from: content)
                    let mergedMeta = ExtractedDraftMeta(
                        threadID: fencedMeta.threadID ?? meta.threadID,
                        replyToMessageID: fencedMeta.replyToMessageID ?? meta.replyToMessageID,
                        contextLastFrom: fencedMeta.contextLastFrom ?? meta.contextLastFrom,
                        contextLastDate: fencedMeta.contextLastDate ?? meta.contextLastDate,
                        contextSnippet: fencedMeta.contextSnippet ?? meta.contextSnippet,
                        contextOriginalAsk: fencedMeta.contextOriginalAsk ?? meta.contextOriginalAsk
                    )
                    let normalizedFenced = normalizeLeadingBulletsOnEmailHeaders(fencedNoMeta)
                    if let email = EmailDraft.parse(normalizedFenced, linked: lang == "email" || lang == "mail" || linkedEmail) {
                        var editable = V2EditableEmailDraft.fromEmailDraft(email)
                        let overrides = extractEmailHeaderOverrides(from: normalizedFenced)
                        if !overrides.to.isEmpty { editable.to = overrides.to }
                        if !overrides.cc.isEmpty { editable.cc = overrides.cc }
                        if !overrides.bcc.isEmpty { editable.bcc = overrides.bcc }
                        return applyMeta(mergedMeta, to: editable)
                    }
                    if ["email", "mail", "draft", "message"].contains(lang)
                        || content.firstMatch(of: greetingLine) != nil {
                        return applyMeta(mergedMeta, to: V2EditableEmailDraft(to: [], cc: [], subject: "", body: content))
                    }
                }
            }
        }

        // B. Embedded To:/Subject: block anywhere in the section
        let lines = text.components(separatedBy: "\n")
        if let firstHeaderIdx = lines.firstIndex(where: { $0.firstMatch(of: emailHeaderLine) != nil }) {
            let slice = normalizeLeadingBulletsOnEmailHeaders(lines[firstHeaderIdx...].joined(separator: "\n"))
            if let email = EmailDraft.parse(slice, linked: linkedEmail) {
                var editable = V2EditableEmailDraft.fromEmailDraft(email)
                let overrides = extractEmailHeaderOverrides(from: slice)
                if !overrides.to.isEmpty { editable.to = overrides.to }
                if !overrides.cc.isEmpty { editable.cc = overrides.cc }
                if !overrides.bcc.isEmpty { editable.bcc = overrides.bcc }
                return applyMeta(meta, to: editable)
            }
        }

        return nil
    }

    /// Merges a rewritten inline chat draft into an existing parsed proposed action while preserving
    /// thread metadata, missing headers, agent take, and non-boilerplate action summary.
    static func applyingInlineDraft(
        _ inlineDraft: V2InlineChatDraft,
        to existing: V2ParsedProposedAction?
    ) -> V2ParsedProposedAction {
        let rawSummary = existing?.actionSummary ?? ""
        let cleanSummary = V2StructuredPlanParser.isBoilerplateActionSummary(rawSummary) ? "" : rawSummary
        let agentTake = existing?.agentTake ?? []
        let nextSteps = existing?.nextSteps ?? []

        switch inlineDraft {
        case var .email(newEmail):
            if case let .email(oldEmail) = existing?.kind {
                if newEmail.from == GmailIdentity.preferredFrom && oldEmail.from != GmailIdentity.preferredFrom {
                    newEmail.from = oldEmail.from
                }
                if newEmail.to.isEmpty { newEmail.to = oldEmail.to }
                if newEmail.cc.isEmpty { newEmail.cc = oldEmail.cc }
                if newEmail.bcc.isEmpty { newEmail.bcc = oldEmail.bcc }
                if newEmail.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    newEmail.subject = oldEmail.subject
                }
                if newEmail.threadID == nil { newEmail.threadID = oldEmail.threadID }
                if newEmail.replyToMessageID == nil { newEmail.replyToMessageID = oldEmail.replyToMessageID }
                if newEmail.contextLastFrom == nil { newEmail.contextLastFrom = oldEmail.contextLastFrom }
                if newEmail.contextLastDate == nil { newEmail.contextLastDate = oldEmail.contextLastDate }
                if newEmail.contextSnippet == nil { newEmail.contextSnippet = oldEmail.contextSnippet }
                if newEmail.contextOriginalAsk == nil { newEmail.contextOriginalAsk = oldEmail.contextOriginalAsk }
            }
            return V2ParsedProposedAction(
                kind: .email(newEmail),
                actionSummary: cleanSummary,
                agentTake: agentTake,
                nextSteps: nextSteps
            )

        case var .slack(newSlack):
            if case let .slack(oldSlack) = existing?.kind {
                if newSlack.workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    newSlack.workspace = oldSlack.workspace
                }
                if newSlack.channel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    newSlack.channel = oldSlack.channel
                }
                if newSlack.channelName == nil { newSlack.channelName = oldSlack.channelName }
                if newSlack.channelID == nil { newSlack.channelID = oldSlack.channelID }
                if newSlack.teamID == nil { newSlack.teamID = oldSlack.teamID }
                if newSlack.threadTS == nil { newSlack.threadTS = oldSlack.threadTS }
                if newSlack.slackLink == nil { newSlack.slackLink = oldSlack.slackLink }
                if newSlack.threadNote == nil { newSlack.threadNote = oldSlack.threadNote }
                if newSlack.recipientName == nil { newSlack.recipientName = oldSlack.recipientName }
            }
            return V2ParsedProposedAction(
                kind: .slack(newSlack),
                actionSummary: cleanSummary,
                agentTake: agentTake,
                nextSteps: nextSteps
            )
        }
    }
}

enum V2DraftModel {
    static func selfTestMetaStripping() -> [String] {
        var failures: [String] = []

        // 1. Email fixture with all meta keys + normal body
        let expectedBody = "Hi Sam,\n\nFollowing up...\n\nThanks,\nAlex"
        let emailRaw = """
        Action: Send follow-up email to Sam
        To: Sam Carter <sam@datacircle.example>
        Subject: Re: DataCircle follow-up
        - **Thread:** 19a8bcdef0123456
        Thread ID: 19a8bcdef0123456
        **Reply-To-Message:** 19a8bcdef9999999
        In-Reply-To: <abc123@mail.gmail.com>
        Message-ID: <def456@mail.gmail.com>
        Context: Sam asked about the Q4 rollout timeline
        Last message: Sam Carter (21 Nov): "Can we confirm next week?"
        Who wrote last: Sam Carter
        Snippet: Can we confirm next week?
        Original ask: Confirm Q4 rollout dates
        Last from: Sam Carter <sam@datacircle.example>
        Last date: 21 Nov 2026

        Hi Sam,

        Following up...

        Thanks,
        Alex
        """

        let emailItem = TodoItem(title: "Follow up with Sam")
        if let parsed = V2DraftParser.parseUncached(item: emailItem, overrideRaw: emailRaw) {
            if case let .email(draft) = parsed.kind {
                let sentDraft = draft.toEmailDraft()
                if sentDraft.body != expectedBody {
                    failures.append("Email toEmailDraft().body mismatch:\n  expected: \(expectedBody.debugDescription)\n  got:      \(sentDraft.body.debugDescription)")
                }
                if !draft.to.contains(where: { $0.contains("sam@datacircle.example") }) {
                    failures.append("Email To not preserved: \(draft.to)")
                }
                if draft.subject != "Re: DataCircle follow-up" {
                    failures.append("Email Subject not preserved: '\(draft.subject)'")
                }
                if draft.threadID != "19a8bcdef0123456" {
                    failures.append("Email threadID not captured: '\(draft.threadID ?? "nil")'")
                }
                if draft.replyToMessageID != "19a8bcdef9999999" {
                    failures.append("Email replyToMessageID not captured: '\(draft.replyToMessageID ?? "nil")'")
                }
                let leakedKeys = [
                    "Reply-To-Message:", "Who wrote last:", "Snippet:",
                    "Original ask:", "Last from:", "Last date:",
                    "Thread ID:", "In-Reply-To:", "Message-ID:", "Context:", "Last message:"
                ]
                for key in leakedKeys {
                    if draft.clipboardText.localizedCaseInsensitiveContains(key) {
                        failures.append("Email clipboardText leaked meta key '\(key)'")
                    }
                    if parsed.renderNotionParagraphs().joined(separator: "\n").localizedCaseInsensitiveContains(key) {
                        failures.append("Email renderNotionParagraphs() leaked meta key '\(key)'")
                    }
                }
                // Defensive scrub check: top and bottom meta lines
                let dirtyBody = "Who wrote last: Sam\nSnippet: test\n\n\(expectedBody)\n\nReply-To-Message: 19a8bcdef9999999\nLast date: 21 Nov"
                let scrubbed = V2DraftParser.scrubEmailMetaLines(from: dirtyBody)
                if scrubbed != expectedBody {
                    failures.append("Defensive scrubEmailMetaLines failed:\n  expected: \(expectedBody.debugDescription)\n  got:      \(scrubbed.debugDescription)")
                }
            } else {
                failures.append("Email fixture did not parse as .email (got \(parsed.kind))")
            }
        } else {
            failures.append("Email fixture failed to parse (returned nil)")
        }

        // 2. Slack fixture with Channel type / Workspace / Channel / Thread ts / Slack link headers
        let expectedSlackBody = "Hey Nick,\n\nWe're on it and will share the update shortly."
        let slackRaw = """
        Action: Reply to Nick in Slack
        Channel type: Slack
        Workspace: acmeanalytics
        Channel: #acme-meridianmetalsgroup (C0123456789)
        Thread ts: 1732000000.123456
        Slack link: https://acme.slack.com/archives/C0123456789/p1732000000123456

        Hey Nick,

        We're on it and will share the update shortly.
        """
        let slackItem = TodoItem(title: "Reply to Nick in Slack", source: "Slack")
        if let parsed = V2DraftParser.parseUncached(item: slackItem, overrideRaw: slackRaw) {
            if case let .slack(slackDraft) = parsed.kind {
                if slackDraft.body != expectedSlackBody {
                    failures.append("Slack body mismatch:\n  expected: \(expectedSlackBody.debugDescription)\n  got:      \(slackDraft.body.debugDescription)")
                }
                if slackDraft.clipboardText != expectedSlackBody {
                    failures.append("Slack clipboardText mismatch:\n  expected: \(expectedSlackBody.debugDescription)\n  got:      \(slackDraft.clipboardText.debugDescription)")
                }
                if slackDraft.workspace != "acmeanalytics" {
                    failures.append("Slack workspace not captured: '\(slackDraft.workspace)'")
                }
                if slackDraft.channelID != "C0123456789" {
                    failures.append("Slack channelID not captured: '\(slackDraft.channelID ?? "nil")'")
                }
                if slackDraft.threadTS != "1732000000.123456" {
                    failures.append("Slack threadTS not captured: '\(slackDraft.threadTS ?? "nil")'")
                }
            } else {
                failures.append("Slack fixture did not parse as .slack (got \(parsed.kind))")
            }
        } else {
            failures.append("Slack fixture failed to parse (returned nil)")
        }

        // 3. Draft placeholder detection
        let placeholderSample = "Hi [need: first name], see [link] and <insert deck> for {{client}} (XXX, TBD, [TODO: check])."
        let detected = V2DraftParser.detectPlaceholders(in: placeholderSample)
        let expectedTokens = ["[need: first name]", "[link]", "<insert deck>", "{{client}}", "XXX", "TBD", "[TODO: check]"]
        for tok in expectedTokens where !detected.contains(tok) {
            failures.append("Placeholder detector missed '\(tok)' (got \(detected))")
        }
        if !V2DraftParser.detectPlaceholders(in: "Hi Sam, we voided invoice INV-0001-0004 and stopped billing.").isEmpty {
            failures.append("Placeholder detector false-positived on clean draft")
        }

        // 4. Route agent mapping (non-agent sources -> Chief of Staff on Brain host)
        for sourceName in ["Email", "Slack", "Fireflies", "Manual", "Notion", "Gmail", "Calendar"] {
            let mapped = V2OriginAgent.normalizeAgentName(sourceName)
            if mapped != "Chief of Staff" {
                failures.append("Route agent mapping failed for '\(sourceName)': expected 'Chief of Staff', got '\(mapped)'")
            }
        }
        if V2OriginAgent.normalizeAgentName("Claude Code") != "Claude Code" {
            failures.append("Route agent mapping altered known agent 'Claude Code'")
        }
        if V2OriginAgent.normalizeAgentName("Antigravity") != "Antigravity" {
            failures.append("Route agent mapping altered known agent 'Antigravity'")
        }

        // 5. Clean draft split on email sample with Prepared by + --- + Source: Fireflies
        let emailNotesSample = """
        Hi Lauren,

        Happy to set up a quick test of Acme Analytics this week.

        Thanks,
        Alex
        Prepared by TaskBoard Brain on 2026-11-23
        ---
        Source: Fireflies https://app.fireflies.ai/view/12345
        """
        let emailSplit = V2DraftParser.splitDraftAndNotes(from: emailNotesSample)
        if emailSplit.cleanBody.contains("Prepared by") || emailSplit.cleanBody.contains("Fireflies") || emailSplit.cleanBody.contains("---") {
            failures.append("Email clean draft leaked notes: '\(emailSplit.cleanBody)'")
        }
        if !emailSplit.cleanBody.hasSuffix("Thanks,\nAlex") {
            failures.append("Email clean draft did not end at sign-off: '\(emailSplit.cleanBody)'")
        }
        if !emailSplit.agentNotes.contains("Prepared by TaskBoard Brain") || !emailSplit.agentNotes.contains("Source: Fireflies") {
            failures.append("Email agentNotes missing stripped notes: '\(emailSplit.agentNotes)'")
        }

        // 6. Clean draft split on Slack sample with "(too long)" reviewer note
        let slackNotesSample = "Hey Nick, we updated the report and shared the link (too long). Let me know what you think!"
        let slackSplit = V2DraftParser.splitDraftAndNotes(from: slackNotesSample)
        if slackSplit.cleanBody.contains("too long") {
            failures.append("Slack clean draft leaked '(too long)': '\(slackSplit.cleanBody)'")
        }
        if !slackSplit.hadInlineNotes {
            failures.append("Slack clean draft did not flag hadInlineNotes for inline '(too long)'")
        }
        if !slackSplit.agentNotes.contains("too long") {
            failures.append("Slack agentNotes missing '(too long)': '\(slackSplit.agentNotes)'")
        }

        // 7. Slack deep link resolution (explicit teamID + unknown workspace fallback + parenthetical Thread ts)
        let acmeDraft = V2EditableSlackDraft(
            workspace: "Acme Analytics",
            channel: "#general",
            body: "Hi team",
            channelID: "C0123456789",
            threadTS: "1732000000.123456",
            teamID: "T01EXAMPLE1"
        )
        let acmeLink = acmeDraft.resolvedDeepLink()
        let expectedAcme = "slack://channel?team=T01EXAMPLE1&id=C0123456789&message=1732000000.123456&thread_ts=1732000000.123456"
        if acmeLink.url.absoluteString != expectedAcme || acmeLink.needsWorkspaceSwitch {
            failures.append("Acme Analytics deep link mismatch: got '\(acmeLink.url.absoluteString)' (switch=\(acmeLink.needsWorkspaceSwitch))")
        }

        let gmDraft = V2EditableSlackDraft(
            workspace: "MentorHub",
            channel: "#general",
            body: "Hi team",
            channelID: "C0987654321",
            teamID: "T01EXAMPLE2"
        )
        let gmLink = gmDraft.resolvedDeepLink()
        if gmLink.url.absoluteString != "slack://channel?team=T01EXAMPLE2&id=C0987654321" || gmLink.needsWorkspaceSwitch {
            failures.append("MentorHub deep link mismatch: got '\(gmLink.url.absoluteString)' (switch=\(gmLink.needsWorkspaceSwitch))")
        }

        let unknownWSDraft = V2EditableSlackDraft(
            workspace: "Unrecognized External Org",
            channel: "#general",
            body: "Hi",
            channelID: "C0987654321"
        )
        let unknownWSLink = unknownWSDraft.resolvedDeepLink()
        if unknownWSLink.url.absoluteString != "slack://open" || !unknownWSLink.needsWorkspaceSwitch {
            failures.append("Unknown workspace without team should fall back to slack://open: got '\(unknownWSLink.url.absoluteString)'")
        }

        let explicitTeamDraft = V2EditableSlackDraft(
            workspace: "Acme Analytics",
            channel: "#general",
            body: "Hi team",
            channelID: "C0123456789",
            teamID: "T_EXPLICIT_999"
        )
        let explicitTeamLink = explicitTeamDraft.resolvedDeepLink()
        if explicitTeamLink.url.absoluteString != "slack://channel?team=T_EXPLICIT_999&id=C0123456789" {
            failures.append("Explicit Team header did not win: got '\(explicitTeamLink.url.absoluteString)'")
        }

        let dmDraft = V2EditableSlackDraft(
            workspace: "Acme Analytics",
            channel: "DM with John",
            body: "Hey John",
            channelID: "U0123456789",
            teamID: "T01EXAMPLE1"
        )
        let dmLink = dmDraft.resolvedDeepLink()
        if dmLink.url.absoluteString != "slack://user?team=T01EXAMPLE1&id=U0123456789" {
            failures.append("DM deep link should use slack://user: got '\(dmLink.url.absoluteString)'")
        }

        // 7b. Slack deep link with parenthetical workspace + annotated Thread ts
        let nickDraft = V2EditableSlackDraft(
            workspace: "Acme Analytics (acme.slack.com)",
            channel: "#acme-meridianmetalsgroup",
            body: "Hey Nick",
            channelID: "C01EXAMPLE3",
            threadTS: "1795058988.899789 (Sam Brooks, 19 Nov 03:29)",
            teamID: "T01EXAMPLE1"
        )
        let nickLink = nickDraft.resolvedDeepLink()
        let expectedNick = "slack://channel?team=T01EXAMPLE1&id=C01EXAMPLE3&message=1795058988.899789&thread_ts=1795058988.899789"
        if nickLink.url.absoluteString != expectedNick || nickLink.needsWorkspaceSwitch {
            failures.append("Parenthetical Slack workspace/ts deep link mismatch: got '\(nickLink.url.absoluteString)'")
        }

        // 8. Solis Pay channel detection regression: Evidence bullet "- Slack: ..." MUST NOT override email To:/Subject:/[send_email]
        let solispayFixture = """
        Agent's take:
        • Searched Gmail (alex@example.com, thread 19e28a58d4a04b5f), Slack (Acme Analytics, MentorHub, Outreach Pro), and Notion.

        Action: Approve to run these:
        Step 1 [agent_question]: How should we restore the Solis Pay report? | Options: (A) Rebuild original (source missing; closest data is Apr) ; (B) Create a Share Links report (last analysis 19 Jun; most likely match)
        Step 3 [send_email] (after step 1, 2): Send email reply below to Elena Rivera <elena.diaz@solispay.example>.

        To: Elena Rivera <elena.diaz@solispay.example>
        Subject: Re: Acme Analytics x Solis Pay (AI Visibility): Next Steps & Pricing
        Thread: 19e28a58d4a04b5f
        Reply-To-Message: 1a1fa2f023712826

        Hey Elena,

        Quick one so this does not get lost. Here is the AI visibility report again, so your CMO can take a look before we talk.

        Thanks,
        Alex

        Evidence:
        - Gmail thread 19e28a58d4a04b5f: 14 May email from alex@example.com.
        - Slack: Acme Analytics had May/June sales-signal mentions of Elena Diaz (Solis Pay), no report URL.
        """
        let solispayItem = TodoItem(title: "Solis Pay (Elena Diaz): Follow up on Elena booking a call and reshare the report for her CMO")
        if let solispayParsed = V2DraftParser.parseUncached(item: solispayItem, overrideRaw: solispayFixture) {
            if case let .email(kEmail) = solispayParsed.kind {
                if !kEmail.toLine.contains("elena.diaz@solispay.example") {
                    failures.append("Solis Pay email To missing Elena: '\(kEmail.toLine)'")
                }
                if kEmail.body.contains("Evidence:") || kEmail.body.contains("Slack:") {
                    failures.append("Solis Pay email body leaked Evidence/Slack lines: '\(kEmail.body)'")
                }
            } else {
                failures.append("Solis Pay fixture misclassified as \(solispayParsed.kind) instead of .email")
            }
        } else {
            failures.append("Solis Pay fixture failed to parse")
        }

        // 8b. Semicolon inside parentheses in agent_question options must not truncate option B
        let solispayOpts = V2LiveStatusParser.parseOptionsList("(A) Rebuild original (source missing; closest data is Apr) ; (B) Create a Share Links report (last analysis 19 Jun; most likely match)")
        if solispayOpts.count != 2 || !solispayOpts[1].label.hasSuffix("most likely match)") {
            failures.append("parseOptionsList split inside parentheses: count=\(solispayOpts.count) opts=\(solispayOpts.map(\.label))")
        }

        // 9. Instruction-style draft detector blocks instructions and allows real messages
        if !V2DraftParser.isInstructionStyleDraft("Send a message to Elena asking if she booked the call.") {
            failures.append("isInstructionStyleDraft missed 'Send a message to Elena asking...'")
        }
        if !V2DraftParser.isInstructionStyleDraft("Follow up with Brian about the author contacts feature.") {
            failures.append("isInstructionStyleDraft missed 'Follow up with Brian...'")
        }
        if V2DraftParser.isInstructionStyleDraft("Hey Elena,\n\nQuick one so this does not get lost.\n\nThanks,\nAlex") {
            failures.append("isInstructionStyleDraft falsely flagged a real message draft")
        }

        // 10. Natural-language prose Slack DM (Vela Goods -> John in Acme Slack) parses directly as .slack even on Email-origin card
        let velagoodsProseSlack = """
        Check with John today. Slack DM to John in Acme Slack:
        hey John! Vela Goods answered the MediaPulse questions: dedicated read only portal replicating the PulseTrack hub. Chris wants an estimate and timeline on our call tomorrow. what would you estimate for the build? ty!
        """
        var velagoodsEmailOriginItem = TodoItem(
            title: "Vela Goods (Chris Taylor): Bring an estimate and timeline for the MediaPulse to DataPipe connector to the Tue 24 Nov call",
            source: "Email"
        )
        velagoodsEmailOriginItem.origin = .email
        if let parsed = V2DraftParser.parseUncached(item: velagoodsEmailOriginItem, overrideRaw: velagoodsProseSlack) {
            if case let .slack(sd) = parsed.kind {
                if sd.recipientName != "John" {
                    failures.append("Vela Goods prose Slack recipient mismatch: got '\(sd.recipientName ?? "nil")'")
                }
                if !sd.body.hasPrefix("hey John!") || sd.body.contains("Slack DM to John") {
                    failures.append("Vela Goods prose Slack body leaked lead-in: '\(sd.body)'")
                }
                if parsed.actionSummary != "Check with John today." {
                    failures.append("Vela Goods prose Slack actionSummary mismatch: '\(parsed.actionSummary)'")
                }
                if sd.workspace.isEmpty {
                    failures.append("Acme Slack workspace hint was empty")
                }
            } else {
                failures.append("Vela Goods prose Slack misclassified as \(parsed.kind) instead of .slack")
            }
        } else {
            failures.append("Vela Goods prose Slack failed to parse")
        }

        // 11. Natural-language prose DM without explicit workspace (AcmeStaff -> Taylor) parses directly as .slack
        let taylorProseSlack = """
        Reply in your DM with Taylor:
        sure! can you send me Charlie's email? I'll add you both to the Lovable project right away :slightly_smiling_face:
        """
        let taylorItem = TodoItem(title: "AcmeStaff (Taylor): Publish news sections and tell Taylor")
        if let parsed = V2DraftParser.parseUncached(item: taylorItem, overrideRaw: taylorProseSlack) {
            if case let .slack(sd) = parsed.kind {
                if sd.recipientName != "Taylor" {
                    failures.append("Taylor prose Slack recipient mismatch: got '\(sd.recipientName ?? "nil")'")
                }
                if !sd.body.hasPrefix("sure!") {
                    failures.append("Taylor prose Slack body mismatch: '\(sd.body)'")
                }
            } else {
                failures.append("Taylor prose Slack misclassified as \(parsed.kind) instead of .slack")
            }
        } else {
            failures.append("Taylor prose Slack failed to parse")
        }

        // 12. First-picked-up date formatting (`29 Oct 2026`) across importID, First seen, and createdAt
        let protoItem = TodoItem(title: "Northstar: Publish remaining articles", source: "TaskBoard Brain")
        let protoJSON = """
        {"id":"test-1","createdAt":"2026-11-20T14:04:55Z","updatedAt":"2026-11-23T10:00:00Z","revision":1,"importID":"gb_northstarplan29oct","input":{"title":"Northstar: Publish remaining articles"}}
        """
        if let data = protoJSON.data(using: .utf8),
           let protoRecord = try? JSONDecoder().decode(TaskRecord.self, from: data),
           let label = V2TextHelpers.firstPickedUpLabel(item: protoItem, record: protoRecord) {
            if label != "29 Oct 2026" {
                failures.append("Expected '29 Oct 2026' from importID gb_northstarplan29oct, got '\(label)'")
            }
        } else {
            failures.append("Expected non-nil firstPickedUpLabel for gb_northstarplan29oct")
        }

        var firstSeenItem = TodoItem(title: "Ryan Brooks: Brand name")
        firstSeenItem.proposedAction = "First seen 2026-10-15 via Email."
        if let label = V2TextHelpers.firstPickedUpLabel(item: firstSeenItem, record: nil) {
            if label != "15 Oct 2026" {
                failures.append("Expected '15 Oct 2026' from First seen 2026-10-15, got '\(label)'")
            }
        } else {
            failures.append("Expected non-nil firstPickedUpLabel for First seen 2026-10-15")
        }

        // 13. Date-added time frame filter windows (Today, Last 7 days, This month, Last month, Older than 30 days)
        let iso = ISO8601DateFormatter()
        if let refNow = iso.date(from: "2026-11-23T15:00:00Z"),
           let dToday = iso.date(from: "2026-11-23T09:00:00Z"),
           let d5DaysAgo = iso.date(from: "2026-11-18T12:00:00Z"),
           let dLastMonth = iso.date(from: "2026-10-29T12:00:00Z"),
           let dOlder = iso.date(from: "2026-10-15T12:00:00Z") {
            if !V2DateAddedRange.today.matches(dToday, relativeTo: refNow)
                || V2DateAddedRange.today.matches(d5DaysAgo, relativeTo: refNow) {
                failures.append("V2DateAddedRange.today mismatch")
            }
            if !V2DateAddedRange.last7Days.matches(d5DaysAgo, relativeTo: refNow)
                || V2DateAddedRange.last7Days.matches(dLastMonth, relativeTo: refNow) {
                failures.append("V2DateAddedRange.last7Days mismatch")
            }
            if !V2DateAddedRange.thisMonth.matches(d5DaysAgo, relativeTo: refNow)
                || V2DateAddedRange.thisMonth.matches(dLastMonth, relativeTo: refNow) {
                failures.append("V2DateAddedRange.thisMonth mismatch")
            }
            if !V2DateAddedRange.lastMonth.matches(dLastMonth, relativeTo: refNow)
                || V2DateAddedRange.lastMonth.matches(d5DaysAgo, relativeTo: refNow) {
                failures.append("V2DateAddedRange.lastMonth mismatch")
            }
            if !V2DateAddedRange.olderThan30Days.matches(dOlder, relativeTo: refNow)
                || V2DateAddedRange.olderThan30Days.matches(dLastMonth, relativeTo: refNow) {
                failures.append("V2DateAddedRange.olderThan30Days mismatch")
            }
        }

        // 14. Slack-sourced Studio19 email draft parses as Email in both Shared and v2 and passes direct-send validation
        var studio19 = TodoItem(
            title: "Studio19 (Marco Rossi): Tell Marco Copilot tracking is fixed",
            source: "Slack"
        )
        studio19.origin = .slack
        studio19.status = .inProgress
        studio19.storeRevision = 4352
        studio19.proposedAction = """
        To: Marco Rossi <r.silva@studio19.example>
        Subject: Re: Your Acme Analytics trial for Studio19
        Ciao Marco,
        Quick update: Copilot tracking is now working for Studio19. Today's run captured 100 Copilot answers, and 72 of them mention brands, so you should see the data in your dashboard.
        Let me know if anything looks off!
        Thanks,
        Alex
        Next steps:
        Email reply draft in the trial thread:
        """
        if studio19.structuredAction?.email == nil {
            failures.append("Studio19 structuredAction.email must be non-nil even when origin is .slack")
        }
        if let parsed = V2DraftParser.parseUncached(item: studio19),
           case let .email(draft) = parsed.kind {
            if draft.validToAddresses != ["r.silva@studio19.example"] {
                failures.append("Studio19 parsed recipient mismatch: \(draft.validToAddresses)")
            }
            if (try? GmailMessage(draft: draft.toEmailDraft(), from: GmailIdentity.preferredFrom)) == nil {
                failures.append("Studio19 draft failed GmailMessage validation")
            }
        } else {
            failures.append("Studio19 failed to parse as V2 editable email draft")
        }

        // 15. Agent classification and Role/Purpose formatting
        let sampleGrok = AgentDefinition(
            id: "grok-1",
            name: "Chief",
            platform: "TaskBoard Brain",
            role: "Your lead TaskBoard Brain teammate and the coordinator of his agent team."
        )
        let classifiedGrok = V2AgentsModel.classify(sampleGrok)
        if classifiedGrok.roleCategory != .coordinatorOps || !classifiedGrok.purposes.contains(.taskInboxOps) {
            failures.append("Chief agent classification mismatch: role=\(classifiedGrok.roleCategory), purposes=\(classifiedGrok.purposes)")
        }

        let sampleClaude = AgentDefinition(
            id: "/tmp/gsc-analyst.md",
            name: "gsc-analyst",
            platform: "Claude",
            role: "Analyzes exact Google Search Console queries and pages. Boundary: Read-only analyst."
        )
        let classifiedClaude = V2AgentsModel.classify(sampleClaude)
        if classifiedClaude.displayName != "GSC Analyst" {
            failures.append("Expected 'GSC Analyst', got '\(classifiedClaude.displayName)'")
        }
        if classifiedClaude.roleCategory != .seoSearch || !classifiedClaude.purposes.contains(.technicalSEOAnalytics) {
            failures.append("gsc-analyst classification mismatch: role=\(classifiedClaude.roleCategory), purposes=\(classifiedClaude.purposes)")
        }
        if classifiedClaude.boundary != "Read-only analyst." {
            failures.append("gsc-analyst boundary extraction mismatch: '\(classifiedClaude.boundary ?? "nil")'")
        }

        // 16. Card chat delegation safety net (Solis Pay 22:43 regression + status-question non-delegation)
        let solispayPrompt = "Cool. Can you just add Solis Pay to team@example.com? Select 60 prompts in English related to investing. Check Fireflies from May."
        let solispayReplyWithoutTag = "Got it. I'm kicking this off via Chief of Staff right now: 1. Check Fireflies 2. Add Solis Pay to team@example.com."
        let resolvedSolisPay = V2GeminiChatService.resolveDelegation(
            userMessage: solispayPrompt,
            parsed: V2GeminiChatService.parseCardChatReply(solispayReplyWithoutTag)
        )
        if resolvedSolisPay.delegateInstruction == nil {
            failures.append("Solis Pay kickoff reply without [[DELEGATE:]] must still trigger fallback delegation")
        }

        let statusQ = "Hey there! was this done?"
        let statusReply = "No, not yet. Nothing has come back to this card yet.\n[[NO_DELEGATE]]"
        let resolvedStatus = V2GeminiChatService.resolveDelegation(
            userMessage: statusQ,
            parsed: V2GeminiChatService.parseCardChatReply(statusReply)
        )
        if resolvedStatus.delegateInstruction != nil {
            failures.append("Pure status question 'was this done?' must NOT auto-delegate")
        }

        let multiLineTag = "On it now.\n[[DELEGATE:\nCheck Fireflies May call\nAdd Solis Pay with 60 prompts\n]]"
        let parsedMulti = V2GeminiChatService.parseCardChatReply(multiLineTag)
        if parsedMulti.delegateInstruction != "Check Fireflies May call Add Solis Pay with 60 prompts" {
            failures.append("Multi-line [[DELEGATE:]] parse mismatch: '\(parsedMulti.delegateInstruction ?? "nil")'")
        }

        // 17. Agent review column + live session elapsed formatting
        if !V2Filter.activeBoardStatuses.contains(.agentReview) {
            failures.append("activeBoardStatuses must include .agentReview column")
        }
        if !V2Filter.activeBoardStatuses.contains(.backlog) {
            failures.append("activeBoardStatuses must include .backlog column")
        }
        if NotionStatus.local("Backlog") != .backlog || NotionStatus.remote(.backlog) != "Backlog" {
            failures.append("NotionStatus Backlog roundtrip mismatch")
        }
        if V2Theme.statusShortLabel(.agentReview) != "Agent review" {
            failures.append("Unexpected .agentReview label: \(V2Theme.statusShortLabel(.agentReview))")
        }
        if V2Theme.statusShortLabel(.waiting) != "Follow-ups" {
            failures.append("Unexpected .waiting label: \(V2Theme.statusShortLabel(.waiting))")
        }
        let sampleFollowUp = V2FollowUpPreset.threeBusinessDays.targetDate()
        let wd = Calendar(identifier: .gregorian).component(.weekday, from: sampleFollowUp)
        if wd == 1 || wd == 7 {
            failures.append("V2FollowUpPreset.threeBusinessDays landed on a weekend (weekday=\(wd))")
        }
        if V2LiveSessionsStore.formatElapsed(42) != "42s" || V2LiveSessionsStore.formatElapsed(125) != "2m 05s" {
            failures.append("Elapsed formatter mismatch: \(V2LiveSessionsStore.formatElapsed(42)), \(V2LiveSessionsStore.formatElapsed(125))")
        }

        // 18. Column sorting by Priority (asc/desc), Date added (asc/desc), and Due date (asc/desc)
        var tLow = TodoItem(title: "Low old", due: Date(timeIntervalSince1970: 1_760_000_000), priority: .low)
        tLow.persistentID = "sort-low"
        tLow.createdAt = Date(timeIntervalSince1970: 1_750_000_000)
        var tHigh = TodoItem(title: "High new", due: Date(timeIntervalSince1970: 1_770_000_000), priority: .high)
        tHigh.persistentID = "sort-high"
        tHigh.createdAt = Date(timeIntervalSince1970: 1_765_000_000)
        var tMed = TodoItem(title: "Med mid", due: nil, priority: .medium)
        tMed.persistentID = "sort-med"
        tMed.createdAt = Date(timeIntervalSince1970: 1_758_000_000)
        let sortInput = [tLow, tHigh, tMed]
        let sortPrios: [String: TodoPriority] = [tLow.id: .low, tHigh.id: .high, tMed.id: .medium]

        let prioDesc = V2ColumnSort(field: .priority, direction: .descending).sorted(sortInput, records: [:], priorities: sortPrios).map(\.id)
        if prioDesc != [tHigh.id, tMed.id, tLow.id] {
            failures.append("Priority descending order mismatch: \(prioDesc)")
        }
        let prioAsc = V2ColumnSort(field: .priority, direction: .ascending).sorted(sortInput, records: [:], priorities: sortPrios).map(\.id)
        if prioAsc != [tLow.id, tMed.id, tHigh.id] {
            failures.append("Priority ascending order mismatch: \(prioAsc)")
        }
        let dateDesc = V2ColumnSort(field: .dateAdded, direction: .descending).sorted(sortInput, records: [:], priorities: sortPrios).map(\.id)
        if dateDesc != [tHigh.id, tMed.id, tLow.id] {
            failures.append("Date added descending order mismatch: \(dateDesc)")
        }
        let dateAsc = V2ColumnSort(field: .dateAdded, direction: .ascending).sorted(sortInput, records: [:], priorities: sortPrios).map(\.id)
        if dateAsc != [tLow.id, tMed.id, tHigh.id] {
            failures.append("Date added ascending order mismatch: \(dateAsc)")
        }
        let dueAsc = V2ColumnSort(field: .dueDate, direction: .ascending).sorted(sortInput, records: [:], priorities: sortPrios).map(\.id)
        if dueAsc != [tLow.id, tHigh.id, tMed.id] {
            failures.append("Due date ascending order mismatch (nil must trail): \(dueAsc)")
        }
        let dueDesc = V2ColumnSort(field: .dueDate, direction: .descending).sorted(sortInput, records: [:], priorities: sortPrios).map(\.id)
        if dueDesc != [tHigh.id, tLow.id, tMed.id] {
            failures.append("Due date descending order mismatch (nil must trail): \(dueDesc)")
        }

        // 19. External Slack Connect DM resolution (Claire Brooks / BrightDesk regression)
        let slackConnectDM = V2SlackClient.matchSlackConnectDMChannel(
            query: "DM: Claire Brooks",
            in: [
                (dmChannelID: "D01EXAMPLE5", userID: "U01EXAMPLE1", realName: "Claire Brooks", displayName: "Claire Brooks", handle: "claire"),
                (dmChannelID: "D0OTHER0001", userID: "U0OTHER0001", realName: "Jordan Lee", displayName: "John", handle: "john")
            ]
        )
        if slackConnectDM != "D01EXAMPLE5" {
            failures.append("Slack Connect DM match for Claire Brooks failed: got \(slackConnectDM ?? "nil")")
        }

        // 20. Deliverable preview decoding + Source vs Chief of Staff execution routing
        let sampleDeliverableJSON = """
        {"sid":"s-20261124-093836-73f769","page_id":"11111111-2222-3333-4444-555555555503","rel_path":"preview/index.html","bundle_dir":"preview","title":"HTML Page Preview (preview/index.html)","kind":"html_preview","bytes":19876,"updated":"2026-11-24T09:42:00+00:00"}
        """
        if let data = sampleDeliverableJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(V2DeliverableItem.self, from: data) {
            if !decoded.isHTMLPreview || decoded.bundleDir != "preview" || decoded.shortName != "index.html" {
                failures.append("V2DeliverableItem decoded properties mismatch: \(decoded)")
            }
        } else {
            failures.append("Failed to decode V2DeliverableItem JSON")
        }
        var grokOriginTask = TodoItem(title: "Sample Grok-discovered task")
        grokOriginTask.origin = .brainAgent
        let resolvedExec = V2OriginAgent.resolve(item: grokOriginTask, sessionLink: nil)
        if resolvedExec.name != "Chief of Staff" || resolvedExec.kind != .brain {
            failures.append("Grok-origin task should route execution to Chief of Staff (.brain), got \(resolvedExec.name) (\(resolvedExec.kind))")
        }
        let resolvedBodyGrok = V2OriginAgent.resolve(item: grokOriginTask, sessionLink: nil, bodySourceAgent: "TaskBoard Brain")
        if resolvedBodyGrok.name != "Chief of Staff" || resolvedBodyGrok.kind != .brain {
            failures.append("Body 'Source agent: TaskBoard Brain' should route execution to Chief of Staff (.brain), got \(resolvedBodyGrok.name) (\(resolvedBodyGrok.kind))")
        }

        // 21. SocialCo (partner) (Devon) & Beacon Care regression: strip trailing `Links: Notion card: ...` and `Open questions: ...` from sendable drafts
        let socialPartnerRaw = """
        To: Devon Brooks <partner@socialco.example>
        Subject: Re: Thanks for yesterday! Next steps

        Hey Devon,

        Thanks for escalating the u/acmeanalytics appeal and for the video on organic advertising. Understood on r/wellnessguide.

        Thanks,
        Alex
        Links: Notion card: https://www.notion.so/Partner-Note-00000000000000000000000000000001 | Devon's booking link (from his 12 Nov email): https://cal.example.com/demo-link
        """
        let socialPartnerItem = TodoItem(title: "SocialCo (partner) (Devon): Follow up")
        if let parsedDJ = V2DraftParser.parseUncached(item: socialPartnerItem, overrideRaw: socialPartnerRaw),
           case let .email(djEmail) = parsedDJ.kind {
            if djEmail.body.contains("Links:") || djEmail.body.contains("Notion card") || djEmail.body.contains("calendar.app.google") {
                failures.append("SocialCo partner email body leaked internal Links tail: \(djEmail.body.debugDescription)")
            }
            if !djEmail.body.hasSuffix("Thanks,\nAlex") {
                failures.append("SocialCo partner email body did not end cleanly at sign-off: \(djEmail.body.debugDescription)")
            }
            if djEmail.toEmailDraft().body.contains("Links:") {
                failures.append("SocialCo partner toEmailDraft() leaked Links tail")
            }
        } else {
            failures.append("SocialCo partner fixture failed to parse as .email")
        }

        let beaconSlackRaw = """
        Channel type: Slack
        Channel: #acme-beaconcare

        hey Hannah! first preview of the comparison page is ready in the new design.
        Links: Beacon Care: https://www.beaconcare.example/how-it-works
        Open questions: Where should we host the preview link?
        """
        let beaconSlackItem = TodoItem(title: "Beacon Care: Preview", source: "Slack")
        if let parsedKH = V2DraftParser.parseUncached(item: beaconSlackItem, overrideRaw: beaconSlackRaw),
           case let .slack(khSlack) = parsedKH.kind {
            if khSlack.body.contains("Links:") || khSlack.body.contains("Open questions:") || khSlack.body.contains("beaconcare.example/how-it-works") {
                failures.append("Beacon Care Slack body leaked Links/Open questions tail: \(khSlack.body.debugDescription)")
            }
        } else {
            failures.append("Beacon Care Slack fixture failed to parse as .slack")
        }

        // 22. Truncated ---DRAFT--- in Notion conversation message MUST NOT leak raw draft into prose
        let brightsmileTruncatedMsg = "Done (Claude Opus 5.5 medium (Claude Code)). Here is what I completed: - Rechecked 11 dead pages. Please review and send below whenever you are ready. ---DRAFT--- To: Rachel Hart <rachel.hart@brightsmile.example>\nSubject: Re: BrightSmile AEO\n\nHey Rachel, quick update..."
        let extractedBrightSmile = V2GeminiChatService.extractInlineDraft(from: brightsmileTruncatedMsg)
        if extractedBrightSmile.prose.contains("---DRAFT---") || extractedBrightSmile.prose.contains("rachel.hart@brightsmile.example") {
            failures.append("Truncated ---DRAFT--- leaked into conversation prose: \(extractedBrightSmile.prose)")
        }

        // 23. Duplicate email draft deduplication (TravelCo regression) + Fireflies/Notion URL scrub
        let dupTravelCoRaw = """
        To: Jordan Ellis <jordan.ellis@travelco.example>
        Subject: Re: Recap and revised Community plan

        Hey Jordan,

        Does Wednesday 2 Dec from 9AM ET still work on your side? (https://app.fireflies.ai/view/abc123)

        Thanks,
        Alex

        Just following up on this. Does Wednesday 2 Dec from 9AM ET work for you and Nadia?

        Thanks,
        Alex
        """
        let ctItem = TodoItem(title: "TravelCo (Jordan): Check call")
        if let parsedCT = V2DraftParser.parseUncached(item: ctItem, overrideRaw: dupTravelCoRaw),
           case let .email(ctEmail) = parsedCT.kind {
            if ctEmail.body.contains("Just following up on this") {
                failures.append("Duplicate second email body was not stripped: \(ctEmail.body.debugDescription)")
            }
            if ctEmail.body.contains("fireflies.ai") {
                failures.append("Fireflies URL leaked into email body: \(ctEmail.body.debugDescription)")
            }
            if ctEmail.body.components(separatedBy: "Thanks,\nAlex").count - 1 != 1 {
                failures.append("Email body should contain exactly one sign-off: \(ctEmail.body.debugDescription)")
            }
        } else {
            failures.append("TravelCo duplicate fixture failed to parse as .email")
        }

        // 24. Double-click Slack draft preservation when an "Agent notes / sources" toggle precedes the draft
        let slackBelowToggleBlocks: [[String: Any]] = [
            ["id": "b1", "type": "heading_2", "heading_2": ["rich_text": [["plain_text": "Proposed action"]]]],
            ["id": "b2", "type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Agent's take:\n• Follow up on the account access.\nAction: DM contact in Slack\nStep 1 [send_slack]: Send Slack message"]]]],
            ["id": "b3", "type": "toggle", "toggle": ["rich_text": [["plain_text": "Agent notes / sources"]]]],
            ["id": "b4", "type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Channel type: Slack DM\nWorkspace: Acme Analytics\nDM: Mateo Silva"]]]],
            ["id": "b5", "type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Hey Mateo, can you share the updated tracking sheet link?"]]]],
            ["id": "b6", "type": "toggle", "toggle": ["rich_text": [["plain_text": "Original draft (before backfill 2026-11-23)"]]]]
        ]
        if let extractedRaw = V2RevisionService.extractProposedActionText(from: slackBelowToggleBlocks) {
            let slackToggleItem = TodoItem(title: "Follow up on Slack", source: "TaskBoard Brain")
            if let parsedSlack = V2DraftParser.parseUncached(item: slackToggleItem, overrideRaw: extractedRaw),
               case let .slack(sd) = parsedSlack.kind {
                if !sd.body.contains("updated tracking sheet link") {
                    failures.append("Slack draft body below Agent notes toggle missing: \(sd.body.debugDescription)")
                }
            } else {
                failures.append("Slack draft below Agent notes toggle failed to parse as .slack (raw=\(extractedRaw.debugDescription))")
            }
        } else {
            failures.append("V2RevisionService.extractProposedActionText returned nil when Agent notes toggle preceded Slack draft")
        }

        // 25. Learning workspace section & payload decode (including sparse payloads missing allow_custom/source_task)
        if !V2WorkspaceSection.allCases.contains(.learning) || V2WorkspaceSection.learning.label != "Learning" {
            failures.append("V2WorkspaceSection must include .learning")
        }
        let sampleLearningJSON = """
        {"ok":true,"updated_at":"2026-11-24T13:00:00Z","counts":{"pending":2,"answered":0,"skipped":0,"total":2,"core_rules":13},"questions":[{"id":"q1","category":"Pricing","kind":"multiple_choice","source_agent":"Chief of Staff","source_task":"Runway","question":"Default price?","why_it_matters":"Avoid conflict","options":["$2,000/mo","$1,500/mo"],"allow_custom":true,"status":"pending"},{"id":"q2","category":"Design & Client Quality","kind":"multiple_choice","question":"Brief or deck?","options":["1-page brief","5-slide deck"],"status":"pending"}],"learned_preferences_markdown":"## Execution\\n- Execute all the way through"}
        """
        if let data = sampleLearningJSON.data(using: .utf8),
           let decoded = V2LearningStore.decodePayload(from: data) {
            if decoded.counts?.pending != 2 || decoded.questions?.count != 2 || decoded.questions?.last?.allowCustom != true {
                failures.append("V2LearningPayload decoded unexpected values for sparse question")
            }
        } else {
            failures.append("V2LearningPayload JSON decode failed on sparse question payload")
        }

        // 26. Jamie Ross (Bright Labs) regression: placeholder detection + valid direct-send once filled
        let jamieRaw = """
        No nudge due yet; Mateo's revised mockup went out tonight. If Jamie has not replied by Thu 26 Nov, send this in the same email thread:
        To: Jamie Ross growth@brightlabs.example
        Subject: Re: Next steps for Arcadia Games and Clover Quote
        Hey Jamie,
        And to confirm on Arcadia Games: yes, the $2k a month covers [need: confirm 20 non-branded comments per month], posted at around five a week so it stays natural.
        Thanks,
        Alex
        """
        let jamieItem = TodoItem(title: "Bright Labs (Jamie Ross): Check Jamie signs off")
        if let parsedJ = V2DraftParser.parseUncached(item: jamieItem, overrideRaw: jamieRaw),
           case var .email(jEmail) = parsedJ.kind {
            if jEmail.validToAddresses != ["growth@brightlabs.example"] {
                failures.append("Jamie recipient parse mismatch: \(jEmail.validToAddresses)")
            }
            let jPlaceholders = V2DraftParser.detectPlaceholders(in: jEmail.subject + "\n" + jEmail.body)
            if jPlaceholders != ["[need: confirm 20 non-branded comments per month]"] {
                failures.append("Jamie placeholder detection mismatch: \(jPlaceholders)")
            }
            jEmail.body = jEmail.body.replacingOccurrences(of: "[need: confirm 20 non-branded comments per month]", with: "20 non-branded comments per month")
            if !V2DraftParser.detectPlaceholders(in: jEmail.subject + "\n" + jEmail.body).isEmpty {
                failures.append("Jamie placeholders should clear after editing")
            }
            if (try? GmailMessage(draft: jEmail.toEmailDraft(), from: GmailIdentity.preferredFrom)) == nil {
                failures.append("Jamie edited draft failed GmailMessage validation")
            }
        } else {
            failures.append("Jamie fixture failed to parse as .email")
        }

        // 13. Agent card signal decoding + notification center unread/read/dismiss flow
        let sigJSON = """
        {
          "id": "needs_input:11111111-2222-3333-4444-555555555504:2026-11-25T12:11:16+00:00",
          "page_id": "11111111-2222-3333-4444-555555555504",
          "kind": "needs_input",
          "title": "Beacon Care: Perception check",
          "agent_name": "Account Manager",
          "headline": "Account Manager needs your input",
          "detail": "Needs read-only check of Beacon Care report in production.",
          "ts": "2026-11-25T12:11:16+00:00",
          "sid": "s-20261125-120000-abc123"
        }
        """
        if let sigData = sigJSON.data(using: .utf8),
           let sig = try? JSONDecoder().decode(V2AgentCardSignal.self, from: sigData) {
            if sig.notificationKind != .needsInput || !sig.notificationKind.isUrgent {
                failures.append("V2AgentCardSignal kind mismatch: got \(sig.notificationKind)")
            }
        } else {
            failures.append("V2AgentCardSignal failed JSON decode")
        }

        // 14. Regression: Beacon Care Perception card (wrapped Agent's take line + Slack archive URL in Links:)
        // MUST parse as pure client-ready .email (NOT hijacked to Slack!) with zero John/test-account/Links leaks.
        let khPerceptionRaw = """
        Agent's take:
        • I signed in to production as alex+testing1@example.com.
        • Jordan Lee confirmed at 06:43 UTC on November 25 that the production web feature was on for every paid workspace.
        • Proactive idea: Pull a short Beacon Care comparison using the AI visibilit
        y snapshot playbook and her question on the call.
        • Ready to send: nothing has been sent, voided, charged or changed. Review and send directly from TaskBoard.
        Action: Review and send directly from TaskBoard
        Step 1 [send_email]: Send email reply below to Hannah Reed <jordan@beaconcare.example>. (card card-a3156d158b, or Send email in TaskBoard)
        To: Hannah Reed <jordan@beaconcare.example>
        Subject: Perception & Sentiment is live for Beacon Care

        Hey Hannah,

        Quick follow-up from our call. Perception & Sentiment is live in the Beacon Care workspace in Acme Analytics! Sign in with marketing@beaconcare.example and you'll find it under Visibility.

        Thanks,
        Alex
        Links: Verified Perception & Sentiment test report: https://www.example.com/brand-perception?brandId=11111111-2222-3333-4444-555555555505 | John's production rollout confirmation: https://acme.slack.com/archives/D01EXAMPLE2/p1795589004138419 | November 24 Beacon Care call: https://app.fireflies.ai/view/01EXAMPLETRANSCRIPTID00001
        """
        let khItem = TodoItem(title: "Beacon Care (Hannah Reed): Tell Hannah Perception and Sentiment is live on her account")
        if let parsedKH = V2DraftParser.parseUncached(item: khItem, overrideRaw: khPerceptionRaw),
           case let .email(khEmail) = parsedKH.kind {
            if khEmail.validToAddresses != ["jordan@beaconcare.example"] {
                failures.append("Beacon Care Perception To mismatch: \(khEmail.validToAddresses)")
            }
            if !khEmail.body.hasPrefix("Hey Hannah,") || !khEmail.body.hasSuffix("Thanks,\nAlex") {
                failures.append("Beacon Care Perception email body contaminated: \(khEmail.body)")
            }
            if khEmail.body.contains("John") || khEmail.body.contains("Links:") || khEmail.body.contains("snapshot playbook") || khEmail.body.contains("alex+testing") {
                failures.append("Beacon Care Perception email leaked internal context: \(khEmail.body)")
            }
        } else {
            failures.append("Beacon Care Perception card was hijacked away from .email (likely by Slack URL in Links:)")
        }

        // 15. Regression: Slack draft followed by From Fireflies call / Recording / Source / Update 25 Nov
        // MUST strip all internal tail lines cleanly from the sendable Slack body.
        let acmestaffSlackRaw = """
        Agent's take:
        - Verified live production API.
        Action: Send this quick update to Taylor:
        Step 1 [send_slack]: Post Slack reply to #acme-acmestaff
        Channel type: Slack
        Channel: #acme-acmestaff
        hey Taylor! quick update from our call - Perception & Sentiment is live!
        I'll ping you the second the tab is live so you can refresh and see it!
        From Fireflies call: AcmeStaff: Salary Pages (2026-11-24).
        Recording: https://app.fireflies.ai/view/01EXAMPLETRANSCRIPTID00002
        Source: .taskboard
        Update 25 Nov: John confirmed Perception and Sentiment is on in production for every paid workspace.
        """
        let acmestaffSlackItem = TodoItem(title: "AcmeStaff (Taylor Morgan): Enable Perception/Sentiment tab")
        if let parsedFS = V2DraftParser.parseUncached(item: acmestaffSlackItem, overrideRaw: acmestaffSlackRaw),
           case let .slack(fsDraft) = parsedFS.kind {
            if fsDraft.body.contains("From Fireflies") || fsDraft.body.contains("Recording:") || fsDraft.body.contains("Source:") || fsDraft.body.contains("Update 25 Nov") || fsDraft.body.contains("John confirmed") {
                failures.append("AcmeStaff Slack draft leaked internal tail lines: \(fsDraft.body)")
            }
            if !fsDraft.body.hasPrefix("hey Taylor!") || !fsDraft.body.hasSuffix("refresh and see it!") {
                failures.append("AcmeStaff Slack draft body mismatch: \(fsDraft.body)")
            }
        } else {
            failures.append("AcmeStaff Slack draft fixture failed to parse as .slack")
        }

        // 16. Regression: Beacon Care (Amira Patel) prose follow-up starting with "Update 25 Nov 18:21:"
        // followed by "Superseded earlier draft (author photos): ..." MUST parse as a clean editable .slack draft
        // (with #acme-beaconcare channel, clean decoded body, superseded draft moved to agentNotes, and zero stale placeholders).
        let amiraRaw = """
        Update 25 Nov 18:21: Amira wants the Editorial Team section to focus on industry professionals who recommend Beacon Care instead of the writers, and will circle back with their details once affiliates give permission. You replied that you'll wait. No nudge due. If nothing arrives, send this in the same thread on Wed 2 Dec:
        Hey Amira, just checking in on the industry professionals for the Editorial Team page. Any luck with the permissions? Happy to start building as soon as I have their details :slightly_smiling_face:
        Superseded earlier draft (author photos): Amira asked in #acme-beaconcare on 25 Nov whether you need more photos for the authors. Answer her in that thread (Slack thread reply, #acme-beaconcare):
        Hey Amira, no worries at all! [need: yes, we still need headshots for (names) / no, we have all the photos we need]. Once that's sorted I'll share the final Editorial Team pages here for a last look before we publish :slightly_smiling_face:
        """
        var amiraItem = TodoItem(
            title: "Beacon Care (Amira Patel): Get Amira's affiliate professionals' details, then rework and publish the Editorial Team pages",
            source: "TaskBoard Brain"
        )
        // Clear any prior test-only UserDefaults override on the deterministic ID and isolate test 16/17 with a fresh UUID
        V2ChannelChoiceStore.setChoice(nil, for: amiraItem.id)
        amiraItem.persistentID = "selftest-amira-\(UUID().uuidString)"
        amiraItem.notes = "Source: Slack\nWho owes it: Alex"
        if let parsedAmira = V2DraftParser.parseUncached(item: amiraItem, overrideRaw: amiraRaw),
           case let .slack(amiraSlack) = parsedAmira.kind {
            if !amiraSlack.body.hasPrefix("Hey Amira, just checking in") {
                failures.append("Amira Slack draft body mismatch: \(amiraSlack.body.debugDescription)")
            }
            if amiraSlack.body.contains("Superseded earlier draft") || amiraSlack.body.contains("[need:") {
                failures.append("Amira Slack draft leaked superseded draft or stale placeholder: \(amiraSlack.body)")
            }
            if amiraSlack.channelName != "#acme-beaconcare" {
                failures.append("Amira Slack draft missed #acme-beaconcare channel fallback: \(amiraSlack.channelName ?? "nil")")
            }
            if !V2DraftParser.detectPlaceholders(in: amiraSlack.body).isEmpty {
                failures.append("Amira active draft should have zero placeholders")
            }
            if !amiraSlack.agentNotes.contains("Superseded earlier draft") {
                failures.append("Amira superseded draft should be preserved in agentNotes")
            }
        } else {
            failures.append("Amira follow-up card failed to parse as an interactive .slack draft card")
        }

        // 17. Channel override: switching Amira's follow-up card to Email produces a clean editable .email draft for Gmail
        V2ChannelChoiceStore.setChoice(.email, for: amiraItem.id)
        defer { V2ChannelChoiceStore.setChoice(nil, for: amiraItem.id) }
        if let switchedAmira = V2DraftParser.parseUncached(item: amiraItem, overrideRaw: amiraRaw),
           case let .email(amiraEmail) = switchedAmira.kind {
            if !amiraEmail.body.hasPrefix("Hey Amira, just checking in") {
                failures.append("Amira switched-to-email body mismatch: \(amiraEmail.body)")
            }
            if amiraEmail.subject.isEmpty {
                failures.append("Amira switched-to-email subject should not be empty")
            }
        } else {
            failures.append("Switching Amira card to .email did not produce an editable .email draft")
        }

        // 18. Regression: Northstar (Marcus Vance) nudge lead-in MUST be separated from the Slack draft body
        // AND resolve #acme-northstar -> C01EXAMPLE1 in Acme Analytics (T01EXAMPLE1) for Copy & open in Slack.
        let testLocalDir = V2SlackLocalDirectory(entries: [
            .init(id: "C01EXAMPLE1", label: "#acme-northstar", isIM: false, userID: "", userFull: "", updated: 1000),
            .init(id: "C01EXAMPLE2", label: "#acme-beaconcare", isIM: false, userID: "", userFull: "", updated: 1000),
            .init(id: "D01EXAMPLE1", label: "DM:Mateo", isIM: true, userID: "U01EXAMPLE6", userFull: "Mateo", updated: 2000),
            .init(id: "D01EXAMPLE6", label: "DM:Hannah Reed", isIM: true, userID: "U01EXAMPLE5", userFull: "Hannah Reed", updated: 2000),
            .init(id: "D01EXAMPLE3", label: "DM:Jordan Lee", isIM: true, userID: "U01EXAMPLE3", userFull: "Jordan Lee", updated: 3000),
            .init(id: "D01EXAMPLE4", label: "DM:David Park", isIM: true, userID: "U01EXAMPLE2", userFull: "David Park", updated: 1000)
        ])
        let northstarExpectedBody = "Hey Marcus, just bumping this one. Would love to get the seasonal guide live this week so search engines have time to index it before peak traffic. A quick look at the tiers and pricing on both pages would be enough, plus real screenshots or an OK to keep the placeholders for now."
        let northstarRaw = """
        No nudge due yet (asked 27 Nov, 13:47). If Marcus has not replied by Mon 30 Nov, reply in the same #acme-northstar thread:
        \(northstarExpectedBody)
        """
        var northstarItem = TodoItem(
            title: "Northstar (Marcus Vance): Chase Marcus's review of the two workflow landing pages",
            source: "Slack"
        )
        northstarItem.origin = .slack
        northstarItem.client = "Northstar"
        northstarItem.notes = "Source: Slack\nDeadline wording: No deadline stated"
        if let parsedProto = V2DraftParser.parseUncached(item: northstarItem, overrideRaw: northstarRaw),
           case let .slack(protoSlack) = parsedProto.kind {
            if protoSlack.body != northstarExpectedBody {
                failures.append("Northstar Slack body must be pure message only:\n  expected: \(northstarExpectedBody.debugDescription)\n  got:      \(protoSlack.body.debugDescription)")
            }
            if protoSlack.clipboardText != northstarExpectedBody {
                failures.append("Northstar Slack clipboardText leaked nudge lead-in: \(protoSlack.clipboardText.debugDescription)")
            }
            if protoSlack.channelName != "#acme-northstar" {
                failures.append("Northstar Slack channelName mismatch: got '\(protoSlack.channelName ?? "nil")'")
            }
            if !parsedProto.actionSummary.contains("No nudge due yet") || !parsedProto.actionSummary.contains("Mon 30 Nov") {
                failures.append("Northstar nudge timing missing from actionSummary: '\(parsedProto.actionSummary)'")
            }
            if !V2DraftParser.isFollowUpTimingNote(parsedProto.actionSummary) {
                failures.append("Northstar actionSummary should classify as follow-up timing note: '\(parsedProto.actionSummary)'")
            }
            var protoWithTeam = protoSlack
            protoWithTeam.teamID = "T01EXAMPLE1"
            let protoDeep = protoWithTeam.resolvedDeepLink(localDirectory: testLocalDir)
            if !protoDeep.url.absoluteString.contains("team=T01EXAMPLE1") {
                failures.append("Northstar deep link mismatch: got '\(protoDeep.url.absoluteString)' (switch=\(protoDeep.needsWorkspaceSwitch))")
            }
        } else {
            failures.append("Northstar workflow follow-up failed to parse as .slack")
        }

        // 19. Regression: Mateo Slack DM nudge lead-in keeps clean DM body + full timing summary + exact DM deep link
        let mateoRaw = """
        No nudge due yet. If no report by Mon 30 Nov, send this Slack DM to Mateo:
        hey man, any news on the weekly client report? would be great to get the first one this week, with the branded and non-branded split :pray:
        """
        var mateoItem = TodoItem(
            title: "Mateo: Check Mateo starts the weekly client work report with the branded and non-branded split",
            source: "Slack"
        )
        mateoItem.origin = .slack
        if let parsedMateo = V2DraftParser.parseUncached(item: mateoItem, overrideRaw: mateoRaw),
           case let .slack(mateoSlack) = parsedMateo.kind {
            if !mateoSlack.body.hasPrefix("hey man, any news") || mateoSlack.body.contains("No nudge due") {
                failures.append("Mateo Slack body leaked nudge lead-in: '\(mateoSlack.body)'")
            }
            if parsedMateo.actionSummary != "No nudge due yet. If no report by Mon 30 Nov, send this Slack DM to Mateo" {
                failures.append("Mateo actionSummary mismatch: '\(parsedMateo.actionSummary)'")
            }
            var mateoWithTeam = mateoSlack
            mateoWithTeam.teamID = "T01EXAMPLE1"
            let mateoDeep = mateoWithTeam.resolvedDeepLink(localDirectory: testLocalDir)
            if !mateoDeep.url.absoluteString.contains("team=T01EXAMPLE1") {
                failures.append("Mateo DM deep link mismatch: got '\(mateoDeep.url.absoluteString)'")
            }
        } else {
            failures.append("Mateo Slack DM follow-up failed to parse as .slack")
        }

        // 20. Regression: Indexa bare "send:" email follow-up lead-in moves nudge timing to actionSummary
        let indexaRaw = """
        No nudge due yet. If nothing arrives by Tue 1 Dec, send:
        To: Sun support@indexa.example
        Subject: Re: Content Collaboration: Acme Analytics x Indexa
        Hey Sun,
        Just following up on the updated Indexa copy.
        Thanks,
        Alex
        """
        let indexaItem = TodoItem(title: "Indexa (Sun): Check Sun sends revised copy", source: "Email")
        if let parsedIndexa = V2DraftParser.parseUncached(item: indexaItem, overrideRaw: indexaRaw),
           case let .email(citEmail) = parsedIndexa.kind {
            if !citEmail.body.hasPrefix("Hey Sun,") || citEmail.body.contains("No nudge due") {
                failures.append("Indexa email body leaked nudge lead-in: '\(citEmail.body)'")
            }
            if !parsedIndexa.actionSummary.contains("Tue 1 Dec") || !V2DraftParser.isFollowUpTimingNote(parsedIndexa.actionSummary) {
                failures.append("Indexa email follow-up timing missing from actionSummary: '\(parsedIndexa.actionSummary)'")
            }
        } else {
            failures.append("Indexa email follow-up failed to parse as .email")
        }

        // 21. Corrupted bot headers ("Workspace: the video thread...", "Channel: DM with reply") recover Hannah Reed DM
        let brokenHannahRaw = """
        Action: Send Slack DM to reply in the video thread once the cut is ready
        Step 1 [send_slack]: Send Slack DM to reply in the video thread once the cut is ready
        Channel type: Slack DM
        Workspace: the video thread once the cut is ready
        Channel: DM with reply
        @Hannah Reed done! Here is the updated cut.
        """
        var hannahItem = TodoItem(
            title: "Beacon Care (Hannah Reed): Make the last edits to the animated video and post the new cut",
            source: "Slack"
        )
        hannahItem.origin = .slack
        hannahItem.client = "Beacon Care"
        if let parsedHannah = V2DraftParser.parseUncached(item: hannahItem, overrideRaw: brokenHannahRaw),
           case let .slack(hannahSlack) = parsedHannah.kind {
            if hannahSlack.recipientName != "Hannah Reed" {
                failures.append("Hannah Reed DM recovery failed: recipientName='\(hannahSlack.recipientName ?? "nil")'")
            }
            if hannahSlack.workspace.lowercased().contains("video thread") {
                failures.append("Hannah Reed bogus workspace leaked: '\(hannahSlack.workspace)'")
            }
            var hannahWithTeam = hannahSlack
            hannahWithTeam.teamID = "T01EXAMPLE1"
            let hannahDeep = hannahWithTeam.resolvedDeepLink(localDirectory: testLocalDir)
            if !hannahDeep.url.absoluteString.contains("team=T01EXAMPLE1") {
                failures.append("Hannah Reed DM deep link mismatch: got '\(hannahDeep.url.absoluteString)'")
            }
        } else {
            failures.append("Hannah Reed Slack DM failed to parse as .slack")
        }

        // 22. Channel-over-DM priority & cross-workspace safety in local directory resolution
        let channelPlusRecipient = V2EditableSlackDraft(
            workspace: "Acme Analytics",
            channel: "#acme-northstar",
            body: "Hey Marcus",
            channelName: "#acme-northstar",
            teamID: "T01EXAMPLE1",
            recipientName: "Mateo"
        )
        let chPriorityDeep = channelPlusRecipient.resolvedDeepLink(localDirectory: testLocalDir)
        if !chPriorityDeep.url.absoluteString.contains("team=T01EXAMPLE1") {
            failures.append("Explicit #channel must win over recipientName DM: got '\(chPriorityDeep.url.absoluteString)'")
        }
        let otherWSDraft = V2EditableSlackDraft(
            workspace: "Outreach Pro",
            channel: "DM: Mateo",
            body: "Hey",
            teamID: "T01EXAMPLE3",
            recipientName: "Mateo"
        )
        let otherWSDeep = otherWSDraft.resolvedDeepLink(localDirectory: testLocalDir)
        if otherWSDeep.url.absoluteString != "slack://open?team=T01EXAMPLE3" {
            failures.append("Non-Acme workspace must never borrow Acme Analytics channel/DM IDs: got '\(otherWSDeep.url.absoluteString)'")
        }

        // 23. Maya / Harbor Media channel detection regression:
        // "• Channel: email. Same thread..." inside Agent's take MUST route to .email (Gmail), NEVER .slack
        let mayaRaw = """
        Agent's take:
        • Channel: email. Same thread as the 25 Nov send from alex@example.com, subject 'Re: Quick question about Harbor Media'.
        • Couldn't check whether Maya already has an Acme Analytics account. Slack and brain search found nothing on her.
        Action: Approve to run these (each has an approval card):
        Step 1 [approve_agent_plan]: Other: Create Maya's 2-week card-less trial in Admin > Trial Accounts.
        Step 2 [send_email]: Send email reply below to Maya Chen <maya.video@example.com>.
        To: Maya Chen <maya.video@example.com>
        Subject: Re: Quick question about Harbor Media

        Hey Maya,

        Great, let's start with Harbor Media! Your 2-week test account is ready on this email address.

        Thanks,
        Alex

        ---
        Agent notes / sources:
        - Gmail thread found.
        """
        let mayaItem = TodoItem(title: "Harbor Media (Maya Chen): Send Maya her test account link and a first report tutorial")
        if let mayaParsed = V2DraftParser.parseUncached(item: mayaItem, overrideRaw: mayaRaw) {
            if case let .email(fEmail) = mayaParsed.kind {
                if !fEmail.toLine.contains("maya.video@example.com") {
                    failures.append("Maya email To missing address: '\(fEmail.toLine)'")
                }
                if fEmail.subject != "Re: Quick question about Harbor Media" {
                    failures.append("Maya email Subject mismatch: '\(fEmail.subject)'")
                }
                if fEmail.clipboardText.contains("From:") || fEmail.clipboardText.contains("To:") || fEmail.clipboardText.contains("Subject:") {
                    failures.append("Maya email clipboardText leaked envelope headers: \(fEmail.clipboardText.debugDescription)")
                }
                if !fEmail.clipboardText.hasPrefix("Hey Maya,") {
                    failures.append("Maya email clipboardText did not start with greeting: \(fEmail.clipboardText.debugDescription)")
                }
                if !fEmail.decisionText.contains("To:") || !fEmail.decisionText.contains("Subject:") {
                    failures.append("Maya email decisionText missing envelope headers")
                }
            } else {
                failures.append("Maya fixture misclassified as \(mayaParsed.kind) instead of .email")
            }
        } else {
            failures.append("Maya fixture failed to parse")
        }

        // 24. Rewritten chat ---DRAFT--- supersedes older ## Proposed action and respects newer edits + side-draft safety
        let notionBlocksOldProposedNewChat: [[String: Any]] = [
            [
                "id": "b1",
                "type": "heading_2",
                "last_edited_time": "2026-12-02T09:23:00.000Z",
                "heading_2": ["rich_text": [["plain_text": "Proposed action"]]]
            ],
            [
                "id": "b2",
                "type": "paragraph",
                "last_edited_time": "2026-12-02T10:00:00.000Z",
                "paragraph": ["rich_text": [["plain_text": mayaRaw]]]
            ],
            [
                "id": "b3",
                "type": "heading_2",
                "last_edited_time": "2026-12-02T11:21:00.000Z",
                "heading_2": ["rich_text": [["plain_text": "Revision request (2026-12-02 11:21)"]]]
            ],
            [
                "id": "b4",
                "type": "paragraph",
                "last_edited_time": "2026-12-02T11:21:00.000Z",
                "paragraph": ["rich_text": [["plain_text": "Rewrite the email with her live trial dates."]]]
            ],
            [
                "id": "b5",
                "type": "heading_2",
                "last_edited_time": "2026-12-02T11:21:00.000Z",
                "heading_2": ["rich_text": [["plain_text": "Message from Gemini (2026-12-02 11:21)"]]]
            ],
            [
                "id": "b6",
                "type": "paragraph",
                "last_edited_time": "2026-12-02T11:21:00.000Z",
                "paragraph": ["rich_text": [["plain_text": "Updated the email below."]]]
            ],
            [
                "id": "b7",
                "type": "paragraph",
                "last_edited_time": "2026-12-02T11:21:00.000Z",
                "paragraph": ["rich_text": [["plain_text": "---DRAFT---\nTo: Maya Chen <maya.video@example.com>\nSubject: Re: Quick question about Harbor Media"]]]
            ],
            [
                "id": "b8",
                "type": "paragraph",
                "last_edited_time": "2026-12-02T11:21:00.000Z",
                "paragraph": ["rich_text": [["plain_text": "Hey Maya,\n\nYour 2-week test account is live as of today and runs until 25 December.\n\nThanks,\nAlex\n---END_DRAFT---"]]]
            ]
        ]
        let propEdited = V2RevisionService.extractProposedActionEditedAt(from: notionBlocksOldProposedNewChat)
        if let latestChat = V2RevisionService.extractLatestChatDraft(from: notionBlocksOldProposedNewChat, proposedActionEditedAt: propEdited) {
            if case let .email(chatMail) = latestChat.draft {
                if !chatMail.cleanBody.contains("runs until 25 December") {
                    failures.append("Latest chat draft body mismatch: \(chatMail.cleanBody)")
                }
                let baseParsed = V2DraftParser.parseUncached(item: mayaItem, overrideRaw: mayaRaw)
                if !V2CardChatStore.shouldPromoteInlineDraftToPrimary(
                    inlineDraft: latestChat.draft,
                    existingAction: baseParsed,
                    item: mayaItem,
                    userMessage: latestChat.precedingUserRequest
                ) {
                    failures.append("Same-channel email rewrite should promote to primary action")
                }
                let merged = V2DraftParser.applyingInlineDraft(latestChat.draft, to: baseParsed)
                if case let .email(mergedMail) = merged.kind {
                    if !mergedMail.cleanBody.contains("runs until 25 December") {
                        failures.append("applyingInlineDraft did not update email body")
                    }
                    if merged.actionSummary.lowercased().contains("approve to run these") {
                        failures.append("applyingInlineDraft kept boilerplate action summary: '\(merged.actionSummary)'")
                    }
                } else {
                    failures.append("applyingInlineDraft did not produce .email")
                }
            } else {
                failures.append("Latest chat draft was not .email")
            }
        } else {
            failures.append("extractLatestChatDraft missed newer 11:21 Gemini ---DRAFT---")
        }

        // Verify a newer ## Proposed action edit (12:00) wins over an older 11:21 chat draft
        let newerProposedDate = ISO8601DateFormatter().date(from: "2026-12-02T12:00:00Z")
        if V2RevisionService.extractLatestChatDraft(from: notionBlocksOldProposedNewChat, proposedActionEditedAt: newerProposedDate) != nil {
            failures.append("extractLatestChatDraft should return nil when ## Proposed action was edited more recently")
        }

        // Verify a side Slack DM to an internal teammate on a client email card does NOT overwrite the client email
        let sideSlackDraft = V2InlineChatDraft.slack(V2EditableSlackDraft(
            workspace: "Acme Analytics",
            channel: "DM: John",
            body: "hey John, can you check Maya's trial?",
            recipientName: "John"
        ))
        let baseMayaAction = V2DraftParser.parseUncached(item: mayaItem, overrideRaw: mayaRaw)
        if V2CardChatStore.shouldPromoteInlineDraftToPrimary(
            inlineDraft: sideSlackDraft,
            existingAction: baseMayaAction,
            item: mayaItem,
            userMessage: "Ping John on Slack to check Maya's trial"
        ) {
            failures.append("Side Slack DM to internal teammate should NOT replace client email action")
        }

        // 25. Body-only clipboardText across V2EditableEmailDraft, EmailDraft, V2CopyableDraftSnippet, and EmbeddedDraft
        let tylerDraft = V2EditableEmailDraft(
            from: "alex@example.com",
            to: ["Tyler Brooks <tyler@wellnessco.example>"],
            cc: ["ops@wellnessco.example"],
            subject: "Re: WellnessCo Community Plan",
            body: "Hey Tyler,\n\nHere is the updated plan.\n\nThanks,\nAlex"
        )
        let expectedTylerBody = "Hey Tyler,\n\nHere is the updated plan.\n\nThanks,\nAlex"
        if tylerDraft.clipboardText != expectedTylerBody {
            failures.append("V2EditableEmailDraft.clipboardText included headers or altered body: \(tylerDraft.clipboardText.debugDescription)")
        }
        let tylerSnippet = V2CopyableDraftSnippet(
            id: "s1",
            kindLabel: "Email draft",
            systemImage: "envelope",
            toLine: "Tyler Brooks <tyler@wellnessco.example>",
            subject: "Re: WellnessCo Community Plan",
            body: "From: alex@example.com\nTo: Tyler Brooks <tyler@wellnessco.example>\nSubject: Re: WellnessCo Community Plan\n\n\(expectedTylerBody)"
        )
        if tylerSnippet.clipboardText != expectedTylerBody {
            failures.append("V2CopyableDraftSnippet.clipboardText included headers: \(tylerSnippet.clipboardText.debugDescription)")
        }
        let embeddedEmail = V2StructuredPlan.EmbeddedDraft(
            channel: .email,
            introNote: nil,
            toLine: "Tyler Brooks <tyler@wellnessco.example>",
            ccLine: nil,
            subjectLine: "Re: WellnessCo Community Plan",
            slackChannel: nil,
            body: "To: Tyler Brooks <tyler@wellnessco.example>\nSubject: Re: WellnessCo Community Plan\n\n\(expectedTylerBody)"
        )
        if embeddedEmail.clipboardText != expectedTylerBody {
            failures.append("EmbeddedDraft.clipboardText included headers: \(embeddedEmail.clipboardText.debugDescription)")
        }

        return failures
    }

    static func detectPlaceholders(in text: String) -> [String] {
        V2DraftParser.detectPlaceholders(in: text)
    }

    #if DEBUG
    static func selfTestRecipients() -> [String] {
        var failures: [String] = []
        let cases: [(String, [String])] = [
            ("a@b.c", ["a@b.c"]),
            ("Name <a@b.c>", ["Name <a@b.c>"]),
            ("Sam Carter sam@datacircle.example", ["Sam Carter <sam@datacircle.example>"]),
            ("\"Sam Carter\" <sam@datacircle.example>", ["Sam Carter <sam@datacircle.example>"]),
            ("\"Carter, Sam\" <sam@datacircle.example>", ["\"Carter, Sam\" <sam@datacircle.example>"]),
            ("a@b.c, Name <d@e.f>; Other g@h.i", ["a@b.c", "Name <d@e.f>", "Other <g@h.i>"]),
            ("sam@datacircle.example (Sam)", ["Sam <sam@datacircle.example>"]),
            ("Sam Carter <sam@datacircle.example> (CEO)", ["Sam Carter <sam@datacircle.example>"]),
            ("Sam Carter", [])
        ]
        for (input, expected) in cases {
            let actual = V2DraftParser.parseRecipients(input)
            if actual != expected {
                failures.append("Input '\(input)' expected \(expected), got \(actual)")
            }
        }
        return failures
    }
    #endif
}

extension V2DraftParser {
    /// Precompiled single-line placeholder regexes shared across `detectPlaceholders` and `V2PlaceholderTemplate`.
    static let compiledPlaceholderRegexes: [NSRegularExpression] = [
        #"(?i)\[need:[^\]\n]*\]?"#,
        #"(?i)\[TODO[^\]\n]*\]?"#,
        #"(?i)\[link\]"#,
        #"(?i)<insert[^>\n]*>?"#,
        #"\{\{[^}\n]*\}\}?"#,
        #"\bXXX\b"#,
        #"(?i)\bTBD\b"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Fast O(n) pre-filter to avoid running regex scans on every keystroke when a draft has no placeholder markers.
    static func mightContainPlaceholder(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.contains("[")
            || text.contains("<")
            || text.contains("{{")
            || text.contains("XXX")
            || text.range(of: "TBD", options: .caseInsensitive) != nil
    }

    /// Returns all non-overlapping placeholder occurrences in reading order (preserving duplicates for accurate slot counting).
    static func detectPlaceholderOccurrences(in text: String) -> [(range: Range<String.Index>, token: String)] {
        guard mightContainPlaceholder(text) else { return [] }
        var rawMatches: [(range: Range<String.Index>, token: String)] = []
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in compiledPlaceholderRegexes {
            for m in regex.matches(in: text, range: nsRange) {
                guard let r = Range(m.range, in: text) else { continue }
                let token = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty {
                    rawMatches.append((r, token))
                }
            }
        }
        guard !rawMatches.isEmpty else { return [] }
        rawMatches.sort { a, b in
            if a.range.lowerBound != b.range.lowerBound {
                return a.range.lowerBound < b.range.lowerBound
            }
            return a.token.count > b.token.count
        }
        var nonOverlapping: [(range: Range<String.Index>, token: String)] = []
        for item in rawMatches {
            if let last = nonOverlapping.last, item.range.lowerBound < last.range.upperBound {
                continue
            }
            nonOverlapping.append(item)
        }
        return nonOverlapping
    }

    /// Detects remaining unique placeholder tokens in a draft body or subject:
    /// `[need:...]`, `[TODO...]`, `[link]`, `<insert...>`, `{{...}}`, `XXX`, `TBD`.
    static func detectPlaceholders(in text: String) -> [String] {
        let matches = detectPlaceholderOccurrences(in: text)
        guard !matches.isEmpty else { return [] }
        var unique: [String] = []
        var seen: Set<String> = []
        for item in matches {
            let key = item.token.lowercased()
            if seen.insert(key).inserted {
                unique.append(item.token)
            }
        }
        return unique
    }
}
#endif
