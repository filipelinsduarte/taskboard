import Foundation

package struct SlackDraft {
    var workspace = ""
    var destination = ""
    var body: String

    private static let destPrefixRegex = #/(?i)(?:Slack|Channel|DM):\s*(.*)/#
    private static let dmRegex = #/(?i)DM(?:\s+(.+))?/#
    private static let channelTagRegex = #/#[\w-]+/#
    private static let legacySubjectRegex = #/(?i)Subject:\s*\(?(?:Slack thread reply|Slack reply|Slack draft|Slack message|Slack DM)\)?/#
    private static let startsMessageRegex = #/(?i)^(?:Hi|Hey|Hello|Dear)\b/#
    private static let workspaceRegex = #/(?i)Workspace:\s*(.*)/#

    package static func isNonSlackChannelValue(_ raw: String) -> Bool {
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

    static func destinationHeader(_ line: String) -> String? {
        let text = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        if let match = text.wholeMatch(of: destPrefixRegex) {
            let value = String(match.1).trimmingCharacters(in: .whitespaces)
            if isNonSlackChannelValue(value) { return nil }
            return value
        }
        if let match = text.wholeMatch(of: dmRegex) {
            return match.1.map(String.init) ?? ""
        }
        if text.wholeMatch(of: channelTagRegex) != nil { return text }
        return nil
    }

    static func isLegacySubject(_ line: String) -> Bool {
        let text = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        return text.wholeMatch(of: legacySubjectRegex) != nil
    }

    static func startsMessage(_ line: String) -> Bool {
        line.firstMatch(of: startsMessageRegex) != nil
    }

    static func parse(_ lines: ArraySlice<String>, destination: String) -> Self {
        var result = Self(destination: destination, body: "")
        var body = lines.drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        while let line = body.first {
            let header = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            if let match = header.wholeMatch(of: workspaceRegex) {
                result.workspace = String(match.1)
            } else if let value = destinationHeader(header) {
                if !value.isEmpty { result.destination = value }
            } else {
                break
            }
            body = body.dropFirst()
        }
        result.body = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    static func isSlackHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "slack.com" || host.hasSuffix(".slack.com")
    }

    static func sourceLink(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.user == nil, url.password == nil else { return nil }
        if url.scheme?.lowercased() == "slack", url.host != nil { return url }
        if url.scheme?.lowercased() == "https", isSlackHost(url) { return url }
        return nil
    }
}
