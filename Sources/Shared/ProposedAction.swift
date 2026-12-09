import Foundation

package struct ProposedAction {
    package var take: [String] = []
    package var action = ""
    package var steps: [String] = []
    package var email: EmailDraft?
    package var slack: SlackDraft?
    var history: [TaskDetailText.HistoryEntry] = []

    package var preview: String {
        if !action.isEmpty { return action }
        if let email { return email.subject.isEmpty ? "Email draft" : email.subject }
        if slack != nil { return "Slack draft" }
        return steps.first ?? take.first ?? "No draft yet"
    }

    package static func parse(_ text: String, linked: Bool = false, slackSource: Bool = false) -> Self? {
        let (lines, history) = TaskDetailText.splitHistory(text, slackSource: slackSource)
        var result = Self()
        result.history = history
        var readingTake = false
        var readingSteps = false
        var hasStructuredLabels = false
        var bodyStart: Int?
        let hasLaterExplicitEmailHeader = lines.contains { rawLine in
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard EmailDraft.startsWithHeader(trimmed) else { return false }
            let clean = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = clean.lowercased()
            if lower.hasPrefix("to:") && clean.contains("@") { return true }
            if lower.hasPrefix("subject:") && !SlackDraft.isLegacySubject(trimmed) { return true }
            return false
        }
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let label = line.replacingOccurrences(of: "**", with: "")
            let lower = label.lowercased()
            if lower == "## proposed action" || lower == "proposed action:" || line.isEmpty { continue }
            if !readingTake && (lower.hasPrefix("channel:") || lower.hasPrefix("channel type:")) {
                let value = label.split(separator: ":", maxSplits: 1).dropFirst().joined().trimmingCharacters(in: .whitespaces)
                if SlackDraft.isNonSlackChannelValue(value) { continue }
            }
            if let destination = SlackDraft.destinationHeader(line) {
                let draftLines = result.separateSteps(in: lines.dropFirst(index + 1))
                result.slack = SlackDraft.parse(draftLines, destination: destination)
                return result
            }
            if EmailDraft.startsWithHeader(line) {
                let start = lines.dropFirst(index)
                let end = start.firstIndex(where: isStepsHeading) ?? start.endIndex
                let draftLines = start[..<end]
                let rawDraft = draftLines.joined(separator: "\n")
                let hasLegacySlackSubject = draftLines.contains(where: SlackDraft.isLegacySubject)
                let probe = EmailDraft.parse(rawDraft, linked: linked || slackSource, spaceParagraphs: false)
                let looksLikeExplicitEmail: Bool = {
                    guard !hasLegacySlackSubject, let probe else { return false }
                    if !probe.to.isEmpty { return true }
                    let subject = probe.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                    let toLower = probe.displayTo.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let toLooksLikeSlack = toLower.hasPrefix("#") || toLower.hasPrefix("dm ") || toLower.contains("slack")
                    return !subject.isEmpty && !toLooksLikeSlack
                }()
                let isSlack = hasLegacySlackSubject || (slackSource && !looksLikeExplicitEmail)
                if let email = EmailDraft.parse(rawDraft, linked: linked || isSlack, spaceParagraphs: !isSlack) {
                    result.appendSteps(start[end...])
                    if isSlack {
                        result.slack = SlackDraft(destination: email.displayTo, body: email.body)
                    } else {
                        result.email = email
                    }
                    return result
                }
            }
            if lower.hasPrefix("agent's take:") || lower.hasPrefix("agent’s take:") {
                hasStructuredLabels = true
                readingTake = true
                let value = label.dropFirst("Agent's take:".count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { result.take.append(takePoint(value)) }
            } else if lower.hasPrefix("action:") {
                hasStructuredLabels = true
                readingTake = false
                result.action = String(label.dropFirst("Action:".count)).trimmingCharacters(in: .whitespaces)
            } else if isStepsHeading(line) {
                hasStructuredLabels = true
                readingTake = false
                readingSteps = true
            } else if readingTake && !(slackSource && SlackDraft.startsMessage(line)) {
                result.take.append(takePoint(line))
            } else if slackSource && !hasLaterExplicitEmailHeader && !readingSteps && result.steps.isEmpty && !TaskDetailText.isListLine(line) {
                let draftLines = result.separateSteps(in: lines.dropFirst(index))
                result.slack = SlackDraft.parse(draftLines, destination: "")
                return result
            } else {
                if bodyStart == nil { bodyStart = index }
                result.steps.append(line)
            }
        }
        if let bodyStart, !hasStructuredLabels || linked,
           let email = EmailDraft.parse(lines.dropFirst(bodyStart).joined(separator: "\n"), linked: linked) {
            result.email = email
            result.steps = []
        }
        return result.action.isEmpty && result.take.isEmpty && result.steps.isEmpty && result.email == nil && result.history.isEmpty ? nil : result
    }

    private static func isStepsHeading(_ line: String) -> Bool {
        let heading = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#*:")))
        return heading.lowercased() == "next steps"
    }

    private mutating func separateSteps(in lines: ArraySlice<String>) -> ArraySlice<String> {
        guard let index = lines.firstIndex(where: Self.isStepsHeading) else { return lines }
        appendSteps(lines[index...])
        return lines[..<index]
    }

    private mutating func appendSteps(_ lines: ArraySlice<String>) {
        steps += lines.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func takePoint(_ line: String) -> String {
        let prefix = ["- ", "* ", "• "].first { line.hasPrefix($0) }
        return String(line.dropFirst(prefix?.count ?? 0))
    }
}
