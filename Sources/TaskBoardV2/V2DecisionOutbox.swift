#if os(macOS)
import Foundation
import Observation
import OSLog
import Shared

/// Durable, app-level outbox for Your answers and card decisions.
/// Persisted atomically to `~/Library/Application Support/TaskOS/taskboard-v2-outbox.json`,
/// completely decoupled from SwiftUI View lifecycles so closing a card or quitting the app
/// never loses an answer. Delivers directly to TaskBoard Brain over SSH (`brainhost`), with
/// Notion page blocks updated as a mirror, and retries with exponential backoff.
@MainActor
@Observable
final class V2DecisionOutbox {
    static let shared = V2DecisionOutbox()

    enum DeliveryStatus: String, Codable, Equatable, Sendable {
        case sending
        case retrying
        case delivered
        case failed
    }

    struct Entry: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let dedupeKey: String
        let pageID: String?
        let taskID: String
        let title: String
        let notionURL: String
        let decision: String          // "answer", "send", "revise", "discard", "sent"
        let decisionNotionLabel: String
        let agentName: String
        let agentKind: String         // "brain", "terminal", "grok"
        let finalText: String
        let questionID: String?
        let answer: String?
        let customSentNotice: String?
        let createdAt: Date
        var status: DeliveryStatus
        var brainDelivered: Bool
        var notionMirrored: Bool
        var attempts: Int
        var nextRetryAt: Date?
        var deliveredAt: Date?
        var lastError: String?
    }

    typealias BrainDeliverer = @Sendable (Entry) async -> (ok: Bool, detail: String)
    typealias NotionMirrorer = @Sendable (Entry) async -> (ok: Bool, detail: String)

    private static let logger = Logger(subsystem: "dev.taskboard.app", category: "V2DecisionOutbox")
    private static let retryDelaysSeconds: [TimeInterval] = [5, 15, 45, 120, 300]

    private let fileURL: URL
    private let deliverToBrain: BrainDeliverer
    private let mirrorToNotion: NotionMirrorer

    private(set) var entries: [Entry] = []
    private var workerTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var isProcessing = false

    init(
        fileURL: URL? = nil,
        deliverToBrain: BrainDeliverer? = nil,
        mirrorToNotion: NotionMirrorer? = nil
    ) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = support.appendingPathComponent("TaskOS/taskboard-v2-outbox.json")
        }
        self.deliverToBrain = deliverToBrain ?? Self.defaultBrainDeliverer
        self.mirrorToNotion = mirrorToNotion ?? Self.defaultNotionMirrorer
        load()
    }

    // MARK: - Public API

    @discardableResult
    func enqueueAnswer(
        pageID: String?,
        taskID: String,
        title: String,
        notionURL: String?,
        agent: V2OriginAgent,
        questionID: String,
        answer: String
    ) -> Entry {
        let dedupe = "ans-\((pageID ?? taskID).lowercased())-\(questionID)-\(Int(Date().timeIntervalSince1970 / 5))"
        return enqueue(
            dedupeKey: dedupe,
            pageID: pageID,
            taskID: taskID,
            title: title,
            notionURL: notionURL ?? "",
            decision: V2DecisionKind.answered.cliValue,
            decisionNotionLabel: V2DecisionKind.answered.notionLabel,
            agentName: agent.name,
            agentKind: agent.kind.rawValue,
            finalText: answer,
            questionID: questionID,
            answer: answer,
            customSentNotice: nil
        )
    }

    @discardableResult
    func enqueueDecision(
        pageID: String?,
        taskID: String,
        title: String,
        notionURL: String?,
        decision: V2DecisionKind,
        agent: V2OriginAgent,
        finalText: String,
        questionID: String? = nil,
        answer: String? = nil,
        customSentNotice: String? = nil,
        mirrorToNotion: Bool = true
    ) -> Entry {
        let scopeKey = (pageID ?? taskID).lowercased()
        let sig = Self.stableFingerprint("\(decision.cliValue)|\(scopeKey)|\(finalText.trimmingCharacters(in: .whitespacesAndNewlines))")
        let dedupe = "dec-\(decision.cliValue)-\(scopeKey)-\(sig)"
        return enqueue(
            dedupeKey: dedupe,
            pageID: pageID,
            taskID: taskID,
            title: title,
            notionURL: notionURL ?? "",
            decision: decision.cliValue,
            decisionNotionLabel: decision.notionLabel,
            agentName: agent.name,
            agentKind: agent.kind.rawValue,
            finalText: finalText,
            questionID: questionID,
            answer: answer,
            customSentNotice: customSentNotice,
            skipNotionMirror: !mirrorToNotion
        )
    }

    private func enqueue(
        dedupeKey: String,
        pageID: String?,
        taskID: String,
        title: String,
        notionURL: String,
        decision: String,
        decisionNotionLabel: String,
        agentName: String,
        agentKind: String,
        finalText: String,
        questionID: String?,
        answer: String?,
        customSentNotice: String?,
        skipNotionMirror: Bool = false
    ) -> Entry {
        if let existing = entries.first(where: { $0.dedupeKey == dedupeKey }) {
            scheduleProcessing()
            return existing
        }
        let entry = Entry(
            id: UUID().uuidString,
            dedupeKey: dedupeKey,
            pageID: pageID,
            taskID: taskID,
            title: title,
            notionURL: notionURL,
            decision: decision,
            decisionNotionLabel: decisionNotionLabel,
            agentName: agentName,
            agentKind: agentKind,
            finalText: finalText,
            questionID: questionID,
            answer: answer,
            customSentNotice: customSentNotice,
            createdAt: Date(),
            status: .sending,
            brainDelivered: false,
            notionMirrored: skipNotionMirror || (pageID == nil || pageID?.isEmpty == true),
            attempts: 0,
            nextRetryAt: nil,
            deliveredAt: nil,
            lastError: nil
        )
        entries.append(entry)
        pruneDeliveredIfNeeded()
        persist()
        scheduleProcessing()
        return entry
    }

    func resumePending() {
        let hasPending = entries.contains { !$0.brainDelivered || !$0.notionMirrored }
        if hasPending {
            scheduleProcessing()
        }
    }

    /// Returns the latest outbox entry for a specific agent question on a page/task.
    func entry(pageID: String?, taskID: String, questionID: String) -> Entry? {
        let normPage = pageID?.lowercased()
        return entries.last { entry in
            guard entry.questionID == questionID else { return false }
            if let normPage, let ep = entry.pageID?.lowercased(), ep == normPage {
                return true
            }
            return entry.taskID == taskID
        }
    }

    /// Returns delivery status label for UI ("Sending…" or "Delivered ✅").
    func deliveryState(pageID: String?, taskID: String, questionID: String) -> DeliveryStatus? {
        guard let e = entry(pageID: pageID, taskID: taskID, questionID: questionID) else {
            return nil
        }
        if e.brainDelivered {
            return .delivered
        }
        return e.status
    }

    /// Returns the answer text stored in the durable outbox for a question (survives window close/relaunch).
    func pendingOrDeliveredAnswer(pageID: String?, taskID: String, questionID: String) -> String? {
        entry(pageID: pageID, taskID: taskID, questionID: questionID)?.answer
    }

    /// Processes all due outbox items immediately (awaitable for tests and CLI).
    func flushNow() async {
        await processPendingLoop(maxPasses: 1)
    }

    // MARK: - Background Worker

    private func scheduleProcessing() {
        sleepTask?.cancel()
        sleepTask = nil
        if isProcessing { return }
        workerTask?.cancel()
        workerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.processPendingLoop(maxPasses: nil)
        }
    }

    private static func stableFingerprint(_ text: String) -> String {
        // Deterministic 64-bit FNV-1a hex fingerprint for dedupeKey stability across launches
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    private func processPendingLoop(maxPasses: Int?) async {
        guard !isProcessing else { return }
        isProcessing = true
        defer {
            sleepTask = nil
            isProcessing = false
        }

        var pass = 0
        while !Task.isCancelled {
            if let maxPasses, pass >= maxPasses { break }
            pass += 1

            let now = Date()
            // Snapshot stable entry IDs (not array indices) so concurrent enqueue/prune cannot shift targets.
            let dueIDs = entries.compactMap { e -> String? in
                let needsWork = !e.brainDelivered || !e.notionMirrored
                guard needsWork else { return nil }
                if let retryAt = e.nextRetryAt, retryAt > now { return nil }
                return e.id
            }

            if dueIDs.isEmpty {
                // Find soonest scheduled retry, if any.
                let soonest = entries.compactMap { e -> Date? in
                    guard !e.brainDelivered || !e.notionMirrored else { return nil }
                    return e.nextRetryAt
                }.min()
                guard let soonest, maxPasses == nil else { break }
                let waitSeconds = max(1.0, min(60.0, soonest.timeIntervalSinceNow))
                let sleeper = Task<Void, Never> {
                    _ = try? await Task.sleep(for: .seconds(waitSeconds))
                }
                sleepTask = sleeper
                await sleeper.value
                sleepTask = nil
                continue
            }

            for entryID in dueIDs {
                guard let idx = entries.firstIndex(where: { $0.id == entryID }) else { continue }
                var entry = entries[idx]
                guard !entry.brainDelivered || !entry.notionMirrored else { continue }
                entry.status = entry.attempts == 0 ? .sending : .retrying
                entry.attempts += 1
                entries[idx] = entry
                persist()

                // 1. Direct delivery to TaskBoard Brain over SSH (primary path).
                var brainOK = entry.brainDelivered
                var brainDetail = ""
                if !brainOK {
                    let res = await deliverToBrain(entry)
                    brainOK = res.ok
                    brainDetail = res.detail
                }

                // 2. Mirror to Notion page blocks (secondary mirror).
                var notionOK = entry.notionMirrored
                var notionDetail = ""
                if !notionOK {
                    let res = await mirrorToNotion(entry)
                    notionOK = res.ok
                    notionDetail = res.detail
                }

                if let curIdx = entries.firstIndex(where: { $0.id == entryID }) {
                    var updated = entries[curIdx]
                    updated.brainDelivered = brainOK
                    updated.notionMirrored = notionOK
                    if brainOK {
                        updated.status = .delivered
                        if updated.deliveredAt == nil {
                            updated.deliveredAt = Date()
                        }
                    } else {
                        updated.status = .retrying
                    }

                    if brainOK && notionOK {
                        updated.nextRetryAt = nil
                        updated.lastError = nil
                        Self.logger.info("outbox delivered id=\(updated.id, privacy: .public) decision=\(updated.decision, privacy: .public)")
                    } else {
                        let delayIdx = min(max(0, updated.attempts - 1), Self.retryDelaysSeconds.count - 1)
                        let delay = Self.retryDelaysSeconds[delayIdx]
                        updated.nextRetryAt = Date().addingTimeInterval(delay)
                        let errs = [brainOK ? nil : brainDetail, notionOK ? nil : notionDetail].compactMap { $0 }.filter { !$0.isEmpty }
                        updated.lastError = errs.joined(separator: "; ")
                        Self.logger.warning("outbox retry id=\(updated.id, privacy: .public) attempt=\(updated.attempts) brain=\(brainOK) notion=\(notionOK)")
                    }
                    entries[curIdx] = updated
                    persist()
                }
            }
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder.iso8601.decode([Entry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder.iso8601.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func pruneDeliveredIfNeeded() {
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        entries.removeAll { entry in
            entry.brainDelivered && entry.notionMirrored && (entry.deliveredAt ?? entry.createdAt) < cutoff
        }
        if entries.count > 200 {
            let pending = entries.filter { !$0.brainDelivered || !$0.notionMirrored }
            let delivered = entries.filter { $0.brainDelivered && $0.notionMirrored }.suffix(120)
            entries = pending + delivered
        }
    }

    // MARK: - Default Deliverers

    private static let defaultBrainDeliverer: BrainDeliverer = { entry in
        let payload: [String: Any] = [
            "dedupe_key": entry.dedupeKey,
            "page_id": (entry.pageID ?? entry.taskID).lowercased(),
            "title": entry.title,
            "url": entry.notionURL,
            "decision": entry.decisionNotionLabel,
            "decision_cli": entry.decision,
            "agent": entry.agentName,
            "question_id": entry.questionID ?? "",
            "answer": entry.answer ?? "",
            "text": entry.finalText
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload) else {
            return (false, "encode_failed")
        }

        // Run blocking local/remote Brain CLI delivery off the Swift cooperative thread pool
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = BrainTransport.runBrainBin(
                    "taskboard-brain",
                    args: ["deliver-decision"],
                    stdinData: jsonData,
                    timeoutSeconds: 25
                )
                if res.ok {
                    continuation.resume(returning: (true, res.routeUsed))
                    return
                }
                let detail = res.launchError ?? (res.timedOut ? "timeout" : (res.stderrText.isEmpty ? "exit \(res.exitCode)" : String(res.stderrText.prefix(120))))
                continuation.resume(returning: (false, detail))
            }
        }
    }

    private static let defaultNotionMirrorer: NotionMirrorer = { entry in
        guard let pageID = entry.pageID, !pageID.isEmpty else {
            return (true, "no_page")
        }
        let kind = V2RouteKind(rawValue: entry.agentKind) ?? .brain
        let agent = V2OriginAgent(
            name: entry.agentName,
            kind: kind,
            session: nil,
            fromNotionBody: false
        )
        let decision: V2DecisionKind = {
            switch entry.decision {
            case "sent": return .sent
            case "send": return .send
            case "discard": return .discard
            case "revise": return .revise
            case "answer": return .answered
            default: return .answered
            }
        }()
        do {
            _ = try await V2RevisionService.shared.writeDecisionBlocksOnly(
                pageID: pageID,
                decision: decision,
                agent: agent,
                finalText: entry.finalText,
                questionID: entry.questionID,
                answer: entry.answer,
                customSentNotice: entry.customSentNotice
            )
            return (true, "notion_ok")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    nonisolated private static func runProcess(
        executable: String,
        arguments: [String],
        stdinData: Data,
        timeoutSeconds: Double
    ) -> (ok: Bool, detail: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        do {
            try process.run()
        } catch {
            return (false, "launch_failed")
        }

        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
        try? stdinPipe.fileHandleForWriting.close()

        final class Box: @unchecked Sendable { var data = Data() }
        let outBox = Box()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 0.5)
            return (false, "timeout")
        }
        _ = readGroup.wait(timeout: .now() + 1.0)

        guard process.terminationStatus == 0 else {
            return (false, "exit_\(process.terminationStatus)")
        }
        if let json = try? JSONSerialization.jsonObject(with: outBox.data) as? [String: Any],
           let ok = json["ok"] as? Bool {
            return (ok, (json["status"] as? String) ?? (ok ? "ok" : "error"))
        }
        return (true, "ok")
    }

    // MARK: - Self-Test (--selftest-draft-meta)

    static func selfTestPersistenceAndDelivery() -> [String] {
        var failures: [String] = []
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("taskboard-outbox-test-\(UUID().uuidString)")
        let file = tmpDir.appendingPathComponent("outbox.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        final class Counter: @unchecked Sendable {
            var brainCalls = 0
            var notionCalls = 0
        }
        let counter = Counter()

        // 1. Enqueue with failing first attempt -> persisted to disk with .retrying status
        let box1 = V2DecisionOutbox(
            fileURL: file,
            deliverToBrain: { _ in
                counter.brainCalls += 1
                return (false, "simulated_offline")
            },
            mirrorToNotion: { _ in
                counter.notionCalls += 1
                return (true, "ok")
            }
        )
        let agent = V2OriginAgent(name: "TaskBoard Brain", kind: .grok, session: nil, fromNotionBody: false)
        let entry = box1.enqueueAnswer(
            pageID: "11111111-2222-3333-4444-555555555502",
            taskID: "task-solispay",
            title: "Solis Pay test",
            notionURL: "https://notion.so/test",
            agent: agent,
            questionID: "q-step-1",
            answer: "(B) Create a Share Links report"
        )
        if !FileManager.default.fileExists(atPath: file.path) {
            failures.append("V2DecisionOutbox: did not persist immediately on enqueue")
        }
        if box1.deliveryState(pageID: entry.pageID, taskID: entry.taskID, questionID: "q-step-1") != .sending {
            failures.append("V2DecisionOutbox: expected initial state .sending")
        }

        // 2. Simulate app relaunch / new instance loading from disk and delivering successfully
        let box2 = V2DecisionOutbox(
            fileURL: file,
            deliverToBrain: { _ in (true, "ssh_ok") },
            mirrorToNotion: { _ in (true, "notion_ok") }
        )
        if box2.entries.count != 1 || box2.entries.first?.answer != "(B) Create a Share Links report" {
            failures.append("V2DecisionOutbox: failed to reload persisted answer from disk")
        }
        let sem = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await box2.flushNow()
            sem.signal()
        }
        // Pump runloop briefly while MainActor task finishes
        let deadline = Date().addingTimeInterval(3.0)
        while sem.wait(timeout: .now() + 0.01) == .timedOut && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        if box2.deliveryState(pageID: entry.pageID, taskID: entry.taskID, questionID: "q-step-1") != .delivered {
            failures.append("V2DecisionOutbox: expected .delivered after flush, got \(String(describing: box2.deliveryState(pageID: entry.pageID, taskID: entry.taskID, questionID: "q-step-1")))")
        }
        return failures
    }
}

private extension JSONEncoder {
    static let iso8601: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()
}

private extension JSONDecoder {
    static let iso8601: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()
}
#endif
