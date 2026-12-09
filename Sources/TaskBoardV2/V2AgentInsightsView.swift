#if os(macOS)
import Foundation
import Shared
import SwiftUI

// MARK: - Deterministic Per-Agent Insights Snapshot (100% Real Telemetry)

struct V2InsightSlice: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let count: Int
    let share: Double
    let colorHex: UInt32
}

struct V2InsightSourceSlice: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let icon: SourceIcon
    let count: Int
    let share: Double
}

struct V2InsightModelSlice: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let icon: SourceIcon?
    let count: Int
    let share: Double
    let isDefaultFallback: Bool
}

struct V2AgentInsightsSnapshot: Equatable {
    let totalTasks: Int
    let completedCount: Int
    let openCount: Int
    let needsYouCount: Int
    let inProgressCount: Int
    let agentReviewCount: Int
    let waitingCount: Int
    let archivedCount: Int
    let completionRatePercent: Int
    let totalModelRuns: Int
    let avgWorkedSeconds: Int?
    let statusSlices: [V2InsightSlice]
    let taskTypeSlices: [V2InsightSlice]
    let sourceSlices: [V2InsightSourceSlice]
    let modelSlices: [V2InsightModelSlice]
    let usingDefaultModelFallback: Bool
    let topClients: [(name: String, count: Int)]
    let recentCompleted: [TodoItem]

    static func == (lhs: V2AgentInsightsSnapshot, rhs: V2AgentInsightsSnapshot) -> Bool {
        lhs.totalTasks == rhs.totalTasks
            && lhs.completedCount == rhs.completedCount
            && lhs.totalModelRuns == rhs.totalModelRuns
            && lhs.statusSlices == rhs.statusSlices
            && lhs.taskTypeSlices == rhs.taskTypeSlices
            && lhs.modelSlices == rhs.modelSlices
    }

    @MainActor
    static func build(
        for agent: V2AgentEntry,
        allItems: [TodoItem],
        allAgents: [V2AgentEntry],
        model: V2Model,
        directMessages: [V2AgentDirectMessage]
    ) -> V2AgentInsightsSnapshot {
        // Collect ALL tasks belonging to this agent (open + done + archived)
        var ownedTasks: [TodoItem] = []
        var ownedPageIDs = Set<String>()
        for item in allItems {
            let liveAgent = model.liveSession(for: item)?.friendlyAgent
            let reviewAgent = model.reviewItem(for: item)?.agent
            let ownerID = V2AgentTaskMapper.resolveAgentID(
                for: item,
                in: allAgents,
                liveSessionAgent: liveAgent,
                reviewAgent: reviewAgent
            )
            if ownerID == agent.id {
                ownedTasks.append(item)
                if let pid = model.notionPageID(for: item)?.replacingOccurrences(of: "-", with: "").lowercased() {
                    ownedPageIDs.insert(pid)
                }
            }
        }

        var statusCounts: [TodoStatus: Int] = [:]
        var kindCounts: [TaskKind: Int] = [:]
        var originCounts: [TaskOrigin: Int] = [:]
        var clientCounts: [String: Int] = [:]
        var modelCounts: [String: Int] = [:]
        var workedSamples: [Int] = []

        for item in ownedTasks {
            let st = model.effectiveStatus(for: item)
            statusCounts[st, default: 0] += 1
            kindCounts[model.kind(for: item), default: 0] += 1
            originCounts[item.displayOrigin, default: 0] += 1
            if let client = item.client?.trimmingCharacters(in: .whitespacesAndNewlines), !client.isEmpty {
                clientCounts[client, default: 0] += 1
            }
            if let assigned = V2Assignment.parse(item: item) {
                let norm = normalizeModelLabel(assigned.engine)
                if !norm.isEmpty {
                    modelCounts[norm, default: 0] += 1
                }
            }
        }

        // Pull real model runs & durations from Brain host live/recent sessions and Agent Reviews
        let agentNameLower = agent.displayName.lowercased()
        let rawNameLower = agent.rawName.lowercased()
        var seenSessionIDs = Set<String>()

        for session in Array(model.liveSessions.activeByPageID.values) + Array(model.liveSessions.recentByPageID.values) {
            guard seenSessionIDs.insert(session.sid).inserted else { continue }
            let pidNorm = session.pageID.replacingOccurrences(of: "-", with: "").lowercased()
            let sAgent = session.friendlyAgent.lowercased()
            let matches = ownedPageIDs.contains(pidNorm)
                || sAgent == agentNameLower
                || sAgent == rawNameLower
            guard matches else { continue }
            let rawModel = !session.model.isEmpty ? session.model : (!session.engineDisplay.isEmpty ? session.engineDisplay : session.engine)
            let norm = normalizeModelLabel(rawModel)
            if !norm.isEmpty {
                modelCounts[norm, default: 0] += 1
            }
            if session.elapsedSeconds > 0 {
                workedSamples.append(session.elapsedSeconds)
            }
        }

        for review in model.liveSessions.reviewByPageID.values {
            let pidNorm = review.pageID.replacingOccurrences(of: "-", with: "").lowercased()
            let rAgent = review.friendlyAgent.lowercased()
            guard ownedPageIDs.contains(pidNorm) || rAgent == agentNameLower || rAgent == rawNameLower else { continue }
            if !review.sid.isEmpty && seenSessionIDs.contains(review.sid) { continue }
            let norm = normalizeModelLabel(review.engineDisplay)
            if !norm.isEmpty {
                modelCounts[norm, default: 0] += 1
            }
        }

        // Pull real model usage & response durations from direct agent chats in TaskBoard
        for msg in directMessages where !msg.isUser {
            if let lbl = msg.modelLabel, !lbl.isEmpty {
                let norm = normalizeModelLabel(lbl)
                if !norm.isEmpty {
                    modelCounts[norm, default: 0] += 1
                }
            }
            if let secs = msg.workedSeconds, secs > 0 {
                workedSamples.append(secs)
            }
        }

        let totalTasks = ownedTasks.count
        let completedCount = statusCounts[.done] ?? 0
        let archivedCount = statusCounts[.archived] ?? 0
        let needsYouCount = statusCounts[.needsMe] ?? 0
        let inProgressCount = statusCounts[.inProgress] ?? 0
        let agentReviewCount = statusCounts[.agentReview] ?? 0
        let waitingCount = statusCounts[.waiting] ?? 0
        let openCount = totalTasks - completedCount - archivedCount
        let completionDenom = max(1, totalTasks - archivedCount)
        let completionRatePercent = totalTasks > 0 ? Int((Double(completedCount) / Double(completionDenom) * 100.0).rounded()) : 0

        let statusOrder: [(TodoStatus, String, UInt32)] = [
            (.done, "Done", 0x16A34A),
            (.needsMe, "Needs you", 0x2563EB),
            (.agentReview, "Agent review", 0x7C3AED),
            (.inProgress, "In progress", 0xEA580C),
            (.waiting, "Waiting", 0xD97706),
            (.scheduled, "Scheduled", 0x0891B2),
            (.backlog, "Backlog", 0x64748B),
            (.archived, "Archived", 0x94A3B8)
        ]
        let statusSlices: [V2InsightSlice] = statusOrder.compactMap { st, label, hex in
            let cnt = statusCounts[st] ?? 0
            guard cnt > 0 else { return nil }
            return V2InsightSlice(
                id: st.rawValue,
                label: label,
                count: cnt,
                share: totalTasks > 0 ? Double(cnt) / Double(totalTasks) : 0,
                colorHex: hex
            )
        }

        let kindPalette: [UInt32] = [0x2563EB, 0x7C3AED, 0x0D9488, 0xEA580C, 0xDB2777, 0x64748B]
        let sortedKinds = kindCounts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key.label < rhs.key.label
        }
        let taskTypeSlices: [V2InsightSlice] = sortedKinds.enumerated().map { idx, pair in
            V2InsightSlice(
                id: pair.key.rawValue,
                label: pair.key.label,
                count: pair.value,
                share: totalTasks > 0 ? Double(pair.value) / Double(totalTasks) : 0,
                colorHex: kindPalette[idx % kindPalette.count]
            )
        }

        let sortedOrigins = originCounts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key.label < rhs.key.label
        }
        let sourceSlices: [V2InsightSourceSlice] = sortedOrigins.map { origin, cnt in
            V2InsightSourceSlice(
                id: origin.rawValue,
                label: origin.label,
                icon: SourceIcon(origin: origin, gmailBacked: origin == .email),
                count: cnt,
                share: totalTasks > 0 ? Double(cnt) / Double(totalTasks) : 0
            )
        }

        let totalRecordedRuns = modelCounts.values.reduce(0, +)
        let usingDefaultModelFallback: Bool
        let modelSlices: [V2InsightModelSlice]
        if totalRecordedRuns > 0 {
            usingDefaultModelFallback = false
            let sortedModels = modelCounts.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            modelSlices = sortedModels.prefix(6).map { name, cnt in
                V2InsightModelSlice(
                    id: name,
                    label: name,
                    icon: iconForModelLabel(name),
                    count: cnt,
                    share: Double(cnt) / Double(totalRecordedRuns),
                    isDefaultFallback: false
                )
            }
        } else {
            usingDefaultModelFallback = true
            let defaultName = normalizeModelLabel(agent.model ?? "Claude Opus 5.5")
            modelSlices = [
                V2InsightModelSlice(
                    id: defaultName,
                    label: defaultName,
                    icon: iconForModelLabel(defaultName),
                    count: 1,
                    share: 1.0,
                    isDefaultFallback: true
                )
            ]
        }

        let topClients = clientCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
            }
            .prefix(8)
            .map { (name: $0.key, count: $0.value) }

        let recentCompleted = ownedTasks
            .filter {
                let st = model.effectiveStatus(for: $0)
                return st == .done || st == .agentReview
            }
            .sorted { ($0.updatedAt ?? $0.createdAt ?? .distantPast) > ($1.updatedAt ?? $1.createdAt ?? .distantPast) }
            .prefix(6)
            .map { $0 }

        let avgWorked = workedSamples.isEmpty ? nil : max(1, workedSamples.reduce(0, +) / workedSamples.count)

        return V2AgentInsightsSnapshot(
            totalTasks: totalTasks,
            completedCount: completedCount,
            openCount: openCount,
            needsYouCount: needsYouCount,
            inProgressCount: inProgressCount,
            agentReviewCount: agentReviewCount,
            waitingCount: waitingCount,
            archivedCount: archivedCount,
            completionRatePercent: completionRatePercent,
            totalModelRuns: totalRecordedRuns,
            avgWorkedSeconds: avgWorked,
            statusSlices: statusSlices,
            taskTypeSlices: taskTypeSlices,
            sourceSlices: sourceSlices,
            modelSlices: modelSlices,
            usingDefaultModelFallback: usingDefaultModelFallback,
            topClients: topClients,
            recentCompleted: recentCompleted
        )
    }

    nonisolated static func normalizeModelLabel(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return "" }
        if lower.contains("opus 5.5") || lower.contains("opus-5-5") || lower.contains("opus 5") { return "Claude Opus 5.5" }
        if lower.contains("opus 4.6") || lower.contains("opus-4-6") || lower.contains("opus") { return "Claude Opus 4.6" }
        if lower.contains("sonnet") { return "Claude Sonnet 4.6" }
        if lower.contains("haiku") { return "Claude Haiku 4.5" }
        if lower.contains("claude") { return "Claude" }
        if lower.contains("6.2-sol") || lower.contains("6.2 sol") { return "GPT-6.2 Sol" }
        if lower.contains("6.2-astra") || lower.contains("6.2 astra") { return "GPT-6.2 Astra" }
        if lower.contains("gpt-6") || lower.contains("gpt 6") || lower.contains("codex") || lower.contains("openai") || lower.contains("chatgpt") {
            return "ChatGPT (Codex)"
        }
        if lower.contains("neon") { return "Gemini 4 Neon" }
        if lower.contains("carbon") { return "Gemini 4 Carbon" }
        if lower.contains("argon") { return "Gemini 4 Argon" }
        if lower.contains("hydrogen") { return "Gemini 4 Hydrogen" }
        if lower.contains("flash") { return "Gemini 3.8 Flash" }
        if lower.contains("gemini") || lower.contains("agy") { return "Gemini 4" }
        if lower.contains("ollama") { return "Local LLM (Ollama)" }
        if lower.contains("grok") { return "TaskBoard Brain" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func iconForModelLabel(_ label: String) -> SourceIcon? {
        let lower = label.lowercased()
        if lower.contains("claude") || lower.contains("opus") || lower.contains("sonnet") || lower.contains("haiku") {
            return .claude
        }
        if lower.contains("gemini") || lower.contains("orchestrator") {
            return .gemini
        }
        if lower.contains("gpt") || lower.contains("codex") || lower.contains("chatgpt") {
            return .codex
        }
        if lower.contains("grok") {
            return .brainAgent
        }
        return nil
    }

    nonisolated static func selfTest() -> [String] {
        var failures: [String] = []
        if normalizeModelLabel("claude-opus-5-5") != "Claude Opus 5.5" {
            failures.append("V2AgentInsightsSnapshot: claude-opus-5-5 normalization failed")
        }
        if normalizeModelLabel("gpt-6.2-sol") != "GPT-6.2 Sol" {
            failures.append("V2AgentInsightsSnapshot: gpt-6.2-sol normalization failed")
        }
        if normalizeModelLabel("gemini-4-neon-xhigh") != "Gemini 4 Neon" {
            failures.append("V2AgentInsightsSnapshot: gemini-4-neon-xhigh normalization failed")
        }
        if normalizeModelLabel("ollama-2-mini") != "Local LLM (Ollama)" {
            failures.append("V2AgentInsightsSnapshot: ollama-2-mini normalization failed")
        }
        if iconForModelLabel("Claude Opus 5.5") != .claude
            || iconForModelLabel("GPT-6.2 Sol") != .codex
            || iconForModelLabel("Gemini 4 Neon") != .gemini
            || iconForModelLabel("Local LLM (Ollama)") != nil {
            failures.append("V2AgentInsightsSnapshot: provider icon mapping failed")
        }
        return failures
    }
}

// MARK: - Infographics Dashboard View (3rd Tab on Each Agent)

struct V2AgentInsightsView: View {
    let agent: V2AgentEntry
    let allItems: [TodoItem]
    let allAgents: [V2AgentEntry]
    let model: V2Model
    let directMessages: [V2AgentDirectMessage]
    let onSelectTask: (TodoItem) -> Void

    var body: some View {
        let snap = V2AgentInsightsSnapshot.build(
            for: agent,
            allItems: allItems,
            allAgents: allAgents,
            model: model,
            directMessages: directMessages
        )

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                // Header strip
                HStack(spacing: 10) {
                    V2AgentAvatarView(
                        agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                        size: 30
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(agent.displayName) Insights")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        Text("Live breakdown of tasks handled, status split, task types, and models used")
                            .font(.system(size: 11.5))
                            .foregroundStyle(V2Theme.textSecondary)
                    }
                    Spacer()
                }

                // Row 1: 4 KPI Metric Tiles
                HStack(spacing: 10) {
                    kpiTile(
                        title: "Total Tasks",
                        value: "\(snap.totalTasks)",
                        subtitle: "\(snap.openCount) open · \(snap.archivedCount) archived",
                        accent: V2Theme.focusBlue
                    )
                    kpiTile(
                        title: "Completed",
                        value: "\(snap.completedCount)",
                        subtitle: "\(snap.completionRatePercent)% completion rate",
                        accent: V2Theme.doneGreen
                    )
                    kpiTile(
                        title: "Needs Attention",
                        value: "\(snap.needsYouCount + snap.agentReviewCount)",
                        subtitle: "\(snap.agentReviewCount) in review · \(snap.inProgressCount) working",
                        accent: Color(hex: 0x7C3AED)
                    )
                    kpiTile(
                        title: "Model Runs",
                        value: "\(snap.totalModelRuns)",
                        subtitle: snap.avgWorkedSeconds.map { "Avg \($0)s per turn" } ?? "\(agent.definition.routines.count) scheduled routine\(agent.definition.routines.count == 1 ? "" : "s")",
                        accent: V2Theme.revisionOrange
                    )
                }

                // Row 2: Status Split Donut + Models Used Most
                HStack(alignment: .top, spacing: 14) {
                    insightCard(title: "WORKLOAD SPLIT", subtitle: "Open vs completed distribution") {
                        if snap.statusSlices.isEmpty {
                            emptyMetricHint("No tasks recorded for \(agent.displayName) yet.")
                        } else {
                            HStack(alignment: .center, spacing: 18) {
                                V2DonutChartView(
                                    slices: snap.statusSlices,
                                    centerValue: "\(snap.totalTasks)",
                                    centerLabel: "tasks"
                                )
                                .frame(width: 112, height: 112)

                                VStack(alignment: .leading, spacing: 7) {
                                    ForEach(snap.statusSlices) { slice in
                                        HStack(spacing: 7) {
                                            Circle()
                                                .fill(Color(hex: slice.colorHex))
                                                .frame(width: 7.5, height: 7.5)
                                            Text(slice.label)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text("\(slice.count)")
                                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                                .foregroundStyle(V2Theme.textPrimary)
                                            Text("\(Int((slice.share * 100).rounded()))%")
                                                .font(.system(size: 10.5).monospacedDigit())
                                                .foregroundStyle(V2Theme.textTertiary)
                                                .frame(width: 30, alignment: .trailing)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .padding(.top, 4)
                        }
                    }

                    insightCard(
                        title: "MODELS USED MOST",
                        subtitle: snap.usingDefaultModelFallback
                            ? "Configured default (updates as sessions & chats run)"
                            : "Across sessions, agent reviews & chats"
                    ) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(snap.modelSlices) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 7) {
                                        V2ModelLogoView(icon: item.icon, size: 14)
                                        Text(item.label)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if item.isDefaultFallback {
                                            Text("Default")
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(V2Theme.textTertiary)
                                        } else {
                                            Text("\(item.count) run\(item.count == 1 ? "" : "s") · \(Int((item.share * 100).rounded()))%")
                                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                                .foregroundStyle(V2Theme.textSecondary)
                                        }
                                    }
                                    proportionalBar(fraction: item.share, color: V2Theme.focusBlue)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                // Row 3: Types of Tasks + Sources & Channels
                HStack(alignment: .top, spacing: 14) {
                    insightCard(title: "TYPES OF TASKS", subtitle: "Split by task category") {
                        if snap.taskTypeSlices.isEmpty {
                            emptyMetricHint("Task categories will appear as tasks arrive.")
                        } else {
                            VStack(alignment: .leading, spacing: 9) {
                                ForEach(snap.taskTypeSlices) { slice in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 7) {
                                            Circle()
                                                .fill(Color(hex: slice.colorHex))
                                                .frame(width: 7, height: 7)
                                            Text(slice.label)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(V2Theme.textPrimary)
                                            Spacer()
                                            Text("\(slice.count) · \(Int((slice.share * 100).rounded()))%")
                                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                                .foregroundStyle(V2Theme.textSecondary)
                                        }
                                        proportionalBar(fraction: slice.share, color: Color(hex: slice.colorHex))
                                    }
                                }
                            }
                            .padding(.top, 2)
                        }
                    }

                    insightCard(title: "SOURCES & CHANNELS", subtitle: "Where this agent's work originates") {
                        if snap.sourceSlices.isEmpty {
                            emptyMetricHint("No source telemetry recorded yet.")
                        } else {
                            VStack(alignment: .leading, spacing: 9) {
                                ForEach(snap.sourceSlices) { slice in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 7) {
                                            V2SourceIconView(slice.icon, size: 13)
                                            Text(slice.label)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(V2Theme.textPrimary)
                                            Spacer()
                                            Text("\(slice.count) · \(Int((slice.share * 100).rounded()))%")
                                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                                .foregroundStyle(V2Theme.textSecondary)
                                        }
                                        proportionalBar(fraction: slice.share, color: Color(hex: 0x0D9488))
                                    }
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                }

                // Row 4: Top Clients & Recent Completed Work
                if !snap.topClients.isEmpty {
                    insightCard(title: "TOP CLIENTS & ACCOUNTS", subtitle: "Accounts this agent touches most") {
                        V2FlowLayout(spacing: 7, lineSpacing: 7) {
                            ForEach(snap.topClients, id: \.name) { entry in
                                HStack(spacing: 6) {
                                    Text(entry.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(V2Theme.textPrimary)
                                    Text("\(entry.count)")
                                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                        .foregroundStyle(V2Theme.focusBlue)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(V2Theme.focusBlue.opacity(0.1), in: Capsule())
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(V2Theme.surfaceSubtle, in: Capsule())
                                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                            }
                        }
                    }
                }

                if !snap.recentCompleted.isEmpty {
                    insightCard(title: "RECENT COMPLETED & REVIEWED WORK", subtitle: "Click any item to inspect") {
                        VStack(spacing: 0) {
                            ForEach(Array(snap.recentCompleted.enumerated()), id: \.element.id) { idx, item in
                                let st = model.effectiveStatus(for: item)
                                Button {
                                    onSelectTask(item)
                                } label: {
                                    HStack(spacing: 9) {
                                        V2StatusDot(color: V2Theme.statusColor(st), size: 7)
                                        Text(V2PlainText.humanize(item.title))
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(V2Theme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 6)
                                        if let client = item.client, !client.isEmpty {
                                            Text(client)
                                                .font(.system(size: 11))
                                                .foregroundStyle(V2Theme.textTertiary)
                                        }
                                        Text(V2Theme.statusShortLabel(st))
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.statusColor(st))
                                    }
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if idx < snap.recentCompleted.count - 1 {
                                    Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(V2Theme.windowBackground)
    }

    private func kpiTile(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(accent)
                    .frame(width: 6.5, height: 6.5)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
            }
            Text(value)
                .font(.system(size: 22, weight: .bold).monospacedDigit())
                .foregroundStyle(V2Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(V2Theme.textTertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func insightCard<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(V2Theme.textTertiary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(V2Theme.textSecondary)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func proportionalBar(fraction: Double, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(V2Theme.surfaceSubtle)
                Capsule()
                    .fill(color.opacity(0.85))
                    .frame(width: max(6, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6.5)
    }

    private func emptyMetricHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(V2Theme.textTertiary)
            .padding(.vertical, 10)
    }
}

// MARK: - Crisp Vector Donut Ring Infographic

private struct V2DonutChartView: View {
    let slices: [V2InsightSlice]
    let centerValue: String
    let centerLabel: String

    private var segments: [(id: String, start: CGFloat, end: CGFloat, color: Color)] {
        var cursor: CGFloat = 0
        var out: [(String, CGFloat, CGFloat, Color)] = []
        for s in slices {
            let delta = CGFloat(max(0.02, s.share))
            let end = min(1.0, cursor + delta)
            out.append((s.id, cursor, end, Color(hex: s.colorHex)))
            cursor = end
        }
        return out
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(V2Theme.surfaceSubtle, lineWidth: 14)

            ForEach(segments, id: \.id) { seg in
                Circle()
                    .trim(from: seg.start, to: max(seg.start, seg.end - 0.012))
                    .stroke(seg.color, style: StrokeStyle(lineWidth: 14, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }

            VStack(spacing: 0) {
                Text(centerValue)
                    .font(.system(size: 20, weight: .bold).monospacedDigit())
                    .foregroundStyle(V2Theme.textPrimary)
                Text(centerLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
            }
        }
    }
}
#endif
