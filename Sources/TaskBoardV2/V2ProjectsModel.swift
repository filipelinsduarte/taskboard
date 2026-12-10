#if os(macOS)
import AppKit
import Foundation
import Observation
import os
import Shared
import SwiftUI

// MARK: - Autonomy Levels, Goal Status & Check-in Cadence

enum V2ProjectAutonomyLevel: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case l0 = "L0"
    case l1 = "L1"
    case l2 = "L2"
    case l3 = "L3"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .l0: return "Track & Remind"
        case .l1: return "Proactive Drafts"
        case .l2: return "Autonomous Build"
        case .l3: return "Scoped Autopilot"
        }
    }

    var shortBadge: String {
        switch self {
        case .l0: return "L0 Track"
        case .l1: return "L1 Drafts"
        case .l2: return "L2 Auto"
        case .l3: return "L3 Autopilot"
        }
    }

    var systemImage: String {
        switch self {
        case .l0: return "eye"
        case .l1: return "doc.text.magnifyimmglass"
        case .l2: return "bolt.circle.fill"
        case .l3: return "sparkles"
        }
    }

    var description: String {
        switch self {
        case .l0:
            return "Agents monitor progress, surface blockers, and hold you accountable. Zero proactive work until asked."
        case .l1:
            return "Agents proactively research, break goals into tasks, and queue drafts in Agent review or Needs me. Never send externally or merge without your OK."
        case .l2:
            return "Agents proactively create tasks, work on code branches, open PRs, and update TaskBoard/Notion. Ping you only for decisions or external sends."
        case .l3:
            return "Same as L2 plus explicitly whitelisted internal routines for this project, while still obeying global hard safety rules unless explicitly unlocked."
        }
    }

    var capabilities: [String] {
        switch self {
        case .l0:
            return ["Track goals & deadlines", "Proactive accountability nudges", "Wait for your OK before drafting or coding"]
        case .l1:
            return ["Proactive research & task breakdowns", "Queue email/Slack/plan drafts in Agent review", "Hard stop before external sends or merges"]
        case .l2:
            return ["Create & update TaskBoard/Notion tasks", "Run code on git branches & open PRs", "Escalate only decisions & external sends"]
        case .l3:
            return ["All L2 build capabilities", "Run whitelisted internal routines & reports", "Global safety gates stay locked unless unlocked"]
        }
    }

    var tintColor: Color {
        switch self {
        case .l0: return V2Theme.textSecondary
        case .l1: return V2Theme.focusBlue
        case .l2: return V2Theme.revisionOrange
        case .l3: return Color(red: 0.56, green: 0.34, blue: 0.92)
        }
    }
}

enum V2ProjectGoalStatus: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case onTrack = "on_track"
    case atRisk = "at_risk"
    case blocked = "blocked"
    case achieved = "achieved"
    case paused = "paused"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .onTrack: return "On track"
        case .atRisk: return "At risk"
        case .blocked: return "Blocked"
        case .achieved: return "Achieved"
        case .paused: return "Paused"
        }
    }

    var systemImage: String {
        switch self {
        case .onTrack: return "checkmark.circle.fill"
        case .atRisk: return "exclamationmark.triangle.fill"
        case .blocked: return "hand.raised.fill"
        case .achieved: return "rosette"
        case .paused: return "pause.circle.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .onTrack: return Color(red: 0.14, green: 0.65, blue: 0.42)
        case .atRisk: return V2Theme.revisionOrange
        case .blocked: return Color(red: 0.86, green: 0.24, blue: 0.24)
        case .achieved: return V2Theme.focusBlue
        case .paused: return V2Theme.textTertiary
        }
    }
}

enum V2ProjectCadence: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case daily = "daily"
    case threePerWeek = "3x_week"
    case weekly = "weekly"
    case manual = "manual"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .daily: return "Daily"
        case .threePerWeek: return "3x / week"
        case .weekly: return "Weekly"
        case .manual: return "Manual"
        }
    }
}

// MARK: - Core Codable Models (1:1 with ~/.taskboard/config/projects.json)

struct V2ProjectGoal: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var targetDate: String
    var status: V2ProjectGoalStatus
    var progress: Int
    var ownerAgent: String
    var autonomyOverride: V2ProjectAutonomyLevel?
    var metric: String
    var nextStep: String
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, status, progress, metric
        case targetDate = "target_date"
        case ownerAgent = "owner_agent"
        case autonomyOverride = "autonomy_override"
        case nextStep = "next_step"
        case updatedAt = "updated_at"
    }

    init(
        id: String = "goal-\(UUID().uuidString.prefix(8).lowercased())",
        title: String,
        targetDate: String = "",
        status: V2ProjectGoalStatus = .onTrack,
        progress: Int = 0,
        ownerAgent: String = "Chief of Staff",
        autonomyOverride: V2ProjectAutonomyLevel? = nil,
        metric: String = "",
        nextStep: String = "",
        updatedAt: String = V2ProjectsStore.nowISO()
    ) {
        self.id = id
        self.title = title
        self.targetDate = targetDate
        self.status = status
        self.progress = max(0, min(100, progress))
        self.ownerAgent = ownerAgent
        self.autonomyOverride = autonomyOverride
        self.metric = metric
        self.nextStep = nextStep
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? "goal-\(UUID().uuidString.prefix(8).lowercased())"
        self.title = (try? c.decode(String.self, forKey: .title)) ?? ""
        self.targetDate = (try? c.decode(String.self, forKey: .targetDate)) ?? ""
        if let rawSt = try? c.decode(String.self, forKey: .status),
           let parsed = V2ProjectGoalStatus(rawValue: rawSt.lowercased()) {
            self.status = parsed
        } else {
            self.status = .onTrack
        }
        self.progress = max(0, min(100, (try? c.decode(Int.self, forKey: .progress)) ?? 0))
        self.ownerAgent = (try? c.decode(String.self, forKey: .ownerAgent)) ?? "Chief of Staff"
        if let rawOv = try? c.decodeIfPresent(String.self, forKey: .autonomyOverride),
           !rawOv.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.autonomyOverride = V2ProjectAutonomyLevel(rawValue: rawOv.uppercased())
        } else {
            self.autonomyOverride = nil
        }
        self.metric = (try? c.decode(String.self, forKey: .metric)) ?? ""
        self.nextStep = (try? c.decode(String.self, forKey: .nextStep)) ?? ""
        self.updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? V2ProjectsStore.nowISO()
    }
}

struct V2ProjectCheckin: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var ts: String
    var agent: String
    var summary: String
    var needsUser: String
    var channel: String

    enum CodingKeys: String, CodingKey {
        case id, ts, agent, summary, channel
        case needsUser = "needs_user"
    }

    init(
        id: String = "chk-\(UUID().uuidString.prefix(8).lowercased())",
        ts: String = V2ProjectsStore.nowISO(),
        agent: String = "Chief of Staff",
        summary: String,
        needsUser: String = "",
        channel: String = "taskboard+brainagent_mobile"
    ) {
        self.id = id
        self.ts = ts
        self.agent = agent
        self.summary = summary
        self.needsUser = needsUser
        self.channel = channel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? "chk-\(UUID().uuidString.prefix(8).lowercased())"
        self.ts = (try? c.decode(String.self, forKey: .ts)) ?? ""
        self.agent = (try? c.decode(String.self, forKey: .agent)) ?? "Chief of Staff"
        self.summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        self.needsUser = (try? c.decode(String.self, forKey: .needsUser)) ?? ""
        self.channel = (try? c.decode(String.self, forKey: .channel)) ?? "taskboard+brainagent_mobile"
    }
}

struct V2Project: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var slug: String
    var summary: String
    var color: String
    var icon: String
    var status: String
    var autonomyLevel: V2ProjectAutonomyLevel
    var autonomyNotes: String
    var leadAgent: String
    var teamAgents: [String]
    var checkinCadence: V2ProjectCadence
    var nudgeChannels: [String]
    var keywords: [String]
    var clients: [String]
    var repos: [String]
    var sessionHints: [String]
    var goals: [V2ProjectGoal]
    var checkins: [V2ProjectCheckin]
    var createdAt: String
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, name, slug, summary, color, icon, status, keywords, clients, repos, goals, checkins
        case autonomyLevel = "autonomy_level"
        case autonomyNotes = "autonomy_notes"
        case leadAgent = "lead_agent"
        case teamAgents = "team_agents"
        case checkinCadence = "checkin_cadence"
        case nudgeChannels = "nudge_channels"
        case sessionHints = "session_hints"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String,
        name: String,
        slug: String? = nil,
        summary: String = "",
        color: String = "blue",
        icon: String = "folder.fill",
        status: String = "active",
        autonomyLevel: V2ProjectAutonomyLevel = .l1,
        autonomyNotes: String = "",
        leadAgent: String = "Chief of Staff",
        teamAgents: [String] = ["Chief of Staff"],
        checkinCadence: V2ProjectCadence = .daily,
        nudgeChannels: [String] = ["taskboard", "brainagent_mobile"],
        keywords: [String] = [],
        clients: [String] = [],
        repos: [String] = [],
        sessionHints: [String] = [],
        goals: [V2ProjectGoal] = [],
        checkins: [V2ProjectCheckin] = [],
        createdAt: String = V2ProjectsStore.nowISO(),
        updatedAt: String = V2ProjectsStore.nowISO()
    ) {
        self.id = id
        self.name = name
        self.slug = slug ?? id
        self.summary = summary
        self.color = color
        self.icon = icon
        self.status = status
        self.autonomyLevel = autonomyLevel
        self.autonomyNotes = autonomyNotes.isEmpty ? autonomyLevel.description : autonomyNotes
        self.leadAgent = leadAgent
        self.teamAgents = teamAgents
        self.checkinCadence = checkinCadence
        self.nudgeChannels = nudgeChannels
        self.keywords = keywords
        self.clients = clients
        self.repos = repos
        self.sessionHints = sessionHints
        self.goals = goals
        self.checkins = checkins
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = (try? c.decode(String.self, forKey: .name)) ?? "Untitled Project"
        let rawID = (try? c.decode(String.self, forKey: .id)) ?? V2ProjectsStore.slugify(rawName)
        self.id = rawID
        self.name = rawName
        self.slug = (try? c.decode(String.self, forKey: .slug)) ?? rawID
        self.summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        self.color = (try? c.decode(String.self, forKey: .color)) ?? "blue"
        self.icon = (try? c.decode(String.self, forKey: .icon)) ?? "folder.fill"
        self.status = (try? c.decode(String.self, forKey: .status)) ?? "active"
        if let rawLvl = try? c.decode(String.self, forKey: .autonomyLevel),
           let parsed = V2ProjectAutonomyLevel(rawValue: rawLvl.uppercased()) {
            self.autonomyLevel = parsed
        } else {
            self.autonomyLevel = .l1
        }
        self.autonomyNotes = (try? c.decode(String.self, forKey: .autonomyNotes)) ?? self.autonomyLevel.description
        self.leadAgent = (try? c.decode(String.self, forKey: .leadAgent)) ?? "Chief of Staff"
        self.teamAgents = (try? c.decode([String].self, forKey: .teamAgents)) ?? [self.leadAgent]
        if let rawCad = try? c.decode(String.self, forKey: .checkinCadence),
           let parsed = V2ProjectCadence(rawValue: rawCad.lowercased()) {
            self.checkinCadence = parsed
        } else {
            self.checkinCadence = .daily
        }
        self.nudgeChannels = (try? c.decode([String].self, forKey: .nudgeChannels)) ?? ["taskboard", "brainagent_mobile"]
        self.keywords = (try? c.decode([String].self, forKey: .keywords)) ?? []
        self.clients = (try? c.decode([String].self, forKey: .clients)) ?? []
        self.repos = (try? c.decode([String].self, forKey: .repos)) ?? []
        self.sessionHints = (try? c.decode([String].self, forKey: .sessionHints)) ?? []
        self.goals = (try? c.decode([V2ProjectGoal].self, forKey: .goals)) ?? []
        self.checkins = (try? c.decode([V2ProjectCheckin].self, forKey: .checkins)) ?? []
        self.createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        self.updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
    }

    var isActive: Bool { status.lowercased() == "active" }

    var pushesToBrainAgentMobile: Bool {
        nudgeChannels.contains { $0.lowercased() == "brainagent_mobile" }
    }

    var averageProgress: Int {
        guard !goals.isEmpty else { return 0 }
        let total = goals.reduce(0) { $0 + $1.progress }
        return Int(round(Double(total) / Double(goals.count)))
    }

    var atRiskCount: Int {
        goals.filter { $0.status == .atRisk || $0.status == .blocked }.count
    }

    var latestCheckin: V2ProjectCheckin? {
        checkins.last
    }

    nonisolated func effectiveAutonomy(for goal: V2ProjectGoal) -> V2ProjectAutonomyLevel {
        goal.autonomyOverride ?? autonomyLevel
    }

    var accentColor: Color {
        Self.swatchColor(for: color)
    }

    static func swatchColor(for key: String) -> Color {
        switch key.lowercased() {
        case "blue": return V2Theme.focusBlue
        case "indigo": return Color(red: 0.36, green: 0.39, blue: 0.92)
        case "emerald", "green": return Color(red: 0.14, green: 0.65, blue: 0.42)
        case "amber", "orange": return V2Theme.revisionOrange
        case "purple", "violet": return Color(red: 0.56, green: 0.34, blue: 0.92)
        case "rose", "pink", "red": return Color(red: 0.88, green: 0.28, blue: 0.45)
        case "teal", "cyan": return Color(red: 0.08, green: 0.62, blue: 0.68)
        default: return V2Theme.textSecondary
        }
    }

    static let paletteKeys: [(key: String, label: String)] = [
        ("blue", "Blue"),
        ("indigo", "Indigo"),
        ("emerald", "Emerald"),
        ("amber", "Amber"),
        ("purple", "Purple"),
        ("rose", "Rose"),
        ("teal", "Teal"),
        ("slate", "Slate")
    ]

    static let iconChoices: [String] = [
        "sparkles",
        "briefcase.fill",
        "chart.bar.fill",
        "tag.fill",
        "building.columns.fill",
        "rocket.fill",
        "hammer.fill",
        "megaphone.fill",
        "globe",
        "folder.fill"
    ]

    /// Deterministic matching score for assigning a TaskBoard task to a Project.
    nonisolated func matchScore(for item: TodoItem) -> Int {
        let title = item.title.lowercased()
        let client = (item.client ?? "").lowercased()
        let notes = (item.notes ?? "").lowercased()
        let haystack = [title, client, String(notes.prefix(500))].joined(separator: " ")

        var score = 0
        // Direct client match is highest confidence
        for c in clients {
            let needle = c.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            if !client.isEmpty && (client == needle || client.contains(needle) || needle.contains(client)) {
                score += 120
            } else if title.contains(needle) {
                score += 65
            } else if haystack.contains(needle) {
                score += 25
            }
        }

        // Exact project name match
        let lowerName = name.lowercased()
        if lowerName.count >= 4 {
            if title.contains(lowerName) || client.contains(lowerName) {
                score += 90
            } else if haystack.contains(lowerName) {
                score += 35
            }
        }

        // Keyword matching
        for kw in keywords {
            let needle = kw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard needle.count >= 3 else { continue }
            if title.contains(needle) {
                score += 42
            } else if client.contains(needle) {
                score += 38
            } else if haystack.contains(needle) {
                score += 14
            }
        }

        // Special clean fallback for Client Work when task has a non-internal client name
        if id == "client-work" && !client.isEmpty {
            let internalNames: Set<String> = ["ai acme", "acme", "metrics hub", "promo kit", "offer and codes", "growthco", "internal", "personal"]
            if !internalNames.contains(client) {
                score += 30
            }
        }
        return score
    }

    nonisolated func matches(session: V2LiveAgentSession) -> Bool {
        let hay = [session.title, session.pillar, session.agentName, session.currentActivity]
            .joined(separator: " ")
            .lowercased()
        return matchesHaystack(hay)
    }

    nonisolated func matches(review: V2AgentReviewItem) -> Bool {
        let hay = ([review.title, review.pillar, review.agent] + review.summaryPoints)
            .joined(separator: " ")
            .lowercased()
        return matchesHaystack(hay)
    }

    nonisolated func matches(activityNote: V2ExternalActivitySession) -> Bool {
        let hay = [activityNote.title, activityNote.summary, activityNote.agent, activityNote.entity ?? "", activityNote.sourceLabel]
            .joined(separator: " ")
            .lowercased()
        return matchesHaystack(hay)
    }

    nonisolated private func matchesHaystack(_ hay: String) -> Bool {
        let tokens = ([name] + sessionHints + clients + keywords)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { $0.count >= 3 }
        for tok in tokens {
            if hay.contains(tok) {
                return true
            }
        }
        return false
    }
}

struct V2ProjectsDocument: Codable, Equatable, Sendable {
    var version: Int = 1
    var updatedAt: String = V2ProjectsStore.nowISO()
    var defaultAutonomy: V2ProjectAutonomyLevel = .l1
    var nudgeChannels: [String] = ["taskboard", "brainagent_mobile"]
    var projects: [V2Project] = []

    enum CodingKeys: String, CodingKey {
        case version, projects
        case updatedAt = "updated_at"
        case defaultAutonomy = "default_autonomy"
        case nudgeChannels = "nudge_channels"
    }
}

// MARK: - Recent External Sessions (Antigravity / Brain Activity Radar)

struct V2ExternalActivitySession: Identifiable, Equatable, Sendable {
    let id: String
    let agent: String
    let sourceLabel: String
    let title: String
    let summary: String
    let waiting: String
    let nextStep: String
    let entity: String?
    let ts: String

    var isAntigravity: Bool {
        agent.lowercased().contains("antigravity") || sourceLabel.lowercased().contains("antigravity")
    }
}

// MARK: - Persistent Project Chat Store

struct V2ProjectDirectMessage: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let isUser: Bool
    let text: String
    let timestamp: Date
    let workedSeconds: Int?
    let modelLabel: String?
    let effortLabel: String?
    let responderName: String?
}

@MainActor
@Observable
final class V2ProjectChatStore {
    static let shared = V2ProjectChatStore()

    private(set) var messagesByProjectID: [String: [V2ProjectDirectMessage]] = [:]
    private(set) var sendingByProjectID: [String: Bool] = [:]
    private(set) var sendingStartedAt: [String: Date] = [:]
    private(set) var errorByProjectID: [String: String] = [:]
    private(set) var draftByProjectID: [String: String] = [:]
    private var loadedProjectIDs: Set<String> = []

    private let baseDir: URL
    private static let diskQueue = DispatchQueue(label: "dev.taskboard.app.project-chat", qos: .utility)

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        self.baseDir = support.appendingPathComponent("TaskOS/project-chats", isDirectory: true)
    }

    func messages(for projectID: String) -> [V2ProjectDirectMessage] {
        messagesByProjectID[projectID] ?? []
    }

    func isSending(for projectID: String) -> Bool {
        sendingByProjectID[projectID] ?? false
    }

    func error(for projectID: String) -> String? {
        errorByProjectID[projectID]
    }

    func draftText(for projectID: String) -> String {
        draftByProjectID[projectID] ?? ""
    }

    func setDraftText(_ text: String, for projectID: String) {
        if text.isEmpty {
            draftByProjectID.removeValue(forKey: projectID)
        } else if draftByProjectID[projectID] != text {
            draftByProjectID[projectID] = text
        }
    }

    func draftBinding(for projectID: String) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.draftText(for: projectID) ?? "" },
            set: { [weak self] next in self?.setDraftText(next, for: projectID) }
        )
    }

    func loadIfNeeded(for projectID: String) {
        guard !loadedProjectIDs.contains(projectID) else { return }
        loadedProjectIDs.insert(projectID)
        let url = fileURL(for: projectID)
        Self.diskQueue.async { [weak self] in
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([V2ProjectDirectMessage].self, from: data) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if (self.messagesByProjectID[projectID] ?? []).isEmpty {
                    self.messagesByProjectID[projectID] = decoded
                }
            }
        }
    }

    func clearThread(for projectID: String) {
        messagesByProjectID[projectID] = []
        errorByProjectID[projectID] = nil
        persist(messages: [], for: projectID)
    }

    func send(
        to project: V2Project,
        message: String,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession],
        boardModel: V2Model,
        chatModel: V2ChatModelOption,
        effort: V2ChatEffortOption,
        recordCheckinAfter: Bool = false,
        projectsStore: V2ProjectsStore? = nil
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !(sendingByProjectID[project.id] ?? false) else { return }

        loadIfNeeded(for: project.id)
        let projectID = project.id
        let startedAt = Date()
        errorByProjectID[projectID] = nil
        setDraftText("", for: projectID)

        V2GeminiChatService.triggerConversationLearning(
            source: "Project chat (\(project.name))",
            userText: trimmed
        )

        let existing = messagesByProjectID[projectID] ?? []
        let priorHistory: [V2LocalChatMessage] = existing.suffix(12).map { msg in
            V2LocalChatMessage(
                id: msg.id,
                ts: ISO8601DateFormatter().string(from: msg.timestamp),
                role: msg.isUser ? "alex" : "agent",
                text: msg.text,
                modelLabel: msg.modelLabel
            )
        }

        let userMsg = V2ProjectDirectMessage(
            id: "proj-user-\(UUID().uuidString)",
            isUser: true,
            text: trimmed,
            timestamp: startedAt,
            workedSeconds: nil,
            modelLabel: nil,
            effortLabel: nil,
            responderName: nil
        )
        var list = messagesByProjectID[projectID] ?? []
        list.append(userMsg)
        messagesByProjectID[projectID] = list
        persist(messages: list, for: projectID)

        sendingByProjectID[projectID] = true
        sendingStartedAt[projectID] = startedAt

        let tasksSummary = linkedTasks.prefix(20).map { task -> String in
            let st = V2Theme.statusShortLabel(boardModel.effectiveStatus(for: task))
            let clientStr = task.client.map { " [\($0)]" } ?? ""
            let prioStr = task.priority.map { " (\($0.rawValue))" } ?? ""
            return "- [\(st)]\(clientStr) \(task.title)\(prioStr)"
        }.joined(separator: "\n")

        let sessionsSummary = liveSessions.prefix(8).map { sess -> String in
            "- [\(sess.status)] \(sess.friendlyAgent): \(sess.title) (\(sess.displayActivity))"
        }.joined(separator: "\n")

        let boardContext = V2BoardContextBuilder.build(
            from: boardModel,
            userMessage: "\(project.name) \(trimmed)",
            taggedClient: project.clients.first
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let reply = try await V2GeminiChatService.shared.sendProjectChat(
                    project: project,
                    linkedTasksSummary: tasksSummary,
                    liveSessionsSummary: sessionsSummary,
                    userMessage: trimmed,
                    history: priorHistory,
                    boardContext: boardContext,
                    chatModel: chatModel,
                    effort: effort
                )
                let elapsed = max(1, Int(Date().timeIntervalSince(startedAt)))
                let effectiveEffort = chatModel.clampedEffort(effort)
                let assistantMsg = V2ProjectDirectMessage(
                    id: "proj-reply-\(UUID().uuidString)",
                    isUser: false,
                    text: reply,
                    timestamp: Date(),
                    workedSeconds: elapsed,
                    modelLabel: chatModel.label,
                    effortLabel: effectiveEffort.label,
                    responderName: project.leadAgent
                )
                var updated = self.messagesByProjectID[projectID] ?? []
                updated.append(assistantMsg)
                self.messagesByProjectID[projectID] = updated
                self.persist(messages: updated, for: projectID)
                self.sendingByProjectID[projectID] = false
                self.sendingStartedAt.removeValue(forKey: projectID)

                if recordCheckinAfter, let projectsStore {
                    let shortSum = String(reply.replacingOccurrences(of: "\n", with: " ").prefix(280))
                    projectsStore.logCheckin(
                        for: projectID,
                        summary: shortSum,
                        needsUser: "",
                        agent: project.leadAgent,
                        pushMobile: project.pushesToBrainAgentMobile
                    )
                }
            } catch {
                self.sendingByProjectID[projectID] = false
                self.sendingStartedAt.removeValue(forKey: projectID)
                self.errorByProjectID[projectID] = error.localizedDescription
            }
        }
    }

    private func fileURL(for projectID: String) -> URL {
        let safe = projectID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let name = safe.isEmpty ? "project" : String(safe.prefix(64))
        return baseDir.appendingPathComponent("\(name).json")
    }

    private func persist(messages: [V2ProjectDirectMessage], for projectID: String) {
        let url = fileURL(for: projectID)
        let dir = baseDir
        let trimmed = Array(messages.suffix(80))
        Self.diskQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(trimmed) {
                try? data.write(to: url, options: [.atomic])
            }
        }
    }
}

// MARK: - Shared Projects Store (reads/writes ~/.taskboard/config/projects.json + syncs Brain host)

@MainActor
@Observable
final class V2ProjectsStore {
    private(set) var document: V2ProjectsDocument = V2ProjectsDocument()
    private(set) var externalSessions: [V2ExternalActivitySession] = []
    private(set) var version: Int = 0
    private(set) var lastSyncNotice: String? = nil
    private var lastLoadedMtime: TimeInterval = 0

    static var projectsFileURL: URL {
        BrainConfig.current.brainHome.appendingPathComponent("config/projects.json")
    }

    static var brainNotesURL: URL {
        BrainConfig.current.brainHome.appendingPathComponent("state/agent-notes.jsonl")
    }

    init() {
        reloadIfNeeded(force: true)
    }

    var projects: [V2Project] {
        document.projects.filter { $0.status.lowercased() != "archived" }
    }

    var allProjects: [V2Project] {
        document.projects
    }

    var activeCount: Int {
        projects.filter(\.isActive).count
    }

    var totalAtRiskGoalsCount: Int {
        projects.reduce(0) { $0 + $1.atRiskCount }
    }

    func project(id: String?) -> V2Project? {
        guard let id, !id.isEmpty else { return nil }
        return document.projects.first(where: { $0.id == id || $0.slug == id })
    }

    func reloadIfNeeded(force: Bool = false) {
        let url = Self.projectsFileURL
        let mtime = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date)?
            .timeIntervalSince1970 ?? 0

        if force || mtime != lastLoadedMtime {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(V2ProjectsDocument.self, from: data) {
                self.document = decoded
                self.lastLoadedMtime = mtime
                self.version &+= 1
            } else if document.projects.isEmpty {
                // Keep clean empty state if file isn't present yet
                self.lastLoadedMtime = mtime
            }
        }
        reloadExternalSessions()
    }

    func reloadExternalSessions() {
        let notesURL = Self.brainNotesURL
        Task.detached(priority: .utility) {
            var collected: [V2ExternalActivitySession] = []
            if let raw = try? String(contentsOf: notesURL, encoding: .utf8) {
                let lines = raw.components(separatedBy: .newlines).suffix(40).reversed()
                for (idx, line) in lines.enumerated() {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty,
                          let data = trimmed.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        continue
                    }
                    let agent = (obj["agent"] as? String) ?? "Agent"
                    let did = (obj["did"] as? String) ?? ""
                    let waiting = (obj["waiting"] as? String) ?? ""
                    let nextStep = (obj["next"] as? String) ?? ""
                    let entity = obj["entity"] as? String
                    let ts = (obj["ts"] as? String) ?? ""
                    guard !did.isEmpty else { continue }
                    let sourceLabel: String
                    if agent.lowercased().contains("antigravity") {
                        sourceLabel = "Antigravity Session"
                    } else if agent.lowercased().contains("claude") {
                        sourceLabel = "Claude Code"
                    } else if agent.lowercased().contains("codex") {
                        sourceLabel = "Codex Session"
                    } else {
                        sourceLabel = "Brain Activity"
                    }
                    collected.append(V2ExternalActivitySession(
                        id: "note-\(ts)-\(idx)",
                        agent: agent,
                        sourceLabel: sourceLabel,
                        title: entity?.isEmpty == false ? "\(agent) on \(entity!)" : agent,
                        summary: did,
                        waiting: waiting == "-" ? "" : waiting,
                        nextStep: nextStep == "-" ? "" : nextStep,
                        entity: entity,
                        ts: ts
                    ))
                }
            }
            let snapshot = Array(collected.prefix(24))
            await MainActor.run { [weak self] in
                self?.externalSessions = snapshot
            }
        }
    }

    // MARK: - Task / Agent / Session Routing

    func project(forTask item: TodoItem) -> V2Project? {
        Self.resolveProject(for: item, in: projects)
    }

    nonisolated static func resolveProject(for item: TodoItem, in projects: [V2Project]) -> V2Project? {
        var best: (project: V2Project, score: Int)? = nil
        for proj in projects where proj.isActive {
            let s = proj.matchScore(for: item)
            guard s >= 25 else { continue }
            if best == nil || s > best!.score {
                best = (proj, s)
            }
        }
        return best?.project
    }

    func matchingTasks(for project: V2Project, in items: [TodoItem], model: V2Model, includeDone: Bool = false) -> [TodoItem] {
        let activeList = projects
        return items.filter { item in
            let st = model.effectiveStatus(for: item)
            if !includeDone && (st == .done || st == .archived) {
                return false
            }
            if let primary = Self.resolveProject(for: item, in: activeList), primary.id == project.id {
                return true
            }
            return false
        }
    }

    func projects(forAgentName name: String) -> [V2Project] {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return [] }
        return projects.filter { proj in
            proj.leadAgent.lowercased() == lower
                || proj.teamAgents.contains { $0.lowercased() == lower }
                || proj.goals.contains { $0.ownerAgent.lowercased() == lower }
        }
    }

    // MARK: - Mutations (Atomic Local Write + Async Brain Host Sync)

    @discardableResult
    func createProject(_ draft: V2NewProjectDraft) -> V2Project {
        let cleanName = Self.stripEmDashes(draft.name.trimmingCharacters(in: .whitespacesAndNewlines))
        let baseSlug = Self.slugify(cleanName.isEmpty ? "project" : cleanName)
        let existing = Set(document.projects.map { $0.id.lowercased() })
        var pid = baseSlug
        var n = 2
        while existing.contains(pid.lowercased()) {
            pid = "\(baseSlug)-\(n)"
            n += 1
        }
        let now = Self.nowISO()
        let lead = draft.leadAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Chief of Staff"
            : Self.stripEmDashes(draft.leadAgent.trimmingCharacters(in: .whitespacesAndNewlines))
        var team = draft.teamAgents.map { Self.stripEmDashes($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }
        if !team.contains(where: { $0.lowercased() == lead.lowercased() }) {
            team.insert(lead, at: 0)
        }
        let goals: [V2ProjectGoal] = draft.goals
            .filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .enumerated()
            .map { idx, g in
                V2ProjectGoal(
                    id: "goal-\(pid.prefix(12))-\(idx + 1)",
                    title: Self.stripEmDashes(g.title.trimmingCharacters(in: .whitespacesAndNewlines)),
                    targetDate: g.targetDate.trimmingCharacters(in: .whitespacesAndNewlines),
                    status: .onTrack,
                    progress: 0,
                    ownerAgent: g.ownerAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? lead : g.ownerAgent,
                    autonomyOverride: nil,
                    metric: Self.stripEmDashes(g.metric.trimmingCharacters(in: .whitespacesAndNewlines)),
                    nextStep: Self.stripEmDashes(g.nextStep.trimmingCharacters(in: .whitespacesAndNewlines)),
                    updatedAt: now
                )
            }
        let channels = draft.pushToBrainAgentMobile ? ["taskboard", "brainagent_mobile"] : ["taskboard"]
        let kws = draft.keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let project = V2Project(
            id: pid,
            name: cleanName.isEmpty ? "New Project" : cleanName,
            slug: pid,
            summary: Self.stripEmDashes(draft.summary.trimmingCharacters(in: .whitespacesAndNewlines)),
            color: draft.color.isEmpty ? "blue" : draft.color,
            icon: draft.icon.isEmpty ? "folder.fill" : draft.icon,
            status: "active",
            autonomyLevel: draft.autonomyLevel,
            autonomyNotes: Self.stripEmDashes(
                draft.autonomyNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? draft.autonomyLevel.description
                    : draft.autonomyNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            ),
            leadAgent: lead,
            teamAgents: team,
            checkinCadence: draft.checkinCadence,
            nudgeChannels: channels,
            keywords: kws.isEmpty ? [cleanName.lowercased()] : kws,
            clients: draft.clients.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            repos: draft.repos.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            sessionHints: kws.isEmpty ? [cleanName.lowercased()] : kws,
            goals: goals,
            checkins: [
                V2ProjectCheckin(
                    ts: now,
                    agent: lead,
                    summary: "Project created under \(draft.autonomyLevel.rawValue) (\(draft.autonomyLevel.name)). Cadence: \(draft.checkinCadence.label).",
                    needsUser: "",
                    channel: channels.joined(separator: "+")
                )
            ],
            createdAt: now,
            updatedAt: now
        )
        document.projects.append(project)
        saveAndMirror()
        return project
    }

    func updateProject(_ projectID: String, mutate: (inout V2Project) -> Void) {
        guard let idx = document.projects.firstIndex(where: { $0.id == projectID }) else { return }
        mutate(&document.projects[idx])
        document.projects[idx].updatedAt = Self.nowISO()
        saveAndMirror()
    }

    func setAutonomy(_ level: V2ProjectAutonomyLevel, for projectID: String) {
        updateProject(projectID) { proj in
            proj.autonomyLevel = level
            if proj.autonomyNotes.isEmpty || V2ProjectAutonomyLevel.allCases.map(\.description).contains(proj.autonomyNotes) {
                proj.autonomyNotes = level.description
            }
        }
    }

    func addGoal(
        to projectID: String,
        title: String,
        targetDate: String = "",
        ownerAgent: String = "",
        metric: String = "",
        nextStep: String = "",
        autonomyOverride: V2ProjectAutonomyLevel? = nil
    ) {
        let cleanTitle = Self.stripEmDashes(title.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleanTitle.isEmpty else { return }
        updateProject(projectID) { proj in
            let goal = V2ProjectGoal(
                id: "goal-\(proj.slug.prefix(12))-\(UUID().uuidString.prefix(6).lowercased())",
                title: cleanTitle,
                targetDate: targetDate.trimmingCharacters(in: .whitespacesAndNewlines),
                status: .onTrack,
                progress: 0,
                ownerAgent: ownerAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? proj.leadAgent : ownerAgent,
                autonomyOverride: autonomyOverride,
                metric: Self.stripEmDashes(metric.trimmingCharacters(in: .whitespacesAndNewlines)),
                nextStep: Self.stripEmDashes(nextStep.trimmingCharacters(in: .whitespacesAndNewlines)),
                updatedAt: Self.nowISO()
            )
            proj.goals.append(goal)
        }
    }

    func updateGoal(in projectID: String, goalID: String, mutate: (inout V2ProjectGoal) -> Void) {
        updateProject(projectID) { proj in
            guard let gIdx = proj.goals.firstIndex(where: { $0.id == goalID }) else { return }
            mutate(&proj.goals[gIdx])
            proj.goals[gIdx].progress = max(0, min(100, proj.goals[gIdx].progress))
            proj.goals[gIdx].updatedAt = Self.nowISO()
        }
    }

    func deleteGoal(in projectID: String, goalID: String) {
        updateProject(projectID) { proj in
            proj.goals.removeAll { $0.id == goalID }
        }
    }

    func logCheckin(
        for projectID: String,
        summary: String,
        needsUser: String = "",
        agent: String = "",
        pushMobile: Bool = true
    ) {
        let cleanSummary = Self.stripEmDashes(summary.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleanSummary.isEmpty else { return }
        let cleanNeeds = Self.stripEmDashes(needsUser.trimmingCharacters(in: .whitespacesAndNewlines))
        var resolvedAgent = agent.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedSlug = projectID

        updateProject(projectID) { proj in
            if resolvedAgent.isEmpty { resolvedAgent = proj.leadAgent }
            resolvedSlug = proj.slug
            let entry = V2ProjectCheckin(
                ts: Self.nowISO(),
                agent: resolvedAgent,
                summary: cleanSummary,
                needsUser: cleanNeeds,
                channel: proj.nudgeChannels.joined(separator: "+")
            )
            proj.checkins.append(entry)
            if proj.checkins.count > 40 {
                proj.checkins = Array(proj.checkins.suffix(40))
            }
        }

        if pushMobile {
            let slugCopy = resolvedSlug
            let agentCopy = resolvedAgent
            Task.detached(priority: .utility) {
                _ = BrainTransport.runBrainBin(
                    "taskboard-tools",
                    args: ["projects", "checkin", slugCopy, "--summary", cleanSummary, "--needs-user", cleanNeeds, "--agent", agentCopy],
                    stdinData: nil,
                    timeoutSeconds: 18
                )
            }
        }
    }

    func archiveProject(_ projectID: String) {
        updateProject(projectID) { proj in
            proj.status = "archived"
        }
    }

    private func saveAndMirror() {
        document.updatedAt = Self.nowISO()
        version &+= 1
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(document) else { return }
        let url = Self.projectsFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
        lastLoadedMtime = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date)?
            .timeIntervalSince1970 ?? Date().timeIntervalSince1970

        if BrainConfig.current.remoteEnabled {
            Task.detached(priority: .utility) {
                BrainTransport.mirrorBrainFileIfRemote(relativePath: "config/projects.json", data: data)
                await MainActor.run { [weak self] in
                    self?.lastSyncNotice = "Synced to remote Brain"
                }
            }
        }
    }

    // MARK: - Utilities

    nonisolated static func nowISO() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    nonisolated static func slugify(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return cleaned.isEmpty ? "project" : String(cleaned.prefix(48))
    }

    nonisolated static func stripEmDashes(_ text: String) -> String {
        text.replacingOccurrences(of: " — ", with: ", ")
            .replacingOccurrences(of: "—", with: ", ")
    }

    // MARK: - Self-Test

    nonisolated static func selfTest() -> [String] {
        var failures: [String] = []
        let acme = V2Project(
            id: "ai-acme",
            name: "Acme Analytics",
            autonomyLevel: .l1,
            leadAgent: "Chief of Staff",
            keywords: ["ai acme", "acme", "demo", "visibility"],
            clients: ["Acme Analytics"],
            goals: [
                V2ProjectGoal(
                    id: "g1",
                    title: "Hit Q4 MRR target",
                    progress: 40,
                    autonomyOverride: .l2
                )
            ]
        )
        let offer = V2Project(
            id: "offer-and-codes",
            name: "Promo Kit",
            autonomyLevel: .l2,
            leadAgent: "Web Engineer",
            keywords: ["offer", "codes", "coupon", "voucher"]
        )
        let clients = V2Project(
            id: "client-work",
            name: "Client Work",
            autonomyLevel: .l1,
            leadAgent: "Account Manager",
            keywords: ["solispay", "pulsehub.example", "renewal"],
            clients: ["Solis Pay", "PulseHub"]
        )
        let projects = [acme, offer, clients]

        // 1. Goal-level autonomy override check
        if acme.effectiveAutonomy(for: acme.goals[0]) != .l2 {
            failures.append("V2ProjectsStore: goal autonomyOverride failed to override project L1 with L2")
        }

        // 2. Task-to-project matching check
        var t1 = TodoItem(title: "Follow up on Acme Analytics enterprise demo")
        t1.client = "Acme Analytics"
        if resolveProject(for: t1, in: projects)?.id != "ai-acme" {
            failures.append("V2ProjectsStore: failed to route Acme Analytics demo task")
        }

        let t2 = TodoItem(title: "Build Promo Kit voucher checkout page")
        if resolveProject(for: t2, in: projects)?.id != "offer-and-codes" {
            failures.append("V2ProjectsStore: failed to route Promo Kit task")
        }

        var t3 = TodoItem(title: "Prepare Q4 renewal deck")
        t3.client = "Solis Pay"
        if resolveProject(for: t3, in: projects)?.id != "client-work" {
            failures.append("V2ProjectsStore: failed to route Solis Pay client task")
        }

        // 3. Codable JSON round-trip check
        let doc = V2ProjectsDocument(projects: projects)
        if let data = try? JSONEncoder().encode(doc),
           let decoded = try? JSONDecoder().decode(V2ProjectsDocument.self, from: data) {
            if decoded.projects.count != 3 || decoded.projects[1].autonomyLevel != .l2 {
                failures.append("V2ProjectsStore: Codable round-trip mismatch")
            }
        } else {
            failures.append("V2ProjectsStore: Codable round-trip failed")
        }

        // 4. Conversational Create Project blueprint extraction
        let sampleReply = """
        Sounds great! I set this up under L2 Autonomous Build with daily check-ins.

        ---PROJECT_DRAFT_JSON---
        {
          "name": "Promo Kit Launch",
          "summary": "Ship Promo Kit MVP and launch marketing funnel.",
          "color": "amber",
          "icon": "tag.fill",
          "autonomy_level": "L2",
          "lead_agent": "Web Engineer",
          "team_agents": ["Web Engineer", "SEO Specialist"],
          "checkin_cadence": "daily",
          "keywords": ["offer", "codes", "launch"],
          "goals": [{"title": "Ship MVP by Dec 15", "target_date": "2026-12-15", "owner_agent": "Web Engineer", "metric": "Live site", "next_step": "Deploy staging"}]
        }
        ---END_PROJECT_DRAFT_JSON---
        """
        let extracted = V2CreateProjectBuilderService.extractDraft(from: sampleReply)
        if extracted.draft?.name != "Promo Kit Launch"
            || extracted.draft?.autonomyLevel != .l2
            || extracted.draft?.goals.count != 1 {
            failures.append("V2CreateProjectBuilderService: failed to extract project blueprint JSON")
        }

        return failures
    }
}
#endif
