#if os(macOS)
import AppKit
import Shared
import SwiftUI

private struct V2CardBadge: Identifiable {
    let id: String
    let label: String
    let tint: Color
    var pulsing: Bool = false
    var helpText: String? = nil
}

struct V2Card: View {
    let item: TodoItem
    let kind: TaskKind
    let effectivePriority: TodoPriority?
    var person: String? = nil
    var density: V2CardDensity = .compact
    var labelStyle: V2CardLabelStyle = .outline
    var pickedUpLabel: String? = nil
    var precomputedTitle: String? = nil
    var precomputedHasDraft: Bool? = nil
    var precomputedAssignedAgent: String? = nil
    var precomputedAssignedEngine: String? = nil
    var precomputedProposalPreview: String? = nil
    var precomputedIsProactive: Bool = false
    var hasPrecomputedAssignment: Bool = false
    var liveSession: V2LiveAgentSession? = nil
    var reviewItem: V2AgentReviewItem? = nil
    var deliverables: [V2DeliverableItem] = []
    var reconcileHighlight: V2ReconcileHighlight? = nil
    var agentSignal: V2AgentCardSignal? = nil
    var hasUnreadSignal: Bool = false
    let isSelected: Bool
    let isRevisionRequested: Bool
    let notionURL: URL?
    let onSelect: () -> Void
    let onOpenDetail: () -> Void
    let onMove: (TodoStatus) -> Void
    let onMarkDone: () -> Void
    var onScheduleFollowUp: ((V2FollowUpPreset) -> Void)? = nil

    @State private var hovered = false

    private var cleanClient: String? {
        guard let c = item.client?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty else {
            return nil
        }
        return c
    }

    private var cleanPerson: String? {
        guard let p = person?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else {
            return nil
        }
        if let c = cleanClient, c.caseInsensitiveCompare(p) == .orderedSame {
            return nil
        }
        return p
    }

    var body: some View {
        let compact = density == .compact
        // Only surface genuinely urgent blocker signals (e.g. "Chief of staff got stuck" or "Needs your input")
        // on Kanban cards; skip routine column-move notices like "Moved to agent review".
        let urgentSignal: V2AgentCardSignal? = {
            guard let sig = agentSignal, sig.notificationKind.isUrgent else { return nil }
            return sig
        }()
        let cardBorder = V2CardSignalStyling.border(
            signal: liveSession == nil ? urgentSignal : nil,
            isUnread: hasUnreadSignal,
            isSelected: isSelected,
            hovered: hovered
        )
        let resolvedAssignment: (agent: String, engine: String)? = {
            if hasPrecomputedAssignment {
                if let a = precomputedAssignedAgent, let e = precomputedAssignedEngine {
                    return (agent: a, engine: e)
                }
                return nil
            }
            return V2Assignment.parse(item: item)
        }()
        let badges = buildBadges(resolvedAssignment: resolvedAssignment)
        let due = V2TextHelpers.dueDisplay(item)
        let showUnreadDot = (liveSession == nil && urgentSignal != nil && hasUnreadSignal)

        VStack(alignment: .leading, spacing: compact ? 7 : 9) {
            // 1. Midnight eyebrow: Client + Person (+ subtle unread signal dot)
            if cleanClient != nil || cleanPerson != nil || showUnreadDot {
                HStack(spacing: 6) {
                    if let client = cleanClient {
                        Text(client)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if let personName = cleanPerson {
                        Text(personName)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(V2Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if showUnreadDot, let sig = urgentSignal {
                        Circle()
                            .fill(sig.notificationKind.accentColor)
                            .frame(width: 6.5, height: 6.5)
                            .help(V2PlainText.humanize(sig.headline))
                    }
                }
            }

            // 2. Title (SF Pro medium 13.5pt, max 2 lines)
            Text(precomputedTitle ?? V2PlainText.humanize(item.title))
                .font(V2Theme.cardTitle)
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(1.5)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            // 3. Inline metadata row: [Source icon + Source] · Kind   [right-aligned date]
            HStack(spacing: 5) {
                HStack(spacing: 4.5) {
                    V2SourceIconView(SourceIcon(item: item), size: 12)
                    Text(item.displayOrigin.label)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(1)
                }
                .fixedSize()

                Text("·")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)

                Text(kind.label)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(V2Theme.textTertiary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let due {
                    let isFollowUpReminder = item.status == .waiting
                    let remindColor = due.isOverdue
                        ? V2Theme.overdueRed
                        : (isFollowUpReminder ? V2Theme.statusColor(.waiting) : V2Theme.textTertiary)
                    HStack(spacing: 3.5) {
                        Image(systemName: isFollowUpReminder ? "bell.fill" : "clock")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(isFollowUpReminder ? "Remind \(due.label)" : due.label)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(remindColor)
                    .fixedSize()
                } else if let pickedUpLabel {
                    HStack(spacing: 3.5) {
                        Image(systemName: "clock")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(pickedUpLabel)
                            .font(.system(size: 11, weight: .regular).monospacedDigit())
                    }
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize()
                    .help("Added \(pickedUpLabel)")
                }
            }

            // 4. Colored Agent activity / signal / proposal preview strip (2-line readable)
            if let liveSession {
                VStack(alignment: .leading, spacing: 3.5) {
                    HStack(alignment: .center, spacing: 6) {
                        V2PulsingDot(color: V2Theme.focusBlue, size: 6)
                        Text(liveSession.friendlyAgent)
                            .font(.system(size: 11.8, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        V2LiveElapsedLabel(
                            startedDate: liveSession.startedDate,
                            fallbackSeconds: liveSession.elapsedSeconds
                        )
                        .foregroundStyle(V2Theme.focusBlue)
                    }
                    if !liveSession.displayActivity.isEmpty {
                        Text(liveSession.displayActivity)
                            .font(.system(size: 11.3, weight: .regular))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineSpacing(1.5)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.focusBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(V2Theme.focusBlue.opacity(0.32), lineWidth: 1)
                )
            } else if let urgentSignal {
                V2CardSignalStrip(
                    signal: urgentSignal,
                    isUnread: hasUnreadSignal,
                    compact: compact
                )
            } else if let proposalPreview = effectiveProposalPreview {
                let isProactive = precomputedIsProactive || reviewItem?.proactive == true
                let proposalAccent: Color = isProactive ? V2Theme.focusBlue : V2Theme.statusColor(.agentReview)
                HStack(alignment: .top, spacing: 6.5) {
                    Image(systemName: isProactive ? "lightbulb.fill" : "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(proposalAccent)
                        .padding(.top, 2)
                    Text(proposalPreview)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary.opacity(0.88))
                        .lineSpacing(1.8)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(proposalAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(proposalAccent.opacity(0.30), lineWidth: 1)
                )
            } else if !compact, let assigned = resolvedAssignment {
                HStack(spacing: 5) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                    Text(V2PlainText.humanizeAssignment(agent: assigned.agent, engine: nil, compact: true))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            // 5. Minimalist single-row Outline status chips (max 2 visible + "+N" overflow, zero emoji clutter)
            if !badges.isEmpty {
                let shown = Array(badges.prefix(2))
                let overflow = badges.count > 2 ? Array(badges.dropFirst(2)) : []

                HStack(spacing: 5) {
                    ForEach(shown) { badge in
                        V2StyledChip(
                            text: badge.label,
                            tint: badge.tint,
                            style: labelStyle,
                            pulsingDot: badge.pulsing
                        )
                        .help(badge.helpText ?? badge.label)
                    }

                    if !overflow.isEmpty {
                        V2StyledChip(
                            text: "+\(overflow.count)",
                            tint: V2Theme.textSecondary,
                            style: .outline,
                            muted: true
                        )
                        .fixedSize()
                        .help(overflow.map(\.label).joined(separator: ", "))
                    }

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, compact ? 13 : 14)
        .padding(.vertical, compact ? 12.5 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(
            V2Theme.cardShape.strokeBorder(
                cardBorder.color,
                lineWidth: cardBorder.lineWidth
            )
        )
        .shadow(
            color: isSelected
                ? V2Theme.focusBlue.opacity(0.16)
                : (hovered ? V2Theme.cardHoverShadow : V2Theme.cardShadow),
            radius: isSelected ? 4 : (hovered ? 8 : 2.5),
            y: isSelected ? 0 : (hovered ? 3 : 1)
        )
        .contentShape(V2Theme.cardShape)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
        .onTapGesture(count: 2) {
            onSelect()
            onOpenDetail()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .draggable(item.id)
        .contextMenu {
            cardContextMenu
        }
    }

    private var effectiveProposalPreview: String? {
        if let p = precomputedProposalPreview, !p.isEmpty {
            return p
        }
        if let review = reviewItem, review.proactive, let pt = review.summaryPoints.first {
            let clean = V2PlainText.humanize(pt).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { return clean }
        }
        return nil
    }

    private func buildBadges(resolvedAssignment: (agent: String, engine: String)?) -> [V2CardBadge] {
        var out: [V2CardBadge] = []
        let hasDraft = precomputedHasDraft ?? V2ActionParseCache.shared.hasMessageDraft(for: item)
        let localAppItem = deliverables.first(where: \.isLocalApp)
        let hasVideo = deliverables.contains(where: \.isVideo)
        let hasArchive = deliverables.contains(where: \.isArchive)
        let hasHTMLPreview = deliverables.contains(where: \.isHTMLPreview)
        let hasDeliverable = !deliverables.isEmpty
        let isAgentWorking = (liveSession != nil) || item.status == .inProgress
        let isAgentReview = !isAgentWorking && (reviewItem != nil || item.status == .agentReview)

        if let highlight = reconcileHighlight {
            out.append(V2CardBadge(
                id: "reconcile",
                label: V2PlainText.humanize(highlight.bannerTitle),
                tint: highlight.accentColor,
                helpText: V2PlainText.humanize(highlight.summary)
            ))
        }

        if isAgentWorking && liveSession == nil {
            let agentLabel: String = {
                if let assigned = resolvedAssignment {
                    return "\(V2PlainText.friendlyAgentName(assigned.agent)) working"
                }
                return "Agent working"
            }()
            out.append(V2CardBadge(
                id: "working",
                label: agentLabel,
                tint: V2Theme.focusBlue,
                pulsing: true
            ))
        }

        if isRevisionRequested {
            out.append(V2CardBadge(
                id: "revision",
                label: "Changes requested",
                tint: V2Theme.revisionOrange
            ))
        }

        if hasDeliverable {
            let delivColor = localAppItem != nil
                ? V2Theme.doneGreen
                : (hasVideo ? V2Theme.focusBlue : V2Theme.statusColor(.agentReview))
            let delivText: String = {
                if let localAppItem {
                    return (localAppItem.live ?? false) ? "Localhost live" : "Localhost ready"
                }
                if hasVideo { return "Video ready" }
                if hasHTMLPreview { return "Preview ready" }
                if hasArchive { return "File ready" }
                return "Work ready"
            }()
            out.append(V2CardBadge(
                id: "deliverable",
                label: delivText,
                tint: delivColor,
                pulsing: (localAppItem?.live ?? false)
            ))
        } else if isAgentReview {
            out.append(V2CardBadge(
                id: "review",
                label: reviewItem?.pillarLabel ?? "Ready for review",
                tint: V2Theme.statusColor(.agentReview)
            ))
        }

        if precomputedIsProactive || reviewItem?.proactive == true {
            out.append(V2CardBadge(
                id: "proactive",
                label: "Proactive",
                tint: V2Theme.focusBlue
            ))
        }

        if hasDraft {
            out.append(V2CardBadge(
                id: "draft",
                label: "Draft ready",
                tint: V2Theme.focusBlue
            ))
        }

        if let priority = effectivePriority, priority != .low {
            out.append(V2CardBadge(
                id: "priority",
                label: priority.rawValue.capitalized,
                tint: V2Theme.priorityColor(priority)
            ))
        }

        return out
    }

    @ViewBuilder
    private var cardContextMenu: some View {
        Button("Open task") {
            onSelect()
            onOpenDetail()
        }
        if item.status != .done {
            Button("Mark done") { onMarkDone() }
        }
        if item.status != .backlog && item.status != .done && item.status != .archived {
            Button("Move to Backlog") { onMove(.backlog) }
        }
        if let onScheduleFollowUp, item.status != .done && item.status != .archived {
            Menu("Follow-up reminder") {
                ForEach(V2FollowUpPreset.allCases) { preset in
                    let lbl = V2FollowUpPreset.shortDisplayLabel(preset.targetDate())
                    Button("\(preset.label) (\(lbl))") { onScheduleFollowUp(preset) }
                }
            }
        }
        Menu("Move to") {
            ForEach(TodoStatus.allCases.filter { $0 != item.status }, id: \.self) { status in
                Button(V2Theme.statusShortLabel(status)) { onMove(status) }
            }
        }
        if let url = item.url {
            Divider()
            Button("Open original link") { NSWorkspace.shared.open(url) }
        }
        if let notionURL, notionURL != item.url {
            Button("Open in Notion") { NSWorkspace.shared.open(notionURL) }
        }
    }
}

/// Minimalist Midnight-style table row (Client | Person | Task | Status | Due | Source | Added)
/// with TaskBoard Brain status & semantic colors.
struct V2ListRow: View {
    let item: TodoItem
    let kind: TaskKind
    let effectivePriority: TodoPriority?
    var person: String? = nil
    var labelStyle: V2CardLabelStyle = .outline
    var pickedUpLabel: String? = nil
    var precomputedTitle: String? = nil
    var precomputedHasDraft: Bool? = nil
    var reconcileHighlight: V2ReconcileHighlight? = nil
    var agentSignal: V2AgentCardSignal? = nil
    var hasUnreadSignal: Bool = false
    let isSelected: Bool
    let isRevisionRequested: Bool
    let notionURL: URL?
    let onSelect: () -> Void
    let onOpenDetail: () -> Void
    let onMove: (TodoStatus) -> Void
    let onMarkDone: () -> Void
    var onScheduleFollowUp: ((V2FollowUpPreset) -> Void)? = nil

    @State private var hovered = false

    private var cleanClient: String? {
        guard let c = item.client?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty else { return nil }
        return c
    }

    private var cleanPerson: String? {
        guard let p = person?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return nil }
        if let c = cleanClient, c.caseInsensitiveCompare(p) == .orderedSame { return nil }
        return p
    }

    private var primarySignalBadge: (label: String, tint: Color, pulsing: Bool, help: String)? {
        if let sig = agentSignal {
            let text = V2PlainText.humanize(sig.headline.isEmpty ? sig.notificationKind.shortLabel : sig.headline)
            return (text, sig.notificationKind.accentColor, false, V2PlainText.humanize(sig.detail.isEmpty ? text : sig.detail))
        }
        if let hl = reconcileHighlight {
            let text = V2PlainText.humanize(hl.bannerTitle)
            return (text, hl.accentColor, false, V2PlainText.humanize(hl.summary))
        }
        if isRevisionRequested {
            return ("Changes requested", V2Theme.revisionOrange, false, "Changes requested")
        }
        if item.status == .inProgress {
            return ("Agent working", V2Theme.focusBlue, true, "Agent working")
        }
        if precomputedHasDraft ?? V2ActionParseCache.shared.hasMessageDraft(for: item) {
            return ("Draft ready", V2Theme.focusBlue, false, "Draft ready")
        }
        if let priority = effectivePriority, priority == .high {
            return ("High priority", V2Theme.priorityColor(.high), false, "High priority")
        }
        return nil
    }

    var body: some View {
        let due = V2TextHelpers.dueDisplay(item)

        HStack(spacing: 12) {
            // 1. Status dot
            Group {
                if item.status == .inProgress {
                    V2PulsingDot(color: V2Theme.statusColor(item.status), size: 7)
                } else {
                    V2StatusDot(color: V2Theme.statusColor(item.status), size: 7)
                }
            }
            .frame(width: 14, alignment: .center)

            // 2. Client
            Text(cleanClient ?? "-")
                .font(.system(size: 12.5, weight: cleanClient != nil ? .semibold : .regular))
                .foregroundStyle(cleanClient != nil ? V2Theme.textPrimary : V2Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 132, alignment: .leading)

            // 3. Person
            Text(cleanPerson ?? "-")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(cleanPerson != nil ? V2Theme.textSecondary : V2Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 118, alignment: .leading)

            // 4. Task title
            Text(precomputedTitle ?? V2PlainText.humanize(item.title))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 5. Status / Signal
            Group {
                if let badge = primarySignalBadge {
                    V2StyledChip(
                        text: badge.label,
                        tint: badge.tint,
                        style: labelStyle,
                        pulsingDot: badge.pulsing
                    )
                    .help(badge.help)
                } else {
                    Text("-")
                        .font(.system(size: 12))
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }
            .frame(width: 148, alignment: .leading)

            // 6. Due
            Text(due?.label ?? "-")
                .font(.system(size: 12, weight: due?.isOverdue == true ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(
                    due?.isOverdue == true
                        ? V2Theme.overdueRed
                        : (due != nil ? V2Theme.textSecondary : V2Theme.textTertiary)
                )
                .lineLimit(1)
                .frame(width: 72, alignment: .leading)

            // 7. Source icon
            V2SourceIconView(SourceIcon(item: item), size: 13)
                .frame(width: 26, alignment: .center)
                .help("\(item.displayOrigin.label) · \(kind.label)")

            // 8. Added / Updated
            Text(pickedUpLabel ?? "-")
                .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                .foregroundStyle(V2Theme.textTertiary)
                .lineLimit(1)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            (isSelected || hovered) ? V2Theme.surfaceRaised : Color.clear
        )
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
        .onTapGesture(count: 2) {
            onSelect()
            onOpenDetail()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .draggable(item.id)
        .contextMenu {
            Button("Open task") {
                onSelect()
                onOpenDetail()
            }
            if item.status != .done {
                Button("Mark done") { onMarkDone() }
            }
            if item.status != .backlog && item.status != .done && item.status != .archived {
                Button("Move to Backlog") { onMove(.backlog) }
            }
            if let onScheduleFollowUp, item.status != .done && item.status != .archived {
                Menu("Follow-up reminder") {
                    ForEach(V2FollowUpPreset.allCases) { preset in
                        let lbl = V2FollowUpPreset.shortDisplayLabel(preset.targetDate())
                        Button("\(preset.label) (\(lbl))") { onScheduleFollowUp(preset) }
                    }
                }
            }
            Menu("Move to") {
                ForEach(TodoStatus.allCases.filter { $0 != item.status }, id: \.self) { status in
                    Button(V2Theme.statusShortLabel(status)) { onMove(status) }
                }
            }
            if let url = item.url {
                Divider()
                Button("Open original link") { NSWorkspace.shared.open(url) }
            }
            if let notionURL, notionURL != item.url {
                Button("Open in Notion") { NSWorkspace.shared.open(notionURL) }
            }
        }
    }
}
#endif
