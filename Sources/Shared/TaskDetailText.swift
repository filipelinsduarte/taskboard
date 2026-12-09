#if os(macOS)
import Foundation

package enum TaskDetailText {
    private static let provenance = #"(?i)^(?:(?:prepared|drafted) by taskboard brain\b.*|created by the (?:commitments )?tracker\b.*|nothing sent(?:, charged or changed| by the tracker)\.?$)"#
    private static let markdownEdges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "_*"))
    private static let divider = #"^(?:(?:-\s*){3,}|(?:_\s*){3,}|(?:\*\s*){3,})$"#
    private static let tracker = #/(?i)^Update (.+?) \(tracker\):\s*(.*)$/#
    private static let previous = #/(?i)^Proposed action \(updated (.+?)\):\s*(.*)$/#
    private static let evidence = #/(?i)^(Evidence|Links):\s*(.*)$/#
    private static let listPrefix = #/^\s*(?:[-*•]|\d+[.)])\s+/#
    static func isListLine(_ line: String) -> Bool { line.firstMatch(of: listPrefix) != nil }

    private static let markdownLink = #/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/#
    private static let sentenceBoundary = #/[.!?](?=\s|$)/#
    private static let stepLeadBoundary = #/[:.](?=\s|$)/#
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    struct HistoryEntry {
        let title: String
        var dateLabel: String? = nil
        var paragraphs: [String] = []
        var date: Date? = nil
    }

    package static func sanitize(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n").filter { line in
            let content = line.trimmingCharacters(in: markdownEdges)
            return content.range(of: provenance, options: .regularExpression) == nil
        }
        while let last = lines.last {
            let content = last.trimmingCharacters(in: .whitespaces)
            guard content.isEmpty || content.range(of: divider, options: .regularExpression) != nil else { break }
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    static func splitHistory(_ text: String, slackSource: Bool = false) -> (current: [String], history: [HistoryEntry]) {
        enum Section { case action, draft, evidence, history }
        var section = Section.action
        var current: [String] = []
        var history: [HistoryEntry] = []
        for line in sanitize(text).components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let label = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = label.lowercased()
            if let entry = historyHeading(label), entry.dateLabel != nil || section != .draft {
                history.append(entry)
                if entry.dateLabel != nil { section = .history }
                else if section != .history { section = .evidence }
                continue
            }
            let draftHeader = EmailDraft.startsWithHeader(trimmed) || SlackDraft.destinationHeader(trimmed) != nil
            if section == .evidence && (lower.hasPrefix("action:") || lower.hasPrefix("agent's take:")
                                         || lower.hasPrefix("agent’s take:") || draftHeader) {
                section = .action
            }
            if section == .action && (draftHeader || (slackSource && SlackDraft.startsMessage(trimmed))) {
                section = .draft
            }
            switch section {
            case .action, .draft:
                current.append(line)
            case .evidence, .history:
                if !trimmed.isEmpty && trimmed.range(of: divider, options: .regularExpression) == nil {
                    history[history.count - 1].paragraphs.append(trimmed)
                }
            }
        }
        guard !history.isEmpty else { return (current, []) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "d MMM yyyy, HH:mm"
        let dated = history.map { entry in
            var result = entry
            result.date = entry.dateLabel.flatMap {
                formatter.date(from: $0.replacingOccurrences(of: "", with: ""))
            }
            return result
        }
        return (current, dated.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) })
    }

    static func readableBlocks(_ text: String) -> [String] {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var remaining = normalized[...]
        var blocks: [String] = []
        while remaining.count > 210 {
            let prefix = remaining.prefix(211)
            let sentenceEnd = prefix.matches(of: sentenceBoundary).last?.range.upperBound
            let end = sentenceEnd ?? prefix.lastIndex(of: " ") ?? remaining.firstIndex(of: " ") ?? remaining.endIndex
            blocks.append(String(remaining[..<end]))
            remaining = remaining[end...].drop(while: \.isWhitespace)
        }
        if !remaining.isEmpty { blocks.append(String(remaining)) }
        return blocks
    }

    private static func historyHeading(_ line: String) -> HistoryEntry? {
        if let match = line.wholeMatch(of: tracker) {
            return HistoryEntry(title: "Tracker update", dateLabel: String(match.1),
                                paragraphs: nonempty(match.2))
        }
        if let match = line.wholeMatch(of: previous) {
            let date = match.1.replacingOccurrences(of: ", not sent", with: "")
            return HistoryEntry(title: "Previous proposed action", dateLabel: date, paragraphs: nonempty(match.2))
        }
        if let match = line.wholeMatch(of: evidence) {
            return HistoryEntry(title: match.1.capitalized, paragraphs: nonempty(match.2))
        }
        return nil
    }

    private static func nonempty(_ text: Substring) -> [String] {
        text.isEmpty ? [] : [String(text)]
    }

    static func step(_ raw: String) -> (lead: String, body: String) {
        let text = raw.replacing(listPrefix, with: "")
        guard text.count > 110,
              let end = text.firstMatch(of: stepLeadBoundary)?.range.upperBound else { return (text, "") }
        return (String(text[..<end]), text[end...].trimmingCharacters(in: .whitespaces))
    }

    static func linkLabel(_ url: URL) -> String {
        let host = url.host ?? ""
        let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return Formatting.title(domain + url.path, limit: 48) ?? domain
    }

    static func links(in raw: String) -> (text: String, urls: [URL]) {
        var replacements: [(range: Range<String.Index>, label: String, url: URL)] = raw.matches(of: markdownLink)
            .compactMap { match in
                guard let url = TodoItem.webURL(String(match.2)) else { return nil }
                return (match.range, String(match.1), url)
            }
        let detected = linkDetector?.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) ?? []
        for match in detected {
            guard let range = Range(match.range, in: raw),
                  !replacements.contains(where: { $0.range.overlaps(range) }),
                  let url = TodoItem.webURL(String(raw[range])) else { continue }
            let label = range == raw.startIndex..<raw.endIndex ? "" : "the linked page"
            replacements.append((range, label, url))
        }
        replacements.sort { $0.range.lowerBound < $1.range.lowerBound }
        var text = raw
        for replacement in replacements.reversed() {
            text.replaceSubrange(replacement.range, with: replacement.label)
        }
        var seen: Set<URL> = []
        let urls = replacements.map(\.url).filter { seen.insert($0).inserted }
        return (text.trimmingCharacters(in: .whitespaces), urls)
    }
}
#endif
