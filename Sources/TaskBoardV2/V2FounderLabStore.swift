import Foundation
import Observation
import Shared
import SwiftUI

// MARK: - Founder Lab Models (Red-Flag Spotter + Priority Trade-Offs + Live Goals & Objectives)

enum V2FounderLabMode: String, CaseIterable, Hashable, Sendable {
    case redFlags
    case tradeOffs
    case agentDecisions
    case goals

    var label: String {
        switch self {
        case .redFlags: return "Red-Flag Spotter"
        case .tradeOffs: return "Priority Trade-Offs"
        case .agentDecisions: return "Agent Decisions"
        case .goals: return "Goals & Focus"
        }
    }

    var systemImage: String {
        switch self {
        case .redFlags: return "exclamationmark.shield.fill"
        case .tradeOffs: return "scale.3d"
        case .agentDecisions: return "cpu.fill"
        case .goals: return "target"
        }
    }
}

struct V2FounderChallenge: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let kind: String            // "red_flag" or "trade_off"
    let category: String
    let title: String
    let artifactLabel: String   // e.g. "Draft Email to Client" or "4:00 PM Triage Queue"
    let artifactBody: String
    let question: String
    let options: [V2FounderChallengeOption]
    let quickReasons: [String]
}

struct V2FounderChallengeOption: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let label: String
    let detail: String
    let derivedRule: String
}

struct V2FounderChallengeAnswer: Codable, Equatable, Sendable {
    let challengeID: String
    let kind: String
    let category: String
    let title: String
    let chosenOptionID: String
    let chosenLabel: String
    let derivedRule: String
    let note: String
    let answeredAt: String
}

struct V2FounderGoal: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var pillar: String          // "Acme Analytics", "Reddit Services", "SEO Clients", "Overnight Focus"
    var title: String
    var successMetric: String
    var active: Bool
    var updatedAt: String
}

private struct V2FounderLabPayload: Codable {
    let version: Int
    let updatedAt: String
    let answers: [String: V2FounderChallengeAnswer]
    let customChallenges: [V2FounderChallenge]
    let goals: [V2FounderGoal]
}

// MARK: - Seed Challenges & Goals

enum V2FounderLabCatalog {
    static let seedChallenges: [V2FounderChallenge] = [
        V2FounderChallenge(
            id: "rf-voice-signoff",
            kind: "red_flag",
            category: "Email & Brand Voice",
            title: "Spot the robotic tone and missing sign-off rules",
            artifactLabel: "Draft Email from Operations",
            artifactBody: """
            Subject: Following up on our product

            Dear Alex,

            I hope this email finds you well! I just wanted to circle back and see if you had a chance to delve into our seamless platform. Please do not hesitate to reach out at your earliest convenience.

            Best regards,
            Team
            """,
            question: "What needs fixing BEFORE this draft should ever show up in Agent review?",
            options: [
                V2FounderChallengeOption(
                    id: "strip-ai-filler",
                    label: "Rewrite in plain human voice, drop AI filler, use my real sign-off",
                    detail: "Short, direct, natural language with one clear next step and your configured sign-off.",
                    derivedRule: "Reject any email draft containing generic AI filler ('I hope this email finds you well', 'circle back', 'delve', 'Best regards') and rewrite in plain, concise human voice."
                ),
                V2FounderChallengeOption(
                    id: "keep-formal",
                    label: "Keep formal phrasing, just fix the sign-off",
                    detail: "Polite formal openings are fine for external outreach.",
                    derivedRule: "Allow formal email greetings as long as the configured sign-off is used."
                ),
                V2FounderChallengeOption(
                    id: "send-ok",
                    label: "Looks fine as-is",
                    detail: "No changes needed.",
                    derivedRule: "Allow standard business phrasing in outbound drafts."
                ),
            ],
            quickReasons: ["Zero AI filler", "Short and concrete", "Use my real sign-off", "One clear ask"]
        ),
        V2FounderChallenge(
            id: "rf-unverified-facts",
            kind: "red_flag",
            category: "Accuracy & Guardrails",
            title: "Catch unverified claims and raw internal IDs",
            artifactLabel: "Client Report Snippet",
            artifactBody: """
            Competitor X raised pricing to $499/mo last quarter (need: confirm link).
            Our internal tenant_id 48a9c1f2 shows 38% weekly usage growth.
            """,
            question: "Which mistake here is a hard stop?",
            options: [
                V2FounderChallengeOption(
                    id: "both-verify-and-strip",
                    label: "Both: verify claims before writing AND strip raw internal IDs / placeholders",
                    detail: "Never ship unverified competitor numbers, inline [need: ...] placeholders, or internal UUIDs in client-facing text.",
                    derivedRule: "Never publish unverified numbers, inline placeholders, or raw internal database IDs; flag missing facts separately in Agent notes."
                ),
                V2FounderChallengeOption(
                    id: "strip-id-only",
                    label: "Strip the internal ID only; placeholder reminders are helpful",
                    detail: "Keep inline placeholders so I remember to fill them.",
                    derivedRule: "Remove raw IDs from drafts while keeping inline placeholders visible."
                ),
                V2FounderChallengeOption(
                    id: "add-more-stats",
                    label: "Add more statistics to strengthen the claim",
                    detail: "Expand the comparison section.",
                    derivedRule: "Prioritize rich comparison metrics in client reports."
                ),
            ],
            quickReasons: ["Verify every claim", "Zero raw internal IDs", "No inline placeholders", "Flag gaps in Agent notes"]
        ),
        V2FounderChallenge(
            id: "to-morning-triage",
            kind: "trade_off",
            category: "Prioritization",
            title: "Monday 9:00 AM: 3 tasks competing for top spot",
            artifactLabel: "Needs Me Queue",
            artifactBody: """
            A) High-value customer waiting 26h on a renewal question (draft ready)
            B) Engineering PR review for an internal refactor (no deadline)
            C) Nice-to-have landing page polish for next month's campaign
            """,
            question: "How should Chief of Staff rank these at the top of your board?",
            options: [
                V2FounderChallengeOption(
                    id: "customer-first",
                    label: "Customer reply #1, PR review #2, landing page #3",
                    detail: "Unblock paying customers and revenue loops before internal refactors.",
                    derivedRule: "Always prioritize overdue customer/revenue replies above internal refactors and non-urgent marketing polish."
                ),
                V2FounderChallengeOption(
                    id: "eng-first",
                    label: "Unblock engineering PR #1 so the team keeps moving",
                    detail: "Merge velocity comes first in the morning.",
                    derivedRule: "Rank open engineering PRs above routine customer replies during morning triage."
                ),
                V2FounderChallengeOption(
                    id: "chronological",
                    label: "Sort strictly oldest-first (FIFO)",
                    detail: "Clear backlog in arrival order.",
                    derivedRule: "Order Needs me cards chronologically from oldest to newest."
                ),
            ],
            quickReasons: ["Protect 24h reply SLA", "Revenue leverage first", "Unblock teammates fast", "Batch low-urgency work"]
        ),
        V2FounderChallenge(
            id: "ad-proactive-deliverable",
            kind: "agent_decision",
            category: "Agent Autonomy",
            title: "Agent spots a clear opportunity during research",
            artifactLabel: "Autonomy Policy Decision",
            artifactBody: """
            While preparing for a client call, Research Analyst discovers a clear competitive gap that could be turned into a 1-page visual brief in 10 minutes.
            """,
            question: "What should the agent do by default on L1 (Proactive Drafts) projects?",
            options: [
                V2FounderChallengeOption(
                    id: "build-and-review",
                    label: "Build the concise brief immediately and place it in Agent review",
                    detail: "Show up with finished, reviewable work instead of asking permission to start safe internal work.",
                    derivedRule: "On L1+ projects, execute safe internal research and deliverable prep right away and place finished work in Agent review."
                ),
                V2FounderChallengeOption(
                    id: "ask-first",
                    label: "Post a proposal card and wait for my OK before building",
                    detail: "Save tokens and keep my review column minimal.",
                    derivedRule: "Always ask approval before starting proactive deliverables not explicitly requested."
                ),
                V2FounderChallengeOption(
                    id: "notes-only",
                    label: "Drop a 2-line note in project memory for later",
                    detail: "Avoid creating extra cards mid-week.",
                    derivedRule: "Log proactive ideas in project notes instead of creating review cards."
                ),
            ],
            quickReasons: ["Bring finished work", "Safe internal prep is free to run", "Keep approvals 1-click", "Minimize back-and-forth"]
        ),
        V2FounderChallenge(
            id: "ad-multi-agent-handoff",
            kind: "agent_decision",
            category: "Multi-Agent Coordination",
            title: "One customer call spawns a bug, a doc update, and a billing question",
            artifactLabel: "Chief of Staff Coordination Decision",
            artifactBody: """
            A 30-minute call mentions: (1) an API filter bug, (2) 2 outdated docs pages, and (3) a question about next month's invoice.
            """,
            question: "How should your specialist agents coordinate and present this?",
            options: [
                V2FounderChallengeOption(
                    id: "split-merge-one-reply",
                    label: "Split work internally across specialists, merge into ONE crisp reply draft",
                    detail: "Specialists investigate in parallel behind the scenes, then combine everything into one clean customer draft.",
                    derivedRule: "When one call spans engineering, docs, and billing, run specialists in parallel internally and consolidate into ONE unified reply draft in Agent review."
                ),
                V2FounderChallengeOption(
                    id: "three-cards",
                    label: "Create 3 separate TaskBoard cards with 3 separate drafts",
                    detail: "Keep each workstream completely isolated.",
                    derivedRule: "Create separate cards and drafts for each distinct topic from a call."
                ),
                V2FounderChallengeOption(
                    id: "single-agent",
                    label: "Keep everything inside one agent without delegating",
                    detail: "Single owner end-to-end.",
                    derivedRule: "Handle multi-topic call follow-ups in a single agent without cross-agent delegation."
                ),
            ],
            quickReasons: ["1 unified customer reply", "Parallel specialist prep", "Zero fragmented emails", "Clean Chief coordination"]
        ),
    ]

    static let defaultGoals: [V2FounderGoal] = [
        V2FounderGoal(
            id: "goal-core-product",
            pillar: "Core Product",
            title: "Ship high-leverage product improvements with fast local previews and tests",
            successMetric: "Clean PRs with passing test suites and 1-click localhost previews",
            active: true,
            updatedAt: "2026-01-01T00:00:00Z"
        ),
        V2FounderGoal(
            id: "goal-client-delivery",
            pillar: "Client Delivery",
            title: "Keep every customer and partner thread answered within 24 hours",
            successMetric: "Zero overdue replies in Needs me; crisp drafts ready in Agent review",
            active: true,
            updatedAt: "2026-01-01T00:00:00Z"
        ),
        V2FounderGoal(
            id: "goal-ops-focus",
            pillar: "Ops & Focus",
            title: "Let connected coding and research agents prepare briefs before morning review",
            successMetric: "Start each day reviewing finished deliverables instead of raw inbox triage",
            active: true,
            updatedAt: "2026-01-01T00:00:00Z"
        ),
    ]
}

// MARK: - Local-First Founder Lab Store

@MainActor
@Observable
final class V2FounderLabStore {
    var answers: [String: V2FounderChallengeAnswer] = [:]
    var customChallenges: [V2FounderChallenge] = []
    var goals: [V2FounderGoal] = V2FounderLabCatalog.defaultGoals
    var generating: Bool = false
    var statusBanner: String?

    private let stateURL: URL
    private let thinkingDNAURL: URL
    private let goalsMDURL: URL
    private let syncToRemote: Bool

    var allChallenges: [V2FounderChallenge] {
        V2FounderLabCatalog.seedChallenges + customChallenges
    }

    var remainingCount: Int {
        allChallenges.filter { answers[$0.id] == nil }.count
    }

    init(
        stateURL: URL? = nil,
        thinkingDNAURL: URL? = nil,
        goalsMDURL: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.syncToRemote = (stateURL == nil && thinkingDNAURL == nil && goalsMDURL == nil)
        self.stateURL = stateURL ?? home.appendingPathComponent("Library/Application Support/TaskBoard/founder-lab-state.json")
        self.thinkingDNAURL = thinkingDNAURL ?? BrainConfig.current.brainHome.appendingPathComponent("memory/founder-thinking-dna.md")
        self.goalsMDURL = goalsMDURL ?? BrainConfig.current.brainHome.appendingPathComponent("memory/founder-goals.md")
        load()
        // Ensure baseline goals markdown exists for all agents immediately
        if !FileManager.default.fileExists(atPath: self.goalsMDURL.path) {
            persist()
        }
    }

    func challenges(for mode: V2FounderLabMode) -> [V2FounderChallenge] {
        switch mode {
        case .redFlags: return allChallenges.filter { $0.kind == "red_flag" }
        case .tradeOffs: return allChallenges.filter { $0.kind == "trade_off" }
        case .agentDecisions: return allChallenges.filter { $0.kind == "agent_decision" }
        case .goals: return []
        }
    }

    func unansweredChallenges(for mode: V2FounderLabMode) -> [V2FounderChallenge] {
        challenges(for: mode).filter { answers[$0.id] == nil }
    }

    func completedChallenges(for mode: V2FounderLabMode) -> [V2FounderChallenge] {
        challenges(for: mode).filter { answers[$0.id] != nil }
    }

    @discardableResult
    func submitAnswer(
        for challenge: V2FounderChallenge,
        option: V2FounderChallengeOption,
        note: String
    ) -> (answer: V2FounderChallengeAnswer, isFirst: Bool) {
        let isFirst = answers[challenge.id] == nil
        let cleanNote = Self.clean(note)
        let entry = V2FounderChallengeAnswer(
            challengeID: challenge.id,
            kind: challenge.kind,
            category: challenge.category,
            title: challenge.title,
            chosenOptionID: option.id,
            chosenLabel: Self.clean(option.label),
            derivedRule: Self.clean(option.derivedRule),
            note: cleanNote,
            answeredAt: Self.isoNow()
        )
        answers[challenge.id] = entry
        persist()
        return (entry, isFirst)
    }

    func addGoal(pillar: String, title: String, metric: String) {
        let t = Self.clean(title)
        guard !t.isEmpty else { return }
        let g = V2FounderGoal(
            id: "goal-\(UUID().uuidString.prefix(8).lowercased())",
            pillar: Self.clean(pillar).isEmpty ? "Overnight Focus" : Self.clean(pillar),
            title: t,
            successMetric: Self.clean(metric),
            active: true,
            updatedAt: Self.isoNow()
        )
        goals.insert(g, at: 0)
        persist()
    }

    func toggleGoal(_ id: String) {
        if let idx = goals.firstIndex(where: { $0.id == id }) {
            goals[idx].active.toggle()
            goals[idx].updatedAt = Self.isoNow()
            persist()
        }
    }

    func deleteGoal(_ id: String) {
        goals.removeAll { $0.id == id }
        persist()
    }

    /// Generates 3 fresh Red-Flag, Priority Trade-Off, or Agent Decision challenges locally using `claude -p --tools ""` (no Brain host required!).
    func generateFreshChallenges(mode: V2FounderLabMode) async -> Int {
        guard !generating else { return 0 }
        generating = true
        statusBanner = nil
        let targetKind: String
        let modeLabel: String
        switch mode {
        case .tradeOffs:
            targetKind = "trade_off"
            modeLabel = "Priority Trade-Off"
        case .agentDecisions:
            targetKind = "agent_decision"
            modeLabel = "Agent Decision"
        case .redFlags, .goals:
            targetKind = "red_flag"
            modeLabel = "Red-Flag"
        }
        let existingTitles = allChallenges.map(\.title).joined(separator: "; ")
        let goalsSummary = goals.filter(\.active).map { "[\($0.pillar)] \($0.title)" }.joined(separator: " | ")

        let generated = await Task.detached(priority: .userInitiated) {
            Self.runLocalChallengeGenerator(kind: targetKind, existingTitles: existingTitles, goalsSummary: goalsSummary)
        }.value

        generating = false
        if !generated.isEmpty {
            let existingIDs = Set(allChallenges.map(\.id))
            let fresh = generated.filter { !existingIDs.contains($0.id) }
            customChallenges.append(contentsOf: fresh)
            persist()
            statusBanner = "Loaded \(fresh.count) fresh \(modeLabel) challenge\(fresh.count == 1 ? "" : "s")!"
            return fresh.count
        }
        statusBanner = "Couldn't reach local Claude CLI to generate new challenges right now."
        return 0
    }

    func compiledThinkingDNAMarkdown() -> String {
        Self.compileThinkingDNA(answers: answers)
    }

    func compiledGoalsMarkdown() -> String {
        Self.compileGoalsMD(goals: goals)
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let payload = try? JSONDecoder().decode(V2FounderLabPayload.self, from: data) else {
            return
        }
        answers = payload.answers
        customChallenges = payload.customChallenges
        if !payload.goals.isEmpty {
            goals = payload.goals
        }
    }

    private func persist() {
        let payload = V2FounderLabPayload(
            version: 1,
            updatedAt: Self.isoNow(),
            answers: answers,
            customChallenges: customChallenges,
            goals: goals
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try enc.encode(payload)
            try data.write(to: stateURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
        } catch {}

        let dna = Self.compileThinkingDNA(answers: answers)
        let goalsMD = Self.compileGoalsMD(goals: goals)
        for (url, txt) in [(thinkingDNAURL, dna), (goalsMDURL, goalsMD)] {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(txt.utf8).write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {}
        }

        if syncToRemote {
            Self.syncMemoryFileToRemote(filename: "founder-thinking-dna.md", markdown: dna)
            Self.syncMemoryFileToRemote(filename: "founder-goals.md", markdown: goalsMD)
        }
    }

    nonisolated private static func syncMemoryFileToRemote(filename: String, markdown: String) {
        #if os(macOS)
        guard BrainConfig.current.remoteEnabled else { return }
        guard filename == "founder-thinking-dna.md" || filename == "founder-goals.md" else { return }
        let payload = Data(markdown.utf8)
        Task.detached(priority: .utility) {
            BrainTransport.mirrorBrainFileIfRemote(relativePath: "memory/\(filename)", data: payload)
        }
        #endif
    }

    private static func compileThinkingDNA(answers: [String: V2FounderChallengeAnswer]) -> String {
        var lines: [String] = [
            "# Founder Thinking, Red-Flags & Prioritization DNA",
            "",
            "Auto-compiled from TaskBoard Founder Lab (Red-Flag Spotter, Priority Trade-Offs & Agent Decisions). Apply automatically across all connected agents.",
            ""
        ]
        let sorted = answers.values.sorted { $0.answeredAt > $1.answeredAt }
        let redFlags = sorted.filter { $0.kind == "red_flag" }
        let tradeOffs = sorted.filter { $0.kind == "trade_off" }
        let decisions = sorted.filter { $0.kind == "agent_decision" }

        if !redFlags.isEmpty {
            lines.append("## Founder Red-Flag Rules")
            for a in redFlags {
                var row = "- **\(clean(a.category)) - \(clean(a.title))**: \(clean(a.derivedRule))"
                if !a.note.isEmpty { row += " | Note: \"\(clean(a.note))\"" }
                lines.append(row)
            }
            lines.append("")
        }
        if !tradeOffs.isEmpty {
            lines.append("## Prioritization & Autonomy Rules")
            for a in tradeOffs {
                var row = "- **\(clean(a.category)) - \(clean(a.title))**: \(clean(a.derivedRule))"
                if !a.note.isEmpty { row += " | Note: \"\(clean(a.note))\"" }
                lines.append(row)
            }
            lines.append("")
        }
        if !decisions.isEmpty {
            lines.append("## Autonomous Agent Decision-Making Rules")
            for a in decisions {
                var row = "- **\(clean(a.category)) - \(clean(a.title))**: \(clean(a.derivedRule))"
                if !a.note.isEmpty { row += " | Note: \"\(clean(a.note))\"" }
                lines.append(row)
            }
            lines.append("")
        }
        if sorted.isEmpty {
            lines.append("- No Founder Lab rounds completed yet.")
        }
        return clean(lines.joined(separator: "\n")) + "\n"
    }

    private static func compileGoalsMD(goals: [V2FounderGoal]) -> String {
        var lines: [String] = [
            "# Active Goals & Agent Focus Objectives",
            "",
            "Active priorities set in TaskBoard -> Learning -> Founder Lab -> Goals & Focus. All connected agents should align proactive work and triage with these active goals.",
            ""
        ]
        let activeGoals = goals.filter(\.active)
        if activeGoals.isEmpty {
            lines.append("- No active goals pinned.")
        } else {
            for g in activeGoals {
                var row = "- **[\(clean(g.pillar))]** \(clean(g.title))"
                if !g.successMetric.isEmpty {
                    row += " (Success signal: \(clean(g.successMetric)))"
                }
                lines.append(row)
            }
        }
        return clean(lines.joined(separator: "\n")) + "\n"
    }

    nonisolated private static func runLocalChallengeGenerator(
        kind: String,
        existingTitles: String,
        goalsSummary: String
    ) -> [V2FounderChallenge] {
        let userName = BrainConfig.current.userName
        let kindDesc: String
        if kind == "trade_off" {
            kindDesc = "Priority Trade-Off scenarios where 3 competing product, customer, or engineering items arrive at once and \(userName) picks the ordering and delegation strategy"
        } else if kind == "agent_decision" {
            kindDesc = "Autonomous Agent Decision-Making dilemmas (ambiguous customer requests, missing data, competitor opportunities, scope vs pricing pushback, or multi-agent handoffs) teaching agents how \(userName) wants them to decide independently"
        } else {
            kindDesc = "Red-Flag Spotter challenges showing a realistic short draft email, Slack message, brief, or UI spec containing 1-2 realistic operator mistakes (tone, guardrails, data honesty, UI craft) to catch"
        }

        let prompt = """
        Generate exactly 3 fresh, realistic \(kindDesc) tailored to \(userName)'s workflow.
        Active goals: \(goalsSummary)
        Do NOT repeat these existing titles: \(existingTitles)
        Keep artifactBody crisp (3-6 lines).
        Return ONLY a valid JSON array of 3 objects with schema:
        [
          {
            "id": "gen-\(kind)-<6chars>",
            "kind": "\(kind)",
            "category": "short category",
            "title": "short punchy title",
            "artifactLabel": "label for the snippet box",
            "artifactBody": "realistic 3-6 line snippet or scenario",
            "question": "direct question to the user",
            "options": [
              {"id": "opt1", "label": "short choice", "detail": "1 sentence explanation", "derivedRule": "imperative rule for all agents"},
              {"id": "opt2", "label": "short choice", "detail": "1 sentence explanation", "derivedRule": "imperative rule for all agents"},
              {"id": "opt3", "label": "short choice", "detail": "1 sentence explanation", "derivedRule": "imperative rule for all agents"}
            ],
            "quickReasons": ["short chip 1", "short chip 2", "short chip 3"]
          }
        ]
        """

        let res = BrainTransport.runBrainBin(
            "taskboard-chat-stdin",
            args: ["fast", "45"],
            stdinData: Data(prompt.utf8),
            timeoutSeconds: 50
        )
        guard res.ok,
              let raw = String(data: res.stdout, encoding: .utf8),
              let start = raw.firstIndex(of: "["),
              let end = raw.lastIndex(of: "]"),
              start <= end else { return [] }
        let slice = Data(raw[start...end].utf8)
        return (try? JSONDecoder().decode([V2FounderChallenge].self, from: slice)) ?? []
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isoNow() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }
}
