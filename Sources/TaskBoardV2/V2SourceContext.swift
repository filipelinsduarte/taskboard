#if os(macOS)
import AppKit
import Shared
import SwiftUI

/// Extracts where a task originally came from (Gmail, Slack, Fireflies call, Meeting, GitHub, Stripe, Notion)
/// along with a short date/subject hint and a 1-click URL so Alex can jump straight back to the source thread.
struct V2SourceContext: Equatable, Sendable {
    enum Channel: String, Equatable, Sendable {
        case gmail
        case slack
        case fireflies
        case meeting
        case github
        case stripe
        case notion

        var badgeLabel: String {
            switch self {
            case .gmail: return "From Gmail"
            case .slack: return "From Slack"
            case .fireflies: return "From Fireflies call"
            case .meeting: return "From meeting"
            case .github: return "From GitHub"
            case .stripe: return "From Stripe"
            case .notion: return "From Notion"
            }
        }

        var openCTALabel: String {
            switch self {
            case .gmail: return "Open in Gmail"
            case .slack: return "Open in Slack"
            case .fireflies: return "Open in Fireflies"
            case .meeting: return "Open Fireflies"
            case .github: return "Open on GitHub"
            case .stripe: return "Open in Stripe"
            case .notion: return "Open in Notion"
            }
        }

        var symbolName: String {
            switch self {
            case .gmail: return "envelope.fill"
            case .slack: return "bubble.left.and.bubble.right.fill"
            case .fireflies: return "waveform.circle.fill"
            case .meeting: return "video.fill"
            case .github: return "chevron.left.forwardslash.chevron.right"
            case .stripe: return "creditcard.fill"
            case .notion: return "doc.text.fill"
            }
        }

        var tint: Color {
            switch self {
            case .gmail: return V2Theme.focusBlue
            case .slack: return Color.purple
            case .fireflies, .meeting: return Color.orange
            case .github: return V2Theme.textPrimary
            case .stripe: return Color.indigo
            case .notion: return V2Theme.textSecondary
            }
        }
    }

    let channel: Channel
    let dateHint: String?
    let detailHint: String?
    let openURL: URL?

    var summaryLine: String {
        var parts = [channel.badgeLabel]
        if let dateHint, !dateHint.isEmpty { parts.append(dateHint) }
        if let detailHint, !detailHint.isEmpty { parts.append(detailHint) }
        return parts.joined(separator: " · ")
    }

    static func resolve(
        item: TodoItem,
        record: TaskRecord?,
        rawProposedAction: String?,
        notionURL: URL?
    ) -> V2SourceContext? {
        let combined = [
            item.title,
            item.notes ?? "",
            rawProposedAction ?? item.proposedAction ?? "",
            item.url?.absoluteString ?? ""
        ].joined(separator: "\n")
        let lower = combined.lowercased()

        // 1. Direct URL checks first (exact verified https domain links to Gmail / Slack / Fireflies / GitHub / Stripe)
        let allURLs = extractURLs(from: combined)
        if let gmailURL = allURLs.first(where: { hostMatches($0, domain: "mail.google.com") }) {
            return V2SourceContext(
                channel: .gmail,
                dateHint: extractDateHint(from: combined),
                detailHint: extractEmailContextHint(from: combined),
                openURL: gmailURL
            )
        }
        if let ffURL = allURLs.first(where: { hostMatches($0, domain: "fireflies.ai") }) {
            return V2SourceContext(
                channel: .fireflies,
                dateHint: extractDateHint(from: combined),
                detailHint: extractCallHint(from: combined),
                openURL: ffURL
            )
        }
        if let slackURL = allURLs.first(where: { hostMatches($0, domain: "slack.com") }) {
            return V2SourceContext(
                channel: .slack,
                dateHint: extractDateHint(from: combined),
                detailHint: extractSlackHint(from: combined),
                openURL: slackURL
            )
        }
        if let ghURL = allURLs.first(where: { hostMatches($0, domain: "github.com") }) {
            return V2SourceContext(
                channel: .github,
                dateHint: extractDateHint(from: combined),
                detailHint: extractGitHubHint(from: ghURL),
                openURL: ghURL
            )
        }
        if let stripeURL = allURLs.first(where: { hostMatches($0, domain: "stripe.com") }) {
            return V2SourceContext(
                channel: .stripe,
                dateHint: extractDateHint(from: combined),
                detailHint: nil,
                openURL: stripeURL
            )
        }

        // 2. Infer channel from stored origin / text evidence & construct smart 1-click search link
        let origin = item.displayOrigin
        let isFirefliesOrCall = lower.contains("fireflies")
            || lower.range(of: #"\b(?:\d{1,2}\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\s+call|call\s+on\s+\d{1,2}\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)|45\s*min\s+call|discovery\s+call|catch\s*up\s+meeting|setup\s+call\s+held)\b"#, options: .regularExpression) != nil
        let isSlack = origin == .slack
            || lower.contains("in slack")
            || lower.contains("on slack")
            || lower.contains("via slack")
            || lower.contains("slack dm")
            || lower.contains("channel type: slack")
            || lower.range(of: #"#acme-[a-z0-9\-]+"#, options: .regularExpression) != nil
        let isEmail = origin == .email
            || lower.contains("via email")
            || lower.contains("emailed alex")
            || lower.contains("replied on")
            || lower.contains("subject:")
            || lower.contains("in \"re:")
            || lower.contains("gmail")
            || !V2DraftParser.extractEmails(in: combined).isEmpty

        let dateHint = extractDateHint(from: combined)

        if isFirefliesOrCall && !isEmail {
            let query = (item.client?.isEmpty == false ? item.client! : extractCounterparty(item: item, record: record))
            return V2SourceContext(
                channel: lower.contains("fireflies") ? .fireflies : .meeting,
                dateHint: dateHint,
                detailHint: extractCallHint(from: combined),
                openURL: buildFirefliesSearchURL(query: query)
            )
        }

        if isSlack && !lower.contains("via email") && !lower.contains("emailed alex") {
            let hint = extractSlackHint(from: combined)
            let parsed = V2DraftParser.parse(item: item)
            let resolvedSlackURL: URL = {
                if case let .slack(slackDraft) = parsed?.kind {
                    return slackDraft.resolvedDeepLink().url
                }
                // Extract Workspace header or known workspace mention directly from card text
                var wsHint = ""
                if let m = combined.firstMatch(of: #/(?im)^Workspace\s*:\s*([^\n]+)$/#) {
                    wsHint = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    for known in V2SlackAccounts.allKnownWorkspaces {
                        if known.aliases.contains(where: { $0.count >= 4 && lower.contains($0) }) {
                            wsHint = known.displayName
                            break
                        }
                    }
                }
                if !wsHint.isEmpty {
                    let info = V2SlackAccounts.resolveTeamAndSubdomain(workspaceHint: wsHint)
                    if let tid = info.teamID, !tid.isEmpty,
                       let u = URL(string: "slack://open?team=\(tid)") {
                        return u
                    }
                    if let sub = info.subdomain, !sub.isEmpty,
                       let u = URL(string: "https://\(sub).slack.com/") {
                        return u
                    }
                }
                return URL(string: "slack://open")!
            }()
            return V2SourceContext(
                channel: .slack,
                dateHint: dateHint,
                detailHint: hint,
                openURL: resolvedSlackURL
            )
        }

        if isEmail {
            let subjectHint = extractEmailContextHint(from: combined)
            let query = buildGmailQuery(
                subjectHint: subjectHint,
                combined: combined,
                item: item,
                record: record
            )
            return V2SourceContext(
                channel: .gmail,
                dateHint: dateHint,
                detailHint: subjectHint,
                openURL: buildGmailSearchURL(query: query)
            )
        }

        if isFirefliesOrCall {
            let query = (item.client?.isEmpty == false ? item.client! : extractCounterparty(item: item, record: record))
            return V2SourceContext(
                channel: .fireflies,
                dateHint: dateHint,
                detailHint: extractCallHint(from: combined),
                openURL: buildFirefliesSearchURL(query: query)
            )
        }

        if let notionURL {
            return V2SourceContext(
                channel: .notion,
                dateHint: dateHint,
                detailHint: nil,
                openURL: notionURL
            )
        }

        return nil
    }

    // MARK: - Helpers

    private static let linkDetector: NSDataDetector? = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func hostMatches(_ url: URL, domain: String) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }

    private static func extractURLs(from text: String) -> [URL] {
        guard let detector = linkDetector else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return detector.matches(in: text, options: [], range: range).compactMap { match -> URL? in
            guard let url = match.url,
                  url.scheme?.lowercased() == "https",
                  url.user == nil,
                  url.password == nil,
                  let host = url.host, !host.isEmpty else {
                return nil
            }
            return url
        }
    }

    private static func extractDateHint(from text: String) -> String? {
        // Match explicit dates like "19 Oct", "21 Oct 2026", "18 Nov", "2026-10-15"
        if let m = text.firstMatch(of: #/(?i)\b(?:on|seen|call|sent|replied|emailed|dated)?\s*(\d{1,2}\s+(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)(?:\s+20\d{2})?)\b/#) {
            return String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let m = text.firstMatch(of: #/\b(20\d{2}-\d{2}-\d{2})\b/#) {
            return String(m.1)
        }
        return nil
    }

    private static func extractEmailContextHint(from text: String) -> String? {
        if let m = text.firstMatch(of: #/(?i)in\s+"([^"]{4,80})"/#) {
            return "\"\(String(m.1))\""
        }
        if let m = text.firstMatch(of: #/(?im)^\s*Subject\s*:\s*(.{4,80})$/#) {
            let s = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { return "\"\(s)\"" }
        }
        let emails = V2DraftParser.extractEmails(in: text)
            .filter { !$0.lowercased().contains("example.com") && !$0.lowercased().contains("alex") }
        if let first = emails.first {
            return first
        }
        return nil
    }

    private static func extractSlackHint(from text: String) -> String? {
        var wsName: String? = nil
        if let wm = text.firstMatch(of: #/(?im)^Workspace\s*:\s*([^\n]+)$/#) {
            let w = String(wm.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !w.isEmpty { wsName = w }
        }
        var target: String? = nil
        if let m = text.firstMatch(of: #/(#[A-Za-z0-9_\-]{2,40})/#) {
            target = String(m.1)
        } else if let m = text.firstMatch(of: #/(?im)^DM\s*:\s*([^\n]+)$/#) {
            let who = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !who.isEmpty { target = "DM with \(who)" }
        } else if let m = text.firstMatch(of: #/(?i)\bDM\s+(?:with|to)\s+([A-Z][A-Za-z'’\-]+(?:\s+[A-Z][A-Za-z'’\-]+)?)/#) {
            target = "DM with \(String(m.1))"
        }
        switch (wsName, target) {
        case let (w?, t?): return "\(w) · \(t)"
        case let (nil, t?): return t
        case let (w?, nil): return w
        case (nil, nil): return nil
        }
    }

    private static func extractCallHint(from text: String) -> String? {
        if let m = text.firstMatch(of: #/(?i)\b(?:call|meeting)\s+(?:with|on)\s+([^\n.,;]{3,42})/#) {
            return String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func extractGitHubHint(from url: URL) -> String? {
        let comps = url.pathComponents.filter { $0 != "/" }
        if comps.count >= 4 && (comps[2] == "pull" || comps[2] == "issues") {
            return "\(comps[1]) #\(comps[3])"
        }
        return comps.prefix(2).joined(separator: "/")
    }

    private static func extractCounterparty(item: TodoItem, record: TaskRecord?) -> String {
        if let person = record?.input.person?.trimmingCharacters(in: .whitespacesAndNewlines), !person.isEmpty {
            return person
        }
        if let m = item.title.firstMatch(of: #/^([^(:\n]{2,36})\s*(?:\(([^)]{2,36})\))?\s*:/#) {
            let inner = m.2.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let outer = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
            return inner.isEmpty ? outer : inner
        }
        return String(item.title.prefix(40))
    }

    private static func buildGmailQuery(
        subjectHint: String?,
        combined: String,
        item: TodoItem,
        record: TaskRecord?
    ) -> String {
        let emails = V2DraftParser.extractEmails(in: combined)
            .filter { !$0.lowercased().contains("example.com") && !$0.lowercased().contains("alex") }
        if let subjectHint, subjectHint.hasPrefix("\"") {
            let clean = subjectHint
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .replacingOccurrences(of: #"(?i)^re:\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                return "\"\(clean)\""
            }
        }
        if let email = emails.first {
            return email
        }
        return extractCounterparty(item: item, record: record)
    }

    private static func buildGmailSearchURL(query: String) -> URL? {
        var components = URLComponents(string: "https://mail.google.com/mail/u/")
        components?.queryItems = [URLQueryItem(name: "authuser", value: V2GmailThreadLink.authUser)]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            components?.fragment = "inbox"
            return components?.url
        }
        components?.fragment = "search/\(encoded)"
        return components?.url
    }

    private static func buildFirefliesSearchURL(query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return URL(string: "https://app.fireflies.ai/notebook")
        }
        return URL(string: "https://app.fireflies.ai/notebook?search=\(encoded)")
    }
}

/// Sleek, high-contrast context bar showing where a task originated and a 1-click button to open that source.
struct V2SourceContextBar: View {
    let context: V2SourceContext
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: context.channel.symbolName)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                .foregroundStyle(context.channel.tint)

            Text(context.summaryLine)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .lineLimit(compact ? 2 : 1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if let url = context.openURL {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    HStack(spacing: 4) {
                        Text(context.channel.openCTALabel)
                            .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                    }
                    .foregroundStyle(context.channel.tint)
                    .padding(.horizontal, compact ? 8 : 10)
                    .padding(.vertical, compact ? 4 : 5)
                    .background(Color.clear, in: Capsule())
                    .overlay(Capsule().strokeBorder(context.channel.tint.opacity(0.36), lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Open original source (\(context.channel.badgeLabel))")
            }
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 7 : 8)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }
}
#endif
