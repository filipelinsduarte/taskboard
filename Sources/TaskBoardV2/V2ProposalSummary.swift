#if os(macOS)
import AppKit
import Shared
import SwiftUI

// MARK: - Proposal & Recommendation Summary Model

/// Distills what an agent is proposing / recommending on proactive, research, audit, and strategy cards
/// so Alex sees the actual recommendation immediately on the board card, at the top of the Action tab,
/// and clearly structured under the Work tab.
struct V2ProposalSummary: Equatable, Sendable {
    let isProactiveOrResearch: Bool
    let isProactiveBadge: Bool
    let headline: String
    let recommendations: [String]
    let proactiveIdeas: [String]
    let keyFindings: [String]
    let draftBriefMarkdown: String
    let cardPreview: String?

    var hasWorkContent: Bool {
        !headline.isEmpty
            || !recommendations.isEmpty
            || !proactiveIdeas.isEmpty
            || !keyFindings.isEmpty
            || !draftBriefMarkdown.isEmpty
    }
}

enum V2ProposalSummaryExtractor {
    private static let proactiveIdeaPrefix = #/(?i)^proactive\s+(?:idea|suggestion)(?:\s+[^:]{0,48})?\s*:\s*/#
    private static let bestPlayPrefix = #/(?i)^(?:best\s+play(?:\s+today)?|recommended\s+play|top\s+recommendation|recommendation|my\s+recommendation(?:\s+is)?|decision\s+(?:needed|requested|for\s+you)|ready\s+for\s+approval|verdict)\s*:\s*/#
    private static let readyBoilerplatePrefix = #/(?i)^ready\s+(?:to\s+send|for\s+review|for\s+one-click\s+review)\s*:/#

    /// Fast card-level preview computed off-main in `V2DerivedItemCache` so Kanban scrolling stays instant.
    static func cardSummary(for item: TodoItem, reviewItem: V2AgentReviewItem? = nil) -> (preview: String?, isProactive: Bool) {
        let titleLow = item.title.lowercased()
        let raw = item.proposedAction ?? ""
        let rawLow = raw.lowercased()

        let isProactive = (reviewItem?.proactive == true)
            || titleLow.hasPrefix("proactive")
            || titleLow.contains("opportunity (")
            || rawLow.contains("proactive idea:")
            || rawLow.contains("best play today:")
            || rawLow.contains("proposal:")

        let isResearchOrAudit = isProactive
            || titleLow.contains("full client audit")
            || titleLow.contains("30-day")
            || titleLow.contains("30 day")
            || titleLow.contains("gap report")
            || titleLow.contains("competitor")
            || titleLow.contains("research")
            || titleLow.contains("workflow pages")
            || rawLow.contains("decision requested")
            || rawLow.contains("decision needed:")
            || rawLow.contains("draft:\n# ")

        guard isResearchOrAudit else {
            return (nil, isProactive)
        }

        let summary = extract(
            item: item,
            parsed: V2ActionParseCache.shared.parsedAction(for: item),
            classification: nil,
            reviewItem: reviewItem,
            deliverables: []
        )
        return (summary.cardPreview, isProactive)
    }

    static func extract(
        item: TodoItem,
        parsed: V2ParsedProposedAction?,
        classification: V2ActionClassification?,
        reviewItem: V2AgentReviewItem?,
        deliverables: [V2DeliverableItem]
    ) -> V2ProposalSummary {
        let raw = item.proposedAction ?? ""
        let titleLow = item.title.lowercased()
        let rawLow = raw.lowercased()

        let structured: V2StructuredPlan? = {
            guard !raw.isEmpty else { return nil }
            return V2StructuredPlanParser.parse(
                rawText: raw,
                stripAgentTake: true,
                stripActionSummary: false
            )
        }()

        let agentTake = parsed?.agentTake ?? []
        var proactiveIdeas: [String] = []
        var explicitRecs: [String] = []
        var keyFindings: [String] = []

        for point in agentTake {
            let cleaned = V2PlainText.humanize(point)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            if cleaned.firstMatch(of: readyBoilerplatePrefix) != nil { continue }

            let unbolded = cleaned.replacingOccurrences(of: "**", with: "")
            if unbolded.firstMatch(of: proactiveIdeaPrefix) != nil {
                let body = unbolded.replacing(proactiveIdeaPrefix, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    proactiveIdeas.append(body)
                }
            } else if unbolded.firstMatch(of: bestPlayPrefix) != nil {
                explicitRecs.append(unbolded)
            } else {
                keyFindings.append(unbolded)
            }
        }

        // Collect concrete recommended steps (from classification or structured parser)
        var stepRecs: [String] = []
        if let classification {
            for step in classification.proposalSteps + classification.coreSteps {
                let clean = V2StructuredPlanParser.cleanStepText(step.title)
                let humanized = V2PlainText.humanize(clean)
                if !humanized.isEmpty && !isGenericSendStep(humanized) {
                    stepRecs.append(humanized)
                }
            }
        } else if let structured {
            for step in structured.steps {
                let humanized = V2PlainText.humanize(step)
                if !humanized.isEmpty && !isGenericSendStep(humanized) {
                    stepRecs.append(humanized)
                }
            }
        }

        // Also check reviewItem.summaryPoints for concise takeaways if agentTake was empty
        if explicitRecs.isEmpty && keyFindings.isEmpty, let reviewItem {
            for pt in reviewItem.summaryPoints {
                let clean = V2PlainText.humanize(pt).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean.firstMatch(of: readyBoilerplatePrefix) == nil else { continue }
                if clean.firstMatch(of: proactiveIdeaPrefix) != nil {
                    let body = clean.replacing(proactiveIdeaPrefix, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { proactiveIdeas.append(body) }
                } else {
                    keyFindings.append(clean)
                }
            }
        }

        // Combine deduplicated recommendations
        var recommendations: [String] = []
        var seenKeys: Set<String> = []
        func addRec(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            guard !key.isEmpty, seenKeys.insert(key).inserted else { return }
            recommendations.append(trimmed)
        }

        for r in explicitRecs { addRec(r) }
        for s in stepRecs { addRec(s) }
        if recommendations.isEmpty,
           let actionSummary = parsed?.actionSummary,
           !actionSummary.isEmpty,
           !V2StructuredPlanParser.isBoilerplateActionSummary(actionSummary),
           !actionSummary.lowercased().hasPrefix("review and send directly") {
            addRec(V2PlainText.humanize(actionSummary))
        }

        let isProactiveBadge = (reviewItem?.proactive == true)
            || titleLow.hasPrefix("proactive")
            || titleLow.contains("opportunity (")
            || !(classification?.proposalSteps.isEmpty ?? true)

        let isProactiveOrResearch = isProactiveBadge
            || !proactiveIdeas.isEmpty
            || !deliverables.isEmpty
            || !(structured?.draftMarkdown.isEmpty ?? true)
            || titleLow.contains("full client audit")
            || titleLow.contains("30-day")
            || titleLow.contains("30 day")
            || titleLow.contains("gap report")
            || titleLow.contains("competitor")
            || titleLow.contains("research")
            || rawLow.contains("decision requested")
            || rawLow.contains("best play")

        // Pick the sharpest 1-line headline describing what the agent is proposing
        let headline: String = {
            if let firstExplicit = explicitRecs.first {
                return stripLeadLabel(firstExplicit)
            }
            if let firstStep = stepRecs.first {
                if stepRecs.count >= 2 {
                    return firstSentence(firstStep)
                }
                return firstStep
            }
            if let firstIdea = proactiveIdeas.first {
                return firstSentence(firstIdea)
            }
            if let actionSummary = parsed?.actionSummary,
               !actionSummary.isEmpty,
               !V2StructuredPlanParser.isBoilerplateActionSummary(actionSummary),
               !actionSummary.lowercased().hasPrefix("review and send directly") {
                return firstSentence(V2PlainText.humanize(actionSummary))
            }
            if let firstFinding = keyFindings.first {
                return firstSentence(firstFinding)
            }
            return ""
        }()

        // Build compact Kanban card preview line (only when genuinely informative & distinct from the title)
        let cardPreview: String? = {
            guard isProactiveOrResearch else { return nil }
            let candidate: String
            if let firstExplicit = explicitRecs.first {
                candidate = stripLeadLabel(firstExplicit)
            } else if !stepRecs.isEmpty {
                candidate = stepRecs.prefix(2).map { compactPhrase($0, maxLen: 64) }.joined(separator: " + ")
            } else if let firstIdea = proactiveIdeas.first {
                candidate = firstSentence(firstIdea)
            } else if let firstFinding = keyFindings.first {
                candidate = firstSentence(firstFinding)
            } else {
                return nil
            }
            let clipped = compactPhrase(candidate, maxLen: 128)
            guard !clipped.isEmpty else { return nil }
            // Avoid repeating the title verbatim
            if titleLow.contains(clipped.lowercased().prefix(32)) {
                if let fallbackIdea = proactiveIdeas.first {
                    return compactPhrase(firstSentence(fallbackIdea), maxLen: 128)
                }
                return nil
            }
            return clipped
        }()

        return V2ProposalSummary(
            isProactiveOrResearch: isProactiveOrResearch,
            isProactiveBadge: isProactiveBadge,
            headline: headline,
            recommendations: Array(recommendations.prefix(5)),
            proactiveIdeas: Array(proactiveIdeas.prefix(3)),
            keyFindings: Array(keyFindings.prefix(5)),
            draftBriefMarkdown: structured?.draftMarkdown ?? "",
            cardPreview: cardPreview
        )
    }

    private static func isGenericSendStep(_ text: String) -> Bool {
        let low = text.lowercased()
        return low.hasPrefix("send email reply below")
            || low.hasPrefix("post slack reply to")
            || low.hasPrefix("send slack message to")
            || low.hasPrefix("review and send directly")
    }

    private static func stripLeadLabel(_ text: String) -> String {
        text.replacing(bestPlayPrefix, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstSentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 120 else { return trimmed }
        if let dotRange = trimmed.range(of: ". "),
           trimmed.distance(from: trimmed.startIndex, to: dotRange.lowerBound) >= 24 {
            return String(trimmed[..<dotRange.lowerBound]) + "."
        }
        return String(trimmed.prefix(135)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func compactPhrase(_ text: String, maxLen: Int) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard oneLine.count > maxLen else { return oneLine }
        let idx = oneLine.index(oneLine.startIndex, offsetBy: maxLen)
        let prefix = String(oneLine[..<idx])
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > maxLen / 2 {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }

    // MARK: - Self-Test

    static func selfTest() -> [String] {
        var failures: [String] = []

        // 1. Proactive (Distribution) extracts Best play headline + Proactive idea + Draft brief
        var distItem = TodoItem(title: "Proactive (Distribution): Distribution opportunity (2026-11-24)")
        distItem.proposedAction = """
        Agent's take:
        • Best play today: a new example.com guide, "How to Track Brand Mentions in Perplexity". Full article drafted.
        • Why: 14 searches showed 1,580 impressions for 0 clicks.
        • Proactive idea: activate the Reddit citations study once John fixes the 404.
        Action: Approve to run these:
        Step 1 [approve_agent_plan]: Other: Approve: Hand Perplexity tracking guide to the blog pipeline as an unpublished Sanity draft
        Draft:
        # Distribution play: "How to Track Brand Mentions in Perplexity"
        """
        let distSummary = extract(
            item: distItem,
            parsed: V2DraftParser.parseUncached(item: distItem),
            classification: nil,
            reviewItem: nil,
            deliverables: []
        )
        if !distSummary.isProactiveBadge || !distSummary.hasWorkContent {
            failures.append("Distribution proposal should be flagged proactive with work content")
        }
        if !distSummary.headline.contains("How to Track Brand Mentions in Perplexity") {
            failures.append("Distribution headline missed best play: '\(distSummary.headline)'")
        }
        if distSummary.proactiveIdeas.count != 1 {
            failures.append("Distribution expected 1 proactive idea, got \(distSummary.proactiveIdeas)")
        }
        if distSummary.cardPreview == nil {
            failures.append("Distribution expected non-nil Kanban cardPreview")
        }

        // 2. Northstar full client audit extracts steps + 2 proactive ideas + card preview
        var protoItem = TodoItem(title: "Northstar: Review full client audit, open promises & updated Content Workflow v4.1 30-day plan")
        protoItem.client = "Northstar"
        protoItem.proposedAction = """
        Agent's take:
        • Reviewed the overnight audit and 30-day plan.
        • Decision needed: move Article 7 to Thu 26 or Fri 27 Nov until Michael answers free-credit licensing.
        • Proactive idea: offer Michael a 3-email Resend sequence for the 0.7% workflow conversion gap.
        • Proactive idea: run a 2-video YouTube pilot using Manager access.
        Action: Approve to run these:
        Step 1 [approve_agent_plan]: Other: File Notion ticket for John: publish @hello_code_ X posts
        Step 2 [approve_agent_plan]: Other: Run the 28-30 Nov live-site tune sprint
        Step 3 [send_slack]: Post Slack reply to #acme-northstar
        Channel type: Slack
        Channel: #acme-northstar

        hey Michael! quick numbers...
        """
        let protoSummary = extract(
            item: protoItem,
            parsed: V2DraftParser.parseUncached(item: protoItem),
            classification: nil,
            reviewItem: nil,
            deliverables: []
        )
        if protoSummary.proactiveIdeas.count != 2 {
            failures.append("Northstar expected 2 proactive ideas, got \(protoSummary.proactiveIdeas)")
        }
        if protoSummary.recommendations.isEmpty {
            failures.append("Northstar expected concrete recommendations")
        }
        if protoSummary.cardPreview == nil {
            failures.append("Northstar audit expected non-nil Kanban cardPreview")
        }

        // 3. Meridian Metals audit extracts recommendation + proactive idea
        var mmgItem = TodoItem(title: "Meridian Metals (Sam Brooks): Review full client audit, open promises & v4.1 30-day US content plan")
        mmgItem.client = "Meridian Metals"
        mmgItem.proposedAction = """
        Agent's take:
        • Confirmed live: 4 of 10 posts are live.
        • Proactive idea: send Nick the deficit Short script as a Slack doc in the same thread so the YouTube promise closes today.
        Action: Approve to run these:
        Step 1 [approve_agent_plan]: Other: Fix the logo lines and spacing in the MMG blog template before post #5
        Step 2 [approve_agent_plan]: Other: Attach the deficit Short script for Nick
        """
        let mmgSummary = extract(
            item: mmgItem,
            parsed: V2DraftParser.parseUncached(item: mmgItem),
            classification: nil,
            reviewItem: nil,
            deliverables: []
        )
        if mmgSummary.recommendations.count < 2 {
            failures.append("MMG audit expected 2+ recommendations, got \(mmgSummary.recommendations)")
        }
        if mmgSummary.proactiveIdeas.count != 1 {
            failures.append("MMG audit expected 1 proactive idea, got \(mmgSummary.proactiveIdeas)")
        }

        return failures
    }
}

// MARK: - Work Tab Proposal & Research Summary Card

struct V2WorkProposalCard: View {
    let summary: V2ProposalSummary
    let agentName: String
    var compact: Bool = false
    var onCopied: ((String) -> Void)? = nil

    @State private var showAllFindings = false
    @State private var showFullBrief = false

    var body: some View {
        let friendlyAgent = V2PlainText.friendlyAgentName(agentName)

        VStack(alignment: .leading, spacing: compact ? 11 : 14) {
            // 1. Primary "What the agent is proposing" card
            VStack(alignment: .leading, spacing: compact ? 9 : 11) {
                HStack(spacing: 7) {
                    Image(systemName: "lightbulb.fill")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                    Text(summary.isProactiveBadge ? "PROACTIVE PROPOSAL" : "WHAT \(friendlyAgent.uppercased()) IS PROPOSING")
                        .font(V2Theme.sectionHeader)
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)
                    Spacer()
                    if summary.isProactiveBadge {
                        V2StyledChip(text: "Proactive", tint: V2Theme.focusBlue, style: .outline)
                    }
                }

                if !summary.headline.isEmpty {
                    Text(V2RichMarkdownParser.inlineAttributed(summary.headline, agentName: agentName))
                        .font(.system(size: compact ? 13.5 : 14.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !summary.recommendations.isEmpty {
                    VStack(alignment: .leading, spacing: compact ? 7 : 8) {
                        Text("RECOMMENDED NEXT MOVES")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.5)
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.top, 2)

                        ForEach(Array(summary.recommendations.enumerated()), id: \.offset) { idx, rec in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(V2Theme.focusBlue)
                                    .frame(width: 19, height: 19)
                                    .background(V2Theme.focusBlue.opacity(0.12), in: Circle())
                                Text(V2RichMarkdownParser.inlineAttributed(rec, agentName: agentName, autoBoldLeadIn: true))
                                    .font(compact ? .system(size: 12.5) : V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(3.5)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                if !summary.proactiveIdeas.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(summary.proactiveIdeas.enumerated()), id: \.offset) { _, idea in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(V2Theme.focusBlue)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("PROACTIVE IDEA")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .tracking(0.5)
                                        .foregroundStyle(V2Theme.focusBlue)
                                    Text(V2RichMarkdownParser.inlineAttributed(idea, agentName: agentName, autoBoldLeadIn: true))
                                        .font(compact ? .system(size: 12.5) : V2Theme.bodyRegular)
                                        .foregroundStyle(V2Theme.textPrimary)
                                        .lineSpacing(3.5)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(compact ? 9 : 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(V2Theme.focusBlue.opacity(0.28), lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .padding(compact ? 12 : 15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.focusBlue.opacity(0.26), lineWidth: 1))

            // 2. Concise research findings (separated cleanly from recommendations)
            if !summary.keyFindings.isEmpty {
                let visibleFindings = showAllFindings ? summary.keyFindings : Array(summary.keyFindings.prefix(3))
                VStack(alignment: .leading, spacing: 7) {
                    Text("RESEARCH & FINDINGS")
                        .font(V2Theme.sectionHeader)
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)

                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(visibleFindings.enumerated()), id: \.offset) { _, finding in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle()
                                    .fill(V2Theme.textTertiary)
                                    .frame(width: 4.5, height: 4.5)
                                    .offset(y: -2)
                                Text(V2RichMarkdownParser.inlineAttributed(finding, agentName: agentName, autoBoldLeadIn: true))
                                    .font(compact ? .system(size: 12.5) : V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(3.5)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if summary.keyFindings.count > 3 {
                            Button {
                                withAnimation(V2Theme.snappy) {
                                    showAllFindings.toggle()
                                }
                            } label: {
                                Text(showAllFindings ? "Show fewer findings" : "Show \(summary.keyFindings.count - 3) more findings")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(V2Theme.focusBlue)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 12)
                        }
                    }
                    .padding(compact ? 11 : 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: V2Theme.cardShape)
                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }

            // 3. Prepared research brief / draft markdown (when no external file preview exists or alongside it)
            if !summary.draftBriefMarkdown.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("PREPARED BRIEF & DRAFT")
                            .font(V2Theme.sectionHeader)
                            .tracking(0.6)
                            .foregroundStyle(V2Theme.textTertiary)
                        Spacer()
                        V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(summary.draftBriefMarkdown, forType: .string)
                            onCopied?("Draft brief copied")
                        }
                        Button {
                            withAnimation(V2Theme.snappy) {
                                showFullBrief.toggle()
                            }
                        } label: {
                            Text(showFullBrief ? "Collapse" : "Read brief")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(V2Theme.focusBlue)
                        }
                        .buttonStyle(.plain)
                    }

                    if showFullBrief || !compact {
                        V2RichMarkdownView(
                            rawMarkdown: summary.draftBriefMarkdown,
                            agentName: agentName,
                            compact: compact
                        )
                        .padding(compact ? 12 : 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(V2Theme.surface, in: V2Theme.cardShape)
                        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                    }
                }
            }
        }
    }
}
#endif
