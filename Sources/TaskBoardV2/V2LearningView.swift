#if os(macOS)
import AppKit
import Foundation
import Observation
import Shared
import SwiftUI

// MARK: - Defensive Models (Never Fail on Missing Optional Fields)

struct V2LearningQuestion: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let category: String
    let kind: String // "multiple_choice" | "open_text"
    let sourceAgent: String
    let sourceTask: String
    let question: String
    let whyItMatters: String
    let options: [String]
    let allowCustom: Bool
    var status: String // "pending" | "answered" | "skipped"
    var answer: String?
    var answerNote: String?
    var answeredAt: String?
    var createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, category, kind, question, options, status, answer
        case sourceAgent = "source_agent"
        case sourceTask = "source_task"
        case whyItMatters = "why_it_matters"
        case allowCustom = "allow_custom"
        case answerNote = "answer_note"
        case answeredAt = "answered_at"
        case createdAt = "created_at"
    }

    init(
        id: String,
        category: String = "General",
        kind: String = "multiple_choice",
        sourceAgent: String = "Chief of Staff",
        sourceTask: String = "",
        question: String,
        whyItMatters: String = "",
        options: [String] = [],
        allowCustom: Bool = true,
        status: String = "pending",
        answer: String? = nil,
        answerNote: String? = nil,
        answeredAt: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.category = category
        self.kind = kind
        self.sourceAgent = sourceAgent
        self.sourceTask = sourceTask
        self.question = question
        self.whyItMatters = whyItMatters
        self.options = options
        self.allowCustom = allowCustom
        self.status = status
        self.answer = answer
        self.answerNote = answerNote
        self.answeredAt = answeredAt
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? "General"
        let opts = try c.decodeIfPresent([String].self, forKey: .options) ?? []
        self.options = opts
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? (opts.isEmpty ? "open_text" : "multiple_choice")
        self.sourceAgent = try c.decodeIfPresent(String.self, forKey: .sourceAgent) ?? "Chief of Staff"
        self.sourceTask = try c.decodeIfPresent(String.self, forKey: .sourceTask) ?? ""
        self.question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        self.whyItMatters = try c.decodeIfPresent(String.self, forKey: .whyItMatters) ?? ""
        self.allowCustom = try c.decodeIfPresent(Bool.self, forKey: .allowCustom) ?? true
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        self.answer = try c.decodeIfPresent(String.self, forKey: .answer)
        self.answerNote = try c.decodeIfPresent(String.self, forKey: .answerNote)
        self.answeredAt = try c.decodeIfPresent(String.self, forKey: .answeredAt)
        self.createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
    }

    var isMultipleChoice: Bool {
        kind.lowercased() == "multiple_choice" && !options.isEmpty
    }

    var isPending: Bool { status.lowercased() == "pending" }
    var isAnswered: Bool { status.lowercased() == "answered" }
    var isSkipped: Bool { status.lowercased() == "skipped" }

    var xpReward: Int {
        isMultipleChoice ? 35 : 50
    }
}

struct V2LearningCounts: Codable, Equatable, Sendable {
    var pending: Int = 0
    var answered: Int = 0
    var skipped: Int = 0
    var total: Int = 0
    var coreRules: Int = 0

    enum CodingKeys: String, CodingKey {
        case pending, answered, skipped, total
        case coreRules = "core_rules"
    }

    init(pending: Int = 0, answered: Int = 0, skipped: Int = 0, total: Int = 0, coreRules: Int = 0) {
        self.pending = pending
        self.answered = answered
        self.skipped = skipped
        self.total = total
        self.coreRules = coreRules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pending = try c.decodeIfPresent(Int.self, forKey: .pending) ?? 0
        self.answered = try c.decodeIfPresent(Int.self, forKey: .answered) ?? 0
        self.skipped = try c.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        self.total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        self.coreRules = try c.decodeIfPresent(Int.self, forKey: .coreRules) ?? 0
    }
}

struct V2LearningPayload: Codable, Sendable {
    let ok: Bool?
    let updatedAt: String?
    let counts: V2LearningCounts?
    let questions: [V2LearningQuestion]?
    let learnedPreferencesMarkdown: String?

    enum CodingKeys: String, CodingKey {
        case ok, counts, questions
        case updatedAt = "updated_at"
        case learnedPreferencesMarkdown = "learned_preferences_markdown"
    }
}

struct V2LearningActionResponse: Codable, Sendable {
    let ok: Bool?
    let error: String?
    let addedCount: Int?
    let payload: V2LearningPayload?

    enum CodingKeys: String, CodingKey {
        case ok, error, payload
        case addedCount = "added_count"
    }
}

enum V2LearningFilterTab: String, CaseIterable, Hashable {
    case pending
    case tasteLab
    case founderLab
    case answered
    case learnedRules
    case all

    var label: String {
        switch self {
        case .pending: return "Play Quiz"
        case .tasteLab: return "Taste Lab"
        case .founderLab: return "Founder Lab"
        case .answered: return "Answered"
        case .learnedRules: return "Learned Brain"
        case .all: return "All Cards"
        }
    }

    var systemImage: String {
        switch self {
        case .pending: return "gamecontroller.fill"
        case .tasteLab: return "rectangle.split.2x1.fill"
        case .founderLab: return "target"
        case .answered: return "checkmark.seal.fill"
        case .learnedRules: return "brain.head.profile"
        case .all: return "square.stack.3d.up"
        }
    }
}

// MARK: - Brain Mastery Game Engine

struct V2BrainRank: Equatable, Sendable {
    let level: Int
    let title: String
    let emoji: String
    let minXP: Int
    let nextXP: Int?
    let accentHex: Color

    static let ladder: [V2BrainRank] = [
        V2BrainRank(level: 1, title: "Apprentice", emoji: "🌱", minXP: 0, nextXP: 320, accentHex: V2Theme.doneGreen),
        V2BrainRank(level: 2, title: "Sharp Operator", emoji: "⚡️", minXP: 320, nextXP: 600, accentHex: V2Theme.focusBlue),
        V2BrainRank(level: 3, title: "Mind Reader", emoji: "🧠", minXP: 600, nextXP: 950, accentHex: Color(red: 0.65, green: 0.42, blue: 0.98)),
        V2BrainRank(level: 4, title: "Twin Brain", emoji: "🎯", minXP: 950, nextXP: 1350, accentHex: V2Theme.revisionOrange),
        V2BrainRank(level: 5, title: "Founder Clone", emoji: "👑", minXP: 1350, nextXP: nil, accentHex: Color(red: 0.96, green: 0.72, blue: 0.16)),
    ]

    static func rank(for xp: Int) -> V2BrainRank {
        var current = ladder[0]
        for tier in ladder where xp >= tier.minXP {
            current = tier
        }
        return current
    }

    func progress(for xp: Int) -> Double {
        guard let nextXP, nextXP > minXP else { return 1.0 }
        return min(1.0, max(0.0, Double(xp - minXP) / Double(nextXP - minXP)))
    }

    func xpRemaining(for xp: Int) -> Int {
        guard let nextXP else { return 0 }
        return max(0, nextXP - xp)
    }
}

struct V2LearningCelebration: Identifiable, Equatable {
    let id = UUID()
    let xpGained: Int
    let headline: String
    let subtitle: String
    let isLevelUp: Bool
    let streak: Int
}

struct V2LearningClarificationTurn: Identifiable, Equatable, Sendable {
    let id: String
    let isUser: Bool
    let text: String
    let timestamp: String
}

enum V2LearningPlayLayout: String, CaseIterable {
    case deck
    case list

    var label: String {
        switch self {
        case .deck: return "Deck"
        case .list: return "List"
        }
    }

    var systemImage: String {
        switch self {
        case .deck: return "rectangle.stack.fill"
        case .list: return "list.bullet.rectangle.portrait"
        }
    }
}

private struct V2LearningSSHResult: Sendable {
    let stdout: Data
    let stderr: String
    let exitCode: Int32
    let launchError: String?

    var ok: Bool { launchError == nil && exitCode == 0 && !stdout.isEmpty }
}

// MARK: - Lightweight Brain host Thin-Client Store (Multiplexed SSH + Local Cache + Game State)

@MainActor
@Observable
final class V2LearningStore {
    var questions: [V2LearningQuestion] = []
    var counts = V2LearningCounts()
    var learnedPreferencesMarkdown: String = ""
    var updatedAt: String?
    var loaded = false
    var loading = false
    var generating = false
    var submittingQuestionIDs: Set<String> = []
    var recordingRule = false
    var errorMessage: String?
    var toastMessage: String?

    // Game session state (lightweight in-memory)
    var sessionStreak: Int = 0
    var bestSessionStreak: Int = 0
    var sessionAnsweredCount: Int = 0
    var sessionBonusXP: Int = 0
    var soundEnabled: Bool = true
    var activeCelebration: V2LearningCelebration?

    // Per-card Gemini clarification threads (in-memory per session; inference runs on Brain host)
    var clarificationThreads: [String: [V2LearningClarificationTurn]] = [:]
    var clarifyingQuestionIDs: Set<String> = []

    var totalXP: Int {
        (counts.answered * 35) + (counts.coreRules * 15) + sessionBonusXP
    }

    var currentRank: V2BrainRank {
        V2BrainRank.rank(for: totalXP)
    }

    var availableCategories: [String] {
        Array(Set(questions.map(\.category).filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    init() {
        if let cached = Self.loadLocalCache() {
            apply(cached, persistCache: false)
        }
    }

    func loadIfNeeded() {
        guard !loaded && !loading else { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        errorMessage = nil
        _ = await Self.flushPendingSyncToRemote()
        let res = await Self.runBrainLearn(args: ["--questions-json"])
        loading = false
        loaded = true

        if res.ok {
            if let payload = Self.decodePayload(from: res.stdout) {
                apply(payload, persistCache: true)
                return
            } else {
                errorMessage = "Received an unexpected learning payload format from Brain host. Tap Refresh to retry."
                return
            }
        }

        let detail = (res.launchError ?? res.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty {
            errorMessage = "Couldn't reach Brain host learning store (SSH exit \(res.exitCode)). Check your connection and tap Refresh."
        } else {
            let shortDetail = String(detail.prefix(140))
            errorMessage = "Couldn't reach Brain host learning store: \(shortDetail)"
        }
    }

    func submitAnswer(questionID: String, answer: String, note: String = "") async -> Bool {
        let trimmedAnswer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAnswer.isEmpty else { return false }

        let oldRank = currentRank
        let targetQuestion = questions.first(where: { $0.id == questionID })
        let wasPending = targetQuestion?.isPending ?? true
        let baseXP = targetQuestion?.xpReward ?? 35
        let noteBonus = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 15

        // Optimistic instant game update so card play feels snappy & zero-latency!
        let nextStreak = wasPending ? (sessionStreak + 1) : sessionStreak
        let streakBonus = wasPending && nextStreak >= 2 ? min(30, (nextStreak - 1) * 10) : 0
        let gainedXP = baseXP + noteBonus + streakBonus

        if let idx = questions.firstIndex(where: { $0.id == questionID }) {
            questions[idx].status = "answered"
            questions[idx].answer = trimmedAnswer
            questions[idx].answerNote = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : note
            if wasPending {
                counts.pending = max(0, counts.pending - 1)
                counts.answered += 1
            }
        }

        if wasPending {
            sessionStreak = nextStreak
            bestSessionStreak = max(bestSessionStreak, nextStreak)
            sessionAnsweredCount += 1
            sessionBonusXP += (noteBonus + streakBonus)
        }

        let newRank = currentRank
        let leveledUp = newRank.level > oldRank.level
        triggerCelebration(
            xpGained: gainedXP,
            streak: sessionStreak,
            leveledUp: leveledUp,
            newRank: newRank
        )

        submittingQuestionIDs.insert(questionID)
        errorMessage = nil
        var args = ["--answer-id", questionID, "--answer", trimmedAnswer]
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
            args.append(contentsOf: ["--detail", trimmedNote])
        }
        let res = await Self.runBrainLearn(args: args)
        submittingQuestionIDs.remove(questionID)

        if res.ok, let resp = Self.decodeActionResponse(from: res.stdout), resp.ok == true {
            if let payload = resp.payload {
                apply(payload, persistCache: true)
            } else {
                await refresh()
            }
            return true
        }

        // Local-first offline fallback: NEVER roll back Your Play answer when Brain host is asleep!
        persistCurrentStateLocally()
        Self.queuePendingSync(action: "answer", questionID: questionID, answer: trimmedAnswer, note: trimmedNote)
        let qText = targetQuestion?.question ?? questionID
        let ruleLine = "From now on, for '\(qText)': \(trimmedAnswer)\(trimmedNote.isEmpty ? "" : " (\(trimmedNote))")."
        V2GeminiChatService.triggerConversationLearning(source: "TaskBoard Play Quiz", userText: ruleLine)
        errorMessage = nil
        showToast("Saved locally to Brain (will sync to Brain host when online)")
        return true
    }

    func skip(questionID: String) async {
        // Optimistic bounce to skipped so flow never stalls
        if let idx = questions.firstIndex(where: { $0.id == questionID }), questions[idx].isPending {
            questions[idx].status = "skipped"
            counts.pending = max(0, counts.pending - 1)
            counts.skipped += 1
        }
        playSound("Tink")
        submittingQuestionIDs.insert(questionID)
        let res = await Self.runBrainLearn(args: ["--skip-id", questionID])
        submittingQuestionIDs.remove(questionID)
        if res.ok, let resp = Self.decodeActionResponse(from: res.stdout), resp.ok == true, let payload = resp.payload {
            apply(payload, persistCache: true)
            showToast("Skipped for now")
        } else {
            persistCurrentStateLocally()
            Self.queuePendingSync(action: "skip", questionID: questionID, answer: "", note: "")
            showToast("Skipped locally")
        }
    }

    func generateMoreQuestions() async {
        guard !generating else { return }
        generating = true
        errorMessage = nil
        let res = await Self.runBrainLearn(args: ["--generate-questions", "--count", "3"])
        if res.ok, let resp = Self.decodeActionResponse(from: res.stdout), resp.ok == true {
            generating = false
            if let payload = resp.payload {
                apply(payload, persistCache: true)
            }
            let added = resp.addedCount ?? 0
            playSound(added > 0 ? "Hero" : "Pop")
            showToast(added > 0 ? "🃏 Dealt \(added) fresh question\(added == 1 ? "" : "s") from recent tasks!" : "All caught up with current questions")
            return
        }

        // Local-first fallback when Brain host is offline: generate 3 fresh personalized quiz cards via local Claude CLI
        let existingQs = questions.map(\.question).joined(separator: " | ")
        let localNew = await Task.detached(priority: .userInitiated) {
            Self.generateLocalQuizQuestions(existingQuestions: existingQs)
        }.value
        generating = false

        if !localNew.isEmpty {
            let existingIDs = Set(questions.map(\.id))
            let fresh = localNew.filter { !existingIDs.contains($0.id) }
            questions.insert(contentsOf: fresh, at: 0)
            counts.pending = questions.filter(\.isPending).count
            counts.answered = questions.filter(\.isAnswered).count
            counts.skipped = questions.filter(\.isSkipped).count
            counts.total = questions.count
            persistCurrentStateLocally()
            playSound("Hero")
            showToast("🃏 Dealt \(fresh.count) fresh local challenge\(fresh.count == 1 ? "" : "s")!")
        } else {
            errorMessage = "Couldn't generate fresh questions right now."
        }
    }

    private func persistCurrentStateLocally() {
        let payload = V2LearningPayload(
            ok: true,
            updatedAt: ISO8601DateFormatter().string(from: Date()),
            counts: counts,
            questions: questions,
            learnedPreferencesMarkdown: learnedPreferencesMarkdown
        )
        Self.saveLocalCache(payload)
    }

    private static func queuePendingSync(action: String, questionID: String, answer: String, note: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskBoard/learning-pending-sync.json")
        var rows: [[String: String]] = []
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] {
            rows = decoded
        }
        rows.append([
            "action": action,
            "question_id": questionID,
            "answer": answer,
            "note": note,
            "ts": ISO8601DateFormatter().string(from: Date())
        ])
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let out = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted]) {
            try? out.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    nonisolated private static func generateLocalQuizQuestions(existingQuestions: String) -> [V2LearningQuestion] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let claude = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        guard let claude else { return [] }

        let prompt = """
        Generate 3 sharp, practical multiple-choice preference quiz questions for Alex Rivera (founder of Acme Analytics SaaS, ~$20.2K MRR Reddit marketing, and SEO clients Summit Retreats, Northstar, Meridian Metals, AcmeStaff).
        Goal: help his 11 AI agents better understand how he thinks, prioritizes, communicates, and makes design/product/sales calls.
        Avoid repeating: \(String(existingQuestions.prefix(1200)))
        Zero em dashes. Always write "Acme Analytics".
        Return ONLY a valid JSON array of 3 objects matching this exact schema:
        [
          {
            "id": "local-q-<6chars>",
            "category": "Client Strategy | Design & Craft | Sales & Growth | Product & Acme Analytics | Autonomy",
            "kind": "multiple_choice",
            "source_agent": "Chief of Staff",
            "source_task": "Overnight Calibration",
            "question": "Concise practical question?",
            "why_it_matters": "1 sentence on how all 11 agents will apply this.",
            "options": ["Option 1", "Option 2", "Option 3"],
            "allow_custom": true,
            "status": "pending",
            "created": "2026-11-24T23:58:00Z"
          }
        ]
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: claude)
        proc.arguments = ["-p", prompt, "--tools", "", "--output-format", "text"]
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        do { try proc.run() } catch { return [] }

        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let grp = DispatchGroup()
        grp.enter()
        DispatchQueue.global(qos: .utility).async {
            box.data = pipe.fileHandleForReading.readDataToEndOfFile()
            grp.leave()
        }
        if done.wait(timeout: .now() + 45) == .timedOut {
            proc.terminate()
            return []
        }
        _ = grp.wait(timeout: .now() + 2)
        guard let raw = String(data: box.data, encoding: .utf8),
              let start = raw.firstIndex(of: "["),
              let end = raw.lastIndex(of: "]"),
              start <= end else { return [] }
        let slice = Data(raw[start...end].utf8)
        return (try? JSONDecoder().decode([V2LearningQuestion].self, from: slice)) ?? []
    }

    func teachRule(ruleText: String, category: String = "preference") async -> Bool {
        let trimmed = ruleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !recordingRule else { return false }
        recordingRule = true
        errorMessage = nil
        let res = await Self.runBrainLearn(args: ["--record", trimmed, "--kind", category, "--no-reindex"])
        recordingRule = false
        if res.ok, let resp = Self.decodeActionResponse(from: res.stdout), resp.ok == true {
            sessionBonusXP += 35
            playSound("Glass")
            if let payload = resp.payload {
                apply(payload, persistCache: true)
            } else {
                await refresh()
            }
            showToast("⚡️ +35 XP · Rule added straight to your agent brain")
            return true
        }
        // Offline-safe local fallback: persist locally AND queue for Brain host sync on reconnect
        Self.queuePendingSync(action: "teach_rule", questionID: category, answer: trimmed, note: "")
        V2GeminiChatService.triggerConversationLearning(
            source: "TaskBoard Teach Rule (\(category))",
            userText: "Hard rule: \(trimmed)"
        )
        showToast("Saved locally to Brain (will sync to Brain host when online)")
        return true
    }

    /// Replays any offline-queued Learning answers, skips, or taught rules to Brain host.
    nonisolated static func flushPendingSyncToRemote() async -> Int {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskBoard/learning-pending-sync.json")
        guard let data = try? Data(contentsOf: url),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: String]],
              !rows.isEmpty else {
            return 0
        }
        var remaining: [[String: String]] = []
        var flushed = 0
        for row in rows {
            let action = (row["action"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let qid = (row["question_id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ans = (row["answer"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let note = (row["note"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var args: [String] = []
            if action == "skip", !qid.isEmpty {
                args = ["--skip-id", qid]
            } else if action == "teach_rule", !ans.isEmpty {
                args = ["--record", ans, "--kind", qid.isEmpty ? "preference" : qid, "--no-reindex"]
            } else if !qid.isEmpty, !ans.isEmpty {
                args = ["--answer-id", qid, "--answer", ans]
                if !note.isEmpty { args.append(contentsOf: ["--detail", note]) }
            } else {
                continue
            }
            let res = await runBrainLearn(args: args)
            if res.ok {
                flushed += 1
            } else {
                remaining.append(row)
            }
        }
        if flushed > 0 {
            if let out = try? JSONSerialization.data(withJSONObject: remaining, options: [.prettyPrinted]) {
                try? out.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        return flushed
    }

    func askClarification(for question: V2LearningQuestion, prompt userText: String) async {
        let trimmed = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !clarifyingQuestionIDs.contains(question.id) else { return }

        let tsNow = V2ConnectionsHelper.localShortTime(Date())
        let priorLines = (clarificationThreads[question.id] ?? []).suffix(8).map { turn in
            "\(turn.isUser ? "Alex" : "Agent"): \(turn.text)"
        }

        clarificationThreads[question.id, default: []].append(
            V2LearningClarificationTurn(
                id: "u-\(UUID().uuidString)",
                isUser: true,
                text: trimmed,
                timestamp: tsNow
            )
        )
        clarifyingQuestionIDs.insert(question.id)

        do {
            let reply = try await V2GeminiChatService.shared.sendLearningClarification(
                question: question,
                userMessage: trimmed,
                recentConversation: priorLines,
                model: .fast
            )
            clarifyingQuestionIDs.remove(question.id)
            clarificationThreads[question.id, default: []].append(
                V2LearningClarificationTurn(
                    id: "a-\(UUID().uuidString)",
                    isUser: false,
                    text: reply,
                    timestamp: V2ConnectionsHelper.localShortTime(Date())
                )
            )
        } catch {
            clarifyingQuestionIDs.remove(question.id)
            clarificationThreads[question.id, default: []].append(
                V2LearningClarificationTurn(
                    id: "e-\(UUID().uuidString)",
                    isUser: false,
                    text: "Couldn't get a clarification right now: \(V2PlainText.friendlyError(error))",
                    timestamp: V2ConnectionsHelper.localShortTime(Date())
                )
            )
        }
    }

    func recordTasteLabXP(points: Int, headline: String, subtitle: String) {
        let oldRank = currentRank
        sessionStreak += 1
        bestSessionStreak = max(bestSessionStreak, sessionStreak)
        sessionAnsweredCount += 1
        sessionBonusXP += points
        let newRank = currentRank
        let leveledUp = newRank.level > oldRank.level
        playSound(leveledUp ? "Hero" : "Pop")

        let celebration = V2LearningCelebration(
            xpGained: points,
            headline: leveledUp ? "LEVEL UP · \(newRank.emoji) \(newRank.title)!" : "+\(points) XP · \(headline)",
            subtitle: subtitle,
            isLevelUp: leveledUp,
            streak: sessionStreak
        )
        withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
            activeCelebration = celebration
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(leveledUp ? 1750 : 1150))
            withAnimation(.easeOut(duration: 0.25)) {
                if activeCelebration?.id == celebration.id {
                    activeCelebration = nil
                }
            }
        }
    }

    private func triggerCelebration(xpGained: Int, streak: Int, leveledUp: Bool, newRank: V2BrainRank) {
        let headline: String
        let subtitle: String
        if leveledUp {
            headline = "LEVEL UP · \(newRank.emoji) \(newRank.title)!"
            subtitle = "+\(xpGained) XP · Synced across all Brain host agents"
            playSound("Hero")
        } else if streak >= 3 {
            headline = "🔥 \(streak)x COMBO · +\(xpGained) XP!"
            subtitle = "Your agents just got noticeably sharper"
            playSound("Glass")
        } else {
            headline = "+\(xpGained) XP · Brain Upgraded!"
            subtitle = "Saved & live across all Brain host agents"
            playSound("Pop")
        }

        let celebration = V2LearningCelebration(
            xpGained: xpGained,
            headline: headline,
            subtitle: subtitle,
            isLevelUp: leveledUp,
            streak: streak
        )
        withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
            activeCelebration = celebration
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(leveledUp ? 1750 : 1050))
            withAnimation(.easeOut(duration: 0.25)) {
                if activeCelebration?.id == celebration.id {
                    activeCelebration = nil
                }
            }
        }
    }

    func playSound(_ name: String) {
        guard soundEnabled else { return }
        if let s = NSSound(named: NSSound.Name(name)) {
            s.volume = 0.35
            s.play()
        }
    }

    private func apply(_ payload: V2LearningPayload, persistCache: Bool) {
        if let qs = payload.questions {
            questions = qs
        }
        if let c = payload.counts {
            counts = c
        } else {
            counts = V2LearningCounts(
                pending: questions.filter(\.isPending).count,
                answered: questions.filter(\.isAnswered).count,
                skipped: questions.filter(\.isSkipped).count,
                total: questions.count,
                coreRules: counts.coreRules
            )
        }
        if let md = payload.learnedPreferencesMarkdown {
            learnedPreferencesMarkdown = md
            Self.mirrorLearnedPreferencesToLocalBrain(md)
        }
        updatedAt = payload.updatedAt
        if persistCache {
            Self.saveLocalCache(payload)
        }
    }

    /// Mirrors Brain host's LEARNED-PREFERENCES.md onto local ~/.taskboard/memory/LEARNED-PREFERENCES.md
    /// so TaskBoard's BrainContextPack (Chief of Staff chat, card chat, draft regeneration) immediately sees
    /// every Play Quiz decision and Taught Rule.
    private static func mirrorLearnedPreferencesToLocalBrain(_ markdown: String) {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let memURL = BrainConfig.current.brainHome
            .appendingPathComponent("memory/LEARNED-PREFERENCES.md")
        let dir = memURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let existing = try? String(contentsOf: memURL, encoding: .utf8),
           existing.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
            return
        }
        try? Data((trimmed + "\n").utf8).write(to: memURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: memURL.path)
    }

    private func showToast(_ text: String) {
        withAnimation(V2Theme.snappy) { toastMessage = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            withAnimation(V2Theme.snappy) {
                if toastMessage == text { toastMessage = nil }
            }
        }
    }

    // MARK: - Local Cache (Instant Open, 0 KB AI RAM)

    private static var cacheFileURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("TaskBoard/learning-cache.json")
    }

    private static func loadLocalCache() -> V2LearningPayload? {
        guard let data = try? Data(contentsOf: cacheFileURL) else { return nil }
        return decodePayload(from: data)
    }

    private static func saveLocalCache(_ payload: V2LearningPayload) {
        let url = cacheFileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    // MARK: - JSON Decoding & Multiplexed SSH

    nonisolated static func decodePayload(from data: Data) -> V2LearningPayload? {
        if let p = try? JSONDecoder().decode(V2LearningPayload.self, from: data) {
            return p
        }
        guard let str = String(data: data, encoding: .utf8),
              let firstBrace = str.firstIndex(of: "{"),
              let lastBrace = str.lastIndex(of: "}"),
              firstBrace <= lastBrace else { return nil }
        let slice = Data(str[firstBrace...lastBrace].utf8)
        return try? JSONDecoder().decode(V2LearningPayload.self, from: slice)
    }

    nonisolated static func decodeActionResponse(from data: Data) -> V2LearningActionResponse? {
        if let r = try? JSONDecoder().decode(V2LearningActionResponse.self, from: data) {
            return r
        }
        guard let str = String(data: data, encoding: .utf8),
              let firstBrace = str.firstIndex(of: "{"),
              let lastBrace = str.lastIndex(of: "}"),
              firstBrace <= lastBrace else { return nil }
        let slice = Data(str[firstBrace...lastBrace].utf8)
        return try? JSONDecoder().decode(V2LearningActionResponse.self, from: slice)
    }

    nonisolated private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs `taskboard-brain learn ...` locally (or on configured remote host).
    nonisolated private static func runBrainLearn(args: [String]) async -> V2LearningSSHResult {
        await Task.detached(priority: .userInitiated) {
            let res = BrainTransport.runBrainBin(
                "taskboard-brain",
                args: ["learn"] + args,
                stdinData: nil,
                timeoutSeconds: 20
            )
            return V2LearningSSHResult(
                stdout: res.stdout,
                stderr: res.stderrText,
                exitCode: res.exitCode,
                launchError: res.launchError ?? (res.timedOut ? "Timed out reaching Brain" : nil)
            )
        }.value
    }
}

// MARK: - Category Theme Helpers

private enum V2LearningCategoryStyle {
    static func icon(for category: String) -> String {
        let low = category.lowercased()
        if low.contains("design") || low.contains("quality") { return "🎨" }
        if low.contains("pric") || low.contains("propos") { return "💰" }
        if low.contains("voice") || low.contains("tone") || low.contains("writ") { return "✍️" }
        if low.contains("client") || low.contains("outreach") || low.contains("comm") { return "💬" }
        if low.contains("auto") || low.contains("operat") || low.contains("workflow") { return "⚡️" }
        if low.contains("deliver") || low.contains("seo") || low.contains("reddit") { return "🚀" }
        return "✨"
    }

    static func accent(for category: String) -> Color {
        let low = category.lowercased()
        if low.contains("design") || low.contains("quality") { return Color(red: 0.72, green: 0.44, blue: 0.98) }
        if low.contains("pric") || low.contains("propos") { return Color(red: 0.95, green: 0.65, blue: 0.16) }
        if low.contains("voice") || low.contains("tone") || low.contains("writ") { return V2Theme.focusBlue }
        if low.contains("client") || low.contains("comm") { return V2Theme.doneGreen }
        if low.contains("auto") || low.contains("operat") { return V2Theme.revisionOrange }
        return V2Theme.focusBlue
    }
}

// MARK: - Playful Learning Workspace View ("Brain Quest" Game Arena + Brain Rules + Card Browser)

struct V2LearningWorkspaceView: View {
    let store: V2LearningStore
    @Binding var selectedTab: V2LearningFilterTab
    @Binding var selectedCategory: String?
    let searchQuery: String
    let sidebarVisible: Bool
    let onToggleSidebar: () -> Void
    var onOpenSettings: () -> Void = {}

    @AppStorage("v2.learning.playLayout") private var playLayoutRaw: String = V2LearningPlayLayout.deck.rawValue
    @State private var tasteStore = V2TasteLabStore()
    @State private var founderStore = V2FounderLabStore()
    @State private var teachRuleText = ""
    @State private var showTeachComposer = false
    @State private var playIndex: Int = 0
    @State private var bouncedIDs: [String] = []
    @State private var keyMonitor: Any?
    @State private var showPlayCompletedDrawer: Bool = false

    private var playLayout: V2LearningPlayLayout {
        V2LearningPlayLayout(rawValue: playLayoutRaw) ?? .deck
    }

    private var filteredQuestions: [V2LearningQuestion] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.questions.filter { item in
            switch selectedTab {
            case .pending:
                guard item.isPending else { return false }
            case .answered:
                guard item.isAnswered else { return false }
            case .all:
                break
            case .learnedRules, .tasteLab, .founderLab:
                return false
            }
            if let cat = selectedCategory, !cat.isEmpty, item.category != cat {
                return false
            }
            if !q.isEmpty {
                let hay = [item.question, item.whyItMatters, item.category, item.sourceAgent, item.sourceTask, item.answer ?? ""]
                    .joined(separator: " ")
                    .lowercased()
                return hay.contains(q)
            }
            return true
        }
    }

    /// Ordered Play Queue: prioritizes Design & Client Quality first, puts bounced-for-later cards at the tail.
    private var playQueue: [V2LearningQuestion] {
        let pending = filteredQuestions
        let bouncedSet = Set(bouncedIDs)
        let front = pending.filter { !bouncedSet.contains($0.id) }
        let back = bouncedIDs.compactMap { id in pending.first(where: { $0.id == id }) }
        return front + back
    }

    private var activePlayCard: V2LearningQuestion? {
        let queue = playQueue
        guard !queue.isEmpty else { return nil }
        let safeIdx = max(0, min(playIndex, queue.count - 1))
        return queue[safeIdx]
    }

    var body: some View {
        VStack(spacing: 0) {
            learningGameHUD
            Rectangle().fill(V2Theme.border).frame(height: 1)

            if let err = store.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(V2Theme.revisionOrange)
                    Text(err)
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(2)
                    Spacer()
                    V2GhostButton(title: "Retry", compact: true) {
                        Task { await store.refresh() }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .background(V2Theme.surface)
                Rectangle().fill(V2Theme.border).frame(height: 1)
            }

            ZStack {
                switch selectedTab {
                case .pending:
                    playArenaView
                case .tasteLab:
                    V2TasteLabView(tasteStore: tasteStore, learningStore: store)
                case .founderLab:
                    V2FounderLabView(founderStore: founderStore, learningStore: store)
                case .learnedRules:
                    learnedRulesView
                case .answered, .all:
                    questionsFeedView
                }

                // Celebration burst overlay (XP pop + vector sparkles!)
                if let celebration = store.activeCelebration {
                    V2CelebrationOverlay(celebration: celebration)
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 0.82).combined(with: .opacity))
                        .zIndex(20)
                }
            }
        }
        .overlay(alignment: .top) {
            if let toast = store.toastMessage {
                Text(toast)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                    .shadow(color: V2Theme.toastShadow, radius: 12, y: 5)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .task {
            store.loadIfNeeded()
        }
        .onChange(of: selectedCategory) { _, _ in
            playIndex = 0
        }
        .onChange(of: playQueue.count) { _, newCount in
            if playIndex >= newCount {
                playIndex = max(0, newCount - 1)
            }
        }
        .onAppear { installKeyboardPlayMonitor() }
        .onDisappear { removeKeyboardPlayMonitor() }
    }

    // MARK: - Clean 64pt Top Bar (No Duplicate Mode Tabs!) + Inline Progress Strip

    private var learningHeaderTitle: String {
        switch selectedTab {
        case .pending: return "Questions for you"
        case .tasteLab: return "Taste Lab"
        case .founderLab: return "Founder Lab"
        case .answered: return "Answered"
        case .learnedRules: return "Learned rules"
        case .all: return "All questions"
        }
    }

    private var learningHeaderCount: Int {
        switch selectedTab {
        case .pending: return store.counts.pending
        case .tasteLab: return tasteStore.remainingCount
        case .founderLab: return founderStore.remainingCount
        case .answered: return store.counts.answered
        case .learnedRules: return store.counts.coreRules + store.counts.answered
        case .all: return store.counts.total
        }
    }

    private var learningGameHUD: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                if !sidebarVisible {
                    HStack(spacing: 4) {
                        V2TopBarIconButton(
                            systemImage: "sidebar.left",
                            size: 28,
                            iconSize: 13,
                            helpText: "Show sidebar"
                        ) {
                            onToggleSidebar()
                        }
                        .accessibilityLabel("Show sidebar")

                        V2TopBarIconButton(
                            systemImage: "gearshape",
                            size: 28,
                            iconSize: 13,
                            helpText: "Settings (⌘,)"
                        ) {
                            onOpenSettings()
                        }
                        .accessibilityLabel("Settings")
                    }
                    .padding(.trailing, 2)
                    .transition(.opacity)
                }

                Text(learningHeaderTitle)
                    .font(V2Theme.titleLarge)
                    .tracking(-0.25)
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)

                Text("\(learningHeaderCount)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
            }

            Spacer(minLength: 8)

            V2SecondaryButton(
                title: showTeachComposer ? "Close" : "Teach",
                systemImage: "plus.bubble",
                compact: true
            ) {
                withAnimation(V2Theme.snappy) {
                    showTeachComposer.toggle()
                }
            }

            V2PrimaryButton(
                title: store.generating ? "Dealing…" : "Deal 3 new",
                systemImage: "sparkles",
                disabled: store.generating || store.loading
            ) {
                Task { await store.generateMoreQuestions() }
            }
            .help("Ask your Brain host Chief of Staff to generate 3 fresh questions from recent tasks")

            V2TopBarIconButton(
                systemImage: store.soundEnabled ? "speaker.wave.2" : "speaker.slash",
                size: 30,
                iconSize: 12.5,
                helpText: store.soundEnabled ? "Mute game sounds" : "Enable game sounds"
            ) {
                store.soundEnabled.toggle()
            }

            V2TopBarIconButton(
                systemImage: "arrow.clockwise",
                size: 30,
                iconSize: 12.5,
                disabled: store.loading,
                helpText: "Sync with Brain host brain"
            ) {
                Task { await store.refresh() }
            }
        }
        .padding(.top, 26)
        .padding(.bottom, 8)
        .padding(.leading, sidebarVisible ? 16 : 12)
        .padding(.trailing, 18)
        .frame(height: V2Theme.topBarHeight)
        .background(V2Theme.windowBackground)
    }

    private var learningProgressStrip: some View {
        let rank = store.currentRank
        let xp = store.totalXP
        let progress = rank.progress(for: xp)
        let remaining = rank.xpRemaining(for: xp)

        return HStack(spacing: 16) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(V2Theme.primaryFill)
                        .frame(width: 30, height: 30)
                    Text("\(rank.level)")
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                        .foregroundStyle(V2Theme.primaryForeground)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(rank.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("Level \(rank.level) of 5")
                        .font(.system(size: 11))
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("\(xp) XP")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(V2Theme.textPrimary)
                    Spacer()
                    Text(remaining > 0 ? "\(remaining) XP to next level" : "Top level reached")
                        .font(.system(size: 11))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(V2Theme.border)
                        Capsule()
                            .fill(V2Theme.textPrimary)
                            .frame(width: max(6, geo.size.width * progress))
                            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: progress)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 14) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(store.sessionStreak)")
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("streak")
                        .font(.system(size: 10.5))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(store.counts.pending)")
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("left")
                        .font(.system(size: 10.5))
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    // MARK: - Play Arena (1 Focused Game Card at a Time!)

    private var playArenaView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 16) {
                learningProgressStrip

                if showTeachComposer {
                    teachRuleCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Category topic round picker + Deck / List format toggle
                HStack(alignment: .center, spacing: 10) {
                    if !store.availableCategories.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                topicChip(title: "All Topics", emoji: "🎲", count: store.questions.filter(\.isPending).count, isSelected: selectedCategory == nil) {
                                    withAnimation(V2Theme.snappy) { selectedCategory = nil }
                                }
                                ForEach(store.availableCategories, id: \.self) { cat in
                                    let cnt = store.questions.filter { $0.isPending && $0.category == cat }.count
                                    if cnt > 0 || selectedCategory == cat {
                                        topicChip(
                                            title: cat,
                                            emoji: V2LearningCategoryStyle.icon(for: cat),
                                            count: cnt,
                                            isSelected: selectedCategory == cat
                                        ) {
                                            withAnimation(V2Theme.snappy) {
                                                selectedCategory = (selectedCategory == cat) ? nil : cat
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 2)
                        }
                    } else {
                        Spacer()
                    }

                    // Format toggle: Play Deck (1 card) vs Classic Structured List (all cards)
                    HStack(spacing: 3) {
                        ForEach(V2LearningPlayLayout.allCases, id: \.self) { mode in
                            let active = playLayout == mode
                            Button {
                                withAnimation(V2Theme.snappy) {
                                    playLayoutRaw = mode.rawValue
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: mode.systemImage)
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(mode.label)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.textSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(active ? V2Theme.primaryFill : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                    .help("Switch between Deck game mode (one card at a time) and classic structured List mode")
                }

                if store.loading && store.questions.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.regular)
                        Text("Shuffling your agent questions from Brain host…")
                            .font(V2Theme.bodyRegular)
                            .foregroundStyle(V2Theme.textSecondary)
                    }
                    .padding(.vertical, 64)
                    .frame(maxWidth: .infinity)
                } else if playQueue.isEmpty {
                    victoryRoundCard
                } else if playLayout == .list {
                    // Classic structured list format (with full XP, streak, and inline Gemini clarify!)
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(playQueue) { question in
                            V2LearningListCard(
                                question: question,
                                isSubmitting: store.submittingQuestionIDs.contains(question.id),
                                clarificationTurns: store.clarificationThreads[question.id] ?? [],
                                isClarifying: store.clarifyingQuestionIDs.contains(question.id),
                                onSubmit: { answer, note in
                                    Task { _ = await store.submitAnswer(questionID: question.id, answer: answer, note: note) }
                                },
                                onSkip: {
                                    Task { await store.skip(questionID: question.id) }
                                },
                                onAskClarify: { prompt in
                                    Task { await store.askClarification(for: question, prompt: prompt) }
                                }
                            )
                        }
                    }
                } else if let currentCard = activePlayCard {
                    let queue = playQueue
                    let safeIdx = max(0, min(playIndex, queue.count - 1))

                    // Deck progress meter + prev/next controls
                    HStack(spacing: 10) {
                        HStack(spacing: 4) {
                            ForEach(0..<min(queue.count, 16), id: \.self) { idx in
                                Capsule()
                                    .fill(idx == safeIdx ? V2Theme.focusBlue : (idx < safeIdx ? V2Theme.doneGreen.opacity(0.6) : V2Theme.borderStrong))
                                    .frame(width: idx == safeIdx ? 22 : 8, height: 5)
                                    .animation(V2Theme.snappy, value: safeIdx)
                            }
                        }

                        Text("Card \(safeIdx + 1) of \(queue.count)")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(V2Theme.textSecondary)

                        Spacer()

                        if currentCard.isMultipleChoice {
                            Text("Keys 1-\(min(currentCard.options.count, 5)) to answer · S to skip")
                                .font(.system(size: 11))
                                .foregroundStyle(V2Theme.textTertiary)
                        }

                        HStack(spacing: 4) {
                            V2IconCircleButton(
                                systemImage: "chevron.left",
                                size: 26,
                                iconSize: 10,
                                disabled: safeIdx == 0,
                                helpText: "Previous card (←)"
                            ) {
                                withAnimation(V2Theme.snappy) {
                                    playIndex = max(0, safeIdx - 1)
                                }
                            }
                            V2IconCircleButton(
                                systemImage: "chevron.right",
                                size: 26,
                                iconSize: 10,
                                disabled: safeIdx >= queue.count - 1,
                                helpText: "Next card (→)"
                            ) {
                                withAnimation(V2Theme.snappy) {
                                    playIndex = min(queue.count - 1, safeIdx + 1)
                                }
                            }
                        }
                    }

                    // Layered Card Stack (gives tactile card-game depth!)
                    ZStack(alignment: .bottom) {
                        if queue.count > 2 {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(V2Theme.surface.opacity(0.45))
                                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(V2Theme.border.opacity(0.6), lineWidth: 1))
                                .frame(height: 36)
                                .padding(.horizontal, 28)
                                .offset(y: 15)
                        }
                        if queue.count > 1 {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(V2Theme.surface.opacity(0.75))
                                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                .frame(height: 36)
                                .padding(.horizontal, 14)
                                .offset(y: 8)
                        }

                        V2PlayDeckCard(
                            question: currentCard,
                            isSubmitting: store.submittingQuestionIDs.contains(currentCard.id),
                            clarificationTurns: store.clarificationThreads[currentCard.id] ?? [],
                            isClarifying: store.clarifyingQuestionIDs.contains(currentCard.id),
                            onLockIn: { answer, note in
                                Task {
                                    _ = await store.submitAnswer(questionID: currentCard.id, answer: answer, note: note)
                                }
                            },
                            onPassToBack: {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                                    bouncedIDs.removeAll { $0 == currentCard.id }
                                    bouncedIDs.append(currentCard.id)
                                    store.playSound("Tink")
                                }
                            },
                            onDismissSkip: {
                                Task { await store.skip(questionID: currentCard.id) }
                            },
                            onAskClarify: { prompt in
                                Task { await store.askClarification(for: currentCard, prompt: prompt) }
                            }
                        )
                        .id(currentCard.id)
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                    }
                    .padding(.bottom, 20)
                }

                let answeredPlayItems = store.questions.filter { $0.isAnswered && (selectedCategory == nil || $0.category == selectedCategory) }
                if !answeredPlayItems.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            withAnimation(V2Theme.snappy) { showPlayCompletedDrawer.toggle() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: showPlayCompletedDrawer ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(V2Theme.textTertiary)
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(V2Theme.doneGreen)
                                Text("Completed (\(answeredPlayItems.count))")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(V2Theme.textSecondary)
                                Spacer()
                                Text(showPlayCompletedDrawer ? "Hide" : "Expand past answers")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        if showPlayCompletedDrawer {
                            VStack(spacing: 6) {
                                ForEach(answeredPlayItems.prefix(20)) { q in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(q.question)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        if let ans = q.answer, !ans.isEmpty {
                                            Text("Answer: \(ans)")
                                                .font(.system(size: 11.5, weight: .medium))
                                                .foregroundStyle(V2Theme.doneGreen)
                                        }
                                        if let note = q.answerNote, !note.isEmpty {
                                            Text("\"\(note)\"")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(V2Theme.textSecondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: playLayout == .list ? 880 : 780)
            .frame(maxWidth: .infinity)
        }
    }

    private func topicChip(title: String, emoji: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isSelected ? V2Theme.primaryForeground.opacity(0.75) : V2Theme.textTertiary)
            }
            .foregroundStyle(isSelected ? V2Theme.primaryForeground : V2Theme.textSecondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(isSelected ? V2Theme.primaryFill : V2Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? Color.clear : V2Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var victoryRoundCard: some View {
        let rank = store.currentRank
        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(V2Theme.surfaceRaised)
                    .frame(width: 48, height: 48)
                Image(systemName: "checkmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(V2Theme.doneGreen)
            }

            VStack(spacing: 6) {
                Text(selectedCategory == nil ? "All caught up for today" : "All \(selectedCategory ?? "") questions completed")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Text("Every answer you locked in is saved to your Brain DNA and active across all 11 agents.")
                    .font(V2Theme.bodyRegular)
                    .foregroundStyle(V2Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }

            if store.generating {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("Crafting 3 fresh challenges from your Brain DNA...")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 10) {
                victoryStat(label: "Level", value: "Lv \(rank.level)")
                victoryStat(label: "Total XP", value: "\(store.totalXP)")
                victoryStat(label: "Best Streak", value: "\(max(store.bestSessionStreak, store.sessionStreak))")
                victoryStat(label: "Active Rules", value: "\(store.counts.coreRules + store.counts.answered)")
            }

            HStack(spacing: 10) {
                if selectedCategory != nil {
                    V2SecondaryButton(title: "Back to All Topics", systemImage: "square.grid.2x2") {
                        withAnimation(V2Theme.snappy) { selectedCategory = nil }
                    }
                }
                V2PrimaryButton(
                    title: store.generating ? "Loading Fresh Challenges..." : "Load 3 Fresh Challenges",
                    systemImage: "sparkles",
                    disabled: store.generating
                ) {
                    Task { await store.generateMoreQuestions() }
                }
                V2SecondaryButton(title: "View Learned Brain", systemImage: "brain.head.profile") {
                    withAnimation(V2Theme.snappy) { selectedTab = .learnedRules }
                }
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 36)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func victoryStat(label: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 16, weight: .bold).monospacedDigit())
                .foregroundStyle(V2Theme.textPrimary)
            Text(label)
                .font(V2Theme.micro)
                .foregroundStyle(V2Theme.textTertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(V2Theme.windowBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    // MARK: - Keyboard Play Shortcuts (1-5 to answer, S / arrows to navigate)

    private func installKeyboardPlayMonitor() {
        removeKeyboardPlayMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only intercept when in Play tab Deck mode, no modal text editor focused, no Cmd/Ctrl/Opt modifier
            guard selectedTab == .pending && playLayout == .deck else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.isEmpty else { return event }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView || responder is NSTextField {
                return event
            }
            guard let card = activePlayCard, !store.submittingQuestionIDs.contains(card.id) else {
                return event
            }

            if let chars = event.charactersIgnoringModifiers?.lowercased() {
                if card.isMultipleChoice, let digit = Int(chars), digit >= 1, digit <= card.options.count {
                    let chosen = card.options[digit - 1]
                    Task { _ = await store.submitAnswer(questionID: card.id, answer: chosen, note: "") }
                    return nil
                }
                if chars == "s" {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                        bouncedIDs.removeAll { $0 == card.id }
                        bouncedIDs.append(card.id)
                        store.playSound("Tink")
                    }
                    return nil
                }
            }
            if event.keyCode == 124 { // Right arrow
                let count = playQueue.count
                if count > 1 {
                    withAnimation(V2Theme.snappy) { playIndex = min(count - 1, playIndex + 1) }
                    return nil
                }
            } else if event.keyCode == 123 { // Left arrow
                if playIndex > 0 {
                    withAnimation(V2Theme.snappy) { playIndex = max(0, playIndex - 1) }
                    return nil
                }
            }
            return event
        }
    }

    private func removeKeyboardPlayMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    // MARK: - Teach a Rule Card

    private var teachRuleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("⚡️").font(.system(size: 14))
                Text("Teach your agents a rule directly (+35 XP)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }
            Text("Write any preference, design rule, pricing boundary, or tone check. It takes effect immediately across all Brain host agents.")
                .font(V2Theme.micro)
                .foregroundStyle(V2Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            V2GrowingTextEditor(
                text: $teachRuleText,
                minHeight: 72,
                isEnabled: !store.recordingRule,
                focusNonce: 0
            )
            .padding(6)
            .background(V2Theme.windowBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            HStack {
                Spacer()
                V2PrimaryButton(
                    title: store.recordingRule ? "Saving…" : "Lock in rule (+35 XP)",
                    systemImage: "checkmark",
                    disabled: store.recordingRule || teachRuleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    let rule = teachRuleText
                    Task {
                        if await store.teachRule(ruleText: rule) {
                            teachRuleText = ""
                            withAnimation(V2Theme.snappy) { showTeachComposer = false }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    // MARK: - Answered & All Cards List View

    private var questionsFeedView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                if showTeachComposer {
                    teachRuleCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if filteredQuestions.isEmpty {
                    VStack(spacing: 10) {
                        Text(selectedTab == .answered ? "🎯" : "🃏")
                            .font(.system(size: 30))
                        Text(selectedTab == .answered ? "No answered cards yet. Jump into Play Quiz!" : "No cards match this filter.")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        if selectedTab == .answered {
                            V2PrimaryButton(title: "Start playing", systemImage: "gamecontroller.fill") {
                                withAnimation(V2Theme.snappy) { selectedTab = .pending }
                            }
                        }
                    }
                    .padding(.vertical, 48)
                    .frame(maxWidth: .infinity)
                } else {
                    ForEach(filteredQuestions) { question in
                        V2LearningListCard(
                            question: question,
                            isSubmitting: store.submittingQuestionIDs.contains(question.id),
                            clarificationTurns: store.clarificationThreads[question.id] ?? [],
                            isClarifying: store.clarifyingQuestionIDs.contains(question.id),
                            onSubmit: { answer, note in
                                Task { _ = await store.submitAnswer(questionID: question.id, answer: answer, note: note) }
                            },
                            onSkip: {
                                Task { await store.skip(questionID: question.id) }
                            },
                            onAskClarify: { prompt in
                                Task { await store.askClarification(for: question, prompt: prompt) }
                            }
                        )
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: - Learned Brain Rules View

    private var learnedRulesView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                if showTeachComposer {
                    teachRuleCard
                }

                let sections = Self.parsePreferenceSections(store.learnedPreferencesMarkdown)
                if sections.isEmpty {
                    Text("No learned rules loaded yet. Tap Sync above to pull from your Brain host brain.")
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textSecondary)
                        .padding(.top, 24)
                } else {
                    ForEach(sections, id: \.title) { sec in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(sec.title.uppercased())
                                .font(V2Theme.sectionHeader)
                                .tracking(0.6)
                                .foregroundStyle(V2Theme.textTertiary)
                            VStack(alignment: .leading, spacing: 9) {
                                ForEach(Array(sec.bullets.enumerated()), id: \.offset) { _, bullet in
                                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                                        Circle()
                                            .fill(V2Theme.focusBlue)
                                            .frame(width: 5, height: 5)
                                            .offset(y: -2)
                                        Text(V2PlainText.humanize(bullet))
                                            .font(V2Theme.bodyRegular)
                                            .foregroundStyle(V2Theme.textPrimary)
                                            .lineSpacing(3.5)
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(V2Theme.surface, in: V2Theme.cardShape)
                            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private struct PrefSection {
        let title: String
        let bullets: [String]
    }

    private static func parsePreferenceSections(_ markdown: String) -> [PrefSection] {
        var out: [PrefSection] = []
        var curTitle = ""
        var curBullets: [String] = []
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                if !curTitle.isEmpty && !curBullets.isEmpty {
                    out.append(PrefSection(title: curTitle, bullets: curBullets))
                }
                curTitle = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                curBullets = []
            } else if line.hasPrefix("- ") {
                let item = String(line.dropFirst(2))
                    .replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if !item.isEmpty {
                    curBullets.append(item)
                }
            }
        }
        if !curTitle.isEmpty && !curBullets.isEmpty {
            out.append(PrefSection(title: curTitle, bullets: curBullets))
        }
        return out
    }
}

// MARK: - Play Arena Hero Card (1-Click Instant Play + Hover Polish + Optional Nuance)

private struct V2PlayDeckCard: View {
    let question: V2LearningQuestion
    let isSubmitting: Bool
    let clarificationTurns: [V2LearningClarificationTurn]
    let isClarifying: Bool
    let onLockIn: (String, String) -> Void
    let onPassToBack: () -> Void
    let onDismissSkip: () -> Void
    let onAskClarify: (String) -> Void

    @State private var hoveredIndex: Int?
    @State private var chosenFlashIndex: Int?
    @State private var showCustomDrawer = false
    @State private var showClarifyDrawer = false
    @State private var customText = ""
    @State private var selectedForNuance: String?

    private var catAccent: Color {
        V2LearningCategoryStyle.accent(for: question.category)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Card top bar: Clean outline category label + agent + muted XP
            HStack(spacing: 8) {
                V2StyledChip(
                    text: question.category,
                    tint: catAccent,
                    style: .outline
                )

                HStack(spacing: 4.5) {
                    Image(systemName: "cpu")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                    Text(V2PlainText.friendlyAgentName(question.sourceAgent))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                }

                Spacer()

                Text("+\(question.xpReward) XP")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textTertiary)
            }

            // Big readable Question Headline
            Text(question.question)
                .font(.system(size: 19, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(3.5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            // Why this helps + source task context (calm neutral inset, no colored wash)
            if !question.whyItMatters.isEmpty || !question.sourceTask.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !question.whyItMatters.isEmpty {
                        Text(question.whyItMatters)
                            .font(.system(size: 13))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !question.sourceTask.isEmpty {
                        Text("Triggered by: \(question.sourceTask)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
            }

            // Interactive Play Controls (strictly neutral surfaces + monochrome active ink)
            if question.isMultipleChoice {
                VStack(spacing: 8) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { idx, opt in
                        let isHovered = hoveredIndex == idx
                        let isFlashing = chosenFlashIndex == idx
                        let isSelectedForNuance = showCustomDrawer && selectedForNuance == opt
                        let active = isFlashing || isSelectedForNuance

                        Button {
                            if showCustomDrawer {
                                withAnimation(V2Theme.snappy) { selectedForNuance = opt }
                            } else {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                    chosenFlashIndex = idx
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                    onLockIn(opt, "")
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                // Clean monochrome keycap
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(active ? V2Theme.primaryFill : V2Theme.surfaceRaised)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(active ? Color.clear : V2Theme.borderStrong, lineWidth: 1)
                                        )
                                        .frame(width: 24, height: 24)
                                    if isFlashing {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(V2Theme.primaryForeground)
                                    } else {
                                        Text("\(idx + 1)")
                                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.textSecondary)
                                    }
                                }

                                Text(opt)
                                    .font(.system(size: 13.5, weight: (active || isHovered) ? .semibold : .regular))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)

                                Spacer(minLength: 6)

                                Image(systemName: isFlashing ? "checkmark" : "arrow.right")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(isFlashing ? V2Theme.doneGreen : (isHovered ? V2Theme.textPrimary : V2Theme.textTertiary.opacity(0.45)))
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                (active || isHovered) ? V2Theme.surfaceRaised : V2Theme.surface,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(
                                        active ? V2Theme.textPrimary : (isHovered ? V2Theme.borderStrong : V2Theme.border),
                                        lineWidth: active ? 1.4 : 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSubmitting || chosenFlashIndex != nil)
                        .onHover { hovering in
                            hoveredIndex = hovering ? idx : (hoveredIndex == idx ? nil : hoveredIndex)
                        }
                    }
                }

                // Optional custom answer / nuance drawer
                if question.allowCustom {
                    if showCustomDrawer {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(selectedForNuance == nil ? "Write your own answer (+50 XP):" : "Add nuance to your selected option (+15 XP bonus):")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textSecondary)
                            V2GrowingTextEditor(
                                text: $customText,
                                minHeight: 68,
                                isEnabled: !isSubmitting,
                                focusNonce: 1
                            )
                            .padding(6)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))

                            HStack(spacing: 8) {
                                let finalAnswer = selectedForNuance ?? customText.trimmingCharacters(in: .whitespacesAndNewlines)
                                let finalNote = selectedForNuance != nil ? customText.trimmingCharacters(in: .whitespacesAndNewlines) : ""
                                V2PrimaryButton(
                                    title: isSubmitting ? "Saving…" : "Save answer",
                                    systemImage: "checkmark",
                                    disabled: isSubmitting || finalAnswer.isEmpty
                                ) {
                                    onLockIn(finalAnswer, finalNote)
                                }
                                V2GhostButton(title: "Cancel", compact: true) {
                                    withAnimation(V2Theme.snappy) {
                                        showCustomDrawer = false
                                        selectedForNuance = nil
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            } else {
                // Open-text long-form challenge card (+50 XP)
                VStack(alignment: .leading, spacing: 10) {
                    V2GrowingTextEditor(
                        text: $customText,
                        minHeight: 112,
                        isEnabled: !isSubmitting,
                        focusNonce: 0
                    )
                    .padding(8)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))

                    HStack(spacing: 10) {
                        V2PrimaryButton(
                            title: isSubmitting ? "Saving…" : "Save answer (+50 XP)",
                            systemImage: "checkmark",
                            disabled: isSubmitting || customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ) {
                            onLockIn(customText.trimmingCharacters(in: .whitespacesAndNewlines), "")
                        }
                        Spacer()
                    }
                }
            }

            // Bottom card action bar
            HStack(spacing: 8) {
                V2GhostButton(
                    title: clarificationTurns.isEmpty
                        ? (showClarifyDrawer ? "Hide chat" : "Ask to clarify")
                        : (showClarifyDrawer ? "Hide chat (\(clarificationTurns.count))" : "Clarify (\(clarificationTurns.count))"),
                    systemImage: "bubble.left.and.text.bubble.right",
                    compact: true
                ) {
                    withAnimation(V2Theme.snappy) { showClarifyDrawer.toggle() }
                }
                .help("Ask Gemini to explain what this question means with real examples from your tasks")

                if question.isMultipleChoice && question.allowCustom && !showCustomDrawer {
                    V2GhostButton(title: "Custom / add nuance", systemImage: "pencil.line", compact: true) {
                        withAnimation(V2Theme.snappy) { showCustomDrawer = true }
                    }
                }

                Spacer()

                V2GhostButton(title: "Later", systemImage: "arrow.uturn.right", compact: true, disabled: isSubmitting) {
                    onPassToBack()
                }
                .help("Send this card to the back of the deck (S)")

                V2GhostButton(title: "Skip", systemImage: "forward.end", compact: true, disabled: isSubmitting) {
                    onDismissSkip()
                }
                .help("Skip this question permanently")
            }
            .padding(.top, 2)

            if showClarifyDrawer || !clarificationTurns.isEmpty {
                V2LearningClarifyDrawer(
                    question: question,
                    turns: clarificationTurns,
                    isClarifying: isClarifying,
                    accent: V2Theme.textPrimary,
                    onAsk: onAskClarify
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
        .shadow(color: V2Theme.cardShadow, radius: 6, y: 2)
    }
}

// MARK: - Calm Monochrome Confirmation Toast (No Rainbow Gradients)

private struct V2CelebrationOverlay: View {
    let celebration: V2LearningCelebration
    @State private var animate = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(V2Theme.doneGreen)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(celebration.headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.primaryForeground)
                Text(celebration.subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(V2Theme.primaryForeground.opacity(0.75))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(V2Theme.primaryFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: V2Theme.toastShadow, radius: 14, y: 6)
        .offset(y: animate ? -14 : 6)
        .animation(.spring(response: 0.34, dampingFraction: 0.8), value: animate)
        .onAppear {
            animate = true
        }
    }
}

// MARK: - Inline Gemini Clarification Chat (Inside Every Learning Card)

private struct V2LearningClarifyDrawer: View {
    let question: V2LearningQuestion
    let turns: [V2LearningClarificationTurn]
    let isClarifying: Bool
    let accent: Color
    let onAsk: (String) -> Void

    @State private var inputText = ""
    @State private var isFocused = false
    @State private var focusNonce = 0

    private var starterPrompts: [String] {
        if question.isMultipleChoice {
            return [
                "What do you mean by this?",
                "Give me a real example from my tasks",
                "What changes with each option?"
            ]
        }
        return [
            "What are you looking for here?",
            "Give me a real example from my tasks"
        ]
    }

    private var canSend: Bool {
        !isClarifying && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                V2ChatSpeakerAvatarView(speakerName: "Gemini", size: 18)
                Text("ASK GEMINI TO CLARIFY")
                    .font(V2Theme.sectionHeader)
                    .tracking(0.5)
                    .foregroundStyle(V2Theme.textTertiary)
                Spacer()
                if isClarifying {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Explaining…")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }
            }

            if turns.isEmpty {
                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(starterPrompts, id: \.self) { starter in
                        Button {
                            onAsk(starter)
                        } label: {
                            Text(starter)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(V2Theme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(isClarifying)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(turns) { turn in
                        if turn.isUser {
                            HStack {
                                Spacer(minLength: 48)
                                Text(turn.text)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                            }
                        } else {
                            HStack(alignment: .top, spacing: 8) {
                                V2ChatSpeakerAvatarView(speakerName: "Gemini", size: 20)
                                    .padding(.top, 2)
                                V2StructuredChatBody(rawProse: turn.text, agentName: "Gemini", compact: true)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                Spacer(minLength: 24)
                            }
                        }
                    }
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    V2MultilineComposer(
                        text: $inputText,
                        isFocused: $isFocused,
                        focusNonce: focusNonce,
                        isEnabled: !isClarifying,
                        minHeight: 34,
                        maxHeight: 100,
                        onSubmit: { submit() }
                    )
                    .fixedSize(horizontal: false, vertical: true)

                    if inputText.isEmpty {
                        Text("Ask what this means or for a concrete example…")
                            .font(.system(size: 13))
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.leading, 9)
                            .padding(.top, 7)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .allowsHitTesting(false)
                    }
                }

                Button { submit() } label: {
                    ZStack {
                        Circle()
                            .fill(canSend ? V2Theme.primaryFill : V2Theme.surface)
                            .overlay(Circle().strokeBorder(canSend ? Color.clear : V2Theme.border, lineWidth: 1))
                            .frame(width: 26, height: 26)
                        if isClarifying {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(canSend ? V2Theme.primaryForeground : V2Theme.textTertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isFocused ? accent.opacity(0.7) : V2Theme.borderStrong, lineWidth: isFocused ? 1.2 : 1)
            )
        }
        .padding(13)
        .background(V2Theme.windowBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func submit() {
        guard canSend else { return }
        let msg = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        inputText = ""
        onAsk(msg)
    }
}

// MARK: - Classic Structured List Card (List Play Mode + Answered / All Cards Tabs)

private struct V2LearningListCard: View {
    let question: V2LearningQuestion
    let isSubmitting: Bool
    let clarificationTurns: [V2LearningClarificationTurn]
    let isClarifying: Bool
    let onSubmit: (String, String) -> Void
    let onSkip: () -> Void
    let onAskClarify: (String) -> Void

    @State private var selectedOption: String?
    @State private var customAnswerText: String = ""
    @State private var extraNoteText: String = ""
    @State private var editingAnswered = false
    @State private var showClarifyDrawer = false

    private var catAccent: Color {
        V2LearningCategoryStyle.accent(for: question.category)
    }

    private var effectiveAnswer: String {
        if question.isMultipleChoice {
            if let sel = selectedOption, !sel.isEmpty { return sel }
            return customAnswerText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return customAnswerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header chips: Outline category label, plain agent text, clean learned/XP metadata
            HStack(spacing: 8) {
                V2StyledChip(
                    text: question.category,
                    tint: catAccent,
                    style: .outline
                )
                V2StyledChip(
                    text: question.isMultipleChoice ? "Multiple choice" : "Long answer",
                    tint: V2Theme.textSecondary,
                    style: .outline,
                    muted: true
                )
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                    Text(V2PlainText.friendlyAgentName(question.sourceAgent))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
                if question.isAnswered {
                    V2StyledChip(
                        text: "Learned",
                        tint: V2Theme.doneGreen,
                        style: .outline
                    )
                } else {
                    Text("+\(question.xpReward) XP")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }

            // Question headline
            Text(question.question)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if !question.whyItMatters.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.top, 2)
                    Text(question.whyItMatters)
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !question.sourceTask.isEmpty {
                Text("Triggered by: \(question.sourceTask)")
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
            }

            if question.isAnswered && !editingAnswered {
                VStack(alignment: .leading, spacing: 6) {
                    Text("YOUR ANSWER")
                        .font(V2Theme.sectionHeader)
                        .tracking(0.5)
                        .foregroundStyle(V2Theme.doneGreen)
                    Text(question.answer ?? "")
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note = question.answerNote, !note.isEmpty {
                        Text("Note: \(note)")
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textSecondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                HStack {
                    V2GhostButton(
                        title: clarificationTurns.isEmpty
                            ? (showClarifyDrawer ? "Hide chat" : "Ask to clarify")
                            : (showClarifyDrawer ? "Hide chat (\(clarificationTurns.count))" : "Clarify (\(clarificationTurns.count))"),
                        systemImage: "bubble.left.and.text.bubble.right",
                        compact: true
                    ) {
                        withAnimation(V2Theme.snappy) { showClarifyDrawer.toggle() }
                    }
                    Spacer()
                    V2GhostButton(title: "Update answer", systemImage: "pencil", compact: true) {
                        selectedOption = question.isMultipleChoice ? question.answer : nil
                        customAnswerText = question.isMultipleChoice ? "" : (question.answer ?? "")
                        extraNoteText = question.answerNote ?? ""
                        editingAnswered = true
                    }
                }
            } else {
                if question.isMultipleChoice {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { idx, opt in
                            let isSelected = selectedOption == opt
                            Button {
                                withAnimation(V2Theme.snappy) { selectedOption = opt }
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    ZStack {
                                        Circle()
                                            .strokeBorder(isSelected ? catAccent : V2Theme.borderStrong, lineWidth: isSelected ? 2 : 1.2)
                                            .frame(width: 18, height: 18)
                                        if isSelected {
                                            Circle()
                                                .fill(catAccent)
                                                .frame(width: 10, height: 10)
                                        }
                                    }
                                    .padding(.top, 1)

                                    Text(opt)
                                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(V2Theme.textPrimary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)

                                    Spacer(minLength: 4)

                                    Text("\(idx + 1)")
                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(V2Theme.textTertiary)
                                }
                                .padding(.horizontal, 13)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    isSelected ? V2Theme.surfaceRaised : V2Theme.surface,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(isSelected ? V2Theme.textPrimary : V2Theme.border, lineWidth: isSelected ? 1.4 : 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isSubmitting)
                        }
                    }

                    if question.allowCustom {
                        TextField(
                            selectedOption == nil ? "Or type your own preference…" : "Optional nuance or exception to remember (+15 XP)…",
                            text: selectedOption == nil ? $customAnswerText : $extraNoteText
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(V2Theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(V2Theme.windowBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                        .disabled(isSubmitting)
                    }
                } else {
                    V2GrowingTextEditor(
                        text: $customAnswerText,
                        minHeight: 104,
                        isEnabled: !isSubmitting,
                        focusNonce: 0
                    )
                    .padding(6)
                    .background(V2Theme.windowBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }

                HStack(spacing: 10) {
                    V2PrimaryButton(
                        title: isSubmitting ? "Teaching agents…" : "Save & teach agents",
                        systemImage: "brain.head.profile",
                        disabled: isSubmitting || effectiveAnswer.isEmpty
                    ) {
                        let ans = effectiveAnswer
                        let note = selectedOption != nil ? extraNoteText : ""
                        editingAnswered = false
                        onSubmit(ans, note)
                    }

                    V2GhostButton(
                        title: clarificationTurns.isEmpty
                            ? (showClarifyDrawer ? "Hide chat" : "Ask to clarify")
                            : (showClarifyDrawer ? "Hide chat (\(clarificationTurns.count))" : "Clarify (\(clarificationTurns.count))"),
                        systemImage: "bubble.left.and.text.bubble.right",
                        compact: true
                    ) {
                        withAnimation(V2Theme.snappy) { showClarifyDrawer.toggle() }
                    }
                    .help("Ask Gemini to explain what this question means with real examples from your tasks")

                    Spacer()

                    if editingAnswered {
                        V2GhostButton(title: "Cancel", compact: true) { editingAnswered = false }
                    } else if question.isPending {
                        V2GhostButton(title: "Skip for now", compact: true, disabled: isSubmitting) { onSkip() }
                    }
                }
            }

            if showClarifyDrawer || !clarificationTurns.isEmpty {
                V2LearningClarifyDrawer(
                    question: question,
                    turns: clarificationTurns,
                    isClarifying: isClarifying,
                    accent: catAccent,
                    onAsk: onAskClarify
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(18)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
    }
}
#endif
