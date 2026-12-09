#if os(macOS)
import Foundation
import SwiftUI

enum V2LiveStepStatusKind: String, Codable, Equatable, Sendable {
    case queued
    case agentWorking
    case done
    case failed
    case needsAnswer
    case stalled

    var label: String {
        switch self {
        case .queued: return "⏳ Waiting for an agent"
        case .agentWorking: return "🤖 Agent is on it"
        case .done: return "✅ Done"
        case .failed: return "❌ Couldn’t finish"
        case .needsAnswer: return "❓ Needs your answer"
        case .stalled: return "⚠️ Not started yet"
        }
    }

    func displayLabel(agentName: String?) -> String {
        if self == .agentWorking, let name = agentName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "🤖 \(V2PlainText.friendlyAgentName(name)) is on it"
        }
        return label
    }

    var symbolName: String {
        switch self {
        case .queued: return "clock"
        case .agentWorking: return "sparkles"
        case .done: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .needsAnswer: return "questionmark.circle.fill"
        case .stalled: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .queued: return V2Theme.textSecondary
        case .agentWorking: return V2Theme.focusBlue
        case .done: return V2Theme.doneGreen
        case .failed: return V2Theme.dangerRed
        case .needsAnswer: return V2Theme.revisionOrange
        case .stalled: return V2Theme.revisionOrange
        }
    }

    static func parse(_ raw: String) -> V2LiveStepStatusKind? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch key {
        case "queued", "waiting", "pending":
            return .queued
        case "agent_working", "working", "in_progress", "running":
            return .agentWorking
        case "done", "completed", "complete", "sent", "resolved", "draft_ready", "ready_for_review", "ready":
            return .done
        case "failed", "error":
            return .failed
        case "needs_answer", "needs_your_answer", "question", "blocked_question":
            return .needsAnswer
        case "stalled", "stuck":
            return .stalled
        default:
            return nil
        }
    }
}

struct V2LiveStepUpdate: Equatable, Sendable {
    let status: V2LiveStepStatusKind
    let note: String?
    let timestampLabel: String?
    var eta: String? = nil
}

enum V2AgentWorkState: Equatable, Sendable {
    case working
    case stalled(queuedTimeLabel: String)
    case notPickedUpYet
    case queued(queuedTimeLabel: String?)
}

struct V2DispatchInfo: Equatable, Sendable {
    let time: String
    let agent: String
    let host: String
}

struct V2AgentQuestionOption: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let isDanger: Bool

    init(label: String, isDanger: Bool) {
        self.id = label.lowercased() + (isDanger ? "-danger" : "")
        self.label = label
        self.isDanger = isDanger
    }
}

struct V2AgentQuestion: Identifiable, Equatable, Sendable {
    let id: String
    let question: String
    let options: [V2AgentQuestionOption]
    let agentName: String?
    let timestampLabel: String?
    let stepIndex: Int?
}

struct V2AnsweredQuestion: Equatable, Sendable {
    let questionID: String
    let answer: String
    let timestampLabel: String?
}

enum V2ConversationEntryKind: Equatable, Sendable {
    case alexDecision(label: String, text: String)
    case agentMessage(agentName: String, text: String)
    case systemRow(text: String)
    case agentQuestion(V2AgentQuestion)
}

struct V2ConversationEntry: Identifiable, Equatable, Sendable {
    let id: String
    let kind: V2ConversationEntryKind
    let timestampLabel: String?
    var isOptimistic: Bool = false
}

struct V2LiveCardStatus: Equatable, Sendable {
    var stepStatuses: [Int: V2LiveStepUpdate] = [:]
    var cardStatuses: [String: V2LiveStepUpdate] = [:]
    var latestDispatch: V2DispatchInfo? = nil
    var questions: [V2AgentQuestion] = []
    var answeredQuestions: [String: V2AnsweredQuestion] = [:]
    var lastApprovedDecisionText: String? = nil
    var lastApprovedTimestamp: String? = nil
    var conversation: [V2ConversationEntry] = []

    static let empty = V2LiveCardStatus()

    var isEmpty: Bool {
        stepStatuses.isEmpty && cardStatuses.isEmpty && latestDispatch == nil && questions.isEmpty && answeredQuestions.isEmpty
    }

    func update(forStep index: Int, cardIDs: [String] = []) -> V2LiveStepUpdate? {
        if let direct = stepStatuses[index] {
            return direct
        }
        for cid in cardIDs {
            if let mapped = cardStatuses[cid.lowercased()] {
                return mapped
            }
        }
        return nil
    }

    /// Evaluates whether the agent is actively working, queued, not picked up yet, or stalled.
    func workState(approvedAt: Date?, now: Date = Date(), thresholdMinutes: Int = 10) -> V2AgentWorkState {
        let allUpdates = Array(stepStatuses.values) + Array(cardStatuses.values)
        if let stalledUpdate = allUpdates.first(where: { $0.status == .stalled }) {
            let queuedLabel = Self.extractQueuedTime(from: stalledUpdate.note)
                ?? latestDispatch?.time
                ?? lastApprovedTimestamp
                ?? approvedAt.map { V2ConnectionsHelper.localShortTime($0) }
                ?? "earlier"
            return .stalled(queuedTimeLabel: queuedLabel)
        }

        let hasActiveAgentStatus = allUpdates.contains {
            $0.status == .agentWorking || $0.status == .done || $0.status == .failed || $0.status == .needsAnswer
        }
        if hasActiveAgentStatus {
            return .working
        }

        if let approvedAt, now.timeIntervalSince(approvedAt) > Double(thresholdMinutes * 60) {
            let label = latestDispatch?.time ?? V2ConnectionsHelper.localShortTime(approvedAt)
            return .stalled(queuedTimeLabel: label)
        }

        if latestDispatch == nil {
            return .notPickedUpYet
        }

        return .queued(queuedTimeLabel: latestDispatch?.time)
    }

    private static func extractQueuedTime(from note: String?) -> String? {
        guard let note, let match = note.firstMatch(of: #/(?i)queued\s+([^)\n]+)/#) else { return nil }
        let val = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }
}

enum V2LiveStatusParser {
    private static let stepStatusLineRegex = #/(?i)^\s*(?:[-*•]\s+)?Step\s+(\d+)\s*:\s*([A-Za-z_ ]+?)(?:\s*\|\s*(.+))?$/#
    private static let cardStatusLineRegex = #/(?i)^\s*(?:[-*•]\s+)?Card\s+(card-[0-9a-f]{10})\s*:\s*([A-Za-z_ ]+?)(?:\s*\|\s*(.+))?$/#
    private static let dispatchedLineRegex = #/(?i)^\s*(?:[-*•]\s+)?Dispatched\s*:\s*(.+?)\s+to\s+(.+?)\s+via\s+(.+)$/#
    private static let questionIDLineRegex = #/(?i)^\s*(?:[-*•]\s+)?Question-ID\s*:\s*(q-[A-Za-z0-9_\-]+)\s*$/#
    private static let answerLineRegex = #/(?i)^\s*(?:[-*•]\s+)?Answer\s*:\s*(.+)$/#
    private static let decisionAnsweredRegex = #/(?i)^\s*(?:[-*•]\s+)?Decision\s*:\s*Answered\s*$/#
    private static let agentQuestionStepRegex = #/(?i)^\s*(?:[-*•]\s+)?Step\s+(\d+)\s*\[\s*agent[_\s-]?question\s*\](?:\s*\([^)]+\))?\s*:\s*(.+)$/#
    private static let dangerSuffixRegex = #/(?i)\s*\(\s*danger\s*\)\s*$/#

    /// Parses `"<question> | Options: <A> (danger) ; <B>"` into the prompt and typed options.
    static func parseAgentQuestionPayload(_ raw: String) -> (question: String, options: [V2AgentQuestionOption]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"\|\s*Options\s*:"#, options: [.regularExpression, .caseInsensitive]) else {
            return (trimmed, [])
        }
        let question = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let optionsRaw = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (question, parseOptionsList(optionsRaw))
    }

    static func parseOptionsList(_ raw: String) -> [V2AgentQuestionOption] {
        // Split on top-level semicolons only (do not split inside parentheses like "(last analysis 19 Jun; most likely match)").
        var parts: [String] = []
        var current = ""
        var parenDepth = 0
        for ch in raw {
            if ch == "(" {
                parenDepth += 1
                current.append(ch)
            } else if ch == ")" {
                parenDepth = max(0, parenDepth - 1)
                current.append(ch)
            } else if ch == ";" && parenDepth == 0 {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty { parts.append(trailing) }

        return parts.map { entry in
            if entry.firstMatch(of: dangerSuffixRegex) != nil {
                let clean = entry.replacing(dangerSuffixRegex, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return V2AgentQuestionOption(label: clean, isDanger: true)
            }
            return V2AgentQuestionOption(label: entry, isDanger: false)
        }
    }

    static func extractNoteAndETA(from rawNote: String?) -> (note: String?, eta: String?) {
        guard let rawNote else { return (nil, nil) }
        let trimmed = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }

        // Split on `|` segments to find `eta: <value>`
        let segments = trimmed.components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var noteParts: [String] = []
        var foundETA: String?

        for seg in segments {
            if let m = seg.wholeMatch(of: #/(?i)^eta\s*:\s*(.+)$/#) {
                foundETA = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let m = seg.firstMatch(of: #/(?i)\(?eta\s*:\s*([^)\n|]+)\)?/#) {
                foundETA = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
                let cleaned = seg.replacing(m.0, with: "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·-")))
                if !cleaned.isEmpty { noteParts.append(cleaned) }
            } else {
                noteParts.append(seg)
            }
        }

        let joined = noteParts.joined(separator: " | ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (joined.isEmpty ? nil : joined, foundETA)
    }

    static func parseStepStatusLine(_ raw: String, timestampLabel: String? = nil) -> (stepIndex: Int, update: V2LiveStepUpdate)? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "")
        guard let match = cleaned.wholeMatch(of: stepStatusLineRegex),
              let stepIdx = Int(match.1),
              let kind = V2LiveStepStatusKind.parse(String(match.2)) else {
            return nil
        }
        let parsed = extractNoteAndETA(from: match.3.map(String.init))
        return (stepIdx, V2LiveStepUpdate(status: kind, note: parsed.note, timestampLabel: timestampLabel, eta: parsed.eta))
    }

    static func parseCardStatusLine(_ raw: String, timestampLabel: String? = nil) -> (cardID: String, update: V2LiveStepUpdate)? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "")
        guard let match = cleaned.wholeMatch(of: cardStatusLineRegex),
              let kind = V2LiveStepStatusKind.parse(String(match.2)) else {
            return nil
        }
        let cardID = String(match.1).lowercased()
        let parsed = extractNoteAndETA(from: match.3.map(String.init))
        return (cardID, V2LiveStepUpdate(status: kind, note: parsed.note, timestampLabel: timestampLabel, eta: parsed.eta))
    }

    static func parseDispatchedLine(_ raw: String) -> V2DispatchInfo? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "")
        guard let match = cleaned.wholeMatch(of: dispatchedLineRegex) else { return nil }
        return V2DispatchInfo(
            time: String(match.1).trimmingCharacters(in: .whitespacesAndNewlines),
            agent: String(match.2).trimmingCharacters(in: .whitespacesAndNewlines),
            host: String(match.3).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    static func parse(fromBlocks blocks: [[String: Any]]) -> V2LiveCardStatus {
        var entries: [(isHeading: Bool, text: String)] = []
        for block in blocks {
            guard let type = block["type"] as? String else { continue }
            guard let content = block[type] as? [String: Any],
                  let richText = content["rich_text"] as? [[String: Any]] else { continue }
            let text = richText.compactMap { $0["plain_text"] as? String }.joined()
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let isHeading = type.hasPrefix("heading_") || trimmed.hasPrefix("#")
            entries.append((isHeading: isHeading, text: trimmed))
        }
        return parse(fromSectionEntries: entries)
    }

    static func parse(fromLines lines: [String]) -> V2LiveCardStatus {
        let entries = lines.map { line -> (isHeading: Bool, text: String) in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return (isHeading: trimmed.hasPrefix("#"), text: trimmed)
        }.filter { !$0.text.isEmpty }
        return parse(fromSectionEntries: entries)
    }

    private enum SectionKind {
        case none
        case stepStatus(timestamp: String?)
        case decision(timestamp: String?)
        case revisionRequest(timestamp: String?)
        case agentQuestion(timestamp: String?)
        case agentMessage(agentName: String, timestamp: String?)
    }

    private static func parse(fromSectionEntries entries: [(isHeading: Bool, text: String)]) -> V2LiveCardStatus {
        var result = V2LiveCardStatus()
        var section: SectionKind = .none

        // Decision section accumulators
        var decisionIsAnswered = false
        var decisionIsApproved = false
        var decisionLabel: String?
        var decisionBodyLines: [String] = []
        var decisionQuestionID: String?
        var decisionAnswer: String?
        var decisionTimestamp: String?
        var decisionDispatchLines: [String] = []

        // Revision request (Alex chat message) accumulators
        var revLines: [String] = []
        var revTimestamp: String?

        // Agent question section accumulators
        var qID: String?
        var qText: String?
        var qOptions: [V2AgentQuestionOption] = []
        var qAgent: String?
        var qStepIndex: Int?
        var qTimestamp: String?

        // Agent message section accumulators
        var msgAgentName: String?
        var msgLines: [String] = []
        var msgTimestamp: String?

        func appendConversation(_ kind: V2ConversationEntryKind, timestamp: String?) {
            result.conversation.append(
                V2ConversationEntry(
                    id: "conv-\(result.conversation.count + 1)",
                    kind: kind,
                    timestampLabel: timestamp
                )
            )
        }

        func flushSection() {
            switch section {
            case .decision:
                if decisionIsAnswered, let qid = decisionQuestionID, let ans = decisionAnswer {
                    result.answeredQuestions[qid] = V2AnsweredQuestion(
                        questionID: qid,
                        answer: ans,
                        timestampLabel: decisionTimestamp
                    )
                }
                if decisionIsApproved {
                    result.lastApprovedTimestamp = decisionTimestamp
                    let joined = decisionBodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty {
                        result.lastApprovedDecisionText = joined
                    }
                }
                let label = decisionLabel ?? (decisionIsAnswered ? "Answered" : (decisionIsApproved ? "Approved" : "Decision"))
                let bodyText: String = {
                    if let ans = decisionAnswer, !ans.isEmpty { return ans }
                    let joined = decisionBodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    return joined
                }()
                if !label.isEmpty || !bodyText.isEmpty {
                    appendConversation(.alexDecision(label: label, text: bodyText), timestamp: decisionTimestamp)
                }
                for disp in decisionDispatchLines {
                    appendConversation(.systemRow(text: disp), timestamp: decisionTimestamp)
                }
            case .revisionRequest:
                let joined = revLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty {
                    appendConversation(.alexDecision(label: "Message", text: joined), timestamp: revTimestamp)
                }
            case .agentQuestion:
                if let text = qText, !text.isEmpty {
                    let finalID = qID ?? "q-step-\(qStepIndex ?? (result.questions.count + 1))"
                    let question = V2AgentQuestion(
                        id: finalID,
                        question: text,
                        options: qOptions,
                        agentName: qAgent,
                        timestampLabel: qTimestamp,
                        stepIndex: qStepIndex
                    )
                    if let existingIdx = result.questions.firstIndex(where: { $0.id == finalID }) {
                        result.questions[existingIdx] = question
                    } else {
                        result.questions.append(question)
                    }
                    appendConversation(.agentQuestion(question), timestamp: qTimestamp)
                }
            case .agentMessage:
                let joined = msgLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty {
                    appendConversation(
                        .agentMessage(agentName: msgAgentName ?? V2OriginAgent.defaultAgentName, text: joined),
                        timestamp: msgTimestamp
                    )
                }
            case .none, .stepStatus:
                break
            }
            decisionIsAnswered = false
            decisionIsApproved = false
            decisionLabel = nil
            decisionBodyLines = []
            decisionQuestionID = nil
            decisionAnswer = nil
            decisionTimestamp = nil
            decisionDispatchLines = []
            revLines = []
            revTimestamp = nil
            qID = nil
            qText = nil
            qOptions = []
            qAgent = nil
            qStepIndex = nil
            qTimestamp = nil
            msgAgentName = nil
            msgLines = []
            msgTimestamp = nil
        }

        for entry in entries {
            if entry.isHeading, let matched = matchLiveHeading(entry.text) {
                flushSection()
                section = matched
                switch matched {
                case let .decision(ts): decisionTimestamp = ts
                case let .revisionRequest(ts): revTimestamp = ts
                case let .agentQuestion(ts): qTimestamp = ts
                case let .agentMessage(agentName, ts):
                    msgAgentName = agentName
                    msgTimestamp = ts
                case .stepStatus, .none: break
                }
                continue
            } else if entry.isHeading {
                flushSection()
                section = .none
                continue
            }

            let lines = entry.text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for line in lines {
                let clean = line.replacingOccurrences(of: "**", with: "")
                switch section {
                case let .stepStatus(ts):
                    if let step = parseStepStatusLine(clean, timestampLabel: ts) {
                        result.stepStatuses[step.stepIndex] = step.update
                        appendConversation(.systemRow(text: clean), timestamp: ts)
                    } else if let card = parseCardStatusLine(clean, timestampLabel: ts) {
                        result.cardStatuses[card.cardID] = card.update
                        appendConversation(.systemRow(text: clean), timestamp: ts)
                    } else if let taskMatch = clean.firstMatch(of: #/(?i)^(?:task|question\s+([A-Za-z0-9_-]+))\s*:\s*([A-Za-z0-9_\- ]+?)(?:\s*\|\s*(.+))?$/#),
                              let statusKind = V2LiveStepStatusKind.parse(String(taskMatch.2)) {
                        let note = taskMatch.3.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                        let update = V2LiveStepUpdate(status: statusKind, note: note?.isEmpty == true ? nil : note, timestampLabel: ts)
                        if let qid = taskMatch.1.map({ String($0).lowercased() }), !qid.isEmpty {
                            result.cardStatuses[qid] = update
                        } else {
                            // Page-level `Task: <status> | <note>` applies to Step 1 if not already overridden
                            result.stepStatuses[1] = update
                        }
                        appendConversation(.systemRow(text: clean), timestamp: ts)
                    } else if parseDispatchedLine(clean) != nil {
                        appendConversation(.systemRow(text: clean), timestamp: ts)
                    }
                case .decision:
                    if let dispatch = parseDispatchedLine(clean) {
                        result.latestDispatch = dispatch
                        decisionDispatchLines.append(clean)
                    } else if clean.lowercased().hasPrefix("dispatched:") {
                        decisionDispatchLines.append(clean)
                    } else if clean.wholeMatch(of: decisionAnsweredRegex) != nil {
                        decisionIsAnswered = true
                        decisionLabel = "Answered"
                    } else if let m = clean.firstMatch(of: #/(?i)^Decision\s*:\s*(.+)$/#) {
                        let rawVal = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
                        decisionLabel = rawVal
                        if rawVal.firstMatch(of: #/(?i)^(?:Approved|Send)\b/#) != nil {
                            decisionIsApproved = true
                        }
                    } else if let m = clean.wholeMatch(of: questionIDLineRegex) {
                        decisionQuestionID = String(m.1)
                    } else if let m = clean.wholeMatch(of: answerLineRegex) {
                        decisionAnswer = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if clean.firstMatch(of: #/(?i)^(?:Route|Decision|Question-ID|Dispatched)\s*:/#) == nil {
                        decisionBodyLines.append(clean)
                    }
                case .revisionRequest:
                    revLines.append(clean)
                case .agentQuestion:
                    if let m = clean.wholeMatch(of: questionIDLineRegex) {
                        qID = String(m.1)
                    } else if let m = clean.wholeMatch(of: #/(?i)^(?:Agent|From)\s*:\s*(.+)$/#) {
                        qAgent = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if let m = clean.wholeMatch(of: #/(?i)^Options\s*:\s*(.+)$/#) {
                        qOptions = parseOptionsList(String(m.1))
                    } else if let m = clean.wholeMatch(of: agentQuestionStepRegex) {
                        qStepIndex = Int(m.1)
                        let parsed = parseAgentQuestionPayload(String(m.2))
                        qText = parsed.question
                        if !parsed.options.isEmpty { qOptions = parsed.options }
                    } else if qText == nil {
                        let stripped = clean.replacingOccurrences(of: #"(?i)^Question\s*:\s*"#, with: "", options: .regularExpression)
                        let parsed = parseAgentQuestionPayload(stripped)
                        qText = parsed.question
                        if !parsed.options.isEmpty { qOptions = parsed.options }
                    }
                case .agentMessage:
                    msgLines.append(clean)
                case .none:
                    if let dispatch = parseDispatchedLine(clean) {
                        result.latestDispatch = dispatch
                        appendConversation(.systemRow(text: clean), timestamp: nil)
                    }
                }
            }
        }

        flushSection()
        return result
    }

    private static func matchLiveHeading(_ raw: String) -> SectionKind? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("#") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()

        let ts: String? = {
            guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"), open < close else {
                return nil
            }
            let inside = String(text[text.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
            return inside.isEmpty ? nil : inside
        }()

        if lower.hasPrefix("agent step status") {
            return .stepStatus(timestamp: ts)
        }
        if lower.hasPrefix("alex decision") {
            return .decision(timestamp: ts)
        }
        if lower.hasPrefix("revision request") {
            return .revisionRequest(timestamp: ts)
        }
        if lower.hasPrefix("agent question") {
            return .agentQuestion(timestamp: ts)
        }
        if let match = text.firstMatch(of: #/(?i)^message\s+from\s+([^(]+?)(?:\s*\(([^)]+)\))?\s*$/#) {
            let rawAgent = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let msgTS = match.2.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            return .agentMessage(agentName: rawAgent.isEmpty ? V2OriginAgent.defaultAgentName : rawAgent, timestamp: msgTS ?? ts)
        }
        return nil
    }

    // MARK: - Self-test

    static func selfTestStatusAndQuestions() -> [String] {
        var failures: [String] = []

        // 1. agent_question options parsing
        let payload = "Void invoice INV-0001-0004 ($1,350) now? | Options: Void now (danger) ; Hold for Sam ; Ask finance"
        let parsedQ = parseAgentQuestionPayload(payload)
        if parsedQ.question != "Void invoice INV-0001-0004 ($1,350) now?" {
            failures.append("agent_question prompt mismatch: '\(parsedQ.question)'")
        }
        if parsedQ.options.count != 3 {
            failures.append("agent_question expected 3 options, got \(parsedQ.options.count)")
        } else {
            if parsedQ.options[0].label != "Void now" || !parsedQ.options[0].isDanger {
                failures.append("agent_question option 0 mismatch: \(parsedQ.options[0])")
            }
            if parsedQ.options[1].label != "Hold for Sam" || parsedQ.options[1].isDanger {
                failures.append("agent_question option 1 mismatch: \(parsedQ.options[1])")
            }
            if parsedQ.options[2].label != "Ask finance" || parsedQ.options[2].isDanger {
                failures.append("agent_question option 2 mismatch: \(parsedQ.options[2])")
            }
        }

        // 2. Status lines, dispatch info, Agent question section, and Answered decision
        let fixtureLines = [
            "## Alex decision (2026-11-23 11:05)",
            "Decision: Approved to send",
            "Route: .taskboard",
            "Dispatched: 11:06 to .taskboard via brain-host",
            "## Agent step status (2026-11-23 11:11)",
            "Step 1: done | Voided in Stripe 11:11",
            "Step 2: agent_working | Drafting reply",
            "Step 3: queued",
            "Card card-62baad0faf: done | Voided 11:10",
            "Card card-4017effd95: needs_answer | Confirm refund amount",
            "## Agent question (2026-11-23 11:12)",
            "Question-ID: q-abc123",
            "Step 4 [agent_question]: Proceed with partial refund? | Options: Refund $500 (danger) ; Keep invoice open",
            "## Alex decision (2026-11-23 11:15)",
            "Decision: Answered",
            "Route: .taskboard",
            "Question-ID: q-abc123",
            "Answer: Keep invoice open"
        ]
        let parsed = parse(fromLines: fixtureLines)
        if parsed.stepStatuses[1]?.status != .done || parsed.stepStatuses[1]?.note != "Voided in Stripe 11:11" {
            failures.append("step 1 status mismatch: \(String(describing: parsed.stepStatuses[1]))")
        }
        if parsed.stepStatuses[2]?.status != .agentWorking {
            failures.append("step 2 status mismatch: \(String(describing: parsed.stepStatuses[2]))")
        }
        if parsed.stepStatuses[3]?.status != .queued {
            failures.append("step 3 status mismatch: \(String(describing: parsed.stepStatuses[3]))")
        }
        if parsed.cardStatuses["card-62baad0faf"]?.status != .done {
            failures.append("card-62baad0faf status mismatch: \(String(describing: parsed.cardStatuses["card-62baad0faf"]))")
        }
        if parsed.cardStatuses["card-4017effd95"]?.status != .needsAnswer {
            failures.append("card-4017effd95 status mismatch: \(String(describing: parsed.cardStatuses["card-4017effd95"]))")
        }
        if parsed.latestDispatch != V2DispatchInfo(time: "11:06", agent: ".taskboard", host: "brain-host") {
            failures.append("dispatch mismatch: \(String(describing: parsed.latestDispatch))")
        }
        if parsed.questions.count != 1 || parsed.questions[0].id != "q-abc123" || parsed.questions[0].options.count != 2 {
            failures.append("agent question section mismatch: \(parsed.questions)")
        }
        if parsed.answeredQuestions["q-abc123"]?.answer != "Keep invoice open" {
            failures.append("answered question mismatch: \(parsed.answeredQuestions)")
        }

        // 3. ETA parsing and stalled detection
        if let etaParsed = parseStepStatusLine("Step 1: working | Drafting reply | eta: 15 min", timestampLabel: "11:20") {
            if etaParsed.update.status != .agentWorking || etaParsed.update.note != "Drafting reply" || etaParsed.update.eta != "15 min" {
                failures.append("ETA parsing mismatch: \(etaParsed.update)")
            }
        } else {
            failures.append("ETA status line failed to parse")
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let approved15MinAgo = now.addingTimeInterval(-15 * 60)
        let emptyStatus = V2LiveCardStatus.empty
        if case .stalled = emptyStatus.workState(approvedAt: approved15MinAgo, now: now) {
            // ok
        } else {
            failures.append("Expected stalled when approved >10 min ago with no agent status, got \(emptyStatus.workState(approvedAt: approved15MinAgo, now: now))")
        }

        if emptyStatus.workState(approvedAt: now.addingTimeInterval(-60), now: now) != .notPickedUpYet {
            failures.append("Expected notPickedUpYet when no dispatch and approved <10 min ago")
        }

        let stalledLineStatus = parse(fromLines: [
            "## Agent step status (2026-11-23 11:25)",
            "Step 1: stalled | Agent hasn't started (queued 11:05)"
        ])
        if case let .stalled(queuedLabel) = stalledLineStatus.workState(approvedAt: now, now: now) {
            if queuedLabel != "11:05" {
                failures.append("Expected stalled queued time '11:05', got '\(queuedLabel)'")
            }
        } else {
            failures.append("Expected stalled state from explicit stalled status line")
        }

        // 4. Conversation parsing order (oldest at top, newest at bottom)
        let convStatus = parse(fromLines: [
            "## Alex decision (2026-11-23 11:05)",
            "Decision: Approved",
            "Go ahead and send",
            "Dispatched: brain_agent at 2026-11-23 11:06",
            "## Agent step status (2026-11-23 11:07)",
            "Step 1: working | Checking Stripe",
            "## Message from TaskBoard Brain (2026-11-23 11:08)",
            "Invoice voided and confirmation ready.",
            "## Agent question (2026-11-23 11:09)",
            "Question: Send confirmation email now? | Options: Yes ; Hold"
        ])
        if convStatus.conversation.count != 5 {
            failures.append("Conversation expected 5 entries in order, got \(convStatus.conversation.count): \(convStatus.conversation)")
        } else {
            if case .alexDecision = convStatus.conversation[0].kind {} else {
                failures.append("Conversation[0] expected alexDecision, got \(convStatus.conversation[0].kind)")
            }
            if case .systemRow = convStatus.conversation[1].kind {} else {
                failures.append("Conversation[1] expected systemRow (Dispatched), got \(convStatus.conversation[1].kind)")
            }
            if case .systemRow = convStatus.conversation[2].kind {} else {
                failures.append("Conversation[2] expected systemRow (Step status), got \(convStatus.conversation[2].kind)")
            }
            if case let .agentMessage(agent, _) = convStatus.conversation[3].kind, agent == "TaskBoard Brain" {} else {
                failures.append("Conversation[3] expected agentMessage from TaskBoard Brain, got \(convStatus.conversation[3].kind)")
            }
            if case .agentQuestion = convStatus.conversation[4].kind {} else {
                failures.append("Conversation[4] expected agentQuestion, got \(convStatus.conversation[4].kind)")
            }
        }

        return failures
    }
}
#endif
