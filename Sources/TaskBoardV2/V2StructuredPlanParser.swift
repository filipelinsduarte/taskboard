#if os(macOS)
import Foundation
import os
import Shared

/// A labeled external link extracted from a task's `Links:` block.
struct V2StructuredLink: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let url: URL?
    let rawDisplay: String
}

/// Splits a non-draft (`.plain`) proposed action into clean, scannable, noise-free sections so TaskBoard
/// never renders internal telemetry, model/routing dumps, duplicate plans, or broken raw Markdown tables:
/// - `steps`: concise, deduplicated concrete work items (with `[agent task]`, `[read]`, `[prep]`, `Other: Approve:` stripped)
/// - `draftMarkdown`: optional structured Markdown brief / article / table following `Draft:`
/// - `proseBlocks`: remaining rich-Markdown paragraphs/tables (cleaned of internal noise)
/// - `embeddedDraft`: optional outbound Email or Slack reply embedded inside a multi-step plan
/// - `links`: parsed clickable references from `Links:` lines
/// - `openQuestions`: extracted caveats / open questions from `Open questions:` lines
/// - `agentNotes`: trailing `Agent notes / sources` provenance tucked cleanly into a disclosure
struct V2StructuredPlan: Equatable, Sendable {
    struct EmbeddedDraft: Equatable, Sendable {
        enum Channel: Equatable, Sendable {
            case email
            case slack
        }

        let channel: Channel
        let introNote: String?
        let toLine: String?
        let ccLine: String?
        let subjectLine: String?
        let slackChannel: String?
        let body: String

        var clipboardText: String {
            channel == .email
                ? EmailDraft.stripLeadingHeaders(from: body)
                : body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    let steps: [String]
    let draftMarkdown: String
    let proseBlocks: [String]
    let embeddedDraft: EmbeddedDraft?
    let links: [V2StructuredLink]
    let openQuestions: [String]
    let agentNotes: String

    var isEmpty: Bool {
        steps.isEmpty
            && draftMarkdown.isEmpty
            && proseBlocks.isEmpty
            && embeddedDraft == nil
            && links.isEmpty
            && openQuestions.isEmpty
    }
}

enum V2StructuredPlanParser {
    private static let greetingRegex = #/(?i)^(?:hey|hi|hello|dear|good\s+(?:morning|afternoon|evening))\b[^.!?\n]{0,45}[,!]?\s*$/#
    private static let signOffRegex = #/(?i)^(?:thanks|thank\s+you|best|cheers|best\s+regards|kind\s+regards|warm\s+regards|regards|talk\s+soon)[,!]?\s*$/#
    private static let replyLeadInRegex = #/(?i)\b(?:approve\s+this\s+(?:reply|email|message|slack(?:\s+dm)?)|send\s+(?:it|this)\s+(?:to|in)|reply\s+in\s+|with\s+this\s+note|draft\s+(?:email|reply|message)\s*:)\b/#
    private static let stepHeaderRegex = #/(?i)^\s*step\s+\d+\s*(?:\[[^\]]+\])?\s*:\s*/#
    private static let bracketStepTagRegex = #/^\s*(?:\[(?:agent\s+task|approve_agent_plan|read|prep|write|draft|research|exec|execute|plan|review|verify|check|send_email|send_slack|stripe_action|other|tool|sync|build|deploy|publish)\]\s*)+/#
    private static let stepNoisePrefixRegex = #/(?i)^(?:other\s*:\s*)?(?:approve\s*:\s*)?/#
    private static let actionHeaderRegex = #/(?i)^\s*(?:\*\*)?action(?:\*\*)?\s*:\s*/#
    private static let agentTakeHeaderRegex = #/(?i)^\s*(?:\*\*)?agent['’]s\s+take(?:\*\*)?\s*:?\s*$/#
    private static let flagsHeaderRegex = #/(?i)^\s*(?:#{1,6}\s*)?(?:flags?\s*/\s*issues?|flags?|issues?)\s*:?\s*$/#
    private static let notesDividerRegex = #/(?i)^\s*(?:---+|\*\*\*+)\s*$/#
    private static let agentNotesHeadingRegex = #/(?i)^\s*(?:\*\*)?agent\s+notes(?:\s*/\s*sources?)?(?:\*\*)?\s*:?\s*$/#

    // Internal telemetry / routing / model / source lines that should NEVER clutter a task card's Suggested Action
    private static let noiseLinePatterns: [NSRegularExpression] = [
        // "Chief of Staff via Claude Opus 5.5 medium is on it" / "<Agent> via <Model> is on it"
        #"(?i)^[^\n]{1,60}\bvia\s+(?:claude|codex|gemini|grok|gpt|opus|sonnet|haiku|local\s+ai|ollama|antigravity)\b.*$"#,
        // "Partnerships Agent is on it (using Claude)"
        #"(?i)^[^\n]{1,60}\bis\s+on\s+it\b(?:\s*\(using\s+[^)]+\))?\s*\.?$"#,
        // "Status: Agent working. The agent does the prep..."
        #"(?i)^status\s*:\s*(?:agent\s+working|working|in\s+progress|queued|pending|dispatched|waiting).*$"#,
        // "Request: vortex"
        #"(?i)^request\s*:\s*.*$"#,
        // "sending reasons: ..." / "routing reasons: ..." / "router reasons: ..."
        #"(?i)^(?:sending|routing|router|dispatch)\s+reasons?\s*:.*$"#,
        // "Chief run: c-b816d97a7e" / "Run: ..." / "Run ID: ..." / "Session: ..."
        #"(?i)^(?:chief\s+run|run(?:\s*id)?|session(?:\s*id)?|route|page[- ]id|card[- ]id|question[- ]id)\s*:\s*.*$"#,
        // "Source: Brain" / "Source: .taskboard" / "Source: Notion" / "Source: Email"
        #"(?i)^source\s*:\s*(?:brain|alex[-_ ]brain|chief(?:\s+of\s+staff)?|grok\s*bot|notion|email|slack|fireflies|manual|taskboard|system)\s*\.?$"#
    ].map { try! NSRegularExpression(pattern: $0) }

    private static let boilerplateActionPatterns: [NSRegularExpression] = [
        #"(?i)^approve\s+to\s+run\s+these(?:\s*\([^)]*\))?\s*:?$"#,
        #"(?i)^approve\s+the\s+steps?\s+below\s*:?$"#,
        #"(?i)^review\s+and\s+approve\s+the\s+(?:steps?|plan)\s+below\s*:?$"#
    ].map { try! NSRegularExpression(pattern: $0) }

    /// Returns true when an `Action:` headline is purely meta-boilerplate ("Approve to run these (each has an approval card):")
    /// rather than a real human summary of the action.
    static func isBoilerplateActionSummary(_ summary: String) -> Bool {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let nsRange = NSRange(location: 0, length: (trimmed as NSString).length)
        return boilerplateActionPatterns.contains { $0.firstMatch(in: trimmed, range: nsRange) != nil }
    }

    static func isInternalTelemetryLine(_ line: String) -> Bool {
        let trimmed = line
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if V2Assignment.isAssignmentLine(trimmed) { return true }
        let lower = trimmed.lowercased()
        if lower == "plan:" || lower == "plan" { return true }
        let nsRange = NSRange(location: 0, length: (trimmed as NSString).length)
        return noiseLinePatterns.contains { $0.firstMatch(in: trimmed, range: nsRange) != nil }
    }

    private static let trailingStepTagRegex = #/(?i)\s*\[(?:agent\s+task|approve_agent_plan|read|prep|write|research|exec)\]\s*$/#

    private struct PlanCacheKey: Hashable {
        let rawText: String
        let stripAgentTake: Bool
        let stripActionSummary: Bool
    }
    private static let parseCache = OSAllocatedUnfairLock(initialState: [PlanCacheKey: V2StructuredPlan]())

    /// Cleans a single step label by stripping internal tags (`[agent task]`, `[read]`, `[prep]`, `Other: Approve:`).
    static func cleanStepText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading "Step N [tag]: "
        text = text.replacing(stepHeaderRegex, with: "")
        // Strip leading "[read] " / "[prep] " / "[agent task] "
        text = text.replacing(bracketStepTagRegex, with: "")
        // Strip leading "Other: Approve: " or "Other: "
        text = text.replacing(stepNoisePrefixRegex, with: "")
        // Strip any trailing redundant "[agent task]"
        text = text.replacing(trailingStepTagRegex, with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parse(
        rawText: String,
        stripAgentTake: Bool = true,
        stripActionSummary: Bool = true
    ) -> V2StructuredPlan {
        let cacheKey: PlanCacheKey? = rawText.utf8.count <= 24_000
            ? PlanCacheKey(rawText: rawText, stripAgentTake: stripAgentTake, stripActionSummary: stripActionSummary)
            : nil
        if let cacheKey, let cached = parseCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        let result = parseUncached(rawText: rawText, stripAgentTake: stripAgentTake, stripActionSummary: stripActionSummary)
        if let cacheKey {
            parseCache.withLock { cache in
                if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
                cache[cacheKey] = result
            }
        }
        return result
    }

    private static func parseUncached(
        rawText: String,
        stripAgentTake: Bool,
        stripActionSummary: Bool
    ) -> V2StructuredPlan {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return V2StructuredPlan(
                steps: [],
                draftMarkdown: "",
                proseBlocks: [],
                embeddedDraft: nil,
                links: [],
                openQuestions: [],
                agentNotes: ""
            )
        }

        // 1. Separate trailing `Agent notes / sources` provenance block cleanly
        let (mainSection, notesSection) = splitAgentNotes(from: normalized)
        let lines = mainSection.components(separatedBy: "\n")

        // 2. Pull out structured trailing sections (`Links:`, `Open questions:`) and `Draft:` rich-Markdown block,
        //    while stripping already-displayed sections (Agent's take, Action:, Flags) and internal telemetry noise.
        var planLines: [String] = []
        var explicitStepLines: [String] = []
        var draftLines: [String] = []
        var linkLines: [String] = []
        var openQuestionLines: [String] = []

        var skippingTake = false
        var skippingFlags = false
        var inDraftSection = false
        var inLinksSection = false
        var inQuestionsSection = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let unbolded = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = unbolded.lowercased()

            // Detect top-level `Links:` / `Open questions:` sections (can appear after Draft:)
            if lower.hasPrefix("links:") {
                inDraftSection = false
                inQuestionsSection = false
                inLinksSection = true
                skippingTake = false
                skippingFlags = false
                let rest = String(unbolded.dropFirst("links:".count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { linkLines.append(rest) }
                continue
            }

            if lower.hasPrefix("open questions:") || lower.hasPrefix("open question:") {
                inDraftSection = false
                inLinksSection = false
                inQuestionsSection = true
                skippingTake = false
                skippingFlags = false
                let prefixLen = lower.hasPrefix("open questions:") ? "open questions:".count : "open question:".count
                let rest = String(unbolded.dropFirst(prefixLen)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { openQuestionLines.append(rest) }
                continue
            }

            // Always drop internal telemetry lines (Chief run, sending reasons, Source: Brain, model assignment, etc.)
            if !inDraftSection && isInternalTelemetryLine(trimmed) {
                continue
            }
            if inDraftSection && (lower.hasPrefix("source: brain") || lower.hasPrefix("chief run:") || lower.hasPrefix("sending reasons:")) {
                inDraftSection = false
                continue
            }

            if inLinksSection {
                if trimmed.isEmpty {
                    inLinksSection = false
                    continue
                }
                if trimmed.hasPrefix("#") || lower.hasPrefix("draft:") || lower.hasPrefix("action:") {
                    inLinksSection = false
                } else {
                    linkLines.append(trimmed)
                    continue
                }
            }

            if inQuestionsSection {
                if trimmed.isEmpty {
                    inQuestionsSection = false
                    continue
                }
                if trimmed.hasPrefix("#") || lower.hasPrefix("draft:") || lower.hasPrefix("action:") {
                    inQuestionsSection = false
                } else {
                    openQuestionLines.append(trimmed)
                    continue
                }
            }

            // Detect `Draft:` rich-Markdown deliverable section
            if !inDraftSection && (lower == "draft:" || lower.hasPrefix("draft:")) {
                inDraftSection = true
                skippingTake = false
                skippingFlags = false
                let rest = String(unbolded.dropFirst("draft:".count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { draftLines.append(rest) }
                continue
            }

            if inDraftSection {
                draftLines.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                if skippingFlags { skippingFlags = false }
                if skippingTake { skippingTake = false }
                planLines.append("")
                continue
            }

            if stripAgentTake && trimmed.wholeMatch(of: agentTakeHeaderRegex) != nil {
                skippingTake = true
                continue
            }

            if trimmed.wholeMatch(of: flagsHeaderRegex) != nil {
                skippingFlags = true
                continue
            }

            if skippingFlags {
                if trimmed.hasPrefix("-") || trimmed.hasPrefix("•") || trimmed.hasPrefix("*") {
                    continue
                }
                skippingFlags = false
            }

            if skippingTake {
                if trimmed.firstMatch(of: actionHeaderRegex) != nil
                    || trimmed.firstMatch(of: stepHeaderRegex) != nil
                    || trimmed.hasPrefix("To:")
                    || trimmed.hasPrefix("Subject:")
                    || trimmed.wholeMatch(of: greetingRegex) != nil {
                    skippingTake = false
                } else if trimmed.hasPrefix("•") || trimmed.hasPrefix("-") || trimmed.hasPrefix("*") {
                    continue
                } else {
                    skippingTake = false
                }
            }

            if trimmed.firstMatch(of: actionHeaderRegex) != nil {
                let actionVal = unbolded.replacing(actionHeaderRegex, with: "").trimmingCharacters(in: .whitespaces)
                if stripActionSummary || isBoilerplateActionSummary(actionVal) {
                    continue
                }
                planLines.append(actionVal)
                continue
            }

            if trimmed.firstMatch(of: stepHeaderRegex) != nil {
                let cleanedStep = cleanStepText(trimmed)
                if !cleanedStep.isEmpty {
                    explicitStepLines.append(cleanedStep)
                    planLines.append("__STEP_HEADER__" + cleanedStep)
                }
                continue
            }

            planLines.append(rawLine)
        }

        // Remove redundant __STEP_HEADER__ lines ONLY when child bullets exist AND there's just 1 wrapper step
        // (like Vela Goods's single `Step 1 [approve_agent_plan]: ...` followed by `- Replace...` bullets).
        // When there are multiple Step 1 / Step 2 lines (like Vortex), keep them as clean deduplicated steps!
        let hasBulletItems = planLines.contains { line in
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.hasPrefix("- ") || t.hasPrefix("• ") || t.hasPrefix("* ")
        }
        let hasNumberedPlanItems = planLines.contains { line in
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) != nil
        }

        let cleanedLines: [String] = planLines.compactMap { line in
            if line.hasPrefix("__STEP_HEADER__") {
                let text = String(line.dropFirst("__STEP_HEADER__".count))
                // If Vela Goods-style single step header with child bullets, skip duplicate wrapper header
                if explicitStepLines.count == 1 && hasBulletItems && stripActionSummary {
                    return nil
                }
                // Otherwise convert directly into a clean bullet step so it participates in deduplication!
                return "- " + text
            }
            return line
        }

        // 3. Detect embedded outbound draft (e.g. `Hey Chris, ... Thanks, Alex`)
        var draftStartIndex: Int?
        var draftEndIndex: Int?
        for (idx, line) in cleanedLines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.wholeMatch(of: greetingRegex) != nil {
                let remaining = cleanedLines[(idx + 1)...].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if !remaining.isEmpty {
                    draftStartIndex = idx
                    var endIdx = cleanedLines.count - 1
                    var sawSignOff = false
                    for j in (idx + 1)..<cleanedLines.count {
                        let jt = cleanedLines[j].trimmingCharacters(in: .whitespacesAndNewlines)
                        if jt.isEmpty { continue }
                        if sawSignOff {
                            if jt.count <= 24 && !jt.hasPrefix("-") && !jt.hasPrefix("•") {
                                endIdx = j
                            }
                            break
                        }
                        if jt.wholeMatch(of: signOffRegex) != nil {
                            sawSignOff = true
                            endIdx = j
                            continue
                        }
                        if jt.hasPrefix("- ") || jt.hasPrefix("• ") || jt.wholeMatch(of: notesDividerRegex) != nil {
                            endIdx = j - 1
                            break
                        }
                    }
                    draftEndIndex = endIdx
                    break
                }
            }
        }

        var embeddedDraft: V2StructuredPlan.EmbeddedDraft?
        var nonDraftLines = cleanedLines

        if let start = draftStartIndex, let end = draftEndIndex, start <= end {
            var leadInIndex: Int?
            var leadInText: String?
            for back in stride(from: start - 1, through: max(0, start - 3), by: -1) {
                let bt = cleanedLines[back].trimmingCharacters(in: .whitespacesAndNewlines)
                if bt.isEmpty { continue }
                if bt.firstMatch(of: replyLeadInRegex) != nil || bt.hasSuffix(":") {
                    leadInIndex = back
                    leadInText = bt.replacingOccurrences(of: #"^[-*•]\s+"#, with: "", options: .regularExpression)
                }
                break
            }

            let rawBodyLines = Array(cleanedLines[start...end])
            let formattedBody = formatEmbeddedDraftBody(rawBodyLines)
            if !formattedBody.isEmpty {
                embeddedDraft = buildEmbeddedDraft(leadIn: leadInText, body: formattedBody)
                var kept: [String] = []
                for (i, l) in cleanedLines.enumerated() {
                    if i >= start && i <= end { continue }
                    if let leadInIndex, i == leadInIndex {
                        if let cleanedStep = trimLeadInToCondition(leadInText ?? "") {
                            kept.append("- " + cleanedStep)
                        }
                        continue
                    }
                    kept.append(l)
                }
                nonDraftLines = kept
            }
        }

        // 4. Separate checklist/numbered items into deduplicated `steps`, keeping rich Markdown tables/headings intact in `proseBlocks`
        var steps: [String] = []
        var seenStepKeys = Set<String>()
        var proseBlocks: [String] = []
        var curProse: [String] = []

        func appendStepIfUnique(_ rawItem: String) {
            let clean = cleanStepText(rawItem)
            guard !clean.isEmpty else { return }
            let normKey = clean
                .lowercased()
                .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !normKey.isEmpty, seenStepKeys.insert(normKey).inserted else { return }
            steps.append(clean)
        }

        func flushProse() {
            let joined = curProse.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { proseBlocks.append(joined) }
            curProse = []
        }

        let containsInlineRichMarkdown = nonDraftLines.contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("# ") || t.hasPrefix("## ") || t.wholeMatch(of: #/^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*$/#) != nil
        }

        if containsInlineRichMarkdown && !hasNumberedPlanItems {
            // Preserve the whole rich-Markdown block structure (headings + tables + bullets together)
            let joined = nonDraftLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                proseBlocks.append(joined)
            }
        } else {
            for rawLine in nonDraftLines {
                let t = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty {
                    flushProse()
                    continue
                }
                if t.wholeMatch(of: notesDividerRegex) != nil {
                    flushProse()
                    continue
                }
                if t.hasPrefix("- ") || t.hasPrefix("• ") || t.hasPrefix("* ") {
                    flushProse()
                    let itemText = String(t.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    appendStepIfUnique(itemText)
                } else if let m = t.firstMatch(of: #/^\d+[.)]\s+(.+)$/#) {
                    flushProse()
                    let itemText = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
                    appendStepIfUnique(itemText)
                } else {
                    curProse.append(rawLine)
                }
            }
            flushProse()
        }

        let cleanDraftMarkdown = draftLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedLinks = parseLinksSection(linkLines)
        let parsedQuestions = parseOpenQuestions(openQuestionLines)

        return V2StructuredPlan(
            steps: steps,
            draftMarkdown: cleanDraftMarkdown,
            proseBlocks: proseBlocks,
            embeddedDraft: embeddedDraft,
            links: parsedLinks,
            openQuestions: parsedQuestions,
            agentNotes: notesSection
        )
    }

    // MARK: - Links & Open Questions Parsers

    private static func parseLinksSection(_ lines: [String]) -> [V2StructuredLink] {
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return [] }

        // Split on newlines OR ` · ` separators
        var rawEntries: [String] = []
        for line in joined.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[-*•]\s+"#, with: "", options: .regularExpression)
            if trimmed.contains(" · ") {
                rawEntries.append(contentsOf: trimmed.components(separatedBy: " · "))
            } else if !trimmed.isEmpty {
                rawEntries.append(trimmed)
            }
        }

        var results: [V2StructuredLink] = []
        var seen = Set<String>()
        let urlCandidateRegex = #/(?:https?:\/\/[^\s,)]+|(?:[a-zA-Z0-9-]+\.)+(?:com|ai|io|org|co|net|dev|app)(?:\/[^\s,)]*)?)/#

        for entry in rawEntries {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let match = trimmed.firstMatch(of: urlCandidateRegex) else { continue }
            let matchedStr = String(match.0).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)"))
            let isTruncated = matchedStr.hasSuffix("…") || matchedStr.hasSuffix("...")
            let usableURLString: String = {
                var s = matchedStr
                if isTruncated {
                    // Fall back to clean root domain when URL was truncated with ellipsis
                    if let slash = s.firstIndex(of: "/"), !s.hasPrefix("http") {
                        s = String(s[..<slash])
                    } else if let schemeEnd = s.range(of: "://")?.upperBound,
                              let slash = s[schemeEnd...].firstIndex(of: "/") {
                        s = String(s[..<slash])
                    }
                }
                return s.hasPrefix("http://") || s.hasPrefix("https://") ? s : "https://\(s)"
            }()

            let labelPart = trimmed[..<match.range.lowerBound]
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-–—")))
            let finalLabel = labelPart.isEmpty ? matchedStr : labelPart
            let dedupKey = finalLabel.lowercased() + "|" + matchedStr.lowercased()
            guard seen.insert(dedupKey).inserted else { continue }

            results.append(V2StructuredLink(
                id: dedupKey,
                label: finalLabel,
                url: TodoItem.webURL(usableURLString),
                rawDisplay: matchedStr
            ))
        }

        return results
    }

    private static func parseOpenQuestions(_ lines: [String]) -> [String] {
        var out: [String] = []
        for raw in lines {
            let trimmed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[-*•]\s+"#, with: "", options: .regularExpression)
            if !trimmed.isEmpty {
                out.append(trimmed)
            }
        }
        return out
    }

    private static func splitAgentNotes(from text: String) -> (main: String, notes: String) {
        let lines = text.components(separatedBy: "\n")
        for (idx, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.wholeMatch(of: agentNotesHeadingRegex) != nil {
                let cutStart = (idx > 0 && lines[idx - 1].trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: notesDividerRegex) != nil)
                    ? idx - 1
                    : idx
                let main = lines[..<cutStart].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                let notes = lines[(idx + 1)...]
                    .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: notesDividerRegex) == nil }
                    .joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (main, notes)
            }
        }
        return (text, "")
    }

    private static func formatEmbeddedDraftBody(_ lines: [String]) -> String {
        let trimmedLines = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !trimmedLines.isEmpty else { return "" }
        var out: [String] = []
        for (i, line) in trimmedLines.enumerated() {
            if i > 0 {
                let prev = trimmedLines[i - 1]
                let prevWasGreeting = (i == 1 && prev.wholeMatch(of: greetingRegex) != nil)
                let isSignOff = line.wholeMatch(of: signOffRegex) != nil
                let prevWasSignOff = prev.wholeMatch(of: signOffRegex) != nil
                if prevWasGreeting || isSignOff || (!prevWasSignOff && prev.hasSuffix(".") || prev.hasSuffix("?") || prev.hasSuffix("!")) {
                    if !prevWasSignOff {
                        out.append("")
                    }
                }
            }
            out.append(line)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildEmbeddedDraft(leadIn: String?, body: String) -> V2StructuredPlan.EmbeddedDraft {
        let lead = (leadIn ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let low = lead.lowercased()
        let isSlack = low.contains("slack") || lead.firstMatch(of: #/#[A-Za-z0-9_\-]+/#) != nil

        if isSlack {
            let ch = lead.firstMatch(of: #/(#[A-Za-z0-9_\-]+)/#).map { String($0.1) }
                ?? lead.firstMatch(of: #/(?i)\bDM\s+to\s+([A-Z][A-Za-z'’\-]+(?:\s+[A-Z][A-Za-z'’\-]+)?)/#).map { "DM with \(String($0.1))" }
            return V2StructuredPlan.EmbeddedDraft(
                channel: .slack,
                introNote: lead.isEmpty ? nil : lead,
                toLine: nil,
                ccLine: nil,
                subjectLine: nil,
                slackChannel: ch,
                body: body
            )
        }

        let emailAddr = V2DraftParser.extractEmails(in: lead).first
        var toLine: String?
        if let emailAddr {
            if let nameMatch = lead.firstMatch(of: #/(?i)\bto\s+([A-Z][A-Za-z'’\-]+(?:\s+[A-Z][A-Za-z'’\-]+)?)\s+/#) {
                toLine = "\(String(nameMatch.1)) <\(emailAddr)>"
            } else {
                toLine = emailAddr
            }
        } else if let nameMatch = lead.firstMatch(of: #/(?i)\bto\s+([A-Z][A-Za-z'’\-]+(?:\s+[A-Z][A-Za-z'’\-]+)?)/#) {
            toLine = String(nameMatch.1)
        }

        var ccLine: String?
        if let ccMatch = lead.firstMatch(of: #/(?i)\b(?:keeping|cc(?:ing)?)\s+([A-Z][A-Za-z'’\-]+(?:\s+[A-Z][A-Za-z'’\-]+)?)\s+on\s+cc\b/#) {
            ccLine = String(ccMatch.1)
        }

        var subjectLine: String?
        if let subjMatch = lead.firstMatch(of: #/(?i)\bin\s+(?:["“]([^"”]{2,80})["”]|(Re:\s*[^,.;\n]{2,60}?)(?:\s+to\s+|\s*$))/#) {
            let s = (subjMatch.1.map(String.init) ?? subjMatch.2.map(String.init) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { subjectLine = s }
        }

        return V2StructuredPlan.EmbeddedDraft(
            channel: .email,
            introNote: lead.isEmpty ? nil : lead,
            toLine: toLine,
            ccLine: ccLine,
            subjectLine: subjectLine,
            slackChannel: nil,
            body: body
        )
    }

    private static func trimLeadInToCondition(_ lead: String) -> String? {
        if let m = lead.firstMatch(of: #/(?i)^((?:once|after|when|if)\s+[^,]{5,90}),\s*(?:approve|send|reply)/#) {
            return "\(String(m.1)), send the message below."
        }
        return nil
    }

    // MARK: - Self-Test

    static func selfTestCleanPlans() -> [String] {
        var failures: [String] = []

        // 1. Vortex telemetry & duplicate plan fixture
        let vortexRaw = """
        Chief of Staff via Claude Opus 5.5 medium is on it
        Status: Agent working. The agent does the prep and comes back with drafts for your review. Nothing is sent without you.
        Step 1 [agent task]: Gather context and review requirements for: Vortex
        Step 2 [agent task]: Prepare draft deliverable (research) for Your review
        Request: vortex
        Plan:
        1. [read] Gather context and review requirements for: Vortex
        2. [prep] Prepare draft deliverable (research) for Your review
        sending reasons: agent match (Chief of Staff): fallback: default orchestrator; skipped gemini: unhealthy
        Chief run: c-b816d97a7e
        Source: Brain
        Source: Brain
        """
        let vortex = parse(rawText: vortexRaw, stripAgentTake: true, stripActionSummary: true)
        if vortex.steps.count != 2 {
            failures.append("Vortex expected 2 deduplicated steps, got \(vortex.steps)")
        }
        if vortex.steps.first != "Gather context and review requirements for: Vortex" {
            failures.append("Vortex step 1 mismatch: \(vortex.steps)")
        }
        if !vortex.proseBlocks.isEmpty || !vortex.draftMarkdown.isEmpty {
            failures.append("Vortex leaked noise into prose/draft: prose=\(vortex.proseBlocks) draft=\(vortex.draftMarkdown)")
        }

        // 2. Proactive Distribution fixture with table, Draft:, Links:, Open questions:
        let distRaw = """
        Agent's take:
        • Best play today: a new example.com guide.
        • Why: 14 searches showed 1,580 impressions for 0 clicks.
        Action: Approve to run these (each has an approval card):
        Step 1 [agent task]: Other: Approve: Hand Perplexity tracking guide to the blog pipeline as an unpublished Sanity draft
        Draft:
        # Distribution play: "How to Track Brand Mentions in Perplexity"

        ## Why this, why now

        Signal | Evidence
        ---|---
        Unanswered how-to demand | 14 searches showed **0 clicks**.
        Open slot | Nothing booked after 23 Nov.

        Links: Perplexity tracker page: example.com/ai-models/perplexity-tracker · Search Console: search.google.com/search-console
        Open questions: A fresh Search Console pull before publishing would confirm the gap is still open.
        """
        let dist = parse(rawText: distRaw, stripAgentTake: true, stripActionSummary: true)
        if dist.steps != ["Hand Perplexity tracking guide to the blog pipeline as an unpublished Sanity draft"] {
            failures.append("Distribution step cleanup mismatch: \(dist.steps)")
        }
        if !dist.draftMarkdown.contains("Signal | Evidence") {
            failures.append("Distribution draftMarkdown missing table: \(dist.draftMarkdown)")
        }
        let blocks = V2RichMarkdownParser.parse(dist.draftMarkdown)
        let foundTable = blocks.contains { if case .table = $0 { return true }; return false }
        if !foundTable {
            failures.append("Distribution draftMarkdown did not produce a real .table block: \(blocks)")
        }
        if dist.links.count != 2 {
            failures.append("Distribution expected 2 links, got \(dist.links)")
        }
        if dist.openQuestions.count != 1 {
            failures.append("Distribution expected 1 open question, got \(dist.openQuestions)")
        }

        return failures
    }
}
#endif
