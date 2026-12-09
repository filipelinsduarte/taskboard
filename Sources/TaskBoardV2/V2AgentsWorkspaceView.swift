#if os(macOS)
import AppKit
import Foundation
import Observation
import os
import Shared
import SwiftUI

// MARK: - Agent <-> Task Ownership Mapper

enum V2AgentTaskMapper {
    private struct AgentRoutingRule: Sendable {
        let canonicalName: String
        let aliases: [String]
        let keywords: [String]
    }

    private static let builtInRules: [AgentRoutingRule] = [
        AgentRoutingRule(
            canonicalName: "Software Engineer",
            aliases: ["software engineer", "software-engineer", "engineer", "dev", "product manager"],
            keywords: [
                "pr #", "pull request", "bug", "sprint", "roadmap", "feature flag", "mcp",
                "api", "regression", "dashboard bug", "github", "linear", "webhook",
                "product spec", "feature request", "tracking bug", "ui fix", "build", "test"
            ]
        ),
        AgentRoutingRule(
            canonicalName: "Research Analyst",
            aliases: ["research analyst", "research-analyst", "research", "seo specialist"],
            keywords: [
                "research", "compare", "audit", "analysis", "benchmark", "report",
                "gsc", "search console", "ga4", "schema", "keyword research", "serp",
                "organic traffic", "seo audit", "market"
            ]
        ),
        AgentRoutingRule(
            canonicalName: "Content & Writing",
            aliases: ["content & writing", "content writer", "content-writer", "writer", "editorial"],
            keywords: [
                "blog", "article", "landing page", "comparison page", "cms", "copywriting",
                "case study", "whitepaper", "newsletter", "editorial", "publish post", "docs"
            ]
        ),
        AgentRoutingRule(
            canonicalName: "Operations & Comms",
            aliases: ["operations & comms", "operations-comms", "account manager", "customer success", "sales rep"],
            keywords: [
                "client check-in", "weekly check-in", "monthly report", "retainer", "renewal",
                "kickoff", "qbr", "account review", "client call", "deliverable review",
                "support ticket", "onboarding", "trial", "billing question", "proposal", "pricing",
                "reply", "follow up", "follow-up"
            ]
        ),
        AgentRoutingRule(
            canonicalName: "Chief of Staff",
            aliases: ["chief of staff", "chief-of-staff", "chief"],
            keywords: [
                "executive", "founder", "chief of staff", "board prep", "tax",
                "legal", "accounting", "hiring", "payroll", "ops", "priority", "brief"
            ]
        )
    ]

    private static let brainKeywordsCache = OSAllocatedUnfairLock(initialState: (mtime: Date.distantPast, map: [String: [String]]()))

    /// Loads extra keyword lists from `~/.taskboard/config/agents.json` (auto-reloads when modified).
    private nonisolated static func loadBrainConfigKeywords() -> [String: [String]] {
        let path = BrainConfig.current.brainHome.appendingPathComponent("config/agents.json").path
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
        if let cached = brainKeywordsCache.withLock({ state -> [String: [String]]? in
            state.mtime == mtime && !state.map.isEmpty ? state.map : nil
        }) {
            return cached
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let agents = root["agents"] as? [[String: Any]] else {
            return [:]
        }
        var out: [String: [String]] = [:]
        for raw in agents {
            guard let name = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }
            var terms: [String] = []
            if let kws = raw["keywords"] as? [String] {
                terms.append(contentsOf: kws)
            }
            if let domains = raw["domains"] as? [String] {
                terms.append(contentsOf: domains)
            }
            if let clients = raw["clients"] as? [String] {
                terms.append(contentsOf: clients)
            }
            let cleaned = terms
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { $0.count >= 3 }
            if !cleaned.isEmpty {
                out[name.lowercased()] = cleaned
            }
        }
        let snapshot = out
        brainKeywordsCache.withLock { state in
            state = (mtime: mtime, map: snapshot)
        }
        return snapshot
    }

    private static let sourceAgentLineRegex = #/(?im)^\s*Source\s+agent\s*:\s*([^\n]+)$/#

    /// Pure deterministic routing for any task to an agent ID in `entries`.
    nonisolated static func resolveAgentID(
        for item: TodoItem,
        in entries: [V2AgentEntry],
        explicitAssignedAgent: String? = nil,
        liveSessionAgent: String? = nil,
        reviewAgent: String? = nil
    ) -> String? {
        guard !entries.isEmpty else { return nil }

        // 1. Explicit "Assigned to: <agent> via <engine>" in notes/proposedAction takes top priority.
        let explicitAssignment = explicitAssignedAgent ?? V2Assignment.parse(item: item)?.agent
        if let assigned = explicitAssignment,
           let matched = matchEntry(named: assigned, in: entries) {
            return matched.id
        }

        // 2. Live session or completed review specialist (if not a generic discovery engine).
        for candidate in [liveSessionAgent, reviewAgent, extractSourceAgentLine(from: item)] {
            guard let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            if isGenericDiscoveryOrOrchestrator(raw) { continue }
            if let matched = matchEntry(named: raw, in: entries) {
                return matched.id
            }
        }

        // 3. Domain + client + keyword scoring across built-in rules and ~/.taskboard/config/agents.json.
        let titleLower = item.title.lowercased()
        let clientLower = (item.client ?? "").lowercased()
        let notesLower = (item.notes ?? "").lowercased()
        let proposedLower = (item.proposedAction ?? "").lowercased()
        let sourceLower = (item.source ?? "").lowercased()

        let brainConfigKeywords = loadBrainConfigKeywords()
        var bestEntry: V2AgentEntry? = nil
        var bestScore = 0

        for entry in entries {
            let entryNameLower = entry.displayName.lowercased()
            // Chief of Staff is the fallback orchestrator unless explicitly matched with high confidence
            if entryNameLower.contains("chief") { continue }

            let rule = builtInRules.first {
                $0.canonicalName.caseInsensitiveCompare(entry.displayName) == .orderedSame
                    || $0.aliases.contains(where: { $0 == entryNameLower || $0 == entry.rawName.lowercased() })
            }
            var keywords = rule?.keywords ?? []
            if let extra = brainConfigKeywords[entryNameLower] ?? brainConfigKeywords[entry.rawName.lowercased()] {
                keywords.append(contentsOf: extra)
            }
            if keywords.isEmpty { continue }

            var score = 0
            var matchedTerms = Set<String>()
            for kw in keywords {
                let term = kw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                guard term.count >= 3, !matchedTerms.contains(term) else { continue }
                var termScore = 0
                if !clientLower.isEmpty && matchesKeyword(term, in: clientLower) {
                    termScore += 5
                }
                if matchesKeyword(term, in: titleLower) {
                    termScore += 4
                }
                if !sourceLower.isEmpty && matchesKeyword(term, in: sourceLower) {
                    termScore += 2
                }
                if !notesLower.isEmpty && matchesKeyword(term, in: notesLower) {
                    termScore += 1
                }
                if !proposedLower.isEmpty && matchesKeyword(term, in: proposedLower) {
                    termScore += 1
                }
                if termScore > 0 {
                    matchedTerms.insert(term)
                    score += termScore
                }
            }

            if score > bestScore {
                bestScore = score
                bestEntry = entry
            }
        }

        if let bestEntry, bestScore >= 3 {
            return bestEntry.id
        }

        // 4. Fallback to Chief of Staff (or first available agent).
        if let chief = entries.first(where: { $0.displayName.lowercased().contains("chief") }) {
            return chief.id
        }
        return entries.first?.id
    }

    private nonisolated static func matchesKeyword(_ keyword: String, in haystack: String) -> Bool {
        guard haystack.contains(keyword) else { return false }
        // Require word boundary for short tokens (3-4 chars like "seo", "mmg", "mcp", "api", "dns", "bug", "gtm", "ga4")
        if keyword.count <= 4 && !keyword.contains(" ") {
            let escaped = NSRegularExpression.escapedPattern(for: keyword)
            return haystack.range(of: "\\b\(escaped)\\b", options: .regularExpression) != nil
        }
        return true
    }

    private nonisolated static func isGenericDiscoveryOrOrchestrator(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        let generic = [
            "chief of staff", "chief", "grok", "taskboard brain", "claude", "codex",
            "gemini", ".taskboard", "brain", "inbox", "manual", "slack", "email"
        ]
        return generic.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") })
    }

    private nonisolated static func extractSourceAgentLine(from item: TodoItem) -> String? {
        for source in [item.notes, item.proposedAction] {
            guard let text = source, !text.isEmpty else { continue }
            if let match = text.firstMatch(of: sourceAgentLineRegex) {
                let candidate = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { return candidate }
            }
        }
        return nil
    }

    private nonisolated static func matchEntry(named raw: String, in entries: [V2AgentEntry]) -> V2AgentEntry? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }

        if let exact = entries.first(where: {
            $0.displayName.lowercased() == lower || $0.rawName.lowercased() == lower
        }) {
            return exact
        }

        for rule in builtInRules {
            if rule.canonicalName.lowercased() == lower
                || rule.aliases.contains(where: { lower == $0 || lower.contains($0) }) {
                if let hit = entries.first(where: {
                    $0.displayName.caseInsensitiveCompare(rule.canonicalName) == .orderedSame
                }) {
                    return hit
                }
            }
        }

        return entries.first(where: {
            lower.contains($0.displayName.lowercased()) || $0.displayName.lowercased().contains(lower)
        })
    }

    @MainActor
    static func groupTasks(
        _ items: [TodoItem],
        agents: [V2AgentEntry],
        model: V2Model,
        priorities: [String: TodoPriority]
    ) -> [String: [TodoItem]] {
        guard !agents.isEmpty else { return [:] }
        var buckets: [String: [TodoItem]] = [:]
        for agent in agents {
            buckets[agent.id] = []
        }

        for item in items {
            let effStatus = model.effectiveStatus(for: item)
            guard effStatus != .done && effStatus != .archived else { continue }
            let liveAgent = model.liveSession(for: item)?.friendlyAgent
            let reviewAgent = model.reviewItem(for: item)?.agent
            if let ownerID = resolveAgentID(
                for: item,
                in: agents,
                liveSessionAgent: liveAgent,
                reviewAgent: reviewAgent
            ) {
                buckets[ownerID, default: []].append(item)
            }
        }

        for (agentID, list) in buckets {
            buckets[agentID] = list.sorted { lhs, rhs in
                let ls = statusRank(model.effectiveStatus(for: lhs))
                let rs = statusRank(model.effectiveStatus(for: rhs))
                if ls != rs { return ls < rs }

                let lp = priorityRank(priorities[lhs.id] ?? lhs.priority)
                let rp = priorityRank(priorities[rhs.id] ?? rhs.priority)
                if lp != rp { return lp < rp }

                let ld = lhs.updatedAt ?? lhs.createdAt ?? .distantPast
                let rd = rhs.updatedAt ?? rhs.createdAt ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }

        return buckets
    }

    nonisolated static func orderedAgents(
        _ entries: [V2AgentEntry],
        tasksByAgentID: [String: [TodoItem]]
    ) -> [V2AgentEntry] {
        entries.sorted { lhs, rhs in
            let lChief = lhs.displayName.lowercased().contains("chief")
            let rChief = rhs.displayName.lowercased().contains("chief")
            if lChief != rChief { return lChief }

            let lc = tasksByAgentID[lhs.id]?.count ?? 0
            let rc = tasksByAgentID[rhs.id]?.count ?? 0
            if (lc > 0) != (rc > 0) { return lc > 0 }
            if lc != rc { return lc > rc }

            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    nonisolated static func statusRank(_ status: TodoStatus) -> Int {
        switch status {
        case .inProgress: return 0
        case .agentReview: return 1
        case .needsMe: return 2
        case .waiting: return 3
        case .scheduled: return 4
        case .backlog: return 5
        case .done: return 6
        case .archived: return 7
        }
    }

    nonisolated static func priorityRank(_ priority: TodoPriority?) -> Int {
        switch priority {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
        case nil: return 3
        }
    }

    nonisolated static func relativeAgeLabel(for item: TodoItem, record: TaskRecord?, now: Date = Date()) -> String {
        let referenceDate = item.updatedAt
            ?? record.flatMap { Formatting.dueDate($0.updatedAt) }
            ?? item.createdAt
            ?? record.flatMap { Formatting.dueDate($0.createdAt) }
        guard let referenceDate else { return "now" }
        return relativeAgeLabel(from: referenceDate, now: now)
    }

    nonisolated static func relativeAgeLabel(from date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 90 { return "now" }
        if elapsed < 3600 { return "\(elapsed / 60)m" }
        if elapsed < 86_400 { return "\(elapsed / 3600)h" }
        if elapsed < 604_800 { return "\(elapsed / 86_400)d" }
        return "\(max(1, elapsed / 604_800))w"
    }

    // MARK: - Self-Test

    nonisolated static func selfTest() -> [String] {
        var failures: [String] = []
        let rosterNames = [
            "Chief of Staff",
            "Software Engineer",
            "Research Analyst",
            "Content & Writing",
            "Operations & Comms"
        ]
        let entries: [V2AgentEntry] = rosterNames.map { name in
            let def = AgentDefinition(
                id: name.lowercased().replacingOccurrences(of: " ", with: "-"),
                name: name,
                platform: "TaskBoard Brain",
                role: name
            )
            return V2AgentsModel.classify(def)
        }

        func expect(_ title: String, client: String? = nil, notes: String? = nil, expected: String) {
            var item = TodoItem(title: title)
            item.client = client
            item.notes = notes
            let resolvedID = resolveAgentID(for: item, in: entries)
            let resolvedName = entries.first(where: { $0.id == resolvedID })?.displayName ?? "<nil>"
            if resolvedName != expected {
                failures.append("V2AgentTaskMapper expected '\(expected)' for '\(title)' (client=\(client ?? "nil")), got '\(resolvedName)'")
            }
        }

        expect("Send weekly check-in to Acme team", client: "Acme", expected: "Operations & Comms")
        expect("Run organic traffic SEO audit", expected: "Research Analyst")
        expect("Draft new landing page blog post", expected: "Content & Writing")
        expect("Review PR #1274 API bug fix", expected: "Software Engineer")
        expect("Prepare executive board prep brief", expected: "Chief of Staff")
        expect("Check status", notes: "Assigned to: Research Analyst via Claude", expected: "Research Analyst")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        if relativeAgeLabel(from: now.addingTimeInterval(-30), now: now) != "now" {
            failures.append("relativeAgeLabel 30s should be 'now'")
        }
        if relativeAgeLabel(from: now.addingTimeInterval(-900), now: now) != "15m" {
            failures.append("relativeAgeLabel 15m failed")
        }
        if relativeAgeLabel(from: now.addingTimeInterval(-10_800), now: now) != "3h" {
            failures.append("relativeAgeLabel 3h failed")
        }
        if relativeAgeLabel(from: now.addingTimeInterval(-172_800), now: now) != "2d" {
            failures.append("relativeAgeLabel 2d failed")
        }

        if V2ChatModelProvider.allCases.map(\.label) != ["Claude", "Gemini", "ChatGPT", "Ollama"] {
            failures.append("Expected 4 top-level model providers [Claude, Gemini, ChatGPT, Ollama], got \(V2ChatModelProvider.allCases.map(\.label))")
        }
        if V2ChatModelOption.gpt62Sol.supportedEfforts != [.low, .medium, .high, .xhigh, .max, .ultra] {
            failures.append("GPT-6.2 Sol effort tiers mismatch: \(V2ChatModelOption.gpt62Sol.supportedEfforts)")
        }
        if V2ChatModelOption.gpt6Luna.supportedEfforts != [.low, .medium, .high, .xhigh, .max] {
            failures.append("GPT-6 Luna should cap at Max (no Ultra)")
        }
        if V2ChatModelOption.claudeOpus55.supportedEfforts != [.low, .medium, .high, .xhigh, .max] {
            failures.append("Claude Opus 5.5 should support Low..Max")
        }
        if V2ChatModelOption.gemini4Neon.supportedEfforts != [.low, .medium, .high, .xhigh] {
            failures.append("Gemini 4 Neon should support Low..Extra High")
        }
        if V2ChatModelOption.gemini4Carbon.supportedEfforts != [.low, .medium, .high] {
            failures.append("Gemini 4 Carbon should support Low..High")
        }
        if V2ChatModelOption.localModel.supportedEfforts != [.low, .medium, .high] {
            failures.append("Local LLM (Ollama) should support Low..High")
        }
        if V2ChatModelOption.claudeOpus55.clampedEffort(.ultra) != .max
            || V2ChatModelOption.gemini4Neon.clampedEffort(.max) != .xhigh
            || V2ChatModelOption.gemini4Carbon.clampedEffort(.xhigh) != .high {
            failures.append("Model-aware effort clamping failed")
        }
        if V2ChatModelOption.gemini4Neon.resolvedCLIModel(for: .xhigh) != "gemini-4-neon-xhigh" {
            failures.append("Gemini 4 Neon xhigh slug resolution failed")
        }
        if V2ChatModelOption.localModel.resolvedCLIModel(for: .medium) != "ollama-2-mini" {
            failures.append("Local LLM (Ollama) slug resolution failed")
        }
        if V2ChatModelOption(storedRawValue: "gemini-4-neon-high") != .gemini4Neon {
            failures.append("Backwards-compatible model migration failed")
        }

        return failures
    }
}

// MARK: - Persistent Direct Agent Chat Store

struct V2AgentDirectMessage: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let isUser: Bool
    let text: String
    let timestamp: Date
    let workedSeconds: Int?
    let modelLabel: String?
    let effortLabel: String?
}

@MainActor
@Observable
final class V2AgentDirectChatStore {
    static let shared = V2AgentDirectChatStore()

    private(set) var messagesByAgentID: [String: [V2AgentDirectMessage]] = [:]
    private(set) var sendingByAgentID: [String: Bool] = [:]
    private(set) var sendingStartedAt: [String: Date] = [:]
    private(set) var errorByAgentID: [String: String] = [:]
    private(set) var draftByAgentID: [String: String] = [:]
    private var loadedAgentIDs: Set<String> = []

    private let baseDir: URL
    private static let diskQueue = DispatchQueue(label: "dev.taskboard.app.agent-direct-chat", qos: .utility)

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        self.baseDir = support.appendingPathComponent("TaskOS/agent-chats", isDirectory: true)
    }

    func messages(for agentID: String) -> [V2AgentDirectMessage] {
        messagesByAgentID[agentID] ?? []
    }

    func isSending(for agentID: String) -> Bool {
        sendingByAgentID[agentID] ?? false
    }

    func error(for agentID: String) -> String? {
        errorByAgentID[agentID]
    }

    func draftText(for agentID: String) -> String {
        draftByAgentID[agentID] ?? ""
    }

    func setDraftText(_ text: String, for agentID: String) {
        if text.isEmpty {
            draftByAgentID.removeValue(forKey: agentID)
        } else if draftByAgentID[agentID] != text {
            draftByAgentID[agentID] = text
        }
    }

    func draftBinding(for agentID: String) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.draftText(for: agentID) ?? "" },
            set: { [weak self] next in self?.setDraftText(next, for: agentID) }
        )
    }

    func loadIfNeeded(for agentID: String) {
        guard !loadedAgentIDs.contains(agentID) else { return }
        loadedAgentIDs.insert(agentID)
        let url = fileURL(for: agentID)
        Self.diskQueue.async { [weak self] in
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([V2AgentDirectMessage].self, from: data) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if (self.messagesByAgentID[agentID] ?? []).isEmpty {
                    self.messagesByAgentID[agentID] = decoded
                }
            }
        }
    }

    func clearThread(for agentID: String) {
        messagesByAgentID[agentID] = []
        errorByAgentID[agentID] = nil
        persist(messages: [], for: agentID)
    }

    func send(
        to agent: V2AgentEntry,
        message: String,
        assignedTasks: [TodoItem],
        boardModel: V2Model,
        chatModel: V2ChatModelOption,
        effort: V2ChatEffortOption
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !(sendingByAgentID[agent.id] ?? false) else { return }

        loadIfNeeded(for: agent.id)
        let agentID = agent.id
        let startedAt = Date()
        errorByAgentID[agentID] = nil
        setDraftText("", for: agentID)

        V2GeminiChatService.triggerConversationLearning(
            source: "Agent chat (\(agent.displayName))",
            userText: trimmed
        )

        let existingMessages = messagesByAgentID[agentID] ?? []
        let priorHistory: [V2LocalChatMessage] = existingMessages.suffix(12).map { msg in
            V2LocalChatMessage(
                id: msg.id,
                ts: ISO8601DateFormatter().string(from: msg.timestamp),
                role: msg.isUser ? "alex" : "agent",
                text: msg.text,
                modelLabel: msg.modelLabel
            )
        }

        let userMsg = V2AgentDirectMessage(
            id: "agent-user-\(UUID().uuidString)",
            isUser: true,
            text: trimmed,
            timestamp: startedAt,
            workedSeconds: nil,
            modelLabel: nil,
            effortLabel: nil
        )
        var list = messagesByAgentID[agentID] ?? []
        list.append(userMsg)
        messagesByAgentID[agentID] = list
        persist(messages: list, for: agentID)

        sendingByAgentID[agentID] = true
        sendingStartedAt[agentID] = startedAt

        let tasksSummary = assignedTasks.prefix(20).map { task -> String in
            let st = V2Theme.statusShortLabel(boardModel.effectiveStatus(for: task))
            let clientStr = task.client.map { " [\($0)]" } ?? ""
            let prioStr = task.priority.map { " (\($0.rawValue))" } ?? ""
            return "- [\(st)]\(clientStr) \(task.title)\(prioStr)"
        }.joined(separator: "\n")

        let boardContext = V2BoardContextBuilder.build(
            from: boardModel,
            userMessage: trimmed,
            taggedClient: nil
        )

        let roleSummary = agent.fullSummary.isEmpty ? agent.shortSummary : agent.fullSummary
        let responsibilities = agent.definition.responsibilities
        let agentName = agent.displayName

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let reply = try await V2GeminiChatService.shared.sendAgentDirectChat(
                    agentName: agentName,
                    agentRole: roleSummary.isEmpty ? agentName : roleSummary,
                    agentResponsibilities: responsibilities,
                    assignedTasksSummary: tasksSummary,
                    userMessage: trimmed,
                    history: priorHistory,
                    boardContext: boardContext,
                    chatModel: chatModel,
                    effort: effort
                )
                let elapsed = max(1, Int(Date().timeIntervalSince(startedAt)))
                let assistantMsg = V2AgentDirectMessage(
                    id: "agent-reply-\(UUID().uuidString)",
                    isUser: false,
                    text: reply,
                    timestamp: Date(),
                    workedSeconds: elapsed,
                    modelLabel: chatModel.shortLabel,
                    effortLabel: effort.label
                )
                var updated = self.messagesByAgentID[agentID] ?? []
                updated.append(assistantMsg)
                self.messagesByAgentID[agentID] = updated
                self.sendingByAgentID[agentID] = false
                self.sendingStartedAt[agentID] = nil
                self.persist(messages: updated, for: agentID)
            } catch {
                self.sendingByAgentID[agentID] = false
                self.sendingStartedAt[agentID] = nil
                self.errorByAgentID[agentID] = V2PlainText.friendlyError(error)
            }
        }
    }

    private func fileURL(for agentID: String) -> URL {
        let safe = agentID.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9_-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let filename = (safe.isEmpty ? "agent" : String(safe.prefix(64))) + ".json"
        return baseDir.appendingPathComponent(filename)
    }

    private func persist(messages: [V2AgentDirectMessage], for agentID: String) {
        let url = fileURL(for: agentID)
        let dir = baseDir
        let trimmed = Array(messages.suffix(80))
        Self.diskQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(trimmed) else { return }
            try? data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}

// MARK: - Agents 2-Column Split Workspace (Middle Chat + Right Task/Overview Workspace)

enum V2AgentsRightTab: Equatable, Hashable {
    case overview
    case profile
    case insights
    case task
}

struct V2AgentsWorkspaceView: View {
    let agent: V2AgentEntry?
    let allAgents: [V2AgentEntry]
    @Binding var selectedTaskID: String?
    let agentTasks: [TodoItem]
    let model: V2Model
    let priorities: [String: TodoPriority]
    var assignedProjects: [V2Project] = []
    let sidebarVisible: Bool
    let onToggleSidebar: () -> Void
    let onMarkDone: (TodoItem) -> Void
    let onArchive: (TodoItem) -> Void
    let onOpenFullTaskDetail: (TodoItem) -> Void
    let onOpenFullAgentProfile: (V2AgentEntry, Bool) -> Void
    var onSelectProject: ((V2Project) -> Void)? = nil

    @AppStorage(V2ChatModelOption.storageKey) private var selectedModelRaw = V2ChatModelOption.claudeOpus55.rawValue
    @AppStorage(V2ChatEffortOption.storageKey) private var selectedEffortRaw = V2ChatEffortOption.medium.rawValue
    @AppStorage("taskBoardV2AgentsOverviewMode") private var overviewLayoutRaw = "list"
    @AppStorage("taskBoardV2AgentsRightPaneVisible") private var showRightWorkspace = true

    @State private var rightTab: V2AgentsRightTab = .overview
    @State private var composerFocused: Bool = false
    @State private var composerFocusNonce: Int = 0
    @State private var composerHeight: CGFloat = 40
    @State private var copiedMessageID: String? = nil
    @State private var toastMessage: String? = nil
    @State private var collapsedOverviewStatuses: Set<TodoStatus> = []
    @State private var expandedHistoryTaskIDs: Set<String> = []
    @State private var activeSessionTaskIDs: Set<String> = []
    @State private var baselineEntryCountByTaskID: [String: Int] = [:]

    private var chatStore: V2CardChatStore { V2CardChatStore.shared }
    private var directStore: V2AgentDirectChatStore { V2AgentDirectChatStore.shared }

    private var selectedModel: V2ChatModelOption {
        get { V2ChatModelOption(storedRawValue: selectedModelRaw) }
        nonmutating set { selectedModelRaw = newValue.rawValue }
    }

    private var selectedEffort: V2ChatEffortOption {
        get {
            let stored = V2ChatEffortOption(rawValue: selectedEffortRaw) ?? .medium
            return selectedModel.clampedEffort(stored)
        }
        nonmutating set { selectedEffortRaw = newValue.rawValue }
    }

    private var selectedTask: TodoItem? {
        guard let selectedTaskID else { return nil }
        return agentTasks.first(where: { $0.id == selectedTaskID })
            ?? model.items.first(where: { $0.id == selectedTaskID })
    }

    var body: some View {
        Group {
            if let agent {
                HStack(spacing: 0) {
                    chatColumn(for: agent)
                        .frame(
                            minWidth: 350,
                            idealWidth: showRightWorkspace ? 396 : nil,
                            maxWidth: showRightWorkspace ? 436 : .infinity
                        )
                        .background(V2Theme.surface)

                    if showRightWorkspace {
                        Rectangle()
                            .fill(V2Theme.border)
                            .frame(width: 1)

                        rightWorkspaceColumn(for: agent)
                            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                            .background(V2Theme.windowBackground)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(V2Theme.snappy, value: showRightWorkspace)
                .overlay(alignment: .bottom) {
                    if let toastMessage {
                        Text(V2PlainText.humanize(toastMessage))
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(V2Theme.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                            .padding(.bottom, 22)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .onAppear {
                    directStore.loadIfNeeded(for: agent.id)
                    if selectedTask != nil {
                        rightTab = .task
                    }
                }
                .onChange(of: agent.id) { _, nextID in
                    directStore.loadIfNeeded(for: nextID)
                    if selectedTaskID == nil {
                        rightTab = .overview
                    }
                }
                .onChange(of: selectedTaskID) { _, nextTaskID in
                    withAnimation(V2Theme.snappy) {
                        if nextTaskID != nil {
                            rightTab = .task
                        } else if rightTab == .task {
                            rightTab = .overview
                        }
                    }
                }
                .onChange(of: selectedModelRaw) { _, nextRaw in
                    let nextModel = V2ChatModelOption(storedRawValue: nextRaw)
                    let curEff = V2ChatEffortOption(rawValue: selectedEffortRaw) ?? .medium
                    let clamped = nextModel.clampedEffort(curEff)
                    if clamped.rawValue != selectedEffortRaw {
                        selectedEffortRaw = clamped.rawValue
                    }
                }
                .task(id: selectedTask?.id ?? "") {
                    if let task = selectedTask {
                        let pageID = model.notionPageID(for: task)
                        if let pageID {
                            _ = await chatStore.loadInspection(pageID: pageID, taskID: task.id, forceRefresh: false)
                        }
                        if !activeSessionTaskIDs.contains(task.id) {
                            baselineEntryCountByTaskID[task.id] = chatStore.mergedConversation(pageID: pageID, taskID: task.id).count
                        }
                    }
                }
            } else {
                emptyNoAgentState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Middle Column: Live Agent / Task Chat

    private func chatColumn(for agent: V2AgentEntry) -> some View {
        let activeTask = selectedTask
        let activePageID = activeTask.flatMap { model.notionPageID(for: $0) }
        let isBusy = activeTask != nil
            ? chatStore.isSending(pageID: activePageID, taskID: activeTask!.id)
            : directStore.isSending(for: agent.id)
        let busyLabel = activeTask != nil
            ? chatStore.sendingStatus(pageID: activePageID, taskID: activeTask!.id)
            : "\(agent.displayName) is thinking..."

        return VStack(spacing: 0) {
            // Top bar aligned to V2Theme.topBarHeight (64pt)
            HStack(spacing: 8) {
                if !sidebarVisible {
                    V2TopBarIconButton(
                        systemImage: "sidebar.left",
                        size: 28,
                        iconSize: 13,
                        helpText: "Show sidebar"
                    ) {
                        onToggleSidebar()
                    }
                }

                V2AgentAvatarView(
                    agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                    size: 22
                )

                Text(agent.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)

                if !agentTasks.isEmpty {
                    Text("\(agentTasks.count)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(V2Theme.focusBlue, in: Capsule())
                }

                Button {
                    withAnimation(V2Theme.snappy) {
                        if selectedTaskID != nil {
                            selectedTaskID = nil
                            rightTab = .overview
                        } else if !directStore.messages(for: agent.id).isEmpty {
                            directStore.clearThread(for: agent.id)
                            showToast("Started fresh thread with \(agent.displayName)")
                        }
                    }
                    composerFocusNonce += 1
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(activeTask != nil ? "Switch back to direct chat with \(agent.displayName)" : "Start a fresh direct thread")

                Spacer(minLength: 4)

                Menu {
                    Button("View agent profile") {
                        withAnimation(V2Theme.snappy) {
                            showRightWorkspace = true
                            rightTab = .profile
                        }
                    }
                    Button("Edit agent with chat...") {
                        onOpenFullAgentProfile(agent, true)
                    }
                    if activeTask == nil && !directStore.messages(for: agent.id).isEmpty {
                        Divider()
                        Button("Clear direct chat") {
                            directStore.clearThread(for: agent.id)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                V2TopBarIconButton(
                    systemImage: "sidebar.right",
                    size: 26,
                    iconSize: 13,
                    active: showRightWorkspace,
                    helpText: showRightWorkspace ? "Collapse right panel (chat only)" : "Show task & overview panel"
                ) {
                    withAnimation(V2Theme.snappy) {
                        showRightWorkspace.toggle()
                    }
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 8)
            .padding(.horizontal, 14)
            .frame(height: V2Theme.topBarHeight)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Active task context strip when talking inside a specific task thread
            if let task = activeTask {
                let effStatus = model.effectiveStatus(for: task)
                HStack(spacing: 7) {
                    V2StatusDot(color: V2Theme.statusColor(effStatus), size: 7)
                    Text(V2PlainText.humanize(task.title))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if !showRightWorkspace {
                        Button {
                            withAnimation(V2Theme.snappy) {
                                showRightWorkspace = true
                                rightTab = .task
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sidebar.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("Show task")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(V2Theme.focusBlue)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(V2Theme.focusBlue.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Expand right task panel")
                    } else {
                        Text("Task chat")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(V2Theme.focusBlue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(V2Theme.focusBlue.opacity(0.1), in: Capsule())
                    }
                    Button {
                        withAnimation(V2Theme.snappy) {
                            selectedTaskID = nil
                            rightTab = .overview
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("Return to direct chat with \(agent.displayName)")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(V2Theme.surfaceSubtle.opacity(0.75))

                Rectangle().fill(V2Theme.border).frame(height: 1)
            }

            // Scrollable transcript
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let task = activeTask {
                            taskConversationFeed(task: task, pageID: activePageID, agent: agent)
                        } else {
                            directConversationFeed(for: agent)
                        }

                        if isBusy {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(V2Theme.focusBlue)
                                Text(busyLabel)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(V2Theme.textSecondary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("agents-chat-bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .frame(maxWidth: showRightWorkspace ? .infinity : 780, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .onChange(of: transcriptScrollToken(agent: agent, task: activeTask, pageID: activePageID)) { _, _ in
                    withAnimation(V2Theme.snappy) {
                        proxy.scrollTo("agents-chat-bottom", anchor: .bottom)
                    }
                }
            }

            // Capy-style composer card + bottom status strip
            composerArea(for: agent, task: activeTask, pageID: activePageID, isBusy: isBusy)
        }
    }

    private func transcriptScrollToken(agent: V2AgentEntry, task: TodoItem?, pageID: String?) -> String {
        if let task {
            let count = chatStore.mergedConversation(pageID: pageID, taskID: task.id).count
            let busy = chatStore.isSending(pageID: pageID, taskID: task.id)
            return "task|\(task.id)|\(count)|\(busy)"
        }
        let count = directStore.messages(for: agent.id).count
        let busy = directStore.isSending(for: agent.id)
        return "agent|\(agent.id)|\(count)|\(busy)"
    }

    // MARK: - Task Conversation Feed (Collapsed History + Latest Summary & CTAs)

    @ViewBuilder
    private func taskConversationFeed(task: TodoItem, pageID: String?, agent: V2AgentEntry) -> some View {
        let entries = chatStore.mergedConversation(pageID: pageID, taskID: task.id)
        let loading = chatStore.isLoadingHistory(pageID: pageID, taskID: task.id)
        let isExpanded = expandedHistoryTaskIDs.contains(task.id)
        let hasActiveSession = activeSessionTaskIDs.contains(task.id)
        let baseCount = hasActiveSession
            ? min(baselineEntryCountByTaskID[task.id] ?? entries.count, entries.count)
            : entries.count
        let historicalEntries = Array(entries.prefix(baseCount))
        let newSessionEntries = hasActiveSession ? Array(entries.dropFirst(baseCount)) : []

        if loading && entries.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Loading previous conversation...")
                    .font(.system(size: 12))
                    .foregroundStyle(V2Theme.textSecondary)
            }
            .padding(.top, 12)
        } else {
            // 1. Collapsed earlier conversation disclosure row
            if !historicalEntries.isEmpty {
                Button {
                    withAnimation(V2Theme.snappy) {
                        if isExpanded {
                            expandedHistoryTaskIDs.remove(task.id)
                        } else {
                            expandedHistoryTaskIDs.insert(task.id)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)
                            .frame(width: 12)
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                        Text("\(historicalEntries.count) previous message\(historicalEntries.count == 1 ? "" : "s")")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        Spacer(minLength: 6)
                        Text(isExpanded ? "Collapse" : "Show conversation")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(V2Theme.focusBlue)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(V2Theme.surfaceSubtle.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(V2Theme.border, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(historicalEntries) { entry in
                            taskChatBubble(entry, fallbackAgentName: agent.displayName, task: task)
                        }
                    }
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(V2Theme.borderStrong.opacity(0.5))
                            .frame(width: 1.5)
                            .padding(.vertical, 4)
                    }
                }
            }

            // 2. Always-visible latest summary + next step + context-aware CTAs
            taskSummaryAndCTACard(task: task, pageID: pageID, agent: agent, entries: entries)

            // 3. Newly sent live turns in this session appear directly below
            if !newSessionEntries.isEmpty {
                ForEach(newSessionEntries) { entry in
                    taskChatBubble(entry, fallbackAgentName: agent.displayName, task: task)
                }
            }
        }
    }

    private func taskSummaryAndCTACard(
        task: TodoItem,
        pageID: String?,
        agent: V2AgentEntry,
        entries: [V2ConversationEntry]
    ) -> some View {
        let effStatus = model.effectiveStatus(for: task)
        let hasDraft = V2ActionParseCache.shared.hasMessageDraft(for: task)
        let reviewItem = model.reviewItem(for: task)
        let deliverables = model.deliverables(for: task)
        let summaryContent = buildTaskLatestSummary(
            task: task,
            entries: entries,
            reviewItem: reviewItem,
            agentName: agent.displayName
        )
        let nextStepText = buildTaskNextStepLine(
            task: task,
            effStatus: effStatus,
            hasDraft: hasDraft,
            reviewItem: reviewItem,
            deliverablesCount: deliverables.count
        )
        let ctas = buildTaskQuickCTAs(
            task: task,
            effStatus: effStatus,
            hasDraft: hasDraft,
            hasDeliverables: !deliverables.isEmpty || reviewItem != nil
        )
        let extracted = V2ChatContentParser.extractChatContent(from: summaryContent.markdown, entryID: "summary-\(task.id)")

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                V2AgentAvatarView(
                    agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                    size: 22
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(summaryContent.headerTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    if let subtitle = summaryContent.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }
                Spacer(minLength: 4)
                V2StyledChip(
                    text: V2Theme.statusShortLabel(effStatus),
                    tint: V2Theme.statusColor(effStatus),
                    style: .outline
                )
            }

            if !extracted.prose.isEmpty {
                V2StructuredChatBody(rawProse: extracted.prose, agentName: agent.displayName, compact: true)
            }

            if let snippet = extracted.snippetDraft {
                V2CopyableDraftSnippetCard(snippet: snippet) { toast in
                    showToast(toast)
                }
            } else if let interactive = extracted.interactiveDraft {
                inlineDraftCard(interactive)
            }

            // Next step recommendation banner
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.focusBlue)
                    .padding(.top, 1.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What to do next")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                    Text(nextStepText)
                        .font(.system(size: 12))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.focusBlue.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(V2Theme.focusBlue.opacity(0.22), lineWidth: 1)
            )

            // Context-aware CTA pills
            V2FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(ctas, id: \.title) { cta in
                    quickPromptChip(cta.title) {
                        sendTaskMessage(cta.prompt, task: task, pageID: pageID, agent: agent)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(V2Theme.borderStrong, lineWidth: 1)
        )
    }

    private func buildTaskLatestSummary(
        task: TodoItem,
        entries: [V2ConversationEntry],
        reviewItem: V2AgentReviewItem?,
        agentName: String
    ) -> (headerTitle: String, subtitle: String?, markdown: String) {
        // 1. Prefer the latest agent message from the conversation
        for entry in entries.reversed() {
            if case let .agentMessage(speaker, text) = entry.kind {
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    let who = speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? agentName
                        : V2PlainText.friendlyAgentName(speaker)
                    let sub = entry.timestampLabel.map { "\(who) · \($0)" } ?? who
                    return ("Latest summary", sub, cleaned)
                }
            }
        }

        // 2. Fall back to completed review summary points
        if let reviewItem, !reviewItem.summaryPoints.isEmpty {
            let bullets = reviewItem.summaryPoints.prefix(6).map { "- \($0)" }.joined(separator: "\n")
            let sub = reviewItem.completedShortTime.map { "\(reviewItem.friendlyAgent) · \($0)" } ?? reviewItem.friendlyAgent
            return ("Agent review summary", sub, bullets)
        }

        // 3. Fall back to task notes / proposed action preview
        if let notes = task.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            let sanitized = TaskDetailText.sanitize(notes)
            let clipped = sanitized.count > 700 ? String(sanitized.prefix(700)) + "..." : sanitized
            return ("Task brief", task.client ?? task.displayOrigin.label, clipped)
        }

        return (
            "Ready to work on this task",
            task.client ?? task.displayOrigin.label,
            "No conversation messages yet. Pick a quick action below or ask \(agentName) anything about this task."
        )
    }

    private func buildTaskNextStepLine(
        task: TodoItem,
        effStatus: TodoStatus,
        hasDraft: Bool,
        reviewItem: V2AgentReviewItem?,
        deliverablesCount: Int
    ) -> String {
        if hasDraft {
            return "A ready-to-send draft is prepared in the Action tab on the right. Review and send it, or ask below to adjust tone or details."
        }
        if effStatus == .agentReview || reviewItem != nil {
            if deliverablesCount > 0 {
                return "Review the \(deliverablesCount) completed deliverable\(deliverablesCount == 1 ? "" : "s") in the Work tab, then approve or request changes below."
            }
            return "Review the completed work on the right, then mark done or request revisions below."
        }
        if effStatus == .inProgress {
            return "An agent is actively working on this task. You can steer priorities or add extra instructions below."
        }
        if effStatus == .waiting {
            return "Waiting on an external reply. Check recent emails or Slack below, or draft a quick follow-up."
        }
        return "Decide the next action below, ask for a draft reply, or have the agent inspect recent emails and Slack threads."
    }

    private func buildTaskQuickCTAs(
        task: TodoItem,
        effStatus: TodoStatus,
        hasDraft: Bool,
        hasDeliverables: Bool
    ) -> [(title: String, prompt: String)] {
        if hasDraft {
            return [
                ("Tighten & polish draft", "Review the current draft on this task and suggest a tighter, cleaner version I can send."),
                ("Make it warmer & shorter", "Rewrite the draft on this task to be warmer, more direct, and shorter."),
                ("Check emails & Slack first", "Check recent Gmail, Outlook, and Slack messages related to this task so we do not miss any new context before sending."),
                ("Summarize next steps", "Summarize the conversation so far in bullets and tell me the exact next steps.")
            ]
        }
        if effStatus == .agentReview || hasDeliverables {
            return [
                ("Summarize what was built", "Give me a crisp executive summary of what the agent completed and what needs my approval."),
                ("Show findings in a table", "Present the key findings, options, and tradeoffs for this task in a clean comparison table."),
                ("Draft client update", "Draft a concise update message for the client based on the completed work here."),
                ("What is missing?", "Audit this deliverable critically: what gaps or risks should we fix before approving?")
            ]
        }
        return [
            ("Summarize & next steps", "Summarize the full context of this task and give me the clearest next step to take right now."),
            ("Draft a reply", "Draft a crisp reply I can review and send for this task."),
            ("Check emails & Slack", "Check recent Gmail, Outlook, and Slack threads related to this task and summarize anything new."),
            ("Break down action plan", "Break this task into a concise step-by-step action plan with owners in a table.")
        ]
    }

    @ViewBuilder
    private func taskChatBubble(_ entry: V2ConversationEntry, fallbackAgentName: String, task: TodoItem) -> some View {
        switch entry.kind {
        case let .alexDecision(label, text):
            let clean = V2PlainText.humanize(text)
            HStack {
                Spacer(minLength: 36)
                VStack(alignment: .trailing, spacing: 4) {
                    VStack(alignment: .leading, spacing: 4) {
                        if !label.isEmpty && label.lowercased() != "message" && label.lowercased() != "note" {
                            Text(V2PlainText.friendlyDecisionBadge(label))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2Theme.focusBlue)
                        }
                        if !clean.isEmpty {
                            Text(clean)
                                .font(.system(size: 13))
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(3.5)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9.5)
                    .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(V2Theme.border.opacity(0.85), lineWidth: 1)
                    )

                    if let ts = entry.timestampLabel {
                        Text(ts)
                            .font(.system(size: 10.5))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }
            }

        case let .systemRow(text):
            let clean = V2PlainText.humanize(text)
            let isDone = clean.lowercased().contains("finished") || clean.lowercased().contains("sent") || clean.lowercased().contains("saved")
            HStack(spacing: 6) {
                Spacer()
                if isDone {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(V2Theme.doneGreen)
                }
                Text(clean)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
                    .multilineTextAlignment(.center)
                Spacer()
            }
            .padding(.vertical, 2)

        case let .agentMessage(rawAgent, text):
            let extracted = V2ChatContentParser.extractChatContent(from: text, entryID: entry.id)
            let speaker = rawAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? fallbackAgentName
                : V2PlainText.friendlyAgentName(rawAgent)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(speaker)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textSecondary)
                    if let ts = entry.timestampLabel {
                        Text("· \(ts)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    Spacer()
                    copyButton(id: entry.id, text: extracted.prose.isEmpty ? text : extracted.prose)
                }

                if !extracted.prose.isEmpty {
                    V2StructuredChatBody(rawProse: extracted.prose, agentName: speaker, compact: true)
                }

                if let snippet = extracted.snippetDraft {
                    V2CopyableDraftSnippetCard(snippet: snippet) { toast in
                        showToast(toast)
                    }
                } else if let interactive = extracted.interactiveDraft {
                    inlineDraftCard(interactive)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case let .agentQuestion(q):
            let qAgent = V2PlainText.friendlyAgentName(q.agentName ?? fallbackAgentName)
            VStack(alignment: .leading, spacing: 7) {
                Text(qAgent)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text(V2PlainText.humanize(q.question))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !q.options.isEmpty {
                        Button("Answer in full view ->") {
                            onOpenFullTaskDetail(task)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))
            }
        }
    }

    // MARK: - Direct Agent Conversation Feed

    @ViewBuilder
    private func directConversationFeed(for agent: V2AgentEntry) -> some View {
        let messages = directStore.messages(for: agent.id)
        if messages.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    V2AgentAvatarView(
                        agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Talk to \(agent.displayName)")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        Text(agentTasks.isEmpty ? "No open tasks assigned right now" : "\(agentTasks.count) open task\(agentTasks.count == 1 ? "" : "s") in queue")
                            .font(.system(size: 12))
                            .foregroundStyle(V2Theme.textSecondary)
                    }
                }

                if !agent.shortSummary.isEmpty {
                    Text(agent.shortSummary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                    quickPromptChip("What needs my attention first?") {
                        directStore.send(
                            to: agent,
                            message: "What needs my attention first across your open tasks today?",
                            assignedTasks: agentTasks,
                            boardModel: model,
                            chatModel: selectedModel,
                            effort: selectedEffort
                        )
                    }
                    quickPromptChip("Summarize open tasks") {
                        directStore.send(
                            to: agent,
                            message: "Give me a quick executive summary of all your open tasks and what is waiting on me vs you.",
                            assignedTasks: agentTasks,
                            boardModel: model,
                            chatModel: selectedModel,
                            effort: selectedEffort
                        )
                    }
                    quickPromptChip("Check live emails & Slack") {
                        directStore.send(
                            to: agent,
                            message: "Check recent Gmail, Outlook, and Slack messages in your area and flag anything urgent I missed.",
                            assignedTasks: agentTasks,
                            boardModel: model,
                            chatModel: selectedModel,
                            effort: selectedEffort
                        )
                    }
                }
                .padding(.top, 2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surfaceSubtle.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
        } else {
            ForEach(messages) { msg in
                if msg.isUser {
                    HStack {
                        Spacer(minLength: 36)
                        Text(msg.text)
                            .font(.system(size: 13))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9.5)
                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(V2Theme.border.opacity(0.85), lineWidth: 1)
                            )
                    }
                } else {
                    let extracted = V2ChatContentParser.extractChatContent(from: msg.text, entryID: msg.id)
                    VStack(alignment: .leading, spacing: 8) {
                        if let secs = msg.workedSeconds {
                            HStack {
                                Spacer()
                                Text("Worked for \(secs)s")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textTertiary)
                                Spacer()
                            }
                            .padding(.vertical, 1)
                        }

                        if !extracted.prose.isEmpty {
                            V2StructuredChatBody(rawProse: extracted.prose, agentName: agent.displayName, compact: true)
                        }

                        if let snippet = extracted.snippetDraft {
                            V2CopyableDraftSnippetCard(snippet: snippet) { toast in
                                showToast(toast)
                            }
                        } else if let interactive = extracted.interactiveDraft {
                            inlineDraftCard(interactive)
                        }

                        HStack(spacing: 8) {
                            if let modelLbl = msg.modelLabel {
                                Text(msg.effortLabel.map { "\(modelLbl) · \($0)" } ?? modelLbl)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                            Spacer()
                            copyButton(id: msg.id, text: extracted.prose.isEmpty ? msg.text : extracted.prose)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }

        if let err = directStore.error(for: agent.id), !err.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(V2Theme.dangerRed)
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.dangerRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    @ViewBuilder
    private func inlineDraftCard(_ draft: V2InlineChatDraft) -> some View {
        switch draft {
        case let .email(email):
            let snippet = V2CopyableDraftSnippet(
                id: "inline-email-\(email.subject.hashValue)",
                kindLabel: "Email draft",
                systemImage: "envelope",
                toLine: email.toLine.isEmpty ? nil : email.toLine,
                subject: email.subject.isEmpty ? nil : email.subject,
                body: email.cleanBody
            )
            V2CopyableDraftSnippetCard(snippet: snippet) { toast in
                showToast(toast)
            }
        case let .slack(slack):
            let dest = [slack.workspace, slack.channel]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            let snippet = V2CopyableDraftSnippet(
                id: "inline-slack-\(slack.body.hashValue)",
                kindLabel: "Slack draft",
                systemImage: "bubble.left",
                toLine: dest.isEmpty ? nil : dest,
                subject: nil,
                body: slack.cleanBody
            )
            V2CopyableDraftSnippetCard(snippet: snippet) { toast in
                showToast(toast)
            }
        }
    }

    private func quickPromptChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(V2Theme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func copyButton(id: String, text: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copiedMessageID = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                if copiedMessageID == id { copiedMessageID = nil }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: copiedMessageID == id ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(copiedMessageID == id ? "Copied" : "Copy")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(copiedMessageID == id ? V2Theme.doneGreen : V2Theme.textTertiary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Capy-Style Composer Card (Model + Effort + Blue Send Button)

    private func composerArea(
        for agent: V2AgentEntry,
        task: TodoItem?,
        pageID: String?,
        isBusy: Bool
    ) -> some View {
        let draftBinding: Binding<String> = task != nil
            ? chatStore.draftBinding(pageID: pageID, taskID: task!.id)
            : directStore.draftBinding(for: agent.id)
        let currentText = draftBinding.wrappedValue
        let hasText = !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSend = hasText && (task != nil || !isBusy)

        func submitCurrent() {
            let trimmed = draftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if let task {
                sendTaskMessage(trimmed, task: task, pageID: pageID, agent: agent)
            } else {
                directStore.send(
                    to: agent,
                    message: trimmed,
                    assignedTasks: agentTasks,
                    boardModel: model,
                    chatModel: selectedModel,
                    effort: selectedEffort
                )
            }
        }

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    V2MultilineComposer(
                        text: draftBinding,
                        isFocused: $composerFocused,
                        focusNonce: composerFocusNonce,
                        isEnabled: true,
                        minHeight: 38,
                        maxHeight: 120,
                        measuredHeight: $composerHeight,
                        onSubmit: { submitCurrent() }
                    )
                    .frame(height: max(38, composerHeight))

                    if currentText.isEmpty {
                        Text(
                            task != nil
                                ? "Message \(agent.displayName) about this task..."
                                : "Message \(agent.displayName)..."
                        )
                        .font(.system(size: 13.5))
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.leading, 9)
                        .padding(.top, 8)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .allowsHitTesting(false)
                    }
                }

                HStack(spacing: 8) {
                    // Provider-first cascading hover model selector with real logos
                    V2ModelCascadingPickerButton(selection: Binding(
                        get: { selectedModel },
                        set: { selectedModel = $0 }
                    ))

                    // Effort selector menu (dynamically reflects the exact effort tiers of the selected model)
                    Menu {
                        Section("\(selectedModel.shortLabel) effort") {
                            ForEach(selectedModel.supportedEfforts) { eff in
                                Button {
                                    selectedEffort = eff
                                } label: {
                                    if eff == selectedEffort {
                                        Label(eff.label, systemImage: "checkmark")
                                    } else {
                                        Text(eff.label)
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedEffort.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4.5)
                        .background(V2Theme.surfaceSubtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Choose reasoning effort (\(selectedModel.supportedEfforts.map(\.label).joined(separator: ", ")))")

                    Spacer(minLength: 4)

                    Button {
                        submitCurrent()
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canSend ? V2Theme.focusBlue : V2Theme.surfaceSubtle)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(canSend ? Color.clear : V2Theme.border, lineWidth: 1)
                                )
                            if isBusy && !hasText {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(V2Theme.textSecondary)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(canSend ? Color.white : V2Theme.textTertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("Send message (Enter · Shift+Enter for newline)")
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        composerFocused ? V2Theme.focusBlue.opacity(0.85) : V2Theme.borderStrong,
                        lineWidth: composerFocused ? 1.25 : 1
                    )
            )
            .shadow(color: Color.black.opacity(0.04), radius: 8, y: 2)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            // Bottom live runner status strip
            HStack(spacing: 6) {
                let isLocalGemini = (selectedModel.provider == .gemini)
                let isLocalOllama = (selectedModel.provider == .localLLM)
                let reachable = isLocalGemini ? true : model.liveSessions.brainReachable
                Image(systemName: isLocalGemini ? "laptopcomputer" : (isLocalOllama ? "cpu" : (reachable ? "cloud" : "desktopcomputer")))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V2Theme.textSecondary)
                Text(isLocalGemini ? "Local Gemini" : (isLocalOllama ? "Brain host Local" : (reachable ? "Brain host" : "Local")))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(V2Theme.textSecondary)
                Circle()
                    .fill(reachable ? V2Theme.doneGreen : V2Theme.revisionOrange)
                    .frame(width: 6, height: 6)
                Spacer()
                HStack(spacing: 4) {
                    V2ModelLogoView(icon: selectedModel.sourceIcon, size: 11)
                    Text("\(selectedModel.shortLabel) · \(selectedEffort.label)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: showRightWorkspace ? .infinity : 780)
        .frame(maxWidth: .infinity)
    }

    private func sendTaskMessage(
        _ message: String,
        task: TodoItem,
        pageID: String?,
        agent: V2AgentEntry
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let record = model.records[task.id]
        let dueStr: String? = task.due.map {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: $0)
        }
        let insp = chatStore.inspection(pageID: pageID, taskID: task.id)
        let threadSummary = (insp?.messages ?? []).suffix(6).map { msg -> String in
            let who = msg.role == .agentReply ? "Agent" : "Alex"
            return "[\(who)] \(msg.bodyText)"
        }.joined(separator: "\n\n")

        let snapshot = V2TaskChatSnapshot(
            title: task.title,
            status: task.status.rawValue,
            origin: task.displayOrigin.rawValue,
            kind: task.kind.rawValue,
            client: task.client,
            person: model.person(for: task),
            due: dueStr,
            sourceURL: task.urlString,
            notes: task.notes,
            proposedAction: insp?.proposedActionText ?? record?.input.proposedAction ?? task.proposedAction,
            notionThreadSummary: threadSummary.isEmpty ? nil : threadSummary
        )

        let originAgent = V2OriginAgent.resolve(item: task, sessionLink: model.sessionLink(for: task))
        if !activeSessionTaskIDs.contains(task.id) {
            baselineEntryCountByTaskID[task.id] = chatStore.mergedConversation(pageID: pageID, taskID: task.id).count
            activeSessionTaskIDs.insert(task.id)
        }
        chatStore.setDraftText("", pageID: pageID, taskID: task.id)
        chatStore.sendCardChat(
            item: task,
            pageID: pageID,
            notionURL: model.notionPageURL(for: task)?.absoluteString,
            agent: originAgent,
            model: model,
            snapshot: snapshot,
            userMessage: trimmed,
            chatModel: selectedModel,
            effort: selectedEffort,
            agentPersonaName: agent.displayName,
            agentPersonaRole: agent.fullSummary.isEmpty ? agent.shortSummary : agent.fullSummary
        ) { _, _, toast in
            showToast(toast)
        }
    }

    // MARK: - Right Fluid Workspace Column (Overview | Profile | Active Task)

    private func rightWorkspaceColumn(for agent: V2AgentEntry) -> some View {
        VStack(spacing: 0) {
            // Top Tab Strip aligned to V2Theme.topBarHeight (64pt)
            HStack(spacing: 6) {
                rightTabPill(
                    title: "Overview",
                    systemImage: "list.bullet.rectangle",
                    isSelected: rightTab == .overview
                ) {
                    withAnimation(V2Theme.snappy) { rightTab = .overview }
                }

                rightTabPill(
                    title: "Profile",
                    systemImage: "person.text.rectangle",
                    isSelected: rightTab == .profile
                ) {
                    withAnimation(V2Theme.snappy) { rightTab = .profile }
                }

                rightTabPill(
                    title: "Insights",
                    systemImage: "chart.bar.xaxis",
                    isSelected: rightTab == .insights
                ) {
                    withAnimation(V2Theme.snappy) { rightTab = .insights }
                }

                if let task = selectedTask {
                    let effStatus = model.effectiveStatus(for: task)
                    HStack(spacing: 6) {
                        Button {
                            withAnimation(V2Theme.snappy) { rightTab = .task }
                        } label: {
                            HStack(spacing: 6) {
                                V2StatusDot(color: V2Theme.statusColor(effStatus), size: 7)
                                Text(V2PlainText.humanize(task.title))
                                    .font(.system(size: 12.5, weight: rightTab == .task ? .semibold : .medium))
                                    .foregroundStyle(rightTab == .task ? V2Theme.textPrimary : V2Theme.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: 210, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(V2Theme.snappy) {
                                selectedTaskID = nil
                                rightTab = .overview
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(V2Theme.textTertiary)
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(.plain)
                        .help("Close task tab")
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        rightTab == .task ? V2Theme.surface : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(rightTab == .task ? V2Theme.borderStrong : Color.clear, lineWidth: 1)
                    )
                }

                Spacer(minLength: 8)

                if rightTab != .task {
                    V2SecondaryButton(
                        title: "Edit with Chat",
                        systemImage: "bubble.left.and.text.bubble.right",
                        compact: true
                    ) {
                        onOpenFullAgentProfile(agent, true)
                    }

                    V2TopBarIconButton(
                        systemImage: "arrow.up.left.and.arrow.down.right",
                        size: 28,
                        iconSize: 12,
                        helpText: "Open centered agent profile"
                    ) {
                        onOpenFullAgentProfile(agent, false)
                    }
                }

                V2TopBarIconButton(
                    systemImage: "sidebar.right",
                    size: 28,
                    iconSize: 13,
                    active: true,
                    helpText: "Collapse right panel (chat only)"
                ) {
                    withAnimation(V2Theme.snappy) {
                        showRightWorkspace = false
                    }
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 8)
            .padding(.horizontal, 16)
            .frame(height: V2Theme.topBarHeight)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Active right workspace content
            Group {
                if rightTab == .task, let task = selectedTask {
                    V2RightPane(
                        item: task,
                        model: model,
                        effectivePriority: priorities[task.id] ?? task.priority,
                        onMarkDone: { doneItem in
                            onMarkDone(doneItem)
                            if selectedTaskID == doneItem.id {
                                selectedTaskID = nil
                                rightTab = .overview
                            }
                        },
                        onArchive: { archivedItem in
                            onArchive(archivedItem)
                            if selectedTaskID == archivedItem.id {
                                selectedTaskID = nil
                                rightTab = .overview
                            }
                        },
                        onOpenFullDetail: {
                            onOpenFullTaskDetail(task)
                        },
                        onClose: {
                            withAnimation(V2Theme.snappy) {
                                selectedTaskID = nil
                                rightTab = .overview
                            }
                        },
                        embeddedInAgents: true
                    )
                } else if rightTab == .profile {
                    agentProfileContent(for: agent)
                } else if rightTab == .insights {
                    V2AgentInsightsView(
                        agent: agent,
                        allItems: model.items,
                        allAgents: allAgents.isEmpty ? [agent] : allAgents,
                        model: model,
                        directMessages: directStore.messages(for: agent.id)
                    ) { clickedTask in
                        onOpenFullTaskDetail(clickedTask)
                    }
                } else {
                    agentOverviewContent(for: agent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func rightTabPill(
        title: String,
        systemImage: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? V2Theme.textPrimary : V2Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                isSelected ? V2Theme.surfaceSubtle : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? V2Theme.border : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Overview Tab (Kanban Columns Default + Optional List Toggle)

    private func agentOverviewContent(for agent: V2AgentEntry) -> some View {
        let allSections: [(status: TodoStatus, title: String)] = [
            (.needsMe, "Needs you"),
            (.inProgress, "In progress"),
            (.agentReview, "Agent review"),
            (.waiting, "Waiting"),
            (.scheduled, "Scheduled"),
            (.backlog, "Backlog")
        ]
        let grouped = Dictionary(grouping: agentTasks, by: { model.effectiveStatus(for: $0) })
        let nonEmptySections = allSections.filter { !(grouped[$0.status] ?? []).isEmpty }
        // In Columns mode, keep the 3 primary workflow columns visible alongside any active secondary columns
        let columnSections = allSections.filter { sec in
            let hasItems = !(grouped[sec.status] ?? []).isEmpty
            let isCore = (sec.status == .needsMe || sec.status == .inProgress || sec.status == .agentReview)
            return hasItems || (isCore && !agentTasks.isEmpty)
        }
        let isColumnsMode = (overviewLayoutRaw == "columns")

        return VStack(spacing: 0) {
            if !assignedProjects.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        Text("Projects:")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(V2Theme.textTertiary)
                        ForEach(assignedProjects) { proj in
                            let isLead = proj.leadAgent.caseInsensitiveCompare(agent.displayName) == .orderedSame
                            Button {
                                onSelectProject?(proj)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: proj.icon)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(proj.accentColor)
                                    Text(proj.name)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(V2Theme.textPrimary)
                                    Text(isLead ? "Lead · \(proj.autonomyLevel.rawValue)" : proj.autonomyLevel.rawValue)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(proj.autonomyLevel.tintColor)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(V2Theme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help("Open \(proj.name) in Projects (\(proj.autonomyLevel.rawValue) \(proj.autonomyLevel.name))")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .background(V2Theme.surfaceSubtle.opacity(0.65))
                Rectangle().fill(V2Theme.border).frame(height: 1)
            }

            if !agentTasks.isEmpty {
                HStack(spacing: 10) {
                    Text("\(agentTasks.count) open task\(agentTasks.count == 1 ? "" : "s")")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)

                    let reviewCount = (grouped[.agentReview] ?? []).count
                    if reviewCount > 0 {
                        HStack(spacing: 4) {
                            V2StatusDot(color: V2Theme.statusColor(.agentReview), size: 6.5)
                            Text("\(reviewCount) in Agent review")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                    }

                    Spacer()

                    HStack(spacing: 2) {
                        overviewLayoutButton(
                            title: "List",
                            systemImage: "list.bullet",
                            selected: !isColumnsMode
                        ) {
                            withAnimation(V2Theme.snappy) { overviewLayoutRaw = "list" }
                        }
                        overviewLayoutButton(
                            title: "Columns",
                            systemImage: "rectangle.split.3x1",
                            selected: isColumnsMode
                        ) {
                            withAnimation(V2Theme.snappy) { overviewLayoutRaw = "columns" }
                        }
                    }
                    .padding(2)
                    .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(V2Theme.surface)

                Rectangle().fill(V2Theme.border).frame(height: 1)
            }

            if nonEmptySections.isEmpty {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 12) {
                        V2AgentAvatarView(
                            agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                            size: 44
                        )
                        Text("No open tasks for \(agent.displayName)")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        Text("Chat with \(agent.displayName) on the left to ask for an audit, draft, or status check, or inspect its Profile tab.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(V2Theme.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                        V2SecondaryButton(title: "View agent profile", systemImage: "person.text.rectangle", compact: true) {
                            withAnimation(V2Theme.snappy) { rightTab = .profile }
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 84)
                    .padding(.horizontal, 24)
                }
                .background(V2Theme.surface)
            } else if isColumnsMode {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(columnSections, id: \.status) { section in
                            let items = grouped[section.status] ?? []
                            agentOverviewKanbanColumn(
                                title: section.title,
                                status: section.status,
                                items: items
                            )
                        }
                    }
                    .padding(16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(V2Theme.windowBackground)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(nonEmptySections, id: \.status) { section in
                            let items = grouped[section.status] ?? []
                            let collapsed = collapsedOverviewStatuses.contains(section.status)

                            Button {
                                withAnimation(V2Theme.snappy) {
                                    if collapsed {
                                        collapsedOverviewStatuses.remove(section.status)
                                    } else {
                                        collapsedOverviewStatuses.insert(section.status)
                                    }
                                }
                            } label: {
                                HStack(spacing: 7) {
                                    V2StatusDot(color: V2Theme.statusColor(section.status), size: 7)
                                    Text(section.title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.textPrimary)
                                    Text("\(items.count)")
                                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                                        .foregroundStyle(V2Theme.textTertiary)
                                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.textTertiary)
                                    Spacer()
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(V2Theme.surfaceSubtle.opacity(0.65))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Rectangle().fill(V2Theme.border).frame(height: 1)

                            if !collapsed {
                                ForEach(items) { item in
                                    V2AgentOverviewTaskRow(
                                        item: item,
                                        status: section.status,
                                        priority: priorities[item.id] ?? item.priority,
                                        ageLabel: V2AgentTaskMapper.relativeAgeLabel(for: item, record: model.records[item.id]),
                                        hasDraft: V2ActionParseCache.shared.hasMessageDraft(for: item),
                                        isSelected: selectedTaskID == item.id
                                    ) {
                                        withAnimation(V2Theme.snappy) {
                                            selectedTaskID = item.id
                                            rightTab = .task
                                        }
                                    }
                                    Rectangle().fill(V2Theme.border.opacity(0.6)).frame(height: 1)
                                }
                            }
                        }
                    }
                }
                .background(V2Theme.surface)
            }
        }
    }

    private func overviewLayoutButton(
        title: String,
        systemImage: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? V2Theme.textPrimary : V2Theme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(selected ? V2Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func agentOverviewKanbanColumn(
        title: String,
        status: TodoStatus,
        items: [TodoItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Column header
            HStack(spacing: 7) {
                V2StatusDot(color: V2Theme.statusColor(status), size: 8)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer(minLength: 4)
                Text("\(items.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Rectangle().fill(V2Theme.border.opacity(0.7)).frame(height: 1)

            if items.isEmpty {
                VStack(spacing: 6) {
                    Text("No tasks")
                        .font(.system(size: 11.5))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(items) { item in
                            let reviewSummary = model.reviewItem(for: item)?.summaryPoints.first
                            V2AgentOverviewKanbanCard(
                                item: item,
                                status: status,
                                priority: priorities[item.id] ?? item.priority,
                                ageLabel: V2AgentTaskMapper.relativeAgeLabel(for: item, record: model.records[item.id]),
                                hasDraft: V2ActionParseCache.shared.hasMessageDraft(for: item),
                                reviewHighlight: reviewSummary,
                                isSelected: selectedTaskID == item.id
                            ) {
                                withAnimation(V2Theme.snappy) {
                                    selectedTaskID = item.id
                                    rightTab = .task
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(width: 248)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(V2Theme.surfaceSubtle.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    // MARK: - Profile Tab (Full Agent Role, Responsibilities, Routines, Tools & Memory)

    private func agentProfileContent(for agent: V2AgentEntry) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    V2AgentAvatarView(
                        agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                        size: 46
                    )
                    VStack(alignment: .leading, spacing: 5) {
                        Text(agent.displayName)
                            .font(.system(size: 19, weight: .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(V2Theme.textPrimary)

                        HStack(spacing: 6) {
                            V2StyledChip(
                                text: agent.roleCategory.label,
                                tint: agent.roleCategory.tintColor,
                                style: .outline
                            )
                            Text(agent.platform)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(V2Theme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                            if let modelStr = agent.model, !modelStr.isEmpty {
                                Text(modelStr)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                        }
                    }
                    Spacer()
                }

                if !agent.fullSummary.isEmpty {
                    profileCard(title: "WHAT IT DOES") {
                        Text(agent.fullSummary)
                            .font(V2Theme.bodyRegular)
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                    }
                }

                if let boundary = agent.boundary, !boundary.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2Theme.revisionOrange)
                            Text("BOUNDARY")
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(V2Theme.revisionOrange)
                        }
                        Text(boundary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }

                if !agent.definition.responsibilities.isEmpty {
                    profileCard(title: "RESPONSIBILITIES") {
                        profileBulletList(agent.definition.responsibilities)
                    }
                }

                if !agent.definition.routines.isEmpty {
                    profileCard(title: "SCHEDULED ROUTINES") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(agent.definition.routines.enumerated()), id: \.offset) { _, routine in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(routine.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.textPrimary)
                                    Text(routine.schedule)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(V2Theme.textSecondary)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(V2Theme.surfaceSubtle.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }

                if !agent.definition.skills.isEmpty || !agent.definition.connectors.isEmpty {
                    profileCard(title: "TOOLS & CONNECTORS") {
                        V2FlowLayout(spacing: 6, lineSpacing: 6) {
                            ForEach(Array(agent.definition.skills.enumerated()), id: \.offset) { _, skill in
                                V2Chip(
                                    text: skill,
                                    color: V2Theme.textSecondary,
                                    background: V2Theme.chipFill,
                                    border: V2Theme.border,
                                    systemImage: "wrench"
                                )
                            }
                            ForEach(Array(agent.definition.connectors.enumerated()), id: \.offset) { _, conn in
                                V2Chip(
                                    text: conn,
                                    color: V2Theme.textSecondary,
                                    background: V2Theme.chipFill,
                                    border: V2Theme.border,
                                    systemImage: "link"
                                )
                            }
                        }
                    }
                }

                if !agent.definition.memory.isEmpty {
                    profileCard(title: "MEMORY & RULES") {
                        profileBulletList(agent.definition.memory)
                    }
                }
            }
            .padding(22)
        }
        .background(V2Theme.windowBackground)
    }

    private func profileCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func profileBulletList(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, text in
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(V2Theme.textTertiary)
                        .frame(width: 4.5, height: 4.5)
                        .padding(.top, 6)
                    Text(text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var emptyNoAgentState: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.regular)
            Text("Loading your agents...")
                .font(V2Theme.bodyMedium)
                .foregroundStyle(V2Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func showToast(_ msg: String) {
        withAnimation(V2Theme.snappy) { toastMessage = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if toastMessage == msg {
                withAnimation(V2Theme.snappy) { toastMessage = nil }
            }
        }
    }
}

// MARK: - Overview Task Row (Capy-Inspired Clean List Row)

private struct V2AgentOverviewTaskRow: View {
    let item: TodoItem
    let status: TodoStatus
    let priority: TodoPriority?
    let ageLabel: String
    let hasDraft: Bool
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 11) {
                V2StatusDot(color: V2Theme.statusColor(status), size: 9)

                VStack(alignment: .leading, spacing: 3) {
                    Text(V2PlainText.humanize(item.title))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 6) {
                        if let client = item.client?.trimmingCharacters(in: .whitespacesAndNewlines), !client.isEmpty {
                            Text(client)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        Text(item.displayOrigin.label)
                            .font(.system(size: 11.5))
                            .foregroundStyle(V2Theme.textTertiary)
                        if hasDraft {
                            Text("Draft ready")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2Theme.focusBlue)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(V2Theme.focusBlue.opacity(0.1), in: Capsule())
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 3) {
                    if let priority {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(V2Theme.priorityColor(priority))
                                .frame(width: 6, height: 6)
                            Text(priority.rawValue.capitalized)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                    }
                    Text(ageLabel)
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(
                isSelected
                    ? V2Theme.focusBlue.opacity(0.07)
                    : (hovered ? V2Theme.surfaceSubtle.opacity(0.75) : V2Theme.surface)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside
        }
    }
}

// MARK: - Overview Kanban Card

private struct V2AgentOverviewKanbanCard: View {
    let item: TodoItem
    let status: TodoStatus
    let priority: TodoPriority?
    let ageLabel: String
    let hasDraft: Bool
    let reviewHighlight: String?
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    V2SourceIconView(SourceIcon(item: item), size: 12)
                    if let client = item.client?.trimmingCharacters(in: .whitespacesAndNewlines), !client.isEmpty {
                        Text(client)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                    } else {
                        Text(item.displayOrigin.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(V2Theme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(ageLabel)
                        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(V2Theme.textTertiary)
                }

                Text(V2PlainText.humanize(item.title))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let reviewHighlight, !reviewHighlight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(V2PlainText.humanize(reviewHighlight))
                        .font(.system(size: 11.5))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(2)
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 5) {
                    if let priority {
                        HStack(spacing: 3.5) {
                            Circle()
                                .fill(V2Theme.priorityColor(priority))
                                .frame(width: 5.5, height: 5.5)
                            Text(priority.rawValue.capitalized)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(V2Theme.surfaceSubtle, in: Capsule())
                        .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                    }

                    if hasDraft {
                        Text("Draft ready")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(V2Theme.focusBlue)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(V2Theme.focusBlue.opacity(0.1), in: Capsule())
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    isSelected ? V2Theme.focusBlue : (hovered ? V2Theme.borderStrong : V2Theme.border),
                    lineWidth: isSelected ? 1.5 : 1
                )
            )
            .shadow(
                color: hovered ? Color.black.opacity(0.06) : Color.black.opacity(0.02),
                radius: hovered ? 6 : 2,
                y: hovered ? 2 : 1
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

// MARK: - Provider-First Cascading Hover Model Picker (With Real Logos)

struct V2ModelLogoView: View {
    let icon: SourceIcon?
    var size: CGFloat = 14

    var body: some View {
        if let icon {
            V2SourceIconView(icon, size: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: max(3, size * 0.28), style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x4F46E5), Color(hex: 0x0EA5E9)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "cpu")
                    .font(.system(size: max(8, size * 0.58), weight: .bold))
                    .foregroundStyle(Color.white)
            }
            .frame(width: size, height: size)
        }
    }
}

struct V2ModelCascadingPickerButton: View {
    @Binding var selection: V2ChatModelOption
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 5.5) {
                V2ModelLogoView(icon: selection.sourceIcon, size: 14)
                Text(selection.shortLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(V2Theme.surfaceSubtle.opacity(0.75), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(isPresented ? V2Theme.focusBlue.opacity(0.6) : V2Theme.border.opacity(0.8), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose AI provider & model (hover Claude, Gemini, or ChatGPT to browse all active models)")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            V2ModelCascadingPopover(selection: $selection) {
                isPresented = false
            }
        }
    }
}

private struct V2ModelCascadingPopover: View {
    @Binding var selection: V2ChatModelOption
    let onDismiss: () -> Void

    @State private var hoveredProvider: V2ChatModelProvider? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // Left pane: the 4 top-level choices first (Claude, Gemini, ChatGPT, Ollama)
            VStack(alignment: .leading, spacing: 3) {
                Text("PROVIDER")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(V2Theme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 3)

                ForEach(V2ChatModelProvider.allCases) { provider in
                    let isSelectedProvider = (selection.provider == provider)
                    let isHovered = (hoveredProvider == provider)
                    let modelCount = provider.models.count

                    Button {
                        if provider == .localLLM {
                            selection = .localModel
                            onDismiss()
                        } else {
                            withAnimation(V2Theme.snappy) {
                                hoveredProvider = provider
                            }
                        }
                    } label: {
                        HStack(spacing: 9) {
                            V2ModelLogoView(icon: provider.sourceIcon, size: 16)

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(provider.label)
                                        .font(.system(size: 12.5, weight: (isSelectedProvider || isHovered) ? .semibold : .medium))
                                        .foregroundStyle(V2Theme.textPrimary)
                                    Circle()
                                        .fill(V2Theme.doneGreen)
                                        .frame(width: 5.5, height: 5.5)
                                }
                                Text(provider.hasSubmenu ? "\(modelCount) active models" : provider.subtitle)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }

                            Spacer(minLength: 6)

                            if provider.hasSubmenu {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(isHovered ? V2Theme.textPrimary : V2Theme.textTertiary)
                            } else if isSelectedProvider {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(V2Theme.focusBlue)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7.5)
                        .background(
                            (isHovered || (isSelectedProvider && hoveredProvider == nil))
                                ? V2Theme.surfaceRaised
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside {
                            withAnimation(V2Theme.snappy) {
                                hoveredProvider = provider.hasSubmenu ? provider : nil
                            }
                        }
                    }
                }
            }
            .padding(8)
            .frame(width: 196)

            // Right flyout submenu panel: appears on hover over Claude, Gemini, or ChatGPT
            if let activeProvider = hoveredProvider, activeProvider.hasSubmenu {
                Rectangle()
                    .fill(V2Theme.border)
                    .frame(width: 1)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        V2ModelLogoView(icon: activeProvider.sourceIcon, size: 14)
                        Text("\(activeProvider.label) models")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        Spacer()
                        HStack(spacing: 4) {
                            Circle()
                                .fill(V2Theme.doneGreen)
                                .frame(width: 5.5, height: 5.5)
                            Text("All active")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(V2Theme.doneGreen)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 5)
                    .padding(.bottom, 4)

                    Rectangle()
                        .fill(V2Theme.border.opacity(0.7))
                        .frame(height: 1)
                        .padding(.horizontal, 6)

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(activeProvider.models) { modelOpt in
                                V2ModelFlyoutOptionRow(
                                    option: modelOpt,
                                    isSelected: selection == modelOpt
                                ) {
                                    selection = modelOpt
                                    onDismiss()
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .frame(maxHeight: 280)
                }
                .padding(8)
                .frame(width: 246)
                .transition(.opacity.combined(with: .move(edge: .leading)))
            }
        }
        .background(V2Theme.surface)
        .animation(V2Theme.snappy, value: hoveredProvider)
    }
}

private struct V2ModelFlyoutOptionRow: View {
    let option: V2ChatModelOption
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                V2ModelLogoView(icon: option.sourceIcon, size: 14)

                Text(option.label)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(option.badge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(V2Theme.surfaceSubtle, in: Capsule())

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(V2Theme.focusBlue)
                        .frame(width: 14)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                isSelected
                    ? V2Theme.focusBlue.opacity(0.08)
                    : (hovered ? V2Theme.surfaceSubtle : Color.clear),
                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside
        }
    }
}
#endif
