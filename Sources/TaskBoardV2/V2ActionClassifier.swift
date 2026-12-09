#if os(macOS)
import Foundation
import Shared

enum V2ActionStepType: String, Codable, Equatable, Sendable, CaseIterable {
    case sendEmail
    case sendSlack
    case stripeAction
    case approveAgentPlan
    case replyDraftOnly
    case decision
    case agentQuestion
    case markDone
    case archive
    case hold

    var label: String {
        switch self {
        case .sendEmail: return "✉️ Email"
        case .sendSlack: return "💬 Slack"
        case .stripeAction: return "💳 Billing"
        case .approveAgentPlan: return "🤖 Agent task"
        case .replyDraftOnly: return "📝 Draft only"
        case .decision: return "❓ Question"
        case .agentQuestion: return "❓ Question"
        case .markDone: return "✅ Finish task"
        case .archive: return "📦 Archive"
        case .hold: return "⏳ Hold"
        }
    }

    var symbolName: String {
        switch self {
        case .sendEmail: return "envelope.fill"
        case .sendSlack: return "bubble.left.and.bubble.right.fill"
        case .stripeAction: return "creditcard.fill"
        case .approveAgentPlan: return "sparkles"
        case .replyDraftOnly: return "doc.text"
        case .decision, .agentQuestion: return "questionmark.circle.fill"
        case .markDone: return "checkmark.circle.fill"
        case .archive: return "archivebox.fill"
        case .hold: return "clock"
        }
    }

    var isActionable: Bool {
        true
    }

    static func parseFlexible(_ raw: String) -> V2ActionStepType? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch key {
        case "sendemail", "send_email", "email", "mail":
            return .sendEmail
        case "sendslack", "send_slack", "slack":
            return .sendSlack
        case "stripeaction", "stripe_action", "stripe", "billing", "invoice", "refund":
            return .stripeAction
        case "approveagentplan", "approve_agent_plan", "agent_plan", "agent", "plan", "research", "prep", "work":
            return .approveAgentPlan
        case "replydraftonly", "reply_draft_only", "draft_only", "draft":
            return .replyDraftOnly
        case "decision", "question", "ask":
            return .decision
        case "agent_question", "agentquestion":
            return .agentQuestion
        case "markdone", "mark_done", "done", "close":
            return .markDone
        case "archive", "mark_archive", "markarchive":
            return .archive
        case "hold", "snooze", "wait", "schedule":
            return .hold
        default:
            return nil
        }
    }
}

enum V2ActionStepState: String, Codable, Equatable, Sendable {
    case proposed
    case approved
    case inProgress
    case done
    case failed

    var label: String {
        switch self {
        case .proposed: return "Ready to review"
        case .approved: return "Approved"
        case .inProgress: return "In progress"
        case .done: return "✅ Done"
        case .failed: return "❌ Couldn’t finish"
        }
    }

    static func parseFlexible(_ raw: String?) -> V2ActionStepState? {
        guard let raw else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch key {
        case "proposed", "pending", "ready", "needs_review": return .proposed
        case "approved": return .approved
        case "in_progress", "inprogress", "working", "running": return .inProgress
        case "done", "completed", "sent": return .done
        case "failed", "error": return .failed
        default: return nil
        }
    }
}

enum V2StripeOperation: String, Codable, Equatable, Sendable {
    case voidInvoice
    case refund
    case stopBilling
    case other

    var primaryButtonTitle: String {
        switch self {
        case .voidInvoice: return "Approve void in Stripe"
        case .refund: return "Approve refund in Stripe"
        case .stopBilling: return "Approve stopping billing in Stripe"
        case .other: return "Approve Stripe change"
        }
    }
}

struct V2StripeDetails: Equatable, Sendable {
    var operation: V2StripeOperation
    var invoiceIDs: [String]
    var subscriptionIDs: [String]
    var amounts: [String]

    var allIdentifiers: [String] {
        invoiceIDs + subscriptionIDs
    }

    var summaryLine: String {
        var parts: [String] = []
        if !invoiceIDs.isEmpty {
            parts.append("Invoice: " + invoiceIDs.joined(separator: ", "))
        }
        if !subscriptionIDs.isEmpty {
            parts.append("Subscription: " + subscriptionIDs.joined(separator: ", "))
        }
        if !amounts.isEmpty {
            parts.append("Amount: " + amounts.joined(separator: ", "))
        }
        return parts.joined(separator: " | ")
    }
}

struct V2CardFlag: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let fixStepIndex: Int?
}

enum V2FlagParser {
    private static let flagSectionHeadingRegex = #/(?i)^(?:#{1,6}\s*)?(?:flags?\s*/\s*issues?|flags?|issues?)\s*:?\s*$/#
    private static let inlineFlagLineRegex = #/(?i)^\s*(?:[-*•]\s+)?(?:\*\*)?flag(?:\*\*)?\s*:\s*(.+)$/#
    private static let seeStepRegex = #/(?i)\bsee\s+step\s+(\d+)\b/#

    static func parse(from text: String) -> [V2CardFlag] {
        let lines = text.components(separatedBy: .newlines)
        var results: [V2CardFlag] = []
        var seen: Set<String> = []
        var inFlagSection = false

        func appendFlag(_ raw: String) {
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned = cleaned.replacingOccurrences(of: #"^[-*•]\s+"#, with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            let key = cleaned.lowercased()
            guard !seen.contains(key) else { return }
            seen.insert(key)
            let stepIdx: Int? = cleaned.firstMatch(of: seeStepRegex).flatMap { Int(String($0.1)) }
            results.append(V2CardFlag(id: "flag-\(results.count + 1)", text: cleaned, fixStepIndex: stepIdx))
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if inFlagSection { inFlagSection = false }
                continue
            }

            let noBold = trimmed.replacingOccurrences(of: "**", with: "")
            if noBold.wholeMatch(of: flagSectionHeadingRegex) != nil {
                inFlagSection = true
                continue
            }

            if trimmed.hasPrefix("#") {
                inFlagSection = false
                continue
            }

            if let match = noBold.wholeMatch(of: inlineFlagLineRegex) {
                appendFlag(String(match.1))
                continue
            }

            if inFlagSection {
                // Stop if we hit a new key-value header like `Action:` or `Step 1 [..]:`
                if noBold.firstMatch(of: #/(?i)^(?:action|to|from|subject|step\s+\d+|channel|workspace)\s*(?:\[[^\]]+\])?\s*:/#) != nil {
                    inFlagSection = false
                    continue
                }
                appendFlag(trimmed)
            }
        }

        return results
    }

    /// Classifies whether a parsed flag line is a true send/action blocker vs an informational note.
    /// Blockers: unresolved placeholders, missing required recipient/destination, channel mismatch/unclear,
    /// Stripe action without id/amount, draft containing notes.
    /// Non-blockers (ignored from the top amber box and moved to Agent notes / sources):
    /// missing Thread header, deadline wording / no deadline, pricing / "priced", and other informational notes.
    static func isBlockerFlag(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }

        // Always hide informational noise about missing Thread header, deadlines, or pricing.
        if lower.contains("thread header")
            || lower.contains("missing thread")
            || lower.contains("no thread header")
            || lower.contains("deadline")
            || lower.contains("pricing")
            || lower.contains("priced") {
            return false
        }

        // 1. Unresolved placeholders
        if lower.contains("placeholder")
            || lower.contains("unresolved")
            || lower.contains("fill in")
            || lower.contains("tbd")
            || lower.contains("{{")
            || lower.range(of: #"\[[a-z0-9 _-]{2,}\]"#, options: .regularExpression) != nil {
            return true
        }

        // 2. Missing required recipient / destination (no To, no resolved thread, no channel)
        if lower.contains("no to")
            || lower.contains("missing to")
            || lower.contains("missing recipient")
            || lower.contains("missing reply recipient")
            || lower.contains("no recipient")
            || lower.contains("unknown recipient")
            || lower.contains("no email")
            || lower.contains("missing email")
            || lower.contains("no address")
            || lower.contains("missing address")
            || lower.contains("no resolved thread")
            || lower.contains("unresolved thread")
            || lower.contains("no channel")
            || lower.contains("missing channel")
            || lower.contains("no destination")
            || lower.contains("missing destination") {
            return true
        }

        // 3. Channel mismatch / unclear
        if lower.contains("channel mismatch")
            || lower.contains("channel unclear")
            || lower.contains("unclear channel")
            || lower.contains("wrong channel")
            || lower.contains("which channel")
            || lower.contains("email or slack")
            || lower.contains("slack or email") {
            return true
        }

        // 4. Stripe action without id/amount
        if (lower.contains("stripe") || lower.contains("invoice") || lower.contains("subscription") || lower.contains("refund"))
            && (lower.contains("without") || lower.contains("missing") || lower.contains("no id") || lower.contains("no amount")) {
            return true
        }

        // 5. Draft containing notes
        if lower.contains("draft contain")
            || lower.contains("notes in draft")
            || lower.contains("draft has notes")
            || lower.contains("draft had notes")
            || lower.contains("reviewer note")
            || lower.contains("prepared by") {
            return true
        }

        return false
    }

    static func partitionBlockers(_ flags: [V2CardFlag]) -> (blockers: [V2CardFlag], informational: [V2CardFlag]) {
        var blockers: [V2CardFlag] = []
        var informational: [V2CardFlag] = []
        for flag in flags {
            if isBlockerFlag(flag.text) {
                blockers.append(flag)
            } else {
                informational.append(flag)
            }
        }
        return (blockers, informational)
    }
}

struct V2ActionStep: Identifiable, Equatable, Sendable {
    let id: String
    let index: Int
    let type: V2ActionStepType
    let title: String
    let detail: String
    let target: String?
    var state: V2ActionStepState
    var stripeDetails: V2StripeDetails? = nil
    var holdUntil: String? = nil
    var isReady: Bool = false
    var dependsOnSteps: [Int] = []
    var dependsOnCardIDs: [String] = []
    var questionID: String? = nil
    var questionOptions: [V2AgentQuestionOption] = []
    var isProposal: Bool = false

    var hasDependencies: Bool {
        !dependsOnSteps.isEmpty || !dependsOnCardIDs.isEmpty
    }

    var dependencyCaption: String? {
        var parts: [String] = []
        if !dependsOnSteps.isEmpty {
            let list = dependsOnSteps.map(String.init).joined(separator: ", ")
            parts.append("After step \(list)")
        }
        if !dependsOnCardIDs.isEmpty {
            parts.append(dependsOnCardIDs.count == 1 ? "Waiting on another task first" : "Waiting on \(dependsOnCardIDs.count) other tasks first")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Returns a human-readable reason why this step's own button is disabled, or `nil` if unblocked.
    func blockedReason(allSteps: [V2ActionStep], liveStatus: V2LiveCardStatus = .empty) -> String? {
        for cid in dependsOnCardIDs {
            if liveStatus.cardStatuses[cid.lowercased()]?.status != .done {
                return "Finish the earlier tasks first"
            }
        }
        for prereq in dependsOnSteps {
            guard let targetStep = allSteps.first(where: { $0.index == prereq }) else {
                return "Approve the earlier steps first"
            }
            if let live = liveStatus.update(forStep: targetStep.index, cardIDs: targetStep.dependsOnCardIDs) {
                if live.status == .done { continue }
            }
            if targetStep.type == .agentQuestion {
                let qid = targetStep.questionID ?? "q-step-\(targetStep.index)"
                if liveStatus.answeredQuestions[qid] != nil { continue }
                return "Answer the question first"
            }
            if targetStep.state != .approved && targetStep.state != .done {
                return "Approve the earlier steps first"
            }
        }
        return nil
    }

    func effectDescription(agentName: String) -> String {
        let friendlyAgent = V2PlainText.friendlyAgentName(agentName)
        let cleanTitle = V2PlainText.humanize(title, agentName: friendlyAgent)
        switch type {
        case .stripeAction:
            let ids = stripeDetails?.allIdentifiers.joined(separator: ", ") ?? ""
            let amt = stripeDetails?.amounts.first.map { " (\($0))" } ?? ""
            if !ids.isEmpty {
                switch stripeDetails?.operation ?? .other {
                case .voidInvoice:
                    return "\(friendlyAgent) voids invoice \(ids)\(amt) in Stripe"
                case .refund:
                    return "\(friendlyAgent) issues a refund for \(ids)\(amt) in Stripe"
                case .stopBilling:
                    return "\(friendlyAgent) stops billing (\(ids)\(amt)) in Stripe"
                case .other:
                    return "\(friendlyAgent) updates \(ids)\(amt) in Stripe"
                }
            }
            return "\(friendlyAgent) updates Stripe: \(cleanTitle)"
        case .sendEmail:
            if let target, !target.isEmpty {
                return "\(friendlyAgent) emails \(target)"
            }
            return "\(friendlyAgent) sends email: \(cleanTitle)"
        case .sendSlack:
            if let target, !target.isEmpty {
                return "\(friendlyAgent) posts in Slack (\(target))"
            }
            return "\(friendlyAgent) sends Slack message: \(cleanTitle)"
        case .approveAgentPlan:
            return "\(friendlyAgent) handles: \(cleanTitle)"
        case .replyDraftOnly:
            return "\(friendlyAgent) saves a draft only (won’t send): \(cleanTitle)"
        case .decision, .agentQuestion:
            return "❓ Needs your answer: \(cleanTitle)"
        case .markDone:
            return "✅ Mark task done"
        case .archive:
            return "📦 Archive this task"
        case .hold:
            if let holdUntil, !holdUntil.isEmpty {
                return "⏳ Hold task until \(holdUntil)"
            }
            return "⏳ Hold task: \(cleanTitle)"
        }
    }
}

enum V2TaskActionStage: Equatable, Sendable {
    case needsReview
    case approvedWorking
    case readyForFinalReview
    case waitingOnOthers
    case done

    var label: String {
        switch self {
        case .needsReview: return "Needs your review"
        case .approvedWorking: return "🤖 Agent is on it"
        case .readyForFinalReview: return "✅ Ready for your final look"
        case .waitingOnOthers: return "⏳ Waiting on a reply"
        case .done: return "✅ Done"
        }
    }
}

enum V2PrimaryCTA: Equatable, Sendable {
    case sendEmail(title: String, icon: String)
    case sendSlack(title: String, icon: String)
    case handSlackToAgent(title: String, icon: String)
    case approveStripe(title: String, icon: String, step: V2ActionStep)
    case approveAgentPlan(title: String, icon: String)
    case askForProposal(title: String, icon: String, reviseText: String)
    case answerDecision(title: String, icon: String, question: String)
    case markDone(title: String, icon: String)
    case archive(title: String, icon: String)
    case approveHold(title: String, icon: String, holdUntil: String)
    case approveAllSteps(title: String, icon: String, count: Int)
    case saveDraftOnly(title: String, icon: String)
    case none
}

struct V2ActionClassification: Equatable, Sendable {
    let steps: [V2ActionStep]
    let stage: V2TaskActionStage
    let primaryCTA: V2PrimaryCTA
    let hasStripeAction: Bool
    let combinedStripeDetails: V2StripeDetails?
    let holdUntil: String?
    let decisionQuestion: String?
    let hasFollowUpDraft: Bool
    let usedExplicitSteps: Bool
    var flags: [V2CardFlag] = []
    var informationalFlags: [V2CardFlag] = []

    var coreSteps: [V2ActionStep] {
        steps.filter { !$0.isProposal }
    }

    var proposalSteps: [V2ActionStep] {
        steps.filter { $0.isProposal }
    }
}

enum V2ActionClassifier {
    private static let fencedActionsRegex = #/(?s)```actions[ \t]*\n(.*?)\n```/#
    private static let explicitStepLineRegex = #/(?im)^\s*Step\s+(\d+)\s*\[([A-Za-z0-9_\- ]+)\](?:\s*\(([^)]+)\))?\s*:\s*(.+)$/#
    private static let afterStepClauseRegex = #/(?i)\b(?:after|depends\s+on|waits?\s+for)\s+steps?\s+(\d+(?:\s*(?:,|and|&)\s*(?:step\s+)?\d+)*)/#
    private static let cardDepClauseRegex = #/(?i)\b(?:depends\s+on|after|waits?\s+for)\b([^\n.;]*)/#
    private static let cardIDRegex = #/(?i)\b(card-[0-9a-f]{10})\b/#
    private static let digitsRegex = #/\d+/#
    private static let invoiceCodeRegex = #/\b([A-Z][A-Z0-9]{4,11}-\d{3,6}|[0-9][A-Z0-9]{4,11}-\d{3,6})\b/#
    private static let stripeInvoicePrefixRegex = #/\b(in_[A-Za-z0-9]{6,})\b/#
    private static let stripeSubPrefixRegex = #/\b(sub_[A-Za-z0-9]{6,})\b/#
    private static let amountRegex = #/((?:US|CA|AU|NZ)?[$€£]\s?\d{1,3}(?:,\d{3})*(?:\.\d{2})?|\b\d{1,3}(?:,\d{3})*(?:\.\d{2})?\s?(?:USD|EUR|GBP)\b)/#
    private static let stripeVerbRegex = #/(?i)\b(?:stripe|void(?:ing|ed)?\s+(?:the\s+)?invoice|refund(?:ing|ed)?|cancel(?:ling|ing|ed)?\s+(?:[A-Za-z0-9'’ ]{0,24})?(?:subscription|recurring|billing)|stop(?:ping|ped)?\s+(?:[A-Za-z0-9'’ ]{0,24})?(?:recurring\s+)?billing|pause(?:d|ing)?\s+(?:the\s+)?(?:subscription|billing)|credit\s+note|recurring\s+billing)\b/#
    private static let markDoneRegex = #/(?i)(?:^|\baction\s*:\s*|\brecommendation\s*:\s*|\bapprove\s*:\s*)(?:mark\s+(?:this\s+|as\s+)?done|set\s+this\s+card\s+to\s+done)\b/#
    private static let archiveRegex = #/(?i)\b(?:mark\s+archive|approve\s+archive|archive\s+(?:this\s+card|the\s+card|the\s+inactive\s+lead|this\s+lead|this\s+task)|recommendation\s*:\s*archive)\b/#
    private static let holdUntilRegex = #/(?i)\b(?:hold|snooze|pause|defer)\s+until\s+([^\n.;]+)/#
    private static let decisionRegex = #/(?im)^\s*(?:[-*•]\s+)?(?:\*\*)?(?:open\s+question(?:\s+for\s+(?:you|alex))?|question\s+for\s+(?:you|alex)|decision\s+needed|need(?:s)?\s+your\s+decision)(?:\*\*)?\s*:\s*(.+)$/#
    private static let replyDraftOnlyRegex = #/(?i)\b(?:draft\s+only|save\s+as\s+(?:a\s+)?draft\s+only|do\s+not\s+send\s+yet|reply\s+draft\s+only)\b/#
    private static let emailReplyVerbRegex = #/(?i)\b(?:reply\s+to|email|send\s+(?:an?\s+)?(?:email|reply|follow-?up\s+email)\s+to)\s+([A-Z][A-Za-z'’\-]+(?:\s+[A-Z][A-Za-z'’\-]+)?)/#
    private static let slackVerbRegex = #/(?i)\b(?:reply\s+in\s+slack|post\s+in\s+#[\w\-]+|send\s+(?:a\s+)?slack|dm\s+[A-Z][A-Za-z'’\-]+(?:\s+in\s+slack)?)\b/#
    private static let numberedLineRegex = #/^\s*(?:\d+[.)]|[-*•])\s+(.+)$/#

    static func classify(
        item: TodoItem,
        record: TaskRecord?,
        parsed: V2ParsedProposedAction?,
        rawText: String? = nil,
        agentName: String,
        messages: [V2RevisionMessage] = [],
        sentReceipt: EmailDraftReceipt? = nil
    ) -> V2ActionClassification {
        V2ActionParseCache.shared.classification(
            for: item,
            record: record,
            parsed: parsed,
            rawText: rawText,
            agentName: agentName,
            messages: messages,
            sentReceipt: sentReceipt
        )
    }

    static func classifyUncached(
        item: TodoItem,
        record: TaskRecord?,
        parsed: V2ParsedProposedAction?,
        rawText: String?,
        agentName: String,
        messages: [V2RevisionMessage],
        sentReceipt: EmailDraftReceipt?
    ) -> V2ActionClassification {
        let effectiveReceipt = sentReceipt ?? item.emailDraftState?.receipt
        let isSent = effectiveReceipt != nil || record?.sentAt != nil
        let isApproved = item.isApproved || record?.approvedAt != nil
        let defaultState: V2ActionStepState = deriveDefaultState(
            status: item.status,
            isApproved: isApproved,
            isSent: isSent
        )

        let combinedRaw = V2Assignment.strippingAssignmentLines(
            from: buildCombinedText(item: item, parsed: parsed, overrideRaw: rawText)
        )

        // 1. Prefer explicit typed steps written by the brain (fenced ```actions JSON or `Step N [type]: title`)
        var usedExplicit = false
        var steps: [V2ActionStep] = []
        if let explicit = parseExplicitJSONSteps(in: combinedRaw, defaultState: defaultState), !explicit.isEmpty {
            steps = explicit
            usedExplicit = true
        } else if let explicitLines = parseExplicitLineSteps(in: combinedRaw, defaultState: defaultState), !explicitLines.isEmpty {
            steps = explicitLines
            usedExplicit = true
        } else {
            steps = inferSteps(
                item: item,
                record: record,
                parsed: parsed,
                combinedRaw: combinedRaw,
                defaultState: defaultState
            )
        }

        // Enrich with Stripe details and inline/card dependencies, then sort in dependency order
        let cardDepsInCombined = extractDependencies(from: combinedRaw).cardIDs
        steps = steps.enumerated().map { idx, step in
            var copy = step
            if copy.type == .stripeAction && copy.stripeDetails == nil {
                copy.stripeDetails = extractStripeDetails(from: [copy.title, copy.detail, copy.target ?? ""].joined(separator: " "))
            }
            let inlineDeps = extractDependencies(from: [copy.title, copy.detail].joined(separator: " "))
            var mergedStepDeps = copy.dependsOnSteps
            for s in inlineDeps.steps where !mergedStepDeps.contains(s) && s != copy.index {
                mergedStepDeps.append(s)
            }
            var mergedCardDeps = copy.dependsOnCardIDs
            for c in inlineDeps.cardIDs where !mergedCardDeps.contains(c) {
                mergedCardDeps.append(c)
            }
            if mergedCardDeps.isEmpty && !cardDepsInCombined.isEmpty && (steps.count == 1 || copy.type == .sendEmail) {
                mergedCardDeps = cardDepsInCombined
            }
            copy.dependsOnSteps = mergedStepDeps
            copy.dependsOnCardIDs = mergedCardDeps
            return V2ActionStep(
                id: copy.id.isEmpty ? "step-\(idx + 1)" : copy.id,
                index: copy.index > 0 ? copy.index : (idx + 1),
                type: copy.type,
                title: copy.title,
                detail: copy.detail,
                target: copy.target,
                state: copy.state,
                stripeDetails: copy.stripeDetails,
                holdUntil: copy.holdUntil,
                isReady: copy.isReady,
                dependsOnSteps: copy.dependsOnSteps,
                dependsOnCardIDs: copy.dependsOnCardIDs,
                questionID: copy.questionID,
                questionOptions: copy.questionOptions,
                isProposal: copy.isProposal
            )
        }
        steps = sortStepsInDependencyOrder(steps)

        let hasEmailDraft: Bool = {
            if case .email = parsed?.kind { return true }
            return false
        }()
        let hasSlackDraft: Bool = {
            if case .slack = parsed?.kind { return true }
            return false
        }()
        let hasFollowUpDraft = hasEmailDraft || hasSlackDraft

        // Deduplicate redundant [approve_agent_plan] wrappers that only tell the user to send a Slack/email
        // message that is ALREADY staged right on the card (prevents unnecessary TaskBoard Brain round-trips).
        steps = collapseRedundantMessagePlanWrappers(
            steps: steps,
            hasEmailDraft: hasEmailDraft,
            hasSlackDraft: hasSlackDraft
        )

        let flagSourceText = [combinedRaw, item.notes ?? ""].joined(separator: "\n")
        let parsedFlags = V2FlagParser.parse(from: flagSourceText)
        let partitionedFlags = V2FlagParser.partitionBlockers(parsedFlags)

        let stripeSteps = steps.filter { $0.type == .stripeAction }
        let combinedStripe = mergeStripeDetails(stripeSteps.compactMap(\.stripeDetails), fallbackText: combinedRaw)
        let holdUntil = steps.first(where: { $0.type == .hold })?.holdUntil
        let decisionQuestion = steps.first(where: { $0.type == .decision }).map { $0.detail.isEmpty ? $0.title : $0.detail }

        let stage = deriveStage(
            status: item.status,
            isApproved: isApproved,
            isSent: isSent,
            hasEmailDraft: hasEmailDraft,
            hasSlackDraft: hasSlackDraft,
            steps: steps,
            messages: messages
        )

        let primaryCTA = derivePrimaryCTA(
            stage: stage,
            steps: steps,
            parsed: parsed,
            combinedRaw: combinedRaw,
            item: item,
            record: record,
            agentName: agentName
        )

        // Suppress bogus "email draft missing recipient" flags on Slack draft, Mark done, and Archive cards.
        let effectiveBlockerFlags: [V2CardFlag] = {
            if hasSlackDraft {
                return partitionedFlags.blockers.filter { !$0.text.lowercased().contains("email draft missing") }
            }
            if case .markDone = primaryCTA {
                return partitionedFlags.blockers.filter { !$0.text.lowercased().contains("email draft missing") }
            }
            if case .archive = primaryCTA {
                return partitionedFlags.blockers.filter { !$0.text.lowercased().contains("email draft missing") }
            }
            return partitionedFlags.blockers
        }()

        return V2ActionClassification(
            steps: steps,
            stage: stage,
            primaryCTA: primaryCTA,
            hasStripeAction: !stripeSteps.isEmpty,
            combinedStripeDetails: !stripeSteps.isEmpty ? combinedStripe : nil,
            holdUntil: holdUntil,
            decisionQuestion: decisionQuestion,
            hasFollowUpDraft: hasFollowUpDraft,
            usedExplicitSteps: usedExplicit,
            flags: effectiveBlockerFlags,
            informationalFlags: partitionedFlags.informational
        )
    }

    // MARK: - Stage & CTA Derivation

    private static func deriveDefaultState(
        status: TodoStatus,
        isApproved: Bool,
        isSent: Bool
    ) -> V2ActionStepState {
        if status == .done || status == .archived || isSent { return .done }
        if status == .inProgress { return .inProgress }
        if isApproved { return .approved }
        return .proposed
    }

    private static func deriveStage(
        status: TodoStatus,
        isApproved: Bool,
        isSent: Bool,
        hasEmailDraft: Bool,
        hasSlackDraft: Bool = false,
        steps: [V2ActionStep],
        messages: [V2RevisionMessage]
    ) -> V2TaskActionStage {
        if status == .done || status == .archived || isSent {
            return .done
        }
        if status == .waiting {
            return .waitingOnOthers
        }
        if status == .inProgress {
            return .approvedWorking
        }
        if status == .agentReview {
            return .readyForFinalReview
        }
        if status == .needsMe {
            let coreSteps = steps.filter { !$0.isProposal }
            let hasReadyEmailStep = coreSteps.contains { $0.type == .sendEmail && $0.isReady }
            let singleDirectEmail = coreSteps.count == 1 && coreSteps[0].type == .sendEmail && hasEmailDraft
            let singleDirectSlack = coreSteps.count == 1 && coreSteps[0].type == .sendSlack && hasSlackDraft
            if isApproved {
                if hasEmailDraft || hasSlackDraft || hasReadyEmailStep {
                    return .readyForFinalReview
                }
                return .approvedWorking
            }
            if singleDirectEmail || singleDirectSlack || (coreSteps.count == 1 && hasReadyEmailStep) {
                return .readyForFinalReview
            }
            return .needsReview
        }
        // Scheduled
        if isApproved {
            return .approvedWorking
        }
        return .needsReview
    }

    /// Removes redundant `[approve_agent_plan]` steps that merely duplicate a ready `.sendSlack` or
    /// `.sendEmail` step (e.g. `"Other: Approve: Send Slack DM to Jordan Lee..."` alongside `Step [send_slack]`),
    /// so simple direct messages never force an extra TaskBoard Brain approval round-trip.
    private static func collapseRedundantMessagePlanWrappers(
        steps: [V2ActionStep],
        hasEmailDraft: Bool,
        hasSlackDraft: Bool
    ) -> [V2ActionStep] {
        guard hasEmailDraft || hasSlackDraft, steps.count > 1 else { return steps }
        let hasSendSlack = steps.contains { $0.type == .sendSlack && !$0.isProposal }
        let hasSendEmail = steps.contains { $0.type == .sendEmail && !$0.isProposal }
        guard hasSendSlack || hasSendEmail else { return steps }

        let redundantRegex = #/(?i)^(?:other\s*:\s*)?(?:approve\s*:\s*)?(?:send\s+(?:the\s+)?(?:slack|dm|email|reply|message)|post\s+(?:in\s+)?slack|dm\s+[a-z]|slack\s+dm|ask\s+[a-z]+\s+(?:to|for|about|whether|if)|reply\s+to\s+[a-z]|message\s+[a-z]|ping\s+[a-z])/#
        let realWorkCueRegex = #/(?i)\b(?:stripe|void|refund|invoice|export|build|audit|deploy|publish|create\s+(?:a\s+)?(?:ticket|proposal|dashboard|page)|fix\s+|update\s+(?:the\s+)?(?:logo|branding|schema|website|code))\b/#

        var removedIndices: Set<Int> = []
        var kept: [V2ActionStep] = []
        for step in steps {
            if step.type == .approveAgentPlan && !step.isProposal {
                let title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let looksLikePureMessageWrapper = title.firstMatch(of: redundantRegex) != nil
                    && title.firstMatch(of: realWorkCueRegex) == nil
                if looksLikePureMessageWrapper {
                    removedIndices.insert(step.index)
                    continue
                }
            }
            kept.append(step)
        }
        guard !removedIndices.isEmpty else { return steps }

        // Remap step indices cleanly and drop dependencies pointing to removed wrapper steps
        var oldToNew: [Int: Int] = [:]
        for (i, s) in kept.enumerated() {
            oldToNew[s.index] = i + 1
        }
        return kept.enumerated().map { idx, step in
            let newIdx = idx + 1
            let remappedDeps = step.dependsOnSteps
                .filter { !removedIndices.contains($0) }
                .compactMap { oldToNew[$0] }
                .filter { $0 != newIdx }
            return V2ActionStep(
                id: step.id,
                index: newIdx,
                type: step.type,
                title: step.title,
                detail: step.detail,
                target: step.target,
                state: step.state,
                stripeDetails: step.stripeDetails,
                holdUntil: step.holdUntil,
                isReady: step.isReady || (remappedDeps.isEmpty && (step.type == .sendSlack || step.type == .sendEmail)),
                dependsOnSteps: remappedDeps,
                dependsOnCardIDs: step.dependsOnCardIDs,
                questionID: step.questionID,
                questionOptions: step.questionOptions,
                isProposal: step.isProposal
            )
        }
    }

    private static func slackTargetLabel(from slack: V2EditableSlackDraft) -> String {
        if let name = slack.channelName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return V2DraftParser.parseDMTarget(from: name) ?? name
        }
        if let recipient = slack.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !recipient.isEmpty {
            return V2DraftParser.parseDMTarget(from: recipient) ?? recipient
        }
        let ch = slack.channel.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dm = V2DraftParser.parseDMTarget(from: ch) { return dm }
        return ch
    }

    private static func derivePrimaryCTA(
        stage: V2TaskActionStage,
        steps: [V2ActionStep],
        parsed: V2ParsedProposedAction?,
        combinedRaw: String,
        item: TodoItem,
        record: TaskRecord?,
        agentName: String
    ) -> V2PrimaryCTA {
        switch stage {
        case .done, .approvedWorking:
            return .none

        case .waitingOnOthers:
            if case let .email(email) = parsed?.kind {
                let name = recipientFirstName(from: email.to, fallbackPerson: record?.input.person)
                let label = name.isEmpty ? "Send follow-up email" : "Send follow-up email to \(name)"
                return .sendEmail(title: label, icon: "envelope.fill")
            }
            if case let .slack(slack) = parsed?.kind {
                let dest = slackTargetLabel(from: slack)
                let label = dest.isEmpty ? "Send Slack message" : "Send Slack message to \(dest)"
                return .sendSlack(title: label, icon: "bubble.left.fill")
            }
            if recommendsArchive(steps: steps, parsed: parsed, combinedRaw: combinedRaw) {
                return .archive(title: "Archive", icon: "archivebox.fill")
            }
            if recommendsMarkDone(steps: steps, parsed: parsed, combinedRaw: combinedRaw) {
                return .markDone(title: "Mark as done", icon: "checkmark.circle.fill")
            }
            return .none

        case .readyForFinalReview:
            let friendlyAgent = V2PlainText.friendlyAgentName(agentName)
            if case let .email(email) = parsed?.kind {
                let name = recipientFirstName(from: email.to, fallbackPerson: record?.input.person)
                let label = name.isEmpty ? "Send email" : "Send email to \(name)"
                return .sendEmail(title: label, icon: "envelope.fill")
            }
            if case let .slack(slack) = parsed?.kind {
                let dest = slackTargetLabel(from: slack)
                let label = dest.isEmpty ? "Send Slack message" : "Send Slack message to \(dest)"
                return .sendSlack(title: label, icon: "bubble.left.fill")
            }
            if let emailStep = steps.first(where: { $0.type == .sendEmail }) {
                let name = firstNameFromText(emailStep.target ?? record?.input.person ?? "")
                let label = name.isEmpty ? "Send email" : "Send email to \(name)"
                return .sendEmail(title: label, icon: "envelope.fill")
            }
            return .approveAgentPlan(title: "Approve & let \(friendlyAgent) handle it", icon: "sparkles")

        case .needsReview:
            let friendlyAgent = V2PlainText.friendlyAgentName(agentName)
            let actionable = steps.filter { $0.state != .done && !$0.isProposal }
            guard !actionable.isEmpty else {
                // Every Needs-me card must have a primary CTA that names the effect.
                return deriveFallbackNeedsMeCTA(
                    parsed: parsed,
                    combinedRaw: combinedRaw,
                    record: record,
                    agentName: friendlyAgent
                )
            }

            if actionable.count > 1 {
                return .approveAllSteps(
                    title: "Approve all \(actionable.count) steps",
                    icon: "checklist",
                    count: actionable.count
                )
            }

            let step = actionable[0]
            switch step.type {
            case .sendEmail:
                let firstName: String
                if case let .email(email) = parsed?.kind {
                    firstName = recipientFirstName(from: email.to, fallbackPerson: record?.input.person)
                } else {
                    firstName = firstNameFromText(step.target ?? record?.input.person ?? "")
                }
                let label = firstName.isEmpty ? "Send email" : "Send email to \(firstName)"
                return .sendEmail(title: label, icon: "envelope.fill")

            case .sendSlack:
                if case let .slack(slack) = parsed?.kind {
                    let dest = slackTargetLabel(from: slack)
                    let label = dest.isEmpty ? "Send Slack message" : "Send Slack message to \(dest)"
                    return .sendSlack(title: label, icon: "bubble.left.fill")
                }
                return .handSlackToAgent(
                    title: "Ask \(friendlyAgent) to send in Slack",
                    icon: "bubble.left.and.bubble.right.fill"
                )

            case .stripeAction:
                let op = step.stripeDetails?.operation ?? .other
                return .approveStripe(
                    title: op.primaryButtonTitle,
                    icon: "creditcard.fill",
                    step: step
                )

            case .approveAgentPlan:
                // Direct-send-first: if a ready, real Email or Slack draft is ALREADY right on this single-step
                // card with no Stripe/question/dependency blockers, let Alex send directly from TaskBoard
                // instead of forcing an extra TaskBoard Brain round-trip.
                if !step.hasDependencies {
                    if case let .email(email) = parsed?.kind,
                       !email.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !V2DraftParser.isInstructionStyleDraft(email.cleanBody) {
                        let name = recipientFirstName(from: email.to, fallbackPerson: record?.input.person)
                        let label = name.isEmpty ? "Send email" : "Send email to \(name)"
                        return .sendEmail(title: label, icon: "envelope.fill")
                    }
                    if case let .slack(slack) = parsed?.kind,
                       !slack.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !V2DraftParser.isInstructionStyleDraft(slack.cleanBody) {
                        let dest = slackTargetLabel(from: slack)
                        let label = dest.isEmpty ? "Send Slack message" : "Send Slack message to \(dest)"
                        return .sendSlack(title: label, icon: "bubble.left.fill")
                    }
                }
                let hasMessageDraft = parsed?.kind.isMessageDraft == true
                if !hasMessageDraft {
                    if recommendsArchive(steps: [step], parsed: parsed, combinedRaw: combinedRaw) {
                        return .archive(title: "Archive", icon: "archivebox.fill")
                    }
                    if recommendsMarkDone(steps: [step], parsed: parsed, combinedRaw: combinedRaw) {
                        return .markDone(title: "Mark as done", icon: "checkmark.circle.fill")
                    }
                }
                return .approveAgentPlan(
                    title: "Approve & let \(friendlyAgent) handle it",
                    icon: "sparkles"
                )

            case .replyDraftOnly:
                return .saveDraftOnly(
                    title: "Save draft for \(friendlyAgent)",
                    icon: "doc.text"
                )

            case .decision, .agentQuestion:
                let q = step.detail.isEmpty ? step.title : step.detail
                return .answerDecision(
                    title: "Send reply to \(friendlyAgent)",
                    icon: "arrow.up.circle.fill",
                    question: q
                )

            case .markDone:
                return .markDone(
                    title: "Mark as done",
                    icon: "checkmark.circle.fill"
                )

            case .archive:
                return .archive(
                    title: "Archive",
                    icon: "archivebox.fill"
                )

            case .hold:
                let dateLabel = step.holdUntil?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "later"
                return .approveHold(
                    title: "Approve for \(dateLabel)",
                    icon: "clock",
                    holdUntil: dateLabel
                )
            }
        }
    }

    /// Derives a concrete primary CTA when a `needs_me` card has no actionable typed step:
    /// 1) If a draft exists, use its channel CTA;
    /// 2) Else if an `Action:` line exists, use `"Approve: <short action>"`;
    /// 3) Else `"Ask <agent> for a concrete proposal"`.
    static func deriveFallbackNeedsMeCTA(
        parsed: V2ParsedProposedAction?,
        combinedRaw: String,
        record: TaskRecord?,
        agentName: String
    ) -> V2PrimaryCTA {
        if case let .email(email) = parsed?.kind {
            let name = recipientFirstName(from: email.to, fallbackPerson: record?.input.person)
            let label = name.isEmpty ? "Send email" : "Send email to \(name)"
            return .sendEmail(title: label, icon: "envelope.fill")
        }
        if case let .slack(slack) = parsed?.kind {
            let dest = slackTargetLabel(from: slack)
            let label = dest.isEmpty ? "Send Slack message" : "Send Slack message to \(dest)"
            return .sendSlack(title: label, icon: "bubble.left.fill")
        }
        let actionLine: String? = {
            if let summary = parsed?.actionSummary.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                return summary
            }
            if let match = combinedRaw.firstMatch(of: #/(?im)^\s*(?:[-*•]\s+)?(?:\*\*)?Action(?:\*\*)?\s*:\s*(.+)$/#) {
                let text = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            return nil
        }()
        if let actionLine, !actionLine.isEmpty {
            if actionLine.firstMatch(of: archiveRegex) != nil {
                return .archive(title: "Archive", icon: "archivebox.fill")
            }
            if actionLine.firstMatch(of: markDoneRegex) != nil {
                return .markDone(title: "Mark as done", icon: "checkmark.circle.fill")
            }
            let shortAction = truncateTitle(V2PlainText.humanize(actionLine), limit: 48)
            return .approveAgentPlan(title: "Approve: \(shortAction)", icon: "sparkles")
        }
        return .askForProposal(
            title: "Ask \(V2PlainText.friendlyAgentName(agentName)) for a concrete plan",
            icon: "sparkles",
            reviseText: "Please suggest clear next steps for this task."
        )
    }

    private static func recommendsArchive(
        steps: [V2ActionStep],
        parsed: V2ParsedProposedAction?,
        combinedRaw: String
    ) -> Bool {
        if steps.contains(where: { $0.type == .archive }) { return true }
        let summary = parsed?.actionSummary ?? ""
        if summary.firstMatch(of: archiveRegex) != nil { return true }
        for s in steps where s.title.firstMatch(of: archiveRegex) != nil {
            return true
        }
        return combinedRaw.firstMatch(of: archiveRegex) != nil
    }

    private static func recommendsMarkDone(
        steps: [V2ActionStep],
        parsed: V2ParsedProposedAction?,
        combinedRaw: String
    ) -> Bool {
        if steps.contains(where: { $0.type == .markDone }) { return true }
        let summary = parsed?.actionSummary ?? ""
        if summary.firstMatch(of: markDoneRegex) != nil { return true }
        for s in steps where s.title.firstMatch(of: markDoneRegex) != nil {
            return true
        }
        return combinedRaw.firstMatch(of: markDoneRegex) != nil
    }

    private static func stripProposalPrefix(_ raw: String) -> (isProposal: Bool, title: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = trimmed.firstMatch(of: #/(?i)^(?:other\s*:\s*)?(?:\*\*)?Proposal(?:\*\*)?\s*:\s*(.+)$/#) {
            return (true, String(match.1).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (false, trimmed)
    }

    // MARK: - Explicit Step Parsers

    private struct ExplicitStepDTO: Decodable {
        let type: String
        let title: String
        let detail: String?
        let target: String?
        let state: String?
        let ready: Bool?
        let holdUntil: String?
        let hold_until: String?
        let dependsOnSteps: [Int]?
        let depends_on_steps: [Int]?
        let afterStep: Int?
        let after_step: Int?
        let dependsOnCards: [String]?
        let depends_on_cards: [String]?
    }

    private static func parseExplicitJSONSteps(
        in text: String,
        defaultState: V2ActionStepState
    ) -> [V2ActionStep]? {
        guard let match = text.firstMatch(of: fencedActionsRegex) else { return nil }
        let jsonBody = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonBody.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([ExplicitStepDTO].self, from: data),
              !decoded.isEmpty else {
            return nil
        }

        return decoded.enumerated().compactMap { idx, dto in
            guard let stepType = V2ActionStepType.parseFlexible(dto.type) else { return nil }
            let state = V2ActionStepState.parseFlexible(dto.state) ?? defaultState
            let isReady = dto.ready ?? (dto.state?.lowercased() == "ready")
            let detail = dto.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stripe = stepType == .stripeAction
                ? extractStripeDetails(from: [dto.title, detail, dto.target ?? ""].joined(separator: " "))
                : nil
            var depSteps = dto.dependsOnSteps ?? dto.depends_on_steps ?? []
            if let after = dto.afterStep ?? dto.after_step, !depSteps.contains(after) {
                depSteps.append(after)
            }
            let depCards = (dto.dependsOnCards ?? dto.depends_on_cards ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { $0.wholeMatch(of: cardIDRegex) != nil }
            let proposalInfo = stepType == .approveAgentPlan
                ? stripProposalPrefix(dto.title)
                : (isProposal: false, title: dto.title.trimmingCharacters(in: .whitespacesAndNewlines))
            return V2ActionStep(
                id: "explicit-json-\(idx + 1)",
                index: idx + 1,
                type: stepType,
                title: proposalInfo.title,
                detail: detail,
                target: dto.target?.trimmingCharacters(in: .whitespacesAndNewlines),
                state: state,
                stripeDetails: stripe,
                holdUntil: dto.holdUntil ?? dto.hold_until,
                isReady: isReady,
                dependsOnSteps: depSteps,
                dependsOnCardIDs: depCards,
                isProposal: proposalInfo.isProposal
            )
        }
    }

    private static func parseExplicitLineSteps(
        in text: String,
        defaultState: V2ActionStepState
    ) -> [V2ActionStep]? {
        let matches = text.matches(of: explicitStepLineRegex)
        guard !matches.isEmpty else { return nil }

        var results: [V2ActionStep] = []
        for (idx, match) in matches.enumerated() {
            let stepNum = Int(String(match.1)) ?? (idx + 1)
            let rawType = String(match.2)
            let rawParen = match.3.map { String($0) } ?? ""
            let rawTitle = String(match.4).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let stepType = V2ActionStepType.parseFlexible(rawType), !rawTitle.isEmpty else { continue }
            let parsedQuestion = stepType == .agentQuestion
                ? V2LiveStatusParser.parseAgentQuestionPayload(rawTitle)
                : (question: rawTitle, options: [V2AgentQuestionOption]())
            let proposalInfo = stepType == .approveAgentPlan
                ? stripProposalPrefix(rawTitle)
                : (isProposal: false, title: rawTitle)
            let finalTitle = stepType == .agentQuestion ? parsedQuestion.question : proposalInfo.title
            let stripe = stepType == .stripeAction ? extractStripeDetails(from: rawTitle) : nil
            let holdDate = stepType == .hold ? extractHoldDate(in: rawTitle) : nil
            let target = extractTarget(for: stepType, from: rawTitle, stripe: stripe)
            let deps = extractDependencies(from: [rawParen, rawTitle].joined(separator: " "))
            results.append(V2ActionStep(
                id: "explicit-line-\(stepNum)",
                index: stepNum,
                type: stepType,
                title: finalTitle,
                detail: "",
                target: target,
                state: defaultState,
                stripeDetails: stripe,
                holdUntil: holdDate,
                isReady: stepType == .sendEmail && rawTitle.lowercased().contains("ready"),
                dependsOnSteps: deps.steps.filter { $0 != stepNum },
                dependsOnCardIDs: deps.cardIDs,
                questionID: stepType == .agentQuestion ? "q-step-\(stepNum)" : nil,
                questionOptions: parsedQuestion.options,
                isProposal: proposalInfo.isProposal
            ))
        }
        return results.isEmpty ? nil : results
    }

    /// Extracts step dependencies (`after step M`, `depends on step M`) and external brain card
    /// dependencies (`depends on card-xxxx`, `after card-xxxx and card-yyyy are approved`).
    static func extractDependencies(from text: String) -> (steps: [Int], cardIDs: [String]) {
        var stepDeps: [Int] = []
        for match in text.matches(of: afterStepClauseRegex) {
            let list = String(match.1)
            for numMatch in list.matches(of: digitsRegex) {
                if let n = Int(String(numMatch.output)), !stepDeps.contains(n) {
                    stepDeps.append(n)
                }
            }
        }

        var cardDeps: [String] = []
        for clauseMatch in text.matches(of: cardDepClauseRegex) {
            let clause = String(clauseMatch.1)
            for idMatch in clause.matches(of: cardIDRegex) {
                let cid = String(idMatch.1).lowercased()
                if !cardDeps.contains(cid) {
                    cardDeps.append(cid)
                }
            }
        }
        return (stepDeps, cardDeps)
    }

    /// Stable topological sort placing prerequisite steps before dependent steps, then normalizing
    /// `index` to `1...N` and remapping `dependsOnSteps` accordingly.
    static func sortStepsInDependencyOrder(_ steps: [V2ActionStep]) -> [V2ActionStep] {
        guard steps.count > 1 else {
            return steps.enumerated().map { idx, step in
                var copy = step
                copy.dependsOnSteps = []
                return V2ActionStep(
                    id: copy.id,
                    index: idx + 1,
                    type: copy.type,
                    title: copy.title,
                    detail: copy.detail,
                    target: copy.target,
                    state: copy.state,
                    stripeDetails: copy.stripeDetails,
                    holdUntil: copy.holdUntil,
                    isReady: copy.isReady,
                    dependsOnSteps: [],
                    dependsOnCardIDs: copy.dependsOnCardIDs,
                    questionID: copy.questionID,
                    questionOptions: copy.questionOptions,
                    isProposal: copy.isProposal
                )
            }
        }

        let originalIndices = Set(steps.map(\.index))
        var remaining = steps
        var ordered: [V2ActionStep] = []
        var placedIndices: Set<Int> = []

        while !remaining.isEmpty {
            if let nextPos = remaining.firstIndex(where: { step in
                step.dependsOnSteps.allSatisfy { dep in
                    !originalIndices.contains(dep) || placedIndices.contains(dep)
                }
            }) {
                let next = remaining.remove(at: nextPos)
                ordered.append(next)
                placedIndices.insert(next.index)
            } else {
                // Cycle fallback: preserve original order for remaining steps
                let next = remaining.removeFirst()
                ordered.append(next)
                placedIndices.insert(next.index)
            }
        }

        var oldToNew: [Int: Int] = [:]
        for (idx, step) in ordered.enumerated() {
            oldToNew[step.index] = idx + 1
        }

        return ordered.enumerated().map { idx, step in
            let newIndex = idx + 1
            let mappedDeps = step.dependsOnSteps.compactMap { oldToNew[$0] }.filter { $0 != newIndex }
            return V2ActionStep(
                id: step.id,
                index: newIndex,
                type: step.type,
                title: step.title,
                detail: step.detail,
                target: step.target,
                state: step.state,
                stripeDetails: step.stripeDetails,
                holdUntil: step.holdUntil,
                isReady: step.isReady,
                dependsOnSteps: mappedDeps,
                dependsOnCardIDs: step.dependsOnCardIDs,
                questionID: step.questionID,
                questionOptions: step.questionOptions,
                isProposal: step.isProposal
            )
        }
    }

    // MARK: - Heuristic Inference

    private static func inferSteps(
        item: TodoItem,
        record: TaskRecord?,
        parsed: V2ParsedProposedAction?,
        combinedRaw: String,
        defaultState: V2ActionStepState
    ) -> [V2ActionStep] {
        let trimmedRaw = combinedRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty || parsed != nil else { return [] }

        let actionLine = parsed?.actionSummary.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let firstNonEmptyLine = trimmedRaw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let leadText = actionLine.isEmpty ? firstNonEmptyLine : actionLine

        // A. Direct Mark Done
        if leadText.firstMatch(of: markDoneRegex) != nil {
            return [V2ActionStep(
                id: "step-mark-done",
                index: 1,
                type: .markDone,
                title: leadText,
                detail: trimmedRaw == leadText ? "" : trimmedRaw,
                target: nil,
                state: defaultState
            )]
        }

        // B. Direct Hold until <date>
        if let holdDate = extractHoldDate(in: leadText) {
            return [V2ActionStep(
                id: "step-hold",
                index: 1,
                type: .hold,
                title: leadText,
                detail: trimmedRaw == leadText ? "" : trimmedRaw,
                target: holdDate,
                state: defaultState,
                holdUntil: holdDate
            )]
        }

        // C. Explicit Open Question / Decision
        if let decisionMatch = trimmedRaw.firstMatch(of: decisionRegex) {
            let question = String(decisionMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !question.isEmpty {
                return [V2ActionStep(
                    id: "step-decision",
                    index: 1,
                    type: .decision,
                    title: "Open question for you",
                    detail: question,
                    target: nil,
                    state: defaultState
                )]
            }
        }

        var steps: [V2ActionStep] = []

        // D. Stripe / billing step(s)
        let stripeDetails = extractStripeDetails(from: trimmedRaw)
        let hasStripeVerb = trimmedRaw.firstMatch(of: stripeVerbRegex) != nil
        let hasStripeID = !stripeDetails.invoiceIDs.isEmpty || !stripeDetails.subscriptionIDs.isEmpty
        if hasStripeVerb || hasStripeID {
            let stripeTitle = buildStripeStepTitle(details: stripeDetails, actionLine: actionLine, raw: trimmedRaw)
            let targetText = stripeDetails.allIdentifiers.isEmpty
                ? stripeDetails.amounts.first
                : ([stripeDetails.allIdentifiers.joined(separator: ", "), stripeDetails.amounts.first].compactMap { $0 }.joined(separator: " "))
            steps.append(V2ActionStep(
                id: "step-stripe",
                index: steps.count + 1,
                type: .stripeAction,
                title: stripeTitle,
                detail: stripeDetails.summaryLine,
                target: targetText,
                state: defaultState,
                stripeDetails: stripeDetails
            ))
        }

        // E. Additional research/prep/verification steps from nextSteps or numbered lines in plain/multi-step cards
        let candidateLines = collectCandidateWorkLines(parsed: parsed, raw: trimmedRaw)
        var nonStripeWorkLines: [String] = []
        var embeddedEmailLine: String?
        var embeddedSlackLine: String?

        for line in candidateLines {
            let lower = line.lowercased()
            let lineStripe = line.firstMatch(of: stripeVerbRegex) != nil
                || !extractStripeDetails(from: line).allIdentifiers.isEmpty
            if lineStripe { continue }

            let mentionsEmail = line.firstMatch(of: emailReplyVerbRegex) != nil
                || lower.contains("reply to ")
                || lower.contains("send email")
                || lower.contains("with this text:")
                || !V2DraftParser.extractEmails(in: line).isEmpty
            let mentionsSlack = line.firstMatch(of: slackVerbRegex) != nil
                || lower.contains("in slack")
                || lower.contains("slack dm")

            if mentionsSlack && embeddedSlackLine == nil {
                embeddedSlackLine = line
                continue
            }
            if mentionsEmail && embeddedEmailLine == nil {
                embeddedEmailLine = line
                continue
            }
            if !line.isEmpty {
                nonStripeWorkLines.append(line)
            }
        }

        for (idx, workLine) in nonStripeWorkLines.prefix(4).enumerated() {
            let proposalInfo = stripProposalPrefix(workLine)
            steps.append(V2ActionStep(
                id: "step-work-\(idx + 1)",
                index: steps.count + 1,
                type: .approveAgentPlan,
                title: truncateTitle(proposalInfo.title, limit: 110),
                detail: proposalInfo.title.count > 110 ? proposalInfo.title : "",
                target: nil,
                state: defaultState,
                isProposal: proposalInfo.isProposal
            ))
        }

        // F. Draft / communication step
        let isDraftOnly = trimmedRaw.firstMatch(of: replyDraftOnlyRegex) != nil
        switch parsed?.kind {
        case let .email(email):
            let recipient = email.toLine.isEmpty ? (record?.input.person ?? "") : email.toLine
            let stepType: V2ActionStepType = isDraftOnly ? .replyDraftOnly : .sendEmail
            let title: String
            if !recipient.isEmpty {
                title = stepType == .replyDraftOnly ? "Draft email to \(recipient)" : "Send email to \(recipient)"
            } else {
                title = stepType == .replyDraftOnly ? "Draft email reply" : "Send email reply"
            }
            steps.append(V2ActionStep(
                id: "step-email",
                index: steps.count + 1,
                type: stepType,
                title: title,
                detail: email.subject.isEmpty ? "" : "Subject: \(email.subject)",
                target: recipient.isEmpty ? nil : recipient,
                state: defaultState,
                isReady: steps.isEmpty && !isDraftOnly
            ))

        case let .slack(slack):
            let dest = slack.displayHeader.isEmpty ? slack.channel : slack.displayHeader
            let title = dest.isEmpty ? "Send Slack message" : "Send Slack message to \(dest)"
            steps.append(V2ActionStep(
                id: "step-slack",
                index: steps.count + 1,
                type: .sendSlack,
                title: title,
                detail: slack.workspace.isEmpty ? "" : "Workspace: \(slack.workspace)",
                target: dest.isEmpty ? nil : dest,
                state: defaultState,
                isReady: steps.isEmpty
            ))

        case .ambiguous:
            // Channel unclear banner handles disambiguation; represent as draft pending channel choice.
            steps.append(V2ActionStep(
                id: "step-draft-pending-channel",
                index: steps.count + 1,
                type: .replyDraftOnly,
                title: "Confirm reply channel (Slack or email)",
                detail: "",
                target: record?.input.person,
                state: defaultState
            ))

        case .plain, .none:
            if let embeddedSlackLine {
                steps.append(V2ActionStep(
                    id: "step-embedded-slack",
                    index: steps.count + 1,
                    type: .sendSlack,
                    title: truncateTitle(embeddedSlackLine, limit: 110),
                    detail: "",
                    target: extractTarget(for: .sendSlack, from: embeddedSlackLine, stripe: nil),
                    state: defaultState
                ))
            }
            if let embeddedEmailLine {
                let emails = V2DraftParser.extractEmails(in: embeddedEmailLine)
                let fallbackEmails = emails.isEmpty ? V2DraftParser.extractEmails(in: trimmedRaw) : emails
                let nameTarget = extractTarget(for: .sendEmail, from: embeddedEmailLine, stripe: nil)
                let target = [nameTarget, fallbackEmails.first.map { "<\($0)>" }]
                    .compactMap { $0 }
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces)
                steps.append(V2ActionStep(
                    id: "step-embedded-email",
                    index: steps.count + 1,
                    type: isDraftOnly ? .replyDraftOnly : .sendEmail,
                    title: truncateTitle(embeddedEmailLine, limit: 110),
                    detail: "",
                    target: target.isEmpty ? record?.input.person : target,
                    state: defaultState,
                    isReady: false
                ))
            } else if !steps.isEmpty && trimmedRaw.localizedCaseInsensitiveContains("reply to ") {
                // Multi-step plain text containing an inline "reply to <Name> ... with this text:" paragraph
                if let match = trimmedRaw.firstMatch(of: emailReplyVerbRegex) {
                    let personName = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
                    let emailAddr = V2DraftParser.extractEmails(in: trimmedRaw).first
                    let target = emailAddr.map { "\(personName) <\($0)>" } ?? personName
                    steps.append(V2ActionStep(
                        id: "step-inline-email",
                        index: steps.count + 1,
                        type: isDraftOnly ? .replyDraftOnly : .sendEmail,
                        title: "Reply to \(target)",
                        detail: "After preceding steps are verified",
                        target: target,
                        state: defaultState,
                        isReady: false
                    ))
                }
            }
        }

        // G. Fallback single agent plan step if nothing specific matched
        if steps.isEmpty {
            let summary = !leadText.isEmpty ? truncateTitle(leadText, limit: 110) : truncateTitle(item.title, limit: 110)
            steps.append(V2ActionStep(
                id: "step-agent-plan",
                index: 1,
                type: .approveAgentPlan,
                title: summary,
                detail: "",
                target: nil,
                state: defaultState
            ))
        }

        return steps
    }

    // MARK: - Extractors

    static func extractStripeDetails(from text: String) -> V2StripeDetails {
        var invoices: [String] = []
        var subs: [String] = []
        var amounts: [String] = []

        func appendUnique(_ value: String, into array: inout [String]) {
            if !array.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                array.append(value)
            }
        }

        for m in text.matches(of: stripeInvoicePrefixRegex) {
            appendUnique(String(m.1), into: &invoices)
        }
        for m in text.matches(of: invoiceCodeRegex) {
            let token = String(m.1)
            // Require both a letter and a digit in the prefix so pure numbers/dates aren't matched
            if let dash = token.firstIndex(of: "-") {
                let prefix = token[..<dash]
                if prefix.contains(where: \.isLetter) && prefix.contains(where: \.isNumber) {
                    appendUnique(token, into: &invoices)
                }
            }
        }
        for m in text.matches(of: stripeSubPrefixRegex) {
            appendUnique(String(m.1), into: &subs)
        }
        for m in text.matches(of: amountRegex) {
            let raw = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
            appendUnique(raw, into: &amounts)
        }

        let lower = text.lowercased()
        let operation: V2StripeOperation
        if lower.contains("void") && (lower.contains("invoice") || !invoices.isEmpty) {
            operation = .voidInvoice
        } else if lower.contains("refund") {
            operation = .refund
        } else if (lower.contains("stop") || lower.contains("cancel") || lower.contains("pause"))
            && (lower.contains("billing") || lower.contains("subscription") || lower.contains("recurring") || !subs.isEmpty) {
            operation = .stopBilling
        } else {
            operation = .other
        }

        return V2StripeDetails(
            operation: operation,
            invoiceIDs: invoices,
            subscriptionIDs: subs,
            amounts: amounts
        )
    }

    private static func mergeStripeDetails(_ list: [V2StripeDetails], fallbackText: String) -> V2StripeDetails {
        var invoices: [String] = []
        var subs: [String] = []
        var amounts: [String] = []
        var op: V2StripeOperation = .other

        for d in list {
            if op == .other && d.operation != .other { op = d.operation }
            for inv in d.invoiceIDs where !invoices.contains(inv) { invoices.append(inv) }
            for sub in d.subscriptionIDs where !subs.contains(sub) { subs.append(sub) }
            for amt in d.amounts where !amounts.contains(amt) { amounts.append(amt) }
        }
        if invoices.isEmpty && subs.isEmpty && amounts.isEmpty {
            return extractStripeDetails(from: fallbackText)
        }
        return V2StripeDetails(operation: op, invoiceIDs: invoices, subscriptionIDs: subs, amounts: amounts)
    }

    private static func buildStripeStepTitle(details: V2StripeDetails, actionLine: String, raw: String) -> String {
        let lower = raw.lowercased()
        let hasVoid = lower.contains("void") && (lower.contains("invoice") || !details.invoiceIDs.isEmpty)
        let hasStop = (lower.contains("stop") || lower.contains("cancel"))
            && (lower.contains("billing") || lower.contains("subscription") || lower.contains("recurring"))
        let hasRefund = lower.contains("refund")

        let invPart = details.invoiceIDs.first.map { "invoice \($0)" } ?? "invoice"
        let amtPart = details.amounts.first.map { " (\($0))" } ?? ""

        if hasVoid && hasStop {
            return "Void \(invPart)\(amtPart) and stop recurring billing in Stripe"
        }
        if hasVoid {
            return "Void \(invPart)\(amtPart) in Stripe"
        }
        if hasRefund {
            let refTarget = details.allIdentifiers.first.map { " \($0)" } ?? ""
            return "Issue Stripe refund\(refTarget)\(amtPart)"
        }
        if hasStop {
            let subPart = details.subscriptionIDs.first.map { " (\($0))" } ?? ""
            return "Stop recurring billing\(subPart) in Stripe"
        }
        if !actionLine.isEmpty {
            return truncateTitle(actionLine, limit: 110)
        }
        return "Apply billing change in Stripe"
    }

    private static func collectCandidateWorkLines(parsed: V2ParsedProposedAction?, raw: String) -> [String] {
        var lines: [String] = []
        if let parsed, !parsed.nextSteps.isEmpty {
            lines.append(contentsOf: parsed.nextSteps.map { cleanListMarker($0) }.filter { !V2Assignment.isAssignmentLine($0) })
        }
        if lines.isEmpty {
            // Look for numbered/bulleted action lines in plain text (skip header lines and quoted draft paragraphs)
            var inQuotedBody = false
            for rawLine in raw.components(separatedBy: .newlines) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                let lower = trimmed.lowercased()
                if lower.hasPrefix("with this text:") || lower.hasPrefix("draft:") || lower.hasPrefix("hi ") || lower.hasPrefix("hey ") {
                    inQuotedBody = true
                    continue
                }
                if inQuotedBody { continue }
                if let match = trimmed.firstMatch(of: numberedLineRegex) {
                    let content = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !content.isEmpty && !V2Assignment.isAssignmentLine(content) {
                        lines.append(content)
                    }
                }
            }
        }
        return lines
    }

    private static func cleanListMarker(_ line: String) -> String {
        if let match = line.firstMatch(of: numberedLineRegex) {
            return String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractHoldDate(in text: String) -> String? {
        guard let match = text.firstMatch(of: holdUntilRegex) else { return nil }
        var candidate = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
        // Trim trailing clause words like "(...)" or "unless ..."
        for stop in [" unless ", " if ", " to ", " and ", " ("] {
            if let range = candidate.range(of: stop, options: .caseInsensitive) {
                candidate = String(candidate[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        candidate = candidate.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()\"'"))
        guard !candidate.isEmpty, candidate.count <= 40 else { return nil }
        return candidate
    }

    private static func extractTarget(for type: V2ActionStepType, from text: String, stripe: V2StripeDetails?) -> String? {
        switch type {
        case .stripeAction:
            return stripe?.allIdentifiers.first ?? stripe?.amounts.first
        case .sendEmail, .replyDraftOnly:
            if let email = V2DraftParser.extractEmails(in: text).first {
                return email
            }
            if let match = text.firstMatch(of: emailReplyVerbRegex) {
                return String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return nil
        case .sendSlack:
            if let match = text.firstMatch(of: #/(#[A-Za-z0-9_\-]+)/#) {
                return String(match.1)
            }
            return nil
        case .hold:
            return extractHoldDate(in: text)
        default:
            return nil
        }
    }

    private static func buildCombinedText(item: TodoItem, parsed: V2ParsedProposedAction?, overrideRaw: String?) -> String {
        if let overrideRaw, !overrideRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return overrideRaw
        }
        if let raw = item.proposedAction, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw
        }
        guard let parsed else { return "" }
        var parts: [String] = []
        if !parsed.actionSummary.isEmpty { parts.append("Action: \(parsed.actionSummary)") }
        switch parsed.kind {
        case let .email(e): parts.append(e.decisionText)
        case let .slack(s): parts.append(s.decisionText)
        case let .plain(t): parts.append(t)
        case let .ambiguous(a): parts.append(a.rawText)
        }
        if !parsed.nextSteps.isEmpty {
            parts.append("Next steps:\n" + parsed.nextSteps.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    static func recipientFirstName(from toList: [String], fallbackPerson: String?) -> String {
        if let first = toList.first {
            let parsed = V2RecipientResolver.parseSenderNameAndEmail(first)
            if !parsed.name.isEmpty {
                let firstWord = parsed.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? parsed.name
                if !firstWord.isEmpty { return firstWord }
            }
            if !parsed.email.isEmpty {
                if let fallbackPerson, !fallbackPerson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let fallbackFirst = firstNameFromText(fallbackPerson)
                    if !fallbackFirst.isEmpty { return fallbackFirst }
                }
                return parsed.email
            }
        }
        if let fallbackPerson {
            return firstNameFromText(fallbackPerson)
        }
        return ""
    }

    static func firstNameFromText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parsed = V2RecipientResolver.parseSenderNameAndEmail(trimmed)
        if !parsed.name.isEmpty {
            return parsed.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? parsed.name
        }
        if !parsed.email.isEmpty {
            return parsed.email
        }
        return trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
    }

    private static func truncateTitle(_ text: String, limit: Int) -> String {
        let cleaned = text
            .replacingOccurrences(of: "**", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        let idx = cleaned.index(cleaned.startIndex, offsetBy: max(0, limit - 3))
        return String(cleaned[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    // MARK: - Self-test

    static func selfTestDerivedCTAAndFlags() -> [String] {
        var failures: [String] = []

        // 1. Derived primary CTA when no actionable step exists on a Needs-me card
        let emptyItem = TodoItem(title: "Vague card")
        let emptyClass = classifyUncached(
            item: emptyItem,
            record: nil,
            parsed: nil,
            rawText: "",
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if case let .askForProposal(title, _, reviseText) = emptyClass.primaryCTA {
            if title != "Ask TaskBoard Brain for a concrete plan" || reviseText != "Please suggest clear next steps for this task." {
                failures.append("askForProposal mismatch: title='\(title)' revise='\(reviseText)'")
            }
        } else {
            failures.append("Expected askForProposal for empty needs_me card, got \(emptyClass.primaryCTA)")
        }

        // 2. Derived primary CTA from Action: line when no explicit/actionable steps
        let actionOnlyCTA = deriveFallbackNeedsMeCTA(
            parsed: nil,
            combinedRaw: "Action: Audit CommunityOps blog posts",
            record: nil,
            agentName: "TaskBoard Brain"
        )
        if case let .approveAgentPlan(title, _) = actionOnlyCTA {
            if !title.hasPrefix("Approve: Audit CommunityOps") {
                failures.append("Expected 'Approve: Audit CommunityOps...', got '\(title)'")
            }
        } else {
            failures.append("Expected approveAgentPlan from Action: line, got \(actionOnlyCTA)")
        }

        // 3. Proposal: steps separated from core steps
        let proposalRaw = """
        Step 1 [approve_agent_plan]: Audit the 31 CommunityOps posts
        Step 2 [approve_agent_plan]: Proposal: Add FAQ schema to top 5 posts (based on GSC impressions)
        """
        let propClass = classifyUncached(
            item: emptyItem,
            record: nil,
            parsed: nil,
            rawText: proposalRaw,
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if propClass.coreSteps.count != 1 || propClass.proposalSteps.count != 1 {
            failures.append("Expected 1 core step and 1 proposal step, got core=\(propClass.coreSteps.count) proposal=\(propClass.proposalSteps.count)")
        } else if !propClass.proposalSteps[0].title.hasPrefix("Add FAQ schema") {
            failures.append("Proposal prefix not stripped: '\(propClass.proposalSteps[0].title)'")
        }

        // 4. Flags / issues parsing including "see step N"
        let flagRaw = """
        ## Flags / issues
        - Invoice INV-0001-0004 is still open in Stripe (see step 1)
        - Missing reply recipient address
        Flag: Check recurring billing before emailing (see step 2)
        """
        let flags = V2FlagParser.parse(from: flagRaw)
        if flags.count != 3 {
            failures.append("Expected 3 flags, got \(flags.count): \(flags)")
        } else {
            if flags[0].fixStepIndex != 1 {
                failures.append("Flag 0 expected fixStepIndex 1, got \(String(describing: flags[0].fixStepIndex))")
            }
            if flags[1].fixStepIndex != nil {
                failures.append("Flag 1 expected nil fixStepIndex, got \(String(describing: flags[1].fixStepIndex))")
            }
            if flags[2].fixStepIndex != 2 {
                failures.append("Flag 2 expected fixStepIndex 2, got \(String(describing: flags[2].fixStepIndex))")
            }
        }

        // 5. Assigned to: lines do not create action steps
        let assignedOnlyClass = classifyUncached(
            item: emptyItem,
            record: nil,
            parsed: nil,
            rawText: "Assigned to: Growth Bot via Codex",
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if !assignedOnlyClass.steps.isEmpty {
            failures.append("Expected 0 steps for Assigned to line only, got \(assignedOnlyClass.steps)")
        }

        // 6. Flag blocker filtering (Thread header / deadline / pricing hidden; blockers kept)
        let noisyFlags = V2FlagParser.parse(from: """
        ## Flags / issues
        - Email draft missing thread header
        - Deadline wording: no deadline
        - Fully priced at $600/mo in October
        - Missing recipient email address
        - Unresolved placeholder [need: deck link]
        """)
        let partitioned = V2FlagParser.partitionBlockers(noisyFlags)
        if partitioned.blockers.count != 2 {
            failures.append("Expected 2 blocker flags, got \(partitioned.blockers.count): \(partitioned.blockers)")
        }
        if partitioned.informational.count != 3 {
            failures.append("Expected 3 informational flags, got \(partitioned.informational.count): \(partitioned.informational)")
        }

        // 7. Waiting card recommending Mark done surfaces .markDone CTA and suppresses bogus email flag
        var ryanItem = TodoItem(title: "Ryan Brooks: Follow up with Ryan on the requested brand-name work")
        ryanItem.status = .waiting
        let ryanRaw = """
        Agent's take:
        • Source check 20 Nov: Ryan replied on 19 Oct at 22:33 in "Re: Small request about our brand name" ("Updated here. TY!").
        • Recommendation: mark this Done. No message needed.
        Action: Mark Done: Ryan updated the brand name on 19 Oct
        Step 1 [mark_done]: Mark Done: Ryan updated the brand name on 19 Oct
        ## Flags / issues
        - Email draft missing recipient (To: Name <email>).
        First seen 2026-10-15 via Email.
        """
        let ryanClass = classifyUncached(
            item: ryanItem,
            record: nil,
            parsed: nil,
            rawText: ryanRaw,
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if case .markDone = ryanClass.primaryCTA {
            if !ryanClass.flags.isEmpty {
                failures.append("Expected bogus email flag suppressed on markDone card, got \(ryanClass.flags)")
            }
        } else {
            failures.append("Expected .markDone primaryCTA for waiting Ryan Brooks card, got \(ryanClass.primaryCTA)")
        }

        // 8. Waiting card recommending Archive surfaces .archive CTA
        var inactiveLeadItem = TodoItem(title: "CommunityOps (Camille Laurent): Check replies")
        inactiveLeadItem.status = .waiting
        let inactiveLeadRaw = """
        Agent's take:
        • No reply after two touches. Archive the inactive lead.
        Action: Mark Archive: no response to the 28 Oct reply or 6 Nov follow-up
        Step 1 [approve_agent_plan]: Mark Archive: no response to the 28 Oct reply or 6 Nov follow-up
        """
        let inactiveLeadClass = classifyUncached(
            item: inactiveLeadItem,
            record: nil,
            parsed: nil,
            rawText: inactiveLeadRaw,
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if case .archive = inactiveLeadClass.primaryCTA {
            // ok
        } else {
            failures.append("Expected .archive primaryCTA for inactive lead card, got \(inactiveLeadClass.primaryCTA)")
        }

        // 9. Source context extraction detects Gmail + subject + clickable Gmail search URL
        if let ctx = V2SourceContext.resolve(item: ryanItem, record: nil, rawProposedAction: ryanRaw, notionURL: nil) {
            if ctx.channel != .gmail || ctx.openURL?.host?.contains("mail.google.com") != true {
                failures.append("Expected Gmail source context with mail.google.com URL, got \(ctx)")
            }
        } else {
            failures.append("Expected non-nil V2SourceContext for Ryan Brooks card")
        }

        // 10. Structured plan parser splits Vela Goods-style plan into clean steps + extracted outbound email draft
        let velagoodsRaw = """
        Agent's take:
        • Chris sent the PulseTrack artwork on 10 Nov.
        Action: Apply the PulseTrack branding and approve the live confirmation
        Step 1 [approve_agent_plan]: Apply the PulseTrack branding and approve the live confirmation
        - Replace the Vela Goods logo with PulseTrack_Logo.png.
        - Open a customer share link as a viewer and verify both marks render legibly.
        - Once the shared view passes the check, approve this reply in Re: PT Logo to Chris Taylor ctaylor@velagoods.example, keeping Nora Shaw on cc.
        Hey Chris,
        The customer-sharing view now uses the larger PulseTrack logo.
        Thanks,
        Alex
        ---
        Agent notes / sources
        Prepared by TaskBoard Brain, 20 Nov 2026.
        """
        let plan = V2StructuredPlanParser.parse(rawText: velagoodsRaw, stripAgentTake: true, stripActionSummary: true)
        if plan.steps.count < 2 {
            failures.append("Expected >= 2 clean steps for Vela Goods plan, got \(plan.steps)")
        }
        if let emb = plan.embeddedDraft {
            if emb.channel != .email || emb.toLine?.contains("ctaylor@velagoods.example") != true || emb.subjectLine != "Re: PT Logo" || emb.ccLine != "Nora Shaw" {
                failures.append("Unexpected embedded draft metadata: \(emb)")
            }
        } else {
            failures.append("Expected embedded email draft extracted from Vela Goods plan")
        }

        // 11. Vela Goods prose Slack DM classifies as direct .sendSlack (never Grok detour) and suppresses bogus email flags
        let velagoodsProseRaw = """
        Check with John today. Slack DM to John in Acme Slack:
        hey John! Vela Goods answered the MediaPulse questions. Chris wants an estimate and timeline on our call tomorrow. what would you estimate for the build? ty!
        ## Flags / issues
        - Email draft missing recipient (To: Name <email>).
        """
        var velagoodsItem = TodoItem(
            title: "Vela Goods (Chris Taylor): Bring an estimate and timeline for the MediaPulse to DataPipe connector to the Tue 24 Nov call",
            source: "Email"
        )
        velagoodsItem.origin = .email
        let velagoodsParsed = V2DraftParser.parseUncached(item: velagoodsItem, overrideRaw: velagoodsProseRaw)
        let velagoodsClass = classifyUncached(
            item: velagoodsItem,
            record: nil,
            parsed: velagoodsParsed,
            rawText: velagoodsProseRaw,
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if case .sendSlack = velagoodsClass.primaryCTA {
            if !velagoodsClass.flags.isEmpty {
                failures.append("Expected bogus email flag suppressed on Slack DM card, got \(velagoodsClass.flags)")
            }
        } else {
            failures.append("Expected .sendSlack primaryCTA for Vela Goods prose Slack DM, got \(velagoodsClass.primaryCTA)")
        }

        // 12. Ready email wrapped in single Step 1 [approve_agent_plan] unlocks direct .sendEmail
        let laurenRaw = """
        Step 1 [approve_agent_plan]: Lauren said on 20 Nov they will take a look for their existing clients. Ask which three, then set them up.
        To: Morgan Reed mreed@harboragency.example
        Subject: Re: Testing Acme Analytics?
        Hey Lauren,
        Which three clients would you like to start with?
        Thanks,
        Alex
        """
        var laurenItem = TodoItem(title: "Harbor Agency (Morgan Reed): Set up trial", source: "Email")
        laurenItem.origin = .email
        let laurenParsed = V2DraftParser.parseUncached(item: laurenItem, overrideRaw: laurenRaw)
        let laurenClass = classifyUncached(
            item: laurenItem,
            record: nil,
            parsed: laurenParsed,
            rawText: laurenRaw,
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if case .sendEmail = laurenClass.primaryCTA {
            // ok
        } else {
            failures.append("Expected .sendEmail primaryCTA for Lauren ready email wrapped in approve_agent_plan, got \(laurenClass.primaryCTA)")
        }

        // 13. Redundant approve_agent_plan wrapper around a ready Slack DM collapses cleanly to direct .sendSlack
        let doitSlackRaw = """
        Action: Approve to run these:
        Step 1 [approve_agent_plan]: Other: Approve: Send Slack DM to Jordan Lee in Acme Analytics Slack (card card-a1424050ff)
        Step 2 [approve_agent_plan]: Proposal: Build a branded one-page scope proposal for Vela Goods (card card-e716c8b9f4)
        Step 3 [send_slack]: Post Slack reply to DM with Jordan Lee (card card-1dc8ce4bed)
        Channel type: Slack
        Workspace: Acme Analytics
        Channel: DM with Jordan Lee

        hey John! What would you estimate for the build? ty!
        """
        let doitParsed = V2DraftParser.parseUncached(item: velagoodsItem, overrideRaw: doitSlackRaw)
        let doitClass = classifyUncached(
            item: velagoodsItem,
            record: nil,
            parsed: doitParsed,
            rawText: doitSlackRaw,
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if doitClass.coreSteps.count != 1 || doitClass.coreSteps.first?.type != .sendSlack {
            failures.append("Expected redundant Slack approve wrapper collapsed to 1 sendSlack core step, got \(doitClass.coreSteps)")
        }
        if case .sendSlack = doitClass.primaryCTA {
            // ok
        } else {
            failures.append("Expected .sendSlack primaryCTA after collapsing redundant Slack wrapper, got \(doitClass.primaryCTA)")
        }

        return failures
    }
}
#endif
